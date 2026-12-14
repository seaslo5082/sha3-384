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

virtual task mcu_i2c_master_read_and_compare(
    bit   [2:0]  mcu_sel,
    logic [6:0]  slv_dev_addr,
    logic [31:0] addr,
    logic        i2c_32bit_addr,
    logic [7:0]  data[],
    bit   [2:0]  scl_spd
);
    int byte_count;

    byte_count = data.size();
    if (byte_count < 1 || byte_count > 16) begin
        `uvm_fatal("MCU_I2C_MASTER",
                   $sformatf("Invalid read length=%0d, expected 1~16", byte_count))
        return;
    end
    if (i2c_32bit_addr !== 1'b0) begin
        `uvm_fatal("MCU_I2C_MASTER", "Use 16-bit internal address mode")
        return;
    end

    `uvm_info(get_type_name(),
        $sformatf("mcu_i2c_master_read START: mcu_sel=%0d dev=0x%02h addr=0x%04h count=%0d scl_spd=%0d data=%p",
                  mcu_sel, slv_dev_addr, addr[15:0], byte_count, scl_spd, data), UVM_LOW)

    mcu_set_i2c_scl_spd(mcu_sel, scl_spd);
    `uvm_info(get_type_name(), "Enable I2C master mode", UVM_LOW)
    write_mcu_i2c_config_reg_bits(mcu_sel, 8'h02, 8'h02);

    `uvm_info(get_type_name(), "TX device address with write bit", UVM_LOW)
    write_mcu_i2c_tx_data(mcu_sel, {slv_dev_addr, 1'b0});
    #1us;
    polling_mcu_i2c_status_reg(mcu_sel, 5, 1'b1);

    `uvm_info(get_type_name(), $sformatf("TX addr[15:8]=0x%02h", addr[15:8]), UVM_LOW)
    write_mcu_i2c_tx_data(mcu_sel, addr[15:8]);
    #1us;
    polling_mcu_i2c_status_reg(mcu_sel, 5, 1'b1);

    `uvm_info(get_type_name(), $sformatf("TX addr[7:0]=0x%02h", addr[7:0]), UVM_LOW)
    write_mcu_i2c_tx_data(mcu_sel, addr[7:0]);
    #1us;

    // MODIFY-1: Keep the original TX FIFO polling order for each path.
    if (byte_count == 1)
        polling_mcu_i2c_status_reg(mcu_sel, 5, 1'b1);
    polling_mcu_i2c_status_reg(mcu_sel, 4, 1'b1);

    `uvm_info(get_type_name(), "Request repeated START", UVM_LOW)
    write_mcu_i2c_config_reg(mcu_sel, 8'h1E);
    #1us;
    polling_mcu_i2c_status_reg(mcu_sel, 5, 1'b1);

    `uvm_info(get_type_name(), "TX device address with read bit", UVM_LOW)
    write_mcu_i2c_tx_data(mcu_sel, {slv_dev_addr, 1'b1});

    if (byte_count == 1) begin
        // MODIFY-2: Keep the currently passing single-byte flow.
        polling_mcu_i2c_status_reg(mcu_sel, 6, 1'b1);
        polling_mcu_i2c_status_reg(mcu_sel, 4, 1'b1);

        `uvm_info(get_type_name(), "Single-byte read: set pre-NACK with CFG=0xCE", UVM_LOW)
        write_mcu_i2c_config_reg(mcu_sel, 8'hCE);
        polling_mcu_i2c_status_reg(mcu_sel, 3, 1'b1);
        `uvm_info(get_type_name(),
            $sformatf("Read RX data[0], expected=0x%02h", data[0]), UVM_LOW)
        read_mcu_i2c_rx_data_compare(mcu_sel, data[0]);

        #1us;
        `uvm_info(get_type_name(), "Single-byte read: request STOP and wait for idle", UVM_LOW)
        write_mcu_i2c_config_reg(mcu_sel, 8'h2E);
        polling_mcu_i2c_config_reg(mcu_sel, 1, 1'b0);
        polling_mcu_i2c_status_reg(mcu_sel, 0, 1'b1);
    end else begin
        // MODIFY-3: Restore the original 2–16-byte flow from the commented task.
        `uvm_info(get_type_name(), "Burst read: enable ACK with CFG=0x5E", UVM_LOW)
        write_mcu_i2c_config_reg(mcu_sel, 8'h5E);
        #1us;

        foreach (data[i]) begin
            if (i == byte_count - 1) begin
                `uvm_info(get_type_name(),
                    $sformatf("Set pre-NACK before polling RX Q2 for final data[%0d]", i),
                    UVM_LOW)
                write_mcu_i2c_config_reg(mcu_sel, 8'hCE);
            end

            `uvm_info(get_type_name(),
                $sformatf("Poll RX Q2 and read data[%0d], expected=0x%02h", i, data[i]),
                UVM_LOW)
            polling_mcu_i2c_status_reg(mcu_sel, 3, 1'b1);
            read_mcu_i2c_rx_data_compare(mcu_sel, data[i]);
            #1us;
        end

        `uvm_info(get_type_name(), "Burst read: request STOP", UVM_LOW)
        write_mcu_i2c_config_reg(mcu_sel, 8'h2E);
        #2us; // Original task had two active #1us delays after STOP.
    end

    trigger_cov_host_and_mcu();
    `uvm_info(get_type_name(),
        $sformatf("mcu_i2c_master_read END: mcu_sel=%0d count=%0d", mcu_sel, byte_count),
        UVM_LOW)
endtask
