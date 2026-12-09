foreach (data[i]) begin
    `uvm_info(get_type_name(), $sformatf("Polling RX FIFO full status, data[%0d] for mcu_sel=%0d", i, mcu_sel), UVM_LOW)
    polling_mcu_i2c_status_reg(mcu_sel, 3, 1'b1);

    // Arm pre-NACK before popping the penultimate byte.
    if (data.size() > 1 && i == data.size() - 2) begin
        `uvm_info(get_type_name(), $sformatf("Setting pre-NACK before popping data[%0d], final data[%0d] for mcu_sel=%0d", i, i + 1, mcu_sel), UVM_LOW)
        write_mcu_i2c_config_reg(mcu_sel, 8'hCE);
    end

    `uvm_info(get_type_name(), $sformatf("Reading RX data[%0d], expected=0x%02h for mcu_sel=%0d", i, data[i], mcu_sel), UVM_LOW)
    read_mcu_i2c_rx_data_compare(mcu_sel, data[i]);
    #1us;
end