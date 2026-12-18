virtual task mcu_i2c_master_read_and_compare(
    bit [2:0] mcu_sel, logic [6:0] slv_dev_addr,
    logic [31:0] addr, logic i2c_32bit_addr,
    logic [7:0] data[], bit [2:0] scl_spd
);
    int byte_count;
    logic [23:0] reg_page;
    logic [7:0] status_offset, cfg_offset, int_flag_offset;
    logic [7:0] status, cfg_val, int_flag;
    time deadline;

    byte_count = data.size();
    if (byte_count < 1 || byte_count > 16 || i2c_32bit_addr !== 1'b0) begin
        `uvm_fatal("MCU_I2C_MASTER", $sformatf("Expected 16-bit address and 1..16 bytes, mode=%b count=%0d", i2c_32bit_addr, byte_count))
        return;
    end

    // MODIFY-1: Only register addresses depend on the instance.
    reg_page = (mcu_sel < 2) ? m_host_top_cfg.mcu_reg_page_addr_1 : m_host_top_cfg.mcu_reg_page_addr_2;
    case (mcu_sel)
        0: status_offset = 8'h11;
        1: status_offset = 8'h21;
        2: status_offset = 8'h0C;
        3: status_offset = 8'h1C;
        4: status_offset = 8'h2A;
        default: begin
            `uvm_fatal("MCU_I2C_MASTER", $sformatf("Unknown mcu_sel=%0d", mcu_sel))
            return;
        end
    endcase
    cfg_offset = status_offset - 8'd1;
    int_flag_offset = status_offset + 8'd2;
    `uvm_info(get_type_name(), $sformatf("MCU I2C master READ START sel=%0d dev=%02h addr=%04h count=%0d speed=%0d data=%p", mcu_sel, slv_dev_addr, addr[15:0], byte_count, scl_spd, data), UVM_LOW)
    `uvm_info(get_type_name(), $sformatf("CFG=%08h STATUS=%08h INT=%08h", {reg_page,cfg_offset}, {reg_page,status_offset}, {reg_page,int_flag_offset}), UVM_LOW)

    mcu_set_i2c_scl_spd(mcu_sel, scl_spd);
    `uvm_info(get_type_name(), "Setting master mode", UVM_LOW)
    write_mcu_i2c_config_reg_bits(mcu_sel, 8'h02, 8'h02);

    `uvm_info(get_type_name(), "TX SLA+W, polling TX Q1 empty", UVM_LOW)
    write_mcu_i2c_tx_data(mcu_sel, {slv_dev_addr,1'b0});
    #1us;
    polling_mcu_i2c_status_reg(mcu_sel, 5, 1'b1);

    `uvm_info(get_type_name(), $sformatf("TX addr[15:8]=%02h, polling TX Q1 empty", addr[15:8]), UVM_LOW)
    write_mcu_i2c_tx_data(mcu_sel, addr[15:8]);
    #1us;
    polling_mcu_i2c_status_reg(mcu_sel, 5, 1'b1);

    `uvm_info(get_type_name(), $sformatf("TX addr[7:0]=%02h, polling TX Q1/Q2 empty", addr[7:0]), UVM_LOW)
    write_mcu_i2c_tx_data(mcu_sel, addr[7:0]);
    #1us;
    polling_mcu_i2c_status_reg(mcu_sel, 5, 1'b1);
    polling_mcu_i2c_status_reg(mcu_sel, 4, 1'b1);

    `uvm_info(get_type_name(), "Request repeated START", UVM_LOW)
    write_mcu_i2c_config_reg(mcu_sel, 8'h1E);
    #1us;
    polling_mcu_i2c_status_reg(mcu_sel, 5, 1'b1);
    if (byte_count == 2) begin
        `uvm_info(get_type_name(), "Clear previous ACK interrupt", UVM_LOW)
        mcu_i2c_int_clear(mcu_sel, 8'h04);
    end
    `uvm_info(get_type_name(), $sformatf("TX SLA+R=%02h sel=%0d", {slv_dev_addr,1'b1}, mcu_sel), UVM_LOW)
    write_mcu_i2c_tx_data(mcu_sel, {slv_dev_addr,1'b1});

    // MODIFY-2: Do not overwrite RESTART while still in the write phase.
    deadline = $time + time'(1ms);
    do begin
        mcu_reg_rd(reg_page, status_offset, status);
        if (status[6] !== 1'b1 && $time >= deadline) begin
            mcu_reg_rd(reg_page, cfg_offset, cfg_val);
            mcu_reg_rd(reg_page, int_flag_offset, int_flag);
            `uvm_fatal("MCU_I2C_MASTER", $sformatf("READ_PHASE timeout sel=%0d count=%0d STATUS@%08h=%02h CFG=%02h INT=%02h", mcu_sel, byte_count, {reg_page,status_offset}, status, cfg_val, int_flag))
            return;
        end
    end while (status[6] !== 1'b1);
    `uvm_info(get_type_name(), $sformatf("READ_PHASE sel=%0d STATUS=%02h count=%0d", mcu_sel, status, byte_count), UVM_LOW)

    if (byte_count == 1) begin
        `uvm_info(get_type_name(), "Single-byte pre-NACK", UVM_LOW)
        write_mcu_i2c_config_reg(mcu_sel, 8'hCE);
    end else begin
        `uvm_info(get_type_name(), "Burst enable ACK", UVM_LOW)
        write_mcu_i2c_config_reg(mcu_sel, 8'h4E);
        if (byte_count == 2) begin
            `uvm_info(get_type_name(), "Waiting for ACK flag in read phase", UVM_LOW)
            deadline = $time + time'(1ms);
            do begin
                mcu_reg_rd(reg_page, int_flag_offset, int_flag);
                if (int_flag[2] !== 1'b1 && $time >= deadline) begin
                    mcu_reg_rd(reg_page, status_offset, status);
                    mcu_reg_rd(reg_page, cfg_offset, cfg_val);
                    `uvm_fatal("MCU_I2C_MASTER", $sformatf("ACK timeout sel=%0d STATUS=%02h CFG=%02h INT=%02h", mcu_sel, status, cfg_val, int_flag))
                    return;
                end
            end while (int_flag[2] !== 1'b1);
            `uvm_info(get_type_name(), "Two-byte pre-NACK", UVM_LOW)
            write_mcu_i2c_config_reg(mcu_sel, 8'hCE);
        end
    end

    foreach (data[i]) begin
        `uvm_info(get_type_name(), $sformatf("Polling RX Q2 full data[%0d] sel=%0d", i, mcu_sel), UVM_LOW)
        deadline = $time + time'(1ms);
        do begin
            mcu_reg_rd(reg_page, status_offset, status);
            if (status[3] !== 1'b1 && $time >= deadline) begin
                mcu_reg_rd(reg_page, cfg_offset, cfg_val);
                mcu_reg_rd(reg_page, int_flag_offset, int_flag);
                `uvm_fatal("MCU_I2C_MASTER", $sformatf("RX timeout sel=%0d index=%0d count=%0d STATUS@%08h=%02h CFG=%02h INT=%02h", mcu_sel, i, byte_count, {reg_page,status_offset}, status, cfg_val, int_flag))
                return;
            end
        end while (status[3] !== 1'b1);
        // MODIFY-4: Arm pre-NACK at penultimate RX Q2 full, before popping RXDATA.
        if (byte_count >= 3 && i == byte_count - 2) begin
            `uvm_info(get_type_name(), $sformatf("Arm pre-NACK before RX pop index=%0d", i), UVM_LOW)
            write_mcu_i2c_config_reg(mcu_sel, 8'hCE);
        end
        `uvm_info(get_type_name(), $sformatf("Reading RX data[%0d] expected=%02h sel=%0d", i, data[i], mcu_sel), UVM_LOW)
        read_mcu_i2c_rx_data_compare(mcu_sel, data[i]);
    end

    // MODIFY-3: Keep STOP timing, capture register values on failure.
    `uvm_info(get_type_name(), $sformatf("Request STOP sel=%0d count=%0d", mcu_sel, byte_count), UVM_LOW)
    write_mcu_i2c_config_reg(mcu_sel, 8'h2E);
    deadline = $time + time'(1ms);
    do begin
        mcu_reg_rd(reg_page, cfg_offset, cfg_val);
        if (cfg_val[1] !== 1'b0 && $time >= deadline) begin
            mcu_reg_rd(reg_page, status_offset, status);
            mcu_reg_rd(reg_page, int_flag_offset, int_flag);
            `uvm_fatal("MCU_I2C_MASTER", $sformatf("STOP timeout sel=%0d count=%0d CFG@%08h=%02h STATUS=%02h INT=%02h", mcu_sel, byte_count, {reg_page,cfg_offset}, cfg_val, status, int_flag))
            return;
        end
    end while (cfg_val[1] !== 1'b0);

    `uvm_info(get_type_name(), "Polling I2C idle after STOP", UVM_LOW)
    polling_mcu_i2c_status_reg(mcu_sel, 0, 1'b1);
    mcu_reg_rd(reg_page, status_offset, status);
    if (status[1:0] !== 2'b01) begin
        `uvm_fatal("MCU_I2C_MASTER", $sformatf("Not idle sel=%0d STATUS=%02h", mcu_sel, status))
        return;
    end
    if (status[3:2] !== 2'b00) begin
        `uvm_error("MCU_I2C_MASTER", $sformatf("Unexpected RX data sel=%0d count=%0d STATUS=%02h", mcu_sel, byte_count, status))
        return;
    end
    trigger_cov_host_and_mcu();
    `uvm_info(get_type_name(), $sformatf("mcu_i2c_master_read END sel=%0d count=%0d", mcu_sel, byte_count), UVM_LOW)
endtask
