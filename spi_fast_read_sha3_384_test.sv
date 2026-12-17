class gpio_prot_en_test extends host_i2c_base_test;
    `uvm_component_utils(gpio_prot_en_test)

    typedef struct packed {
        logic [23:0] page_addr;
        bit [7:0] first_offset;
        bit [7:0] last_offset;
        bit i2c_entry_override;
    } gpio_range_t;

    gpio_range_t gpio_ranges[6];
    logic [7:0] expected_bytes[bit [31:0]];
    int shard;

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
        mcu_reg_rd_host(m_host_top_cfg.access_blocking_page_addr_1, 8'h00, ctrl_low);
        mcu_reg_rd_host(m_host_top_cfg.access_blocking_page_addr_1, 8'h03, ctrl_high);
        if (ctrl_low[2] !== protect_en || ctrl_high[3] !== entry_en)
            `uvm_fatal("GPIO_PROT_CFG",
                $sformatf("GPIO_PROT_EN exp=%0b read=%0b ALLOW_TEST_ENTRY exp=%0b read=%0b",
                          protect_en, ctrl_low[2], entry_en, ctrl_high[3]))
    endtask

    // Capture a byte baseline through MCU before checking the three I2C access paths.
    local task capture_gpio_baseline();
        logic [31:0] addr;
        logic [7:0] data;
        int unsigned byte_index;

        byte_index = 0;
        foreach (gpio_ranges[i]) begin
            for (int unsigned offset = gpio_ranges[i].first_offset;
                 offset <= gpio_ranges[i].last_offset; offset++, byte_index++) begin
                // Match the aligned word's shard in run_gpio_prot_case.
                if (shard >= 0 && int'((byte_index / 4) % 4) != shard)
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

    // All four bytes of a word share the same shard in MCU and I2C byte/AMBA accesses.
    local task run_gpio_prot_case(input logic [6:0] dev_addr, input bit i2c_32bit,
                                  input bit debug_en, input bit protect_en, input bit entry_en);
        bit mcu_write_allowed, i2c_write_allowed;
        int unsigned word_index;
        logic [31:0] addr, word_addr;
        logic [31:0] before_word, word_mask;
        logic [7:0] before_byte, byte_mask;

        set_gpio_protection_config(debug_en, protect_en, entry_en);
        mcu_write_allowed = debug_en || !protect_en;
        word_index = 0;
        `uvm_info("GPIO_PROT", $sformatf("I2C_ADDR_BITS=%0d DEBUG=%0b PROTECT=%0b ENTRY=%0b SHARD=%0d",
                    i2c_32bit ? 32 : 16, debug_en, protect_en, entry_en, shard), UVM_LOW)

        foreach (gpio_ranges[i]) begin
            i2c_write_allowed = mcu_write_allowed || (gpio_ranges[i].i2c_entry_override && entry_en);
            for (int unsigned offset = gpio_ranges[i].first_offset;
                 offset <= gpio_ranges[i].last_offset; offset += 4, word_index++) begin
                if (shard >= 0 && int'(word_index % 4) != shard)
                    continue;

                word_addr = {gpio_ranges[i].page_addr, offset[7:0]};
                for (int unsigned lane = 0; lane < 4; lane++) begin
                    addr = word_addr + lane;
                    byte_mask = gpio_rw_mask(addr);
                    if (i2c_32bit) begin
                        before_byte = expected_bytes[addr];
                        check_mcu_write_readback(addr, {24'h0, ~before_byte}, 1'b0,
                            mcu_write_allowed, {24'h0, byte_mask}, {24'h0, before_byte});
                        if (mcu_write_allowed)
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

        // MODIFY: Both I2C regions and the single MCU region use these remapped ranges.
        gpio_ranges = '{
            '{m_host_top_cfg.dig_reg_page_addr_0,    8'h1C, 8'h1F, 1'b1},
            '{24'h1000_03,                          8'hA8, 8'hB3, 1'b1},
            '{m_host_top_cfg.test_mode_page_addr_0, 8'h44, 8'h4B, 1'b1},
            '{m_host_top_cfg.test_mode_page_addr_0, 8'h50, 8'h57, 1'b1},
            '{m_host_top_cfg.test_mode_page_addr_0, 8'hAC, 8'hCB, 1'b1},
            '{m_host_top_cfg.test_mode_page_addr_1, 8'h00, 8'h0F, 1'b0}
        };
        foreach (gpio_ranges[i]) begin
            if ($isunknown(gpio_ranges[i].page_addr) ||
                gpio_ranges[i].first_offset[1:0] != 2'b00 ||
                gpio_ranges[i].last_offset[1:0] != 2'b11)
                `uvm_fatal("GPIO_PROT_CFG", $sformatf("Invalid GPIO range %0d", i))
        end

        // MODIFY: Randomize one shard per simulation unless explicitly selected.
        if (!$value$plusargs("GPIO_SHARD=%d", shard))
            shard = int'($urandom_range(3, 0));
        if (!(shard inside {[-1:3]}))
            `uvm_fatal("GPIO_PROT_CFG", "GPIO_SHARD must be -1 for all addresses or 0 through 3")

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
