class gpio_prot_en_test extends host_i2c_base_test;
    `uvm_component_utils(gpio_prot_en_test)

    typedef struct packed {
        bit [31:0] first_addr;
        bit [31:0] last_addr;
        bit allow_test_entry_override;
        bit use_test_mode_page;
    } gpio_range_t;

    localparam bit [31:0] GPIO_I2C_BYTE_ONLY_ADDR = 32'h1000_0216;
    localparam bit [7:0] GPIO_0216_WDATA = 8'b0011_1000;
    localparam gpio_range_t GPIO_RANGES [5] = '{
        '{32'h1000_03A6, 32'h1000_03B1, 1'b0, 1'b0},
        '{32'h46, 32'h4C, 1'b1, 1'b1},
        '{32'h50, 32'h58, 1'b1, 1'b1},
        '{32'hAD, 32'hC8, 1'b1, 1'b1},
        '{32'h1000_4602, 32'h1000_460F, 1'b1, 1'b0}
    };

    localparam bit GPIO_USE_AMBA = 1'b0;

    function new(string name, uvm_component parent);
        super.new(name, parent);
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

    virtual task run_gpio_prot_case(input bit eff_mcu_debug_en, input bit gpio_prot_en, input bit allow_test_entry);
        bit mcu_write_allowed, i2c_write_allowed;
        bit [31:0] rw_mask;
        logic [23:0] test_mode_page;
        logic [31:0] first_addr, last_addr;
        logic [31:0] i2c_expected_before, mcu_expected_before;

        set_gpio_protection_config(eff_mcu_debug_en, gpio_prot_en);
        mcu_write_allowed = eff_mcu_debug_en || !gpio_prot_en;
        if (allow_test_entry) begin
            test_mode_page = m_host_top.test_mode_page_addr_0;
            if ($isunknown(test_mode_page))
                `uvm_fatal("GPIO_PROT_CFG", "test_mode_page_addr_0 is unknown")
        end
        `uvm_info("GPIO_PROT", $sformatf("DEBUG_EN=%0b GPIO_PROT_EN=%0b ALLOW_TEST_ENTRY=%0b", eff_mcu_debug_en, gpio_prot_en, allow_test_entry), UVM_LOW)

        foreach (GPIO_RANGES[i]) begin
            if (GPIO_RANGES[i].use_test_mode_page && !allow_test_entry)
                continue;

            first_addr = GPIO_RANGES[i].first_addr;
            last_addr = GPIO_RANGES[i].last_addr;
            if (GPIO_RANGES[i].use_test_mode_page) begin
                first_addr = {test_mode_page, first_addr[7:0]};
                last_addr = {test_mode_page, last_addr[7:0]};
            end

            i2c_write_allowed = mcu_write_allowed || (GPIO_RANGES[i].allow_test_entry_override && allow_test_entry);
            i2c_expected_before = i2c_write_allowed ? 'x : '1;
            mcu_expected_before = i2c_write_allowed ? '0 : '1;

            for (logic [31:0] addr = first_addr; addr <= last_addr; addr++) begin
                rw_mask = {24'h0, gpio_rw_mask(addr)};
                check_i2c_write_readback(slv_dev_addr, addr, 32'h0, GPIO_USE_AMBA, i2c_write_allowed, rw_mask, i2c_expected_before);
                check_mcu_write_readback(addr, ~mcu_expected_before, GPIO_USE_AMBA, mcu_write_allowed, rw_mask, mcu_expected_before);
            end
        end
    endtask

    virtual task run_gpio_0216_case(input bit eff_mcu_debug_en, input bit gpio_prot_en, input logic [7:0] initial_data);
        bit expect_write_valid;
        bit [7:0] mask;
        logic [7:0] read_data, expected_data;

        expect_write_valid = eff_mcu_debug_en || !gpio_prot_en;
        mask = gpio_rw_mask(GPIO_I2C_BYTE_ONLY_ADDR);
        if (mask == 0 || $isunknown(initial_data & mask) || (initial_data & mask) === (GPIO_0216_WDATA & mask)) begin
            `uvm_error("GPIO_0216", $sformatf("Need a known baseline different from 0x%02h on checked bits: initial=0x%02h mask=0x%02h", GPIO_0216_WDATA, initial_data, mask))
            return;
        end

        set_gpio_protection_config(eff_mcu_debug_en, gpio_prot_en);

        read_data = 'x;
        i2c_byte_rd(slv_dev_addr, GPIO_I2C_BYTE_ONLY_ADDR, read_data);
        if ((read_data & mask) !== (initial_data & mask)) begin
            `uvm_error("GPIO_0216", $sformatf("Prewrite read: expected=0x%02h actual=0x%02h mask=0x%02h", initial_data, read_data, mask))
            return;
        end

        i2c_byte_wr(slv_dev_addr, GPIO_I2C_BYTE_ONLY_ADDR, GPIO_0216_WDATA);
        expected_data = expect_write_valid ? GPIO_0216_WDATA : initial_data;
        read_data = 'x;
        i2c_byte_rd(slv_dev_addr, GPIO_I2C_BYTE_ONLY_ADDR, read_data);
        if ((read_data & mask) !== (expected_data & mask))
            `uvm_error("GPIO_0216", $sformatf("Write_allowed=%0b expected=0x%02h actual=0x%02h mask=0x%02h", expect_write_valid, expected_data, read_data, mask))
        else
            `uvm_info("GPIO_0216", $sformatf("PASS: write_allowed=%0b sent=0x%02h readback=0x%02h", expect_write_valid, GPIO_0216_WDATA, read_data), UVM_LOW)
    endtask

    virtual task run_phase(uvm_phase phase);
        int selected_tc;
        bit allow_test_entry;
        logic [7:0] gpio_0216_initial_data;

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

        set_gpio_protection_config(1'b1, 1'b0);
        gpio_0216_initial_data = 'x;
        i2c_byte_rd(slv_dev_addr, GPIO_I2C_BYTE_ONLY_ADDR, gpio_0216_initial_data);

        // Attempt the blocked 0x38 write while the initial value is intact.
        run_gpio_0216_case(1'b0, 1'b1, gpio_0216_initial_data);
        run_gpio_0216_case(1'b0, 1'b0, gpio_0216_initial_data);

        run_gpio_prot_case(1'b0, 1'b0, allow_test_entry);
        run_gpio_prot_case(1'b0, 1'b1, allow_test_entry);
        run_gpio_prot_case(1'b1, 1'b0, allow_test_entry);
        run_gpio_prot_case(1'b1, 1'b1, allow_test_entry);

        release_eff_mcu_debug_en();
        #1us;
        phase.drop_objection(this, "GPIO protection test completed");
    endtask
endclass : gpio_prot_en_test
