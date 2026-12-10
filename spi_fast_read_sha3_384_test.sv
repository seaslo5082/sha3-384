class gpio_prot_en_test extends host_i2c_base_test;
    `uvm_component_utils(gpio_prot_en_test)

    typedef struct packed {
        logic [23:0] page_addr;
        bit [7:0] first_offset;
        bit [7:0] last_offset;
        bit allow_test_entry_override;
        bit requires_test_entry;
    } gpio_range_t;

    localparam bit GPIO_USE_AMBA = 1'b0;

    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction

    virtual function bit [7:0] gpio_rw_mask(input bit [31:0] addr);
        case (addr)
            {m_host_top_cfg.dig_reg_page_addr_0, 8'h16}:   return 8'h38;
            {m_host_top_cfg.test_mode_page_addr_0, 8'hAF}: return 8'hD1; // Preserve I2C pin controls and reserved bits.
            {m_host_top_cfg.test_mode_page_addr_1, 8'h0B}: return 8'h03;
            default:                                     return 8'hFF;
        endcase
    endfunction

    virtual task set_gpio_protection_config(input bit eff_mcu_debug_en, input bit gpio_prot_en);
        logic [7:0] read_data;

        force_eff_mcu_debug_en(eff_mcu_debug_en);
        force_allow_list_and_gpio_prot_enable(1'b0, 1'b0, gpio_prot_en);
        mcu_reg_rd(m_host_top_cfg.access_blocking_page_addr_1, 8'h00, read_data);
        if (read_data[2] !== gpio_prot_en)
            `uvm_fatal("GPIO_PROT_CFG", $sformatf("GPIO_PROT_EN mismatch: expected=%0b actual=%0b", gpio_prot_en, read_data[2]))
    endtask

    virtual task run_gpio_prot_case(input bit eff_mcu_debug_en, input bit gpio_prot_en, input bit allow_test_entry);
        gpio_range_t gpio_ranges [6];
        bit mcu_write_allowed, i2c_write_allowed, i2c_byte_only;
        bit [31:0] rw_mask;
        logic [31:0] addr, i2c_byte_only_addr;
        logic [31:0] i2c_expected_before, mcu_expected_before, i2c_write_data;

        gpio_ranges = '{
            '{m_host_top_cfg.dig_reg_page_addr_0,   8'h16, 8'h16, 1'b0, 1'b0},
            '{24'h1000_03,                         8'hA6, 8'hB1, 1'b0, 1'b0},
            '{m_host_top_cfg.test_mode_page_addr_0, 8'h46, 8'h4C, 1'b1, 1'b1},
            '{m_host_top_cfg.test_mode_page_addr_0, 8'h50, 8'h58, 1'b1, 1'b1},
            '{m_host_top_cfg.test_mode_page_addr_0, 8'hAD, 8'hC8, 1'b1, 1'b1},
            '{m_host_top_cfg.test_mode_page_addr_1, 8'h02, 8'h0F, 1'b1, 1'b0}
        };
        i2c_byte_only_addr = {m_host_top_cfg.dig_reg_page_addr_0, 8'h16};

        set_gpio_protection_config(eff_mcu_debug_en, gpio_prot_en);
        mcu_write_allowed = eff_mcu_debug_en || !gpio_prot_en;
        `uvm_info("GPIO_PROT", $sformatf("DEBUG_EN=%0b GPIO_PROT_EN=%0b ALLOW_TEST_ENTRY=%0b", eff_mcu_debug_en, gpio_prot_en, allow_test_entry), UVM_LOW)

        foreach (gpio_ranges[i]) begin
            if (gpio_ranges[i].requires_test_entry && !allow_test_entry)
                continue;
            if ($isunknown(gpio_ranges[i].page_addr))
                `uvm_fatal("GPIO_PROT_CFG", $sformatf("GPIO page address is unknown for range %0d", i))

            i2c_write_allowed = mcu_write_allowed || (gpio_ranges[i].allow_test_entry_override && allow_test_entry);
            i2c_expected_before = i2c_write_allowed ? 'x : '1;
            mcu_expected_before = i2c_write_allowed ? '0 : '1;

            for (int unsigned offset = gpio_ranges[i].first_offset; offset <= gpio_ranges[i].last_offset; offset++) begin
                addr = {gpio_ranges[i].page_addr, offset[7:0]};
                i2c_byte_only = (addr == i2c_byte_only_addr);
                rw_mask = {24'h0, gpio_rw_mask(addr)};
                // The I2C-only address seeds its own blocked-write baseline.
                i2c_write_data = (i2c_byte_only && i2c_write_allowed) ? '1 : '0;
                check_i2c_write_readback(slv_dev_addr, addr, i2c_write_data, GPIO_USE_AMBA, i2c_write_allowed, rw_mask, i2c_expected_before);
                if (!i2c_byte_only)
                    check_mcu_write_readback(addr, ~mcu_expected_before, GPIO_USE_AMBA, mcu_write_allowed, rw_mask, mcu_expected_before);
            end
        end
    endtask

    virtual task run_phase(uvm_phase phase);
        int selected_tc;
        bit allow_test_entry;

        super.run_phase(phase);
        phase.raise_objection(this, "Starting GPIO protection test");
        if (!$value$plusargs("GPIO_PROT_TC=%d", selected_tc))
            selected_tc = $urandom_range(2, 1);
        if (!(selected_tc inside {1, 2}))
            `uvm_fatal("GPIO_PROT", "GPIO_PROT_TC must be 1 or 2")
        allow_test_entry = (selected_tc == 2);

        `uvm_info("GPIO_PROT", $sformatf("TC%0d: ALLOW_TEST_ENTRY=%0b", selected_tc, allow_test_entry), UVM_LOW)
        if (allow_test_entry)
            mcu_test_preset(0, 0, 1);
        else
            mcu_test_preset();
        i2c_test_preset();

        run_gpio_prot_case(1'b0, 1'b0, allow_test_entry);
        run_gpio_prot_case(1'b0, 1'b1, allow_test_entry);
        run_gpio_prot_case(1'b1, 1'b0, allow_test_entry);
        run_gpio_prot_case(1'b1, 1'b1, allow_test_entry);

        release_eff_mcu_debug_en();
        #1us;
        phase.drop_objection(this, "GPIO protection test completed");
    endtask
endclass : gpio_prot_en_test
