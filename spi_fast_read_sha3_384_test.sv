// Add inside class host_i2c_base_test.
// For readable, stable RW fields. expected_before='x disables the baseline value check.
virtual task check_i2c_write_readback(
    input logic [6:0] dev_addr,
    input logic [31:0] addr,
    input logic [31:0] write_data,
    input bit use_amba = 0,
    input bit expect_write_valid = 1,
    input bit [31:0] rw_mask = '1,
    input logic [31:0] expected_before = 'x
);
    bit [31:0] mask;
    logic [31:0] read_data, write_payload, expected_data;
    logic [7:0] byte_data;
    int unsigned write_count;

    mask = rw_mask & (use_amba ? 32'hFFFF_FFFF : 32'h0000_00FF);
    if ($isunknown(addr) || mask == 0 || (use_amba && addr[1:0] != 2'b00))
        `uvm_fatal("I2C_WRITE_READBACK", $sformatf("Invalid address or mask: addr=0x%08h use_amba=%0b mask=0x%08h", addr, use_amba, mask))
    if ($isunknown(write_data & mask))
        `uvm_fatal("I2C_WRITE_READBACK", $sformatf("Write data is unknown: addr=0x%08h data=0x%08h mask=0x%08h", addr, write_data, mask))

    if (use_amba) begin
        read_data = 'x;
        m_i2c_seq.i2c_over_amba_read(dev_addr, addr, read_data);
    end else begin
        byte_data = 'x;
        i2c_byte_rd(dev_addr, addr, byte_data);
        read_data = {24'h0, byte_data};
    end
    if ($isunknown(read_data & mask) || (expected_before !== 'x && (read_data & mask) !== (expected_before & mask))) begin
        `uvm_error("I2C_WRITE_READBACK", $sformatf("Read before write failed: addr=0x%08h expected=0x%08h actual=0x%08h mask=0x%08h", addr, expected_before, read_data, mask))
        return;
    end

    write_count = 1;
    if ((write_data & mask) == (read_data & mask)) begin
        if (!expect_write_valid) begin
            `uvm_error("I2C_WRITE_READBACK", $sformatf("Blocked-write test needs a different payload: addr=0x%08h data=0x%08h mask=0x%08h", addr, write_data, mask))
            return;
        end
        write_count = 2;
    end

    for (int unsigned i = 0; i < write_count; i++) begin
        write_payload = (read_data & ~mask) | (((write_count == 2 && i == 0) ? ~write_data : write_data) & mask);
        expected_data = expect_write_valid ? write_payload : read_data;

        if (use_amba)
            m_i2c_seq.i2c_over_amba_write(dev_addr, addr, write_payload);
        else
            i2c_byte_wr(dev_addr, addr, write_payload[7:0]);

        if (use_amba) begin
            read_data = 'x;
            m_i2c_seq.i2c_over_amba_read(dev_addr, addr, read_data);
        end else begin
            byte_data = 'x;
            i2c_byte_rd(dev_addr, addr, byte_data);
            read_data = {24'h0, byte_data};
        end
        if ((read_data & mask) !== (expected_data & mask)) begin
            `uvm_error("I2C_WRITE_READBACK", $sformatf("Readback failed: addr=0x%08h use_amba=%0b allowed=%0b sent=0x%08h expected=0x%08h actual=0x%08h mask=0x%08h", addr, use_amba, expect_write_valid, write_payload, expected_data, read_data, mask))
            return;
        end
    end
endtask


// Add inside class host_base_test.
// For readable, stable RW fields. expected_before='x disables the baseline value check.
virtual task check_mcu_write_readback(
    input logic [31:0] addr,
    input logic [31:0] write_data,
    input bit use_amba = 0,
    input bit expect_write_valid = 1,
    input bit [31:0] rw_mask = '1,
    input logic [31:0] expected_before = 'x
);
    bit [31:0] mask;
    logic [31:0] read_data, write_payload, expected_data;
    logic [7:0] byte_data;
    int unsigned write_count;

    mask = rw_mask & (use_amba ? 32'hFFFF_FFFF : 32'h0000_00FF);
    if ($isunknown(addr) || mask == 0 || (use_amba && addr[1:0] != 2'b00))
        `uvm_fatal("MCU_WRITE_READBACK", $sformatf("Invalid address or mask: addr=0x%08h use_amba=%0b mask=0x%08h", addr, use_amba, mask))
    if ($isunknown(write_data & mask))
        `uvm_fatal("MCU_WRITE_READBACK", $sformatf("Write data is unknown: addr=0x%08h data=0x%08h mask=0x%08h", addr, write_data, mask))

    if (use_amba) begin
        read_data = 'x;
        mcu_word_rd(addr[31:8], addr[7:0], read_data);
    end else begin
        byte_data = 'x;
        mcu_byte_rd(addr[31:8], addr[7:0], byte_data);
        read_data = {24'h0, byte_data};
    end
    if ($isunknown(read_data & mask) || (expected_before !== 'x && (read_data & mask) !== (expected_before & mask))) begin
        `uvm_error("MCU_WRITE_READBACK", $sformatf("Read before write failed: addr=0x%08h expected=0x%08h actual=0x%08h mask=0x%08h", addr, expected_before, read_data, mask))
        return;
    end

    write_count = 1;
    if ((write_data & mask) == (read_data & mask)) begin
        if (!expect_write_valid) begin
            `uvm_error("MCU_WRITE_READBACK", $sformatf("Blocked-write test needs a different payload: addr=0x%08h data=0x%08h mask=0x%08h", addr, write_data, mask))
            return;
        end
        write_count = 2;
    end

    for (int unsigned i = 0; i < write_count; i++) begin
        write_payload = (read_data & ~mask) | (((write_count == 2 && i == 0) ? ~write_data : write_data) & mask);
        expected_data = expect_write_valid ? write_payload : read_data;

        if (use_amba)
            mcu_word_wr(addr[31:8], addr[7:0], write_payload);
        else
            mcu_byte_wr(addr[31:8], addr[7:0], write_payload[7:0]);

        if (use_amba) begin
            read_data = 'x;
            mcu_word_rd(addr[31:8], addr[7:0], read_data);
        end else begin
            byte_data = 'x;
            mcu_byte_rd(addr[31:8], addr[7:0], byte_data);
            read_data = {24'h0, byte_data};
        end
        if ((read_data & mask) !== (expected_data & mask)) begin
            `uvm_error("MCU_WRITE_READBACK", $sformatf("Readback failed: addr=0x%08h use_amba=%0b allowed=%0b sent=0x%08h expected=0x%08h actual=0x%08h mask=0x%08h", addr, use_amba, expect_write_valid, write_payload, expected_data, read_data, mask))
            return;
        end
    end
endtask


class gpio_prot_en_test extends host_i2c_base_test;
    `uvm_component_utils(gpio_prot_en_test)

    typedef struct packed {
        bit [31:0] first_addr;
        bit [31:0] last_addr;
        bit need_test_mode;
    } gpio_range_t;

    localparam gpio_range_t GPIO_RANGES [8] = '{
        '{32'h1000_0216, 32'h1000_0216, 1'b0},
        '{32'h1000_03A6, 32'h1000_03B1, 1'b0},
        '{32'h1000_4546, 32'h1000_454C, 1'b0},
        '{32'h1000_4550, 32'h1000_4558, 1'b0},
        '{32'h1000_45AD, 32'h1000_45B7, 1'b1},
        '{32'h1000_45B8, 32'h1000_45C8, 1'b0},
        '{32'h1000_4602, 32'h1000_4605, 1'b1},
        '{32'h1000_4606, 32'h1000_460F, 1'b0}
    };

    localparam bit [31:0] TEST_MODE_PAGE_ADDR = 32'h0010_0045;
    localparam bit [7:0] TEST_KEY_OFFSET = 8'h00;
    localparam bit [7:0] TEST_MODE_KEY = 8'h64;
    localparam bit GPIO_USE_AMBA = 1'b0;

    bit test_pin_forced;

    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction

    virtual function bit [7:0] gpio_rw_mask(input bit [31:0] addr);
        // Add address-specific masks here for registers with partial RW fields.
        return 8'hFF;
    endfunction

    virtual task set_gpio_test_mode(input bit test_mode_en);
        bit [7:0] test_key;
        logic [7:0] read_data;

        if (test_mode_en) begin
            force_en_testmode(1'b1);
            test_pin_forced = 1'b1;
        end
        test_key = test_mode_en ? TEST_MODE_KEY : 8'h00;
        mcu_reg_wr(TEST_MODE_PAGE_ADDR, TEST_KEY_OFFSET, test_key);
        mcu_reg_rd(TEST_MODE_PAGE_ADDR, TEST_KEY_OFFSET, read_data);
        if (read_data !== test_key)
            `uvm_fatal("GPIO_TEST_MODE", $sformatf("Test key mismatch: enable=%0b expected=0x%02h actual=0x%02h", test_mode_en, test_key, read_data))

        if (!test_mode_en && test_pin_forced) begin
            release_en_testmode();
            test_pin_forced = 1'b0;
        end
    endtask

    virtual task set_gpio_protection_config(input bit eff_mcu_debug_en, input bit gpio_prot_en);
        logic [7:0] read_data;

        force_eff_mcu_debug_en(eff_mcu_debug_en);
        force_allow_list_and_gpio_prot_enable(1'b0, 1'b0, gpio_prot_en);
        mcu_reg_rd(m_host_top_cfg.access_blocking_page_addr_1, 8'h00, read_data);
        if (read_data[2] !== gpio_prot_en)
            `uvm_fatal("GPIO_PROT_CFG", $sformatf("GPIO_PROT_EN mismatch: expected=%0b actual=%0b", gpio_prot_en, read_data[2]))
    endtask

    virtual task run_gpio_prot_case(input int unsigned tc, input bit eff_mcu_debug_en, input bit gpio_prot_en, input bit test_mode);
        bit expect_write_valid;
        bit [31:0] rw_mask;
        logic [31:0] expected_before, mcu_write_data;

        expect_write_valid = eff_mcu_debug_en || !gpio_prot_en;
        expected_before = expect_write_valid ? 'x : '1;
        mcu_write_data = expect_write_valid ? '1 : '0;

        set_gpio_protection_config(eff_mcu_debug_en, gpio_prot_en);
        `uvm_info("GPIO_PROT", $sformatf("TC%0d Test Mode=%0b DEBUG_EN=%0b GPIO_PROT_EN=%0b WRITE_ALLOWED=%0b", tc, test_mode, eff_mcu_debug_en, gpio_prot_en, expect_write_valid), UVM_LOW)

        foreach (GPIO_RANGES[i]) begin
            if (GPIO_RANGES[i].need_test_mode != test_mode)
                continue;

            for (bit [31:0] addr = GPIO_RANGES[i].first_addr; addr <= GPIO_RANGES[i].last_addr; addr++) begin
                rw_mask = {24'h0, gpio_rw_mask(addr)};
                check_i2c_write_readback(slv_dev_addr, addr, 32'h0, GPIO_USE_AMBA, expect_write_valid, rw_mask, expected_before);
                check_mcu_write_readback(addr, mcu_write_data, GPIO_USE_AMBA, expect_write_valid, rw_mask, expect_write_valid ? 32'h0 : expected_before);
            end
        end
    endtask

    virtual task run_phase(uvm_phase phase);
        super.run_phase(phase);
        phase.raise_objection(this, "Starting GPIO protection test");
        mcu_test_preset();
        i2c_test_preset();

        for (int unsigned mode = 0; mode < 2; mode++) begin
            force_eff_mcu_debug_en(1'b1);
            set_gpio_test_mode(mode[0]);
            // TC1 leaves the checked bits at 1 for TC2, in the same test mode.
            run_gpio_prot_case(1, 1'b0, 1'b0, mode[0]);
            run_gpio_prot_case(2, 1'b0, 1'b1, mode[0]);
            run_gpio_prot_case(3, 1'b1, 1'b0, mode[0]);
            run_gpio_prot_case(4, 1'b1, 1'b1, mode[0]);
        end

        force_eff_mcu_debug_en(1'b1);
        set_gpio_test_mode(1'b0);
        release_eff_mcu_debug_en();
        #1us;
        phase.drop_objection(this, "GPIO protection test completed");
    endtask
endclass : gpio_prot_en_test
