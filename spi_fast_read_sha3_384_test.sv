class gpio_prot_en_test extends host_i2c_base_test;
    `uvm_component_utils(gpio_prot_en_test)

    typedef struct packed {
        logic [23:0] page_addr;
        bit [7:0] first_offset;
        bit [7:0] last_offset;
        bit i2c_entry_override;
    } gpio_range_t;

    // MODIFY: Keep legacy shard numbers and append the two new words.
    localparam int GPIO_NEW_RANGE = 6;
    localparam int GPIO_LEGACY_WORDS = 20;
    localparam int GPIO_NUM_SHARDS = GPIO_LEGACY_WORDS + 2;
    localparam int GPIO_TC_DEFAULT = 1;
    localparam int GPIO_TC_4570 = 2;

    gpio_range_t gpio_ranges[GPIO_NEW_RANGE + 1];
    logic [7:0] expected_bytes[bit [31:0]];
    int gpio_tc, shard, extra_shard;

    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction

    // Preserve the pin-control and reserved bits in byte and AMBA accesses.
    local function bit [7:0] gpio_rw_mask(input bit [31:0] addr);
        case (addr)
            {m_host_top_cfg.dig_reg_page_addr_0,    8'h1C}: return 8'h38;
            {m_host_top_cfg.test_mode_page_addr_0, 8'hAF}: return 8'hD1;
            {m_host_top_cfg.test_mode_page_addr_1, 8'h0B}: return 8'h03;
            default:                                      return 8'hFF;
        endcase
    endfunction

    // Program the actual ENTRY bit with DEBUG enabled, then apply the tested DEBUG value.
    local task set_gpio_protection_config(input bit debug_en, input bit protect_en, input bit entry_en);
        logic [7:0] ctrl_low, ctrl_high;

        force_eff_mcu_debug_en(1'b1);
        force_allow_list_and_gpio_prot_enable(1'b0, 1'b0, protect_en);
        mcu_reg_rd_host(m_host_top_cfg.access_blocking_page_addr_1, 8'h03, ctrl_high);
        ctrl_high[3] = entry_en;
        mcu_reg_wr_host(m_host_top_cfg.access_blocking_page_addr_1, 8'h03, ctrl_high);
        force_eff_mcu_debug_en(debug_en);
        mcu_reg_rd_host(m_host_top_cfg.access_blocking_page_addr_1, 8'h02, ctrl_low);
        mcu_reg_rd_host(m_host_top_cfg.access_blocking_page_addr_1, 8'h03, ctrl_high);
        if (ctrl_low[2] !== protect_en || ctrl_high[3] !== entry_en)
            `uvm_fatal("GPIO_PROT_CFG",
                $sformatf("GPIO_PROT_EN exp=%0b read=%0b ALLOW_TEST_ENTRY exp=%0b read=%0b",
                          protect_en, ctrl_low[2], entry_en, ctrl_high[3]))
    endtask

    // MODIFY: Use the same word selection for the baseline and access checks.
    local function bit gpio_word_selected(input int range_index, input int word_index);
        if (gpio_tc == GPIO_TC_4570)
            return range_index == GPIO_NEW_RANGE;
        return shard < 0 || word_index == shard || word_index == extra_shard;
    endfunction

    // Capture a byte baseline through MCU before checking the I2C access paths.
    local task capture_gpio_baseline();
        logic [31:0] addr;
        logic [7:0] data;
        int unsigned byte_index;

        byte_index = 0;
        foreach (gpio_ranges[i]) begin
            for (int unsigned offset = gpio_ranges[i].first_offset;
                 offset <= gpio_ranges[i].last_offset; offset++, byte_index++) begin
                // Match the aligned word's shard in run_gpio_prot_case.
                if (!gpio_word_selected(i, int'(byte_index / 4)))
                    continue;
                addr = {gpio_ranges[i].page_addr, offset[7:0]};
                data = 'x;
                mcu_reg_rd_host(addr[31:8], addr[7:0], data);
                if ($isunknown(data & gpio_rw_mask(addr)))
                    `uvm_fatal("GPIO_PROT_BASELINE", $sformatf("Unknown baseline at 0x%08h: 0x%02h", addr, data))
                expected_bytes[addr] = data & gpio_rw_mask(addr);
            end
        end
    endtask

    // Check one unaligned I2C32 burst across two words in the same GPIO range.
    local task check_gpio_i2c32_burst(
        input logic [6:0] dev_addr,
        input logic [31:0] first_word_addr,
        input bit first_word_allowed,
        input bit second_word_allowed
    );
        logic [31:0] burst_addr, addr;
        logic [7:0] baseline[3], masks[3];
        logic [7:0] expected, actual;
        byte payload[$];
        bit write_allowed;

        burst_addr = first_word_addr + 32'd2;

        foreach (baseline[i]) begin
            addr = burst_addr + i;
            masks[i] = gpio_rw_mask(addr);
            mcu_reg_rd_host(addr[31:8], addr[7:0], baseline[i]);
            if ($isunknown(baseline[i]))
                `uvm_fatal("GPIO_PROT_BURST", $sformatf("Unknown baseline at addr=%08h", addr))
            payload.push_back(byte'(baseline[i] ^ masks[i]));
        end

        set_i2c_scb_compare(0);
        m_i2c_seq.i2c_sequential_byte_write(dev_addr, burst_addr, payload.size(), payload);
        #20us;
        set_i2c_scb_compare(1);

        foreach (baseline[i]) begin
            addr = burst_addr + i;
            write_allowed = (addr[31:2] == first_word_addr[31:2])
                          ? first_word_allowed : second_word_allowed;
            expected = write_allowed ? payload[i] : baseline[i];
            mcu_reg_rd_host(addr[31:8], addr[7:0], actual);
            if ((actual & masks[i]) !== (expected & masks[i]))
                `uvm_fatal("GPIO_PROT_BURST",
                    $sformatf("addr=%08h allowed=%0b before=%02h sent=%02h exp=%02h got=%02h mask=%02h",
                              addr, write_allowed, baseline[i], payload[i], expected, actual, masks[i]))
            if (expected_bytes.exists(addr))
                expected_bytes[addr] = expected & masks[i];
        end
    endtask

    // All four bytes of a word share the same shard in MCU and I2C byte/AMBA accesses.
    local task run_gpio_prot_case(input logic [6:0] dev_addr, input bit i2c_32bit,
                                  input bit debug_en, input bit protect_en, input bit entry_en);
        bit i2c_write_allowed, burst_checked;
        int unsigned word_index;
        logic [31:0] addr, word_addr;
        logic [31:0] before_word, word_mask;
        logic [7:0] before_byte, byte_mask;

        set_gpio_protection_config(debug_en, protect_en, entry_en);
        word_index = 0;
        `uvm_info("GPIO_PROT",
            $sformatf("TC=%0d I2C_ADDR_BITS=%0d DEBUG=%0b PROTECT=%0b ENTRY=%0b SHARD=%0d EXTRA_SHARD=%0d",
                      gpio_tc, i2c_32bit ? 32 : 16, debug_en, protect_en, entry_en, shard, extra_shard), UVM_LOW)

        foreach (gpio_ranges[i]) begin
            i2c_write_allowed = debug_en || !protect_en ||
                                (gpio_ranges[i].i2c_entry_override && entry_en);
            burst_checked = 1'b0;
            for (int unsigned offset = gpio_ranges[i].first_offset;
                 offset <= gpio_ranges[i].last_offset; offset += 4, word_index++) begin
                if (!gpio_word_selected(i, int'(word_index)))
                    continue;

                word_addr = {gpio_ranges[i].page_addr, offset[7:0]};
                for (int unsigned lane = 0; lane < 4; lane++) begin
                    addr = word_addr + lane;
                    byte_mask = gpio_rw_mask(addr);
                    // The new range adds I2C protection coverage. MCU provides the read baseline.
                    if (i2c_32bit && i != GPIO_NEW_RANGE) begin
                        before_byte = expected_bytes[addr];
                        check_mcu_write_readback(addr, {24'h0, ~before_byte}, 1'b0,
                            1'b1, {24'h0, byte_mask}, {24'h0, before_byte});
                        expected_bytes[addr] = ~before_byte & byte_mask;
                    end

                    // Check the pre-write read in every state and always attempt a different value.
                    before_byte = expected_bytes[addr];
                    check_i2c_write_readback(dev_addr, addr, {24'h0, ~before_byte}, 1'b0,
                        i2c_write_allowed, {24'h0, byte_mask}, {24'h0, before_byte});
                    if (i2c_write_allowed)
                        expected_bytes[addr] = ~before_byte & byte_mask;
                    before_word[8*lane +: 8] = expected_bytes[addr];
                    word_mask[8*lane +: 8] = byte_mask;
                end

                // MODIFY: AMBA is a separate transaction and only runs with 32-bit I2C addresses.
                if (i2c_32bit) begin
                    check_i2c_write_readback(dev_addr, word_addr, ~before_word, 1'b1,
                        i2c_write_allowed, word_mask, before_word);
                    if (i2c_write_allowed) begin
                        for (int unsigned lane = 0; lane < 4; lane++)
                            expected_bytes[word_addr + lane] =
                                ~before_word[8*lane +: 8] & word_mask[8*lane +: 8];
                    end

                    if (!burst_checked && offset + 7 <= gpio_ranges[i].last_offset) begin
                        check_gpio_i2c32_burst(dev_addr, word_addr,
                                              i2c_write_allowed, i2c_write_allowed);
                        burst_checked = 1'b1;
                    end
                end
            end
        end
    endtask

    virtual task run_phase(uvm_phase phase);
        logic [6:0] dev_addr;
        bit saved_addr_mode;

        super.run_phase(phase);
        phase.raise_objection(this);
        saved_addr_mode = m_host_top_cfg.i2c_32bit_addr_mode;

        // MODIFY: Page 45 offsets 0x70-0x77 allow I2C writes when ENTRY is set.
        gpio_ranges = '{
            '{m_host_top_cfg.dig_reg_page_addr_0,    8'h1C, 8'h1F, 1'b1},
            '{24'h1000_03,                          8'hA8, 8'hB3, 1'b1},
            '{m_host_top_cfg.test_mode_page_addr_0, 8'h44, 8'h4B, 1'b1},
            '{m_host_top_cfg.test_mode_page_addr_0, 8'h50, 8'h57, 1'b1},
            '{m_host_top_cfg.test_mode_page_addr_0, 8'hAC, 8'hCB, 1'b1},
            '{m_host_top_cfg.test_mode_page_addr_1, 8'h00, 8'h0F, 1'b0},
            '{m_host_top_cfg.test_mode_page_addr_0, 8'h70, 8'h77, 1'b1}
        };
        foreach (gpio_ranges[i]) begin
            if ($isunknown(gpio_ranges[i].page_addr) ||
                gpio_ranges[i].first_offset[1:0] != 2'b00 ||
                gpio_ranges[i].last_offset[1:0] != 2'b11)
                `uvm_fatal("GPIO_PROT_CFG", $sformatf("Invalid GPIO range %0d", i))
        end

        // MODIFY: TC2 always checks both new words. Default TC1 includes one new word on every random run.
        if (!$value$plusargs("GPIO_PROT_TC=%d", gpio_tc))
            gpio_tc = GPIO_TC_DEFAULT;
        if (!(gpio_tc inside {GPIO_TC_DEFAULT, GPIO_TC_4570}))
            `uvm_fatal("GPIO_PROT_CFG", "GPIO_PROT_TC must be 1 or 2")

        shard = -1;
        extra_shard = -1;
        if (gpio_tc == GPIO_TC_DEFAULT) begin
            if (!$value$plusargs("GPIO_SHARD=%d", shard)) begin
                shard = int'($urandom_range(GPIO_LEGACY_WORDS - 1, 0));
                extra_shard = int'($urandom_range(GPIO_NUM_SHARDS - 1, GPIO_LEGACY_WORDS));
            end
            if (shard < -1 || shard >= GPIO_NUM_SHARDS)
                `uvm_fatal("GPIO_PROT_CFG",
                    $sformatf("GPIO_SHARD must be -1 or 0 through %0d", GPIO_NUM_SHARDS - 1))
        end

        // MODIFY: Page 45 uses normal initialization. ENTRY is controlled through its register.
        mcu_test_preset();
        m_host_top_cfg.i2c_32bit_addr_mode = 1'b1;
        i2c_test_preset();
        rand_i2c_ffm_dev_addr(dev_addr);
        #100us;

        set_mcu_scb_compare(0);
        set_gpio_protection_config(1'b1, 1'b0, 1'b0);
        capture_gpio_baseline();

        for (int addr_bits = 32; addr_bits >= 16; addr_bits -= 16) begin
            if (addr_bits == 16) begin
                m_host_top_cfg.i2c_32bit_addr_mode = 1'b0;
                set_i2c_16bit_in_32bit_addr();
                dev_addr = m_host_top_cfg.hw_i2c_slv_dev_addr_0;
            end
            for (int unsigned state = 0; state < 8; state++)
                run_gpio_prot_case(dev_addr, addr_bits == 32, state[2], state[1], state[0]);
        end

        set_gpio_protection_config(1'b1, 1'b0, 1'b0);
        if (saved_addr_mode) begin
            m_host_top_cfg.i2c_32bit_addr_mode = 1'b1;
            i2c_test_preset();
        end
        set_i2c_scb_compare(1);
        set_mcu_scb_compare(1);
        release_eff_mcu_debug_en();
        phase.drop_objection(this);
    endtask
endclass : gpio_prot_en_test
