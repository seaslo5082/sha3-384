localparam bit [31:0] GPIO_I2C_BYTE_ONLY_ADDR = 32'h1000_0216;

localparam gpio_range_t GPIO_RANGES [8] = '{
    '{GPIO_I2C_BYTE_ONLY_ADDR, GPIO_I2C_BYTE_ONLY_ADDR, 1'b0},
    '{32'h1000_03A6, 32'h1000_03B1, 1'b0},
    '{32'h1000_4546, 32'h1000_454C, 1'b0},
    '{32'h1000_4550, 32'h1000_4558, 1'b0},
    '{32'h1000_45AD, 32'h1000_45B7, 1'b1},
    '{32'h1000_45B8, 32'h1000_45C8, 1'b0},
    '{32'h1000_4602, 32'h1000_4605, 1'b1},
    '{32'h1000_4606, 32'h1000_460F, 1'b0}
};

virtual task run_gpio_prot_case(
    input int unsigned tc,
    input bit eff_mcu_debug_en,
    input bit gpio_prot_en,
    input bit test_mode
);
    bit expect_write_valid;
    bit [31:0] rw_mask;
    logic [31:0] expected_before, write_data;

    expect_write_valid = eff_mcu_debug_en || !gpio_prot_en;
    expected_before = expect_write_valid ? 'x : '1;
    write_data = expect_write_valid ? '1 : '0;

    set_gpio_protection_config(eff_mcu_debug_en, gpio_prot_en);
    `uvm_info("GPIO_PROT", $sformatf("TC%0d Test Mode=%0b DEBUG_EN=%0b GPIO_PROT_EN=%0b WRITE_ALLOWED=%0b", tc, test_mode, eff_mcu_debug_en, gpio_prot_en, expect_write_valid), UVM_LOW)

    foreach (GPIO_RANGES[i]) begin
        if (GPIO_RANGES[i].need_test_mode != test_mode)
            continue;

        for (bit [31:0] addr = GPIO_RANGES[i].first_addr; addr <= GPIO_RANGES[i].last_addr; addr++) begin
            rw_mask = {24'h0, gpio_rw_mask(addr)};

            if (addr == GPIO_I2C_BYTE_ONLY_ADDR) begin
                check_i2c_write_readback(slv_dev_addr, addr, write_data, 1'b0, expect_write_valid, rw_mask, expected_before);
                continue;
            end

            check_i2c_write_readback(slv_dev_addr, addr, 32'h0, GPIO_USE_AMBA, expect_write_valid, rw_mask, expected_before);
            check_mcu_write_readback(addr, write_data, GPIO_USE_AMBA, expect_write_valid, rw_mask, expect_write_valid ? 32'h0 : expected_before);
        end
    end
endtask