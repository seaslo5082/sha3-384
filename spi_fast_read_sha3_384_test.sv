class gpio_prot_en_test extends host_i2c_base_test;
    `uvm_component_utils(gpio_prot_en_test)

    typedef struct packed {
        bit [31:0] first_addr;
        bit [31:0] last_addr;
        bit allow_test_entry_override;
    } gpio_range_t;

    localparam bit [31:0] GPIO_I2C_BYTE_ONLY_ADDR = 32'h1000_0216;
    localparam bit [7:0] GPIO_0216_WDATA = 8'b0011_1000;
    localparam gpio_range_t GPIO_RANGES [5] = '{
        '{32'h1000_03A6, 32'h1000_03B1, 1'b0},
        '{32'h1000_4546, 32'h1000_454C, 1'b1},
        '{32'h1000_4550, 32'h1000_4558, 1'b1},
        '{32'h1000_45AD, 32'h1000_45C8, 1'b1},
        '{32'h1000_4602, 32'h1000_460F, 1'b1}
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

    virtual task run_gpio_prot_case(input bit eff_mcu_debug_en, input bit gpio_prot_en, input bit allow_test_entry);
        int unsigned tc;
        bit expect_write_valid;
        bit [31:0] rw_mask;
        logic [31:0] expected_before, write_data;

        tc = 1 + int'({eff_mcu_debug_en, gpio_prot_en, allow_test_entry});
        set_gpio_protection_config(eff_mcu_debug_en, gpio_prot_en);
        `uvm_info("GPIO_PROT", $sformatf("TC%0d DEBUG_EN=%0b GPIO_PROT_EN=%0b ALLOW_TEST_ENTRY=%0b", tc, eff_mcu_debug_en, gpio_prot_en, allow_test_entry), UVM_LOW)

        foreach (GPIO_RANGES[i]) begin
            expect_write_valid = eff_mcu_debug_en || !gpio_prot_en || (GPIO_RANGES[i].allow_test_entry_override && allow_test_entry);
            expected_before = expect_write_valid ? 'x : '1;
            write_data = expect_write_valid ? '1 : '0;

            for (bit [31:0] addr = GPIO_RANGES[i].first_addr; addr <= GPIO_RANGES[i].last_addr; addr++) begin
                rw_mask = {24'h0, gpio_rw_mask(addr)};
                check_i2c_write_readback(slv_dev_addr, addr, 32'h0, GPIO_USE_AMBA, expect_write_valid, rw_mask, expected_before);
                check_mcu_write_readback(addr, write_data, GPIO_USE_AMBA, expect_write_valid, rw_mask, expect_write_valid ? 32'h0 : expected_before);
            end
        end
    endtask

    virtual task run_gpio_0216_case(input bit eff_mcu_debug_en, input bit gpio_prot_en, input bit allow_test_entry, input logic [7:0] initial_data);
        int unsigned tc;
        bit expect_write_valid;
        bit [7:0] mask;
        logic [7:0] read_data, expected_data;

        tc = 1 + int'({eff_mcu_debug_en, gpio_prot_en, allow_test_entry});
        expect_write_valid = eff_mcu_debug_en || !gpio_prot_en;
        mask = gpio_rw_mask(GPIO_I2C_BYTE_ONLY_ADDR);
        if (mask == 0 || $isunknown(initial_data & mask) || (initial_data & mask) === (GPIO_0216_WDATA & mask)) begin
            `uvm_error("GPIO_0216", $sformatf("TC%0d needs a known baseline different from 0x%02h on checked bits: initial=0x%02h mask=0x%02h", tc, GPIO_0216_WDATA, initial_data, mask))
            return;
        end

        force_eff_mcu_debug_en(1'b1);
        set_gpio_test_mode(allow_test_entry);
        set_gpio_protection_config(eff_mcu_debug_en, gpio_prot_en);

        read_data = 'x;
        i2c_byte_rd(slv_dev_addr, GPIO_I2C_BYTE_ONLY_ADDR, read_data);
        if ((read_data & mask) !== (initial_data & mask)) begin
            `uvm_error("GPIO_0216", $sformatf("TC%0d prewrite read: expected=0x%02h actual=0x%02h mask=0x%02h", tc, initial_data, read_data, mask))
            return;
        end

        i2c_byte_wr(slv_dev_addr, GPIO_I2C_BYTE_ONLY_ADDR, GPIO_0216_WDATA);
        expected_data = expect_write_valid ? GPIO_0216_WDATA : initial_data;
        read_data = 'x;
        i2c_byte_rd(slv_dev_addr, GPIO_I2C_BYTE_ONLY_ADDR, read_data);
        if ((read_data & mask) !== (expected_data & mask))
            `uvm_error("GPIO_0216", $sformatf("TC%0d write_allowed=%0b expected=0x%02h actual=0x%02h mask=0x%02h", tc, expect_write_valid, expected_data, read_data, mask))
        else
            `uvm_info("GPIO_0216", $sformatf("TC%0d PASS: write_allowed=%0b sent=0x%02h readback=0x%02h", tc, expect_write_valid, GPIO_0216_WDATA, read_data), UVM_LOW)
    endtask

    virtual task run_phase(uvm_phase phase);
        int selected_tc;
        int unsigned cfg_index;
        bit run_0216_only;
        logic [7:0] gpio_0216_initial_data;

        super.run_phase(phase);
        phase.raise_objection(this, "Starting GPIO protection test");
        mcu_test_preset();
        i2c_test_preset();

        run_0216_only = $value$plusargs("GPIO_0216_TC=%d", selected_tc);
        if (run_0216_only && !(selected_tc inside {[1:8]}))
            `uvm_fatal("GPIO_0216", "GPIO_0216_TC must be in the range 1..8")

        force_eff_mcu_debug_en(1'b1);
        set_gpio_test_mode(1'b0);
        set_gpio_protection_config(1'b1, 1'b0);
        gpio_0216_initial_data = 'x;
        i2c_byte_rd(slv_dev_addr, GPIO_I2C_BYTE_ONLY_ADDR, gpio_0216_initial_data);

        if (run_0216_only) begin
            cfg_index = selected_tc - 1;
            run_gpio_0216_case(cfg_index[2], cfg_index[1], cfg_index[0], gpio_0216_initial_data);
        end else begin
            // Keep the initial value for both blocked writes before writing 0x38.
            run_gpio_0216_case(1'b0, 1'b1, 1'b0, gpio_0216_initial_data);
            run_gpio_0216_case(1'b0, 1'b1, 1'b1, gpio_0216_initial_data);
            run_gpio_0216_case(1'b0, 1'b0, 1'b1, gpio_0216_initial_data);

            for (int unsigned mode = 0; mode < 2; mode++) begin
                force_eff_mcu_debug_en(1'b1);
                set_gpio_test_mode(mode[0]);
                // The first case seeds the checked bits for the blocked case.
                run_gpio_prot_case(1'b0, 1'b0, mode[0]);
                run_gpio_prot_case(1'b0, 1'b1, mode[0]);
                run_gpio_prot_case(1'b1, 1'b0, mode[0]);
                run_gpio_prot_case(1'b1, 1'b1, mode[0]);
            end
        end

        force_eff_mcu_debug_en(1'b1);
        set_gpio_test_mode(1'b0);
        release_eff_mcu_debug_en();
        #1us;
        phase.drop_objection(this, "GPIO protection test completed");
    endtask
endclass : gpio_prot_en_test
