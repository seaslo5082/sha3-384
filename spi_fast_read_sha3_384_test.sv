virtual task mcu_i2c_master_read_and_compare(
    bit [2:0] mcu_sel,
    logic [6:0] slv_dev_addr,
    logic [31:0] addr,
    logic i2c_32bit_addr,
    logic [7:0] data[],
    bit [2:0] scl_spd
);
    if (data.size() < 1 || data.size() > 16) begin
        `uvm_fatal("MCU_I2C_MASTER", $sformatf("Invalid read length=%0d, expected 1~16", data.size()))
        return;
    end

    if (i2c_32bit_addr !== 1'b0) begin
        `uvm_fatal("MCU_I2C_MASTER", "Use 16-bit internal address mode")
        return;
    end

    `uvm_info(get_type_name(), $sformatf("MCU_I2C master READ START: mcu_sel=%0d, slv_dev_addr=0x%02h, addr=0x%08h, data[]=%p, i2c_32bit_addr=%0b, data_count=%0d", mcu_sel, slv_dev_addr, addr, data, i2c_32bit_addr, data.size()), UVM_LOW)

    mcu_set_i2c_scl_spd(mcu_sel, scl_spd);
    `uvm_info(get_type_name(), $sformatf("Setting config reg (conf[1]: master mode) for mcu_sel=%0d", mcu_sel), UVM_LOW)
    write_mcu_i2c_config_reg_bits(mcu_sel, 8'h02, 8'h02);

    `uvm_info(get_type_name(), $sformatf("TX device address (write bit) for mcu_sel=%0d", mcu_sel), UVM_LOW)
    write_mcu_i2c_tx_data(mcu_sel, {slv_dev_addr, 1'b0});
    #1us;
    `uvm_info(get_type_name(), $sformatf("Polling TX FIFO null status for mcu_sel=%0d", mcu_sel), UVM_LOW)
    polling_mcu_i2c_status_reg(mcu_sel, 5, 1'b1);

    `uvm_info(get_type_name(), $sformatf("Write TX addr[15:8] for mcu_sel=%0d", mcu_sel), UVM_LOW)
    write_mcu_i2c_tx_data(mcu_sel, addr[15:8]);
    #1us;
    `uvm_info(get_type_name(), $sformatf("Polling 1st TX FIFO null status for addr[15:8] TX for mcu_sel=%0d", mcu_sel), UVM_LOW)
    polling_mcu_i2c_status_reg(mcu_sel, 5, 1'b1);

    `uvm_info(get_type_name(), $sformatf("Write TX addr[7:0] for mcu_sel=%0d", mcu_sel), UVM_LOW)
    write_mcu_i2c_tx_data(mcu_sel, addr[7:0]);
    #1us;
    `uvm_info(get_type_name(), $sformatf("Polling 1st TX FIFO null status for addr[7:0] TX for mcu_sel=%0d", mcu_sel), UVM_LOW)
    polling_mcu_i2c_status_reg(mcu_sel, 5, 1'b1);

    `uvm_info(get_type_name(), $sformatf("Polling 2nd TX FIFO null status before repeat START for mcu_sel=%0d", mcu_sel), UVM_LOW)
    polling_mcu_i2c_status_reg(mcu_sel, 4, 1'b1);
    `uvm_info(get_type_name(), $sformatf("Setting config reg (conf[1]: master, conf[4]: repeat start) for mcu_sel=%0d", mcu_sel), UVM_LOW)
    write_mcu_i2c_config_reg(mcu_sel, 8'h1E);
    #1us;
    `uvm_info(get_type_name(), $sformatf("Polling 1st TX FIFO null status for read device address for mcu_sel=%0d", mcu_sel), UVM_LOW)
    polling_mcu_i2c_status_reg(mcu_sel, 5, 1'b1);

    `uvm_info(get_type_name(), $sformatf("TX device address (read bit) for mcu_sel=%0d", mcu_sel), UVM_LOW)
    write_mcu_i2c_tx_data(mcu_sel, {slv_dev_addr, 1'b1});

    // MODIFY-1: Use the DD restart-first flow and wait for the read address to drain.
    `uvm_info(get_type_name(), $sformatf("Waiting for read phase and TX Q2 empty for mcu_sel=%0d", mcu_sel), UVM_LOW)
    polling_mcu_i2c_status_reg(mcu_sel, 6, 1'b1);
    if (data.size() == 3) begin
        `uvm_info(get_type_name(), $sformatf("Enable ACK on entry to the three-byte read for mcu_sel=%0d", mcu_sel), UVM_LOW)
        write_mcu_i2c_config_reg(mcu_sel, 8'h4E);
    end
    polling_mcu_i2c_status_reg(mcu_sel, 4, 1'b1);

    // MODIFY-2: Prime pre-NACK before the first byte for a single-byte read.
    `uvm_info(get_type_name(), $sformatf("Read configuration: data_count=%0d, single-byte pre-NACK=%0b, mcu_sel=%0d", data.size(), data.size() == 1, mcu_sel), UVM_LOW)
    write_mcu_i2c_config_reg(mcu_sel, (data.size() == 1) ? 8'hCE : 8'h4E);

    foreach (data[i]) begin
        `uvm_info(get_type_name(), $sformatf("Polling RX Q2 full for data[%0d], mcu_sel=%0d", i, mcu_sel), UVM_LOW)
        polling_mcu_i2c_status_reg(mcu_sel, 3, 1'b1);
        `uvm_info(get_type_name(), $sformatf("Reading RX data[%0d], expected=0x%02h, mcu_sel=%0d", i, data[i], mcu_sel), UVM_LOW)
        read_mcu_i2c_rx_data_compare(mcu_sel, data[i]);

        // MODIFY-3: Arm pre-NACK after consuming the penultimate byte.
        if (data.size() > 1 && i == data.size() - 2) begin
            `uvm_info(get_type_name(), $sformatf("Arm pre-NACK for final data[%0d], mcu_sel=%0d", i + 1, mcu_sel), UVM_LOW)
            write_mcu_i2c_config_reg(mcu_sel, 8'hCE);
        end
    end

    // MODIFY-4: Request STOP separately after receiving the requested data.
    #1us;
    `uvm_info(get_type_name(), $sformatf("Request STOP after RXDATA read, mcu_sel=%0d", mcu_sel), UVM_LOW)
    write_mcu_i2c_config_reg(mcu_sel, 8'h2E);
    `uvm_info(get_type_name(), $sformatf("Polling for master mode to clear after STOP, mcu_sel=%0d", mcu_sel), UVM_LOW)
    polling_mcu_i2c_config_reg(mcu_sel, 1, 1'b0);
    `uvm_info(get_type_name(), $sformatf("Polling I2C idle status for mcu_sel=%0d", mcu_sel), UVM_LOW)
    polling_mcu_i2c_status_reg(mcu_sel, 0, 1'b1);

    trigger_cov_host_and_mcu();
    `uvm_info(get_type_name(), $sformatf("mcu_i2c_master_read END: mcu_sel=%0d", mcu_sel), UVM_LOW)
endtask