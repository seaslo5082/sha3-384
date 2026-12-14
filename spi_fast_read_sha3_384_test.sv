// 透過 MCU 先讀、再寫、再讀回，只比對 rw_mask 選到的 bits。
// Read, write, and read back via MCU, comparing only the bits selected by rw_mask.
//
// 用法 / Usage
// check_mcu_write_readback(addr, write_data, use_amba,
//                          expect_write_valid, rw_mask, expected_before);
//
// use_amba：0 = 1 byte，1 = 4 bytes（addr 須 4-byte 對齊）。
// use_amba: 0 = 1 byte, 1 = 4 bytes (addr must be 4-byte aligned).
// expect_write_valid：1 = 讀回寫入值，0 = 讀回原值。
// expect_write_valid: 1 = expect the written value, 0 = expect the original value.
// expected_before：省略或傳 'x 時，跳過寫入前的預期值比對。
// expected_before: Omit it or pass 'x to skip the pre-write value comparison.
//
// 範例：預期 MCU 可寫 0x1000_0216 的 bits [5:3]。
// Example: Expect MCU writes to bits [5:3] of 0x1000_0216 to succeed.
// check_mcu_write_readback(32'h1000_0216, 32'h0000_0038,
//                          1'b0, 1'b1, 32'h0000_0038);



// 透過 I2C 先讀、再寫、再讀回，只比對 rw_mask 選到的 bits。
// Read, write, and read back via I2C, comparing only the bits selected by rw_mask.
//
// 用法 / Usage
// check_i2c_write_readback(dev_addr, addr, write_data, use_amba,
//                          expect_write_valid, rw_mask, expected_before);
//
// dev_addr 是 I2C slave address，addr 是 register address。
// dev_addr is the I2C slave address, and addr is the register address.
// use_amba：0 = I2C byte access，1 = I2C-over-AMBA 4-byte access（addr 須 4-byte 對齊）。
// use_amba: 0 = I2C byte access, 1 = I2C-over-AMBA 4-byte access (addr must be 4-byte aligned).
// expect_write_valid：1 = 讀回寫入值，0 = 讀回原值。
// expect_write_valid: 1 = expect the written value, 0 = expect the original value.
//
// 範例：已知 0x1000_0216 的 bits [5:3] 為 3'b111，嘗試清成 3'b000，預期被擋。
// Example: With bits [5:3] of 0x1000_0216 known to be 3'b111, try clearing them and expect the write to be blocked.
// check_i2c_write_readback(slv_dev_addr, 32'h1000_0216, 32'h0000_0000,
//                          1'b0, 1'b0, 32'h0000_0038, 32'h0000_0038);



1: begin
    `uvm_info(get_type_name(), "TC1: Page 45 in test mode", UVM_LOW)
    force_allow_list_and_gpio_prot_enable(.i2c_en(0), .aux_en(0), .gpio_en(0));

    set_mcu_scb_compare(0);
    set_allow_test_entry(1'b1);
    select_tcon_probe(PAGE_45_RANGE, bit'($urandom_range(1, 0)));
    set_mcu_scb_compare(1);

    // MODIFY: I2C32，ENTRY=0 時預期擋寫，仍檢查讀取。
    // MODIFY: In I2C32 mode, expect writes to be blocked at ENTRY=0 and still check reads.
    set_allow_test_entry(1'b0);
    force_eff_mcu_debug_en(1'b0);
    check_single_probe(dev32, tcon_probe[PAGE_45_RANGE],
                       tcon_use_amba[PAGE_45_RANGE], 1'b0, "TC1 I2C32 ENTRY=0");

    // MODIFY: 打開 ENTRY，用同一個位址與寬度驗兩種 I2C 位址模式。
    // MODIFY: Enable ENTRY and check both I2C address modes with the same address and width.
    force_eff_mcu_debug_en(1'b1);
    set_allow_test_entry(1'b1);
    force_eff_mcu_debug_en(1'b0);
    check_single_probe(dev32, tcon_probe[PAGE_45_RANGE],
                       tcon_use_amba[PAGE_45_RANGE], 1'b1, "TC1 I2C32 ENTRY=1");

    set_i2c_16bit_mode(dev16);
    check_single_probe(dev16, tcon_probe[PAGE_45_RANGE],
                       tcon_use_amba[PAGE_45_RANGE], 1'b1, "TC1 I2C16 ENTRY=1");

    // MODIFY: 保持 I2C16，關掉 ENTRY 後再驗一次擋寫。
    // MODIFY: Stay in I2C16 mode, clear ENTRY, and verify that writes are blocked again.
    force_eff_mcu_debug_en(1'b1);
    set_allow_test_entry(1'b0);
    force_eff_mcu_debug_en(1'b0);
    check_single_probe(dev16, tcon_probe[PAGE_45_RANGE],
                       tcon_use_amba[PAGE_45_RANGE], 1'b0, "TC1 I2C16 ENTRY=0");
end
