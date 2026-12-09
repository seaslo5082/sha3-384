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

    localparam bit [23:0] GPIO_PAGE_45 = 24'h100045;
    localparam bit GPIO_USE_AMBA = 1'b0;

    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction

    virtual function int default_gpio_test_entry();
        return -1;
    endfunction

    virtual function bit [7:0] gpio_rw_mask(input bit [31:0] addr);
        // Add address-specific masks here for registers with partial RW fields.
        return 8'hFF;
    endfunction

    virtual task set_gpio_protection_config(input bit eff_mcu_debug_en, input bit gpio_prot_en);
        logic [7:0] read_data;

        force_eff_mcu_debug_en(eff_mcu_debug_en);
        force_allow_list_and_gpio_prot_enable(1'b0, 1'b0, gpio_prot_en);
        mcu_reg_rd(m_host_top_cfg.access_blocking_page_addr_1, 8'h00, read_data);
        if (read_data[2] !== gpio_prot_en)
            `uvm_fatal("GPIO_PROT_CFG", $sformatf("GPIO_PROT_EN mismatch: expected=%0b actual=%0b", gpio_prot_en, read_data[2]))
    endtask

    local task seed_gpio_blocked_ranges(input bit allow_test_entry);
        set_gpio_protection_config(1'b0, 1'b0);
        `uvm_info("GPIO_PROT", "Seeding readable values before the selected blocked-write TC", UVM_LOW)

        foreach (GPIO_RANGES[i]) begin
            if (!allow_test_entry && GPIO_RANGES[i].first_addr[31:8] == GPIO_PAGE_45)
                continue;
            if (allow_test_entry && GPIO_RANGES[i].allow_test_entry_override)
                continue;

            for (bit [31:0] addr = GPIO_RANGES[i].first_addr; addr <= GPIO_RANGES[i].last_addr; addr++)
                check_mcu_write_readback(addr, '1, GPIO_USE_AMBA, 1'b1, {24'h0, gpio_rw_mask(addr)});
        end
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
            if (!allow_test_entry && GPIO_RANGES[i].first_addr[31:8] == GPIO_PAGE_45)
                continue;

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
        int selected_tc, gpio_0216_tc, entry_mode, requested_entry_mode;
        int unsigned cfg_index;
        bit run_selected_tc, run_0216_only, allow_test_entry;
        string entry_option;
        logic [7:0] gpio_0216_initial_data;

        super.run_phase(phase);
        phase.raise_objection(this, "Starting GPIO protection test");
        entry_mode = default_gpio_test_entry();
        if ($value$plusargs("GPIO_TEST_ENTRY=%s", entry_option)) begin
            case (entry_option)
                "0": requested_entry_mode = 0;
                "1": requested_entry_mode = 1;
                "random": requested_entry_mode = -1;
                default: `uvm_fatal("GPIO_PROT", "GPIO_TEST_ENTRY must be 0, 1, or random")
            endcase
            if (entry_mode >= 0 && requested_entry_mode >= 0 && entry_mode != requested_entry_mode)
                `uvm_fatal("GPIO_PROT", "GPIO_TEST_ENTRY conflicts with this UVM test's preset")
            if (entry_mode < 0)
                entry_mode = requested_entry_mode;
        end

        run_selected_tc = $value$plusargs("GPIO_PROT_TC=%d", selected_tc);
        run_0216_only = $value$plusargs("GPIO_0216_TC=%d", gpio_0216_tc);
        if (run_selected_tc && run_0216_only)
            `uvm_fatal("GPIO_PROT", "Choose one of GPIO_PROT_TC and GPIO_0216_TC")
        if (run_0216_only)
            selected_tc = gpio_0216_tc;

        if (run_selected_tc || run_0216_only) begin
            if (!(selected_tc inside {[1:8]}))
                `uvm_fatal("GPIO_PROT", "GPIO TC must be in the range 1..8")
            cfg_index = selected_tc - 1;
            if (entry_mode >= 0 && entry_mode != int'(cfg_index[0]))
                `uvm_fatal("GPIO_PROT", $sformatf("TC%0d requires ALLOW_TEST_ENTRY=%0b at preset", selected_tc, cfg_index[0]))
            entry_mode = int'(cfg_index[0]);
        end

        allow_test_entry = entry_mode < 0 ? ($urandom_range(1, 0) != 0) : (entry_mode != 0);
        `uvm_info("GPIO_PROT", $sformatf("Startup: ALLOW_TEST_ENTRY=%0b selected_tc=%0d gpio_0216_only=%0b", allow_test_entry, (run_selected_tc || run_0216_only) ? selected_tc : 0, run_0216_only), UVM_LOW)
        if (allow_test_entry)
            mcu_test_preset(0, 0, 1);
        else
            mcu_test_preset();
        i2c_test_preset();

        set_gpio_protection_config(1'b1, 1'b0);
        gpio_0216_initial_data = 'x;
        i2c_byte_rd(slv_dev_addr, GPIO_I2C_BYTE_ONLY_ADDR, gpio_0216_initial_data);

        if (run_selected_tc || run_0216_only) begin
            run_gpio_0216_case(cfg_index[2], cfg_index[1], allow_test_entry, gpio_0216_initial_data);
            if (run_selected_tc) begin
                if (!cfg_index[2] && cfg_index[1])
                    seed_gpio_blocked_ranges(allow_test_entry);
                run_gpio_prot_case(cfg_index[2], cfg_index[1], allow_test_entry);
            end
        end else begin
            // Attempt the blocked 0x38 write while the initial value is intact.
            run_gpio_0216_case(1'b0, 1'b1, allow_test_entry, gpio_0216_initial_data);
            run_gpio_0216_case(1'b0, 1'b0, allow_test_entry, gpio_0216_initial_data);

            run_gpio_prot_case(1'b0, 1'b0, allow_test_entry);
            run_gpio_prot_case(1'b0, 1'b1, allow_test_entry);
            run_gpio_prot_case(1'b1, 1'b0, allow_test_entry);
            run_gpio_prot_case(1'b1, 1'b1, allow_test_entry);
        end

        release_eff_mcu_debug_en();
        #1us;
        phase.drop_objection(this, "GPIO protection test completed");
    endtask
endclass : gpio_prot_en_test

class gpio_prot_en_test_entry_test extends gpio_prot_en_test;
    `uvm_component_utils(gpio_prot_en_test_entry_test)

    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction

    virtual function int default_gpio_test_entry();
        return 1;
    endfunction
endclass : gpio_prot_en_test_entry_test
