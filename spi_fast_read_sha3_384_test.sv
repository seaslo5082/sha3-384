virtual task mcu_i2c_master_read_and_compare(
    bit   [2:0]  mcu_sel,
    logic [6:0]  slv_dev_addr,
    logic [31:0] addr,
    logic        i2c_32bit_addr,
    logic [7:0]  data[],
    bit   [2:0]  scl_spd
);

    int byte_count;
    logic [7:0] status;
    logic [7:0] int_flag;
    time deadline;

    // MODIFY-1: Support MCU I2C0~4
    logic [23:0] reg_page;
    logic [7:0]  status_offset;
    logic [7:0]  int_flag_offset;

    byte_count = data.size();

    if (byte_count < 1 || byte_count > 16) begin
        `uvm_fatal("MCU_I2C_MASTER",
            $sformatf("Invalid read length=%0d, expected 1~16",
                      byte_count))
        return;
    end

    if (i2c_32bit_addr !== 1'b0) begin
        `uvm_fatal("MCU_I2C_MASTER",
                   "Use 16-bit internal address mode")
        return;
    end

    //====================================================
    // MODIFY-2: Register mapping for MCU I2C0~4
    //====================================================

    case (mcu_sel)
        0: begin
            reg_page        = m_host_top_cfg.mcu_reg_page_addr_1;
            status_offset   = 8'h11;
            int_flag_offset = 8'h13;
        end

        1: begin
            reg_page        = m_host_top_cfg.mcu_reg_page_addr_1;
            status_offset   = 8'h21;
            int_flag_offset = 8'h23;
        end

        2: begin
            reg_page        = m_host_top_cfg.mcu_reg_page_addr_2;
            status_offset   = 8'h0C;
            int_flag_offset = 8'h0E;
        end

        3: begin
            reg_page        = m_host_top_cfg.mcu_reg_page_addr_2;
            status_offset   = 8'h1C;
            int_flag_offset = 8'h1E;
        end

        4: begin
            reg_page        = m_host_top_cfg.mcu_reg_page_addr_2;
            status_offset   = 8'h2A;
            int_flag_offset = 8'h2C;
        end

        default: begin
            `uvm_fatal("MCU_I2C_MASTER",
                $sformatf("Unknown mcu_sel=%0d", mcu_sel))
            return;
        end
    endcase

    `uvm_info(get_type_name(),
        $sformatf("MCU I2C master READ START: mcu_sel=%0d, slv_dev_addr=0x%02h, addr=0x%08h, data=%p, i2c_32bit_addr=%0b, data_count=%0d, scl_spd=%0d",
                  mcu_sel, slv_dev_addr, addr, data,
                  i2c_32bit_addr, byte_count, scl_spd), UVM_LOW)

    `uvm_info(get_type_name(),
        $sformatf("Register mapping: mcu_sel=%0d, status_addr=0x%08h, int_flag_addr=0x%08h",
                  mcu_sel, {reg_page, status_offset},
                  {reg_page, int_flag_offset}), UVM_LOW)

    //====================================================
    // Master mode
    //====================================================

    mcu_set_i2c_scl_spd(mcu_sel, scl_spd);

    `uvm_info(get_type_name(),
        $sformatf("Setting config reg (conf[1]: master mode) for mcu_sel=%0d",
                  mcu_sel), UVM_LOW)

    write_mcu_i2c_config_reg_bits(mcu_sel, 8'h02, 8'h02);

    //====================================================
    // Device address + W
    //====================================================

    `uvm_info(get_type_name(),
        $sformatf("TX device address (write bit) for mcu_sel=%0d",
                  mcu_sel), UVM_LOW)

    write_mcu_i2c_tx_data(mcu_sel, {slv_dev_addr, 1'b0});

    #1us;

    `uvm_info(get_type_name(),
        $sformatf("Polling TX FIFO null status for mcu_sel=%0d",
                  mcu_sel), UVM_LOW)

    polling_mcu_i2c_status_reg(mcu_sel, 5, 1'b1);

    //====================================================
    // 16-bit address
    //====================================================

    `uvm_info(get_type_name(),
        $sformatf("Write TX addr[15:8]=0x%02h for mcu_sel=%0d",
                  addr[15:8], mcu_sel), UVM_LOW)

    write_mcu_i2c_tx_data(mcu_sel, addr[15:8]);

    #1us;

    `uvm_info(get_type_name(),
        $sformatf("Polling 1st TX FIFO null status for addr[15:8] TX for mcu_sel=%0d",
                  mcu_sel), UVM_LOW)

    polling_mcu_i2c_status_reg(mcu_sel, 5, 1'b1);

    `uvm_info(get_type_name(),
        $sformatf("Write TX addr[7:0]=0x%02h for mcu_sel=%0d",
                  addr[7:0], mcu_sel), UVM_LOW)

    write_mcu_i2c_tx_data(mcu_sel, addr[7:0]);

    #1us;

    `uvm_info(get_type_name(),
        $sformatf("Polling 1st TX FIFO null status for addr[7:0] TX for mcu_sel=%0d",
                  mcu_sel), UVM_LOW)

    polling_mcu_i2c_status_reg(mcu_sel, 5, 1'b1);

    `uvm_info(get_type_name(),
        $sformatf("Polling 2nd TX FIFO null status before repeat START for mcu_sel=%0d",
                  mcu_sel), UVM_LOW)

    polling_mcu_i2c_status_reg(mcu_sel, 4, 1'b1);

    //====================================================
    // Repeated START
    //====================================================

    `uvm_info(get_type_name(),
        $sformatf("Setting config reg (conf[1]: master, conf[4]: repeat start) for mcu_sel=%0d",
                  mcu_sel), UVM_LOW)

    write_mcu_i2c_config_reg(mcu_sel, 8'h1E);

    #1us;

    `uvm_info(get_type_name(),
        $sformatf("Polling 1st TX FIFO null status for read device address for mcu_sel=%0d",
                  mcu_sel), UVM_LOW)

    polling_mcu_i2c_status_reg(mcu_sel, 5, 1'b1);

    // Clear previous ACK interrupt for 2-byte read
    if (byte_count == 2) begin

        `uvm_info(get_type_name(),
            $sformatf("Clear previous ACK interrupt for mcu_sel=%0d",
                      mcu_sel), UVM_LOW)

        mcu_i2c_int_clear(mcu_sel, 8'h04);

    end

    //====================================================
    // Device address + R
    //====================================================

    `uvm_info(get_type_name(),
        $sformatf("TX device address (read bit) for mcu_sel=%0d",
                  mcu_sel), UVM_LOW)

    write_mcu_i2c_tx_data(mcu_sel, {slv_dev_addr, 1'b1});

    //====================================================
    // Single-byte read
    //====================================================

    if (byte_count == 1) begin

        `uvm_info(get_type_name(),
            $sformatf("Single-byte read: setting pre-NACK, mcu_sel=%0d",
                      mcu_sel), UVM_LOW)

        write_mcu_i2c_config_reg(mcu_sel, 8'hCE);

    end

    //====================================================
    // Burst read
    //====================================================

    else begin

        `uvm_info(get_type_name(),
            $sformatf("Burst read: enable ACK, byte_count=%0d, mcu_sel=%0d",
                      byte_count, mcu_sel), UVM_LOW)

        write_mcu_i2c_config_reg(mcu_sel, 8'h4E);

        // 2-byte read
        if (byte_count == 2) begin

            `uvm_info(get_type_name(),
                $sformatf("Waiting for read device address ACK, mcu_sel=%0d",
                          mcu_sel), UVM_LOW)

            deadline = $time + 1ms;

            do begin

                // MODIFY-3: Dynamic interrupt register address
                mcu_reg_rd(reg_page, int_flag_offset, int_flag);

                if ($time >= deadline &&
                    int_flag[2] !== 1'b1) begin

                    `uvm_fatal("MCU_I2C_MASTER",
                        $sformatf("Read address ACK timeout, mcu_sel=%0d, addr=0x%08h, int_flag=0x%02h",
                                  mcu_sel, {reg_page, int_flag_offset},
                                  int_flag))
                    return;

                end

            end while (int_flag[2] !== 1'b1);

            `uvm_info(get_type_name(),
                $sformatf("2-byte read: prepare pre-NACK, mcu_sel=%0d",
                          mcu_sel), UVM_LOW)

            write_mcu_i2c_config_reg(mcu_sel, 8'hCE);

        end

    end

    //====================================================
    // RX data and compare
    //====================================================

    foreach (data[i]) begin

        `uvm_info(get_type_name(),
            $sformatf("Polling RX Q2 full for data[%0d], mcu_sel=%0d",
                      i, mcu_sel), UVM_LOW)

        deadline = $time + 1ms;

        do begin

            // MODIFY-4: Dynamic status register address
            mcu_reg_rd(reg_page, status_offset, status);

            if ($time >= deadline &&
                status[3] !== 1'b1) begin

                `uvm_fatal("MCU_I2C_MASTER",
                    $sformatf("RX timeout: mcu_sel=%0d, index=%0d, count=%0d, addr=0x%08h, status=0x%02h",
                              mcu_sel, i, byte_count,
                              {reg_page, status_offset}, status))
                return;

            end

        end while (status[3] !== 1'b1);

        `uvm_info(get_type_name(),
            $sformatf("Reading RX data[%0d], expected=0x%02h, mcu_sel=%0d",
                      i, data[i], mcu_sel), UVM_LOW)

        read_mcu_i2c_rx_data_compare(mcu_sel, data[i]);

        // 3~16-byte read: prepare pre-NACK after byte N-2
        if (byte_count >= 3 && i == byte_count - 3) begin

            `uvm_info(get_type_name(),
                $sformatf("Prepare pre-NACK after data[%0d], final index=%0d, mcu_sel=%0d",
                          i, byte_count-1, mcu_sel), UVM_LOW)

            write_mcu_i2c_config_reg(mcu_sel, 8'hCE);

        end

    end

    //====================================================
    // STOP
    //====================================================

    `uvm_info(get_type_name(),
        $sformatf("Request STOP after reading %0d bytes, mcu_sel=%0d",
                  byte_count, mcu_sel), UVM_LOW)

    write_mcu_i2c_config_reg(mcu_sel, 8'h2E);

    `uvm_info(get_type_name(),
        $sformatf("Polling master mode clear after STOP, mcu_sel=%0d",
                  mcu_sel), UVM_LOW)

    polling_mcu_i2c_config_reg(mcu_sel, 1, 1'b0);

    `uvm_info(get_type_name(),
        $sformatf("Polling I2C idle status, mcu_sel=%0d",
                  mcu_sel), UVM_LOW)

    polling_mcu_i2c_status_reg(mcu_sel, 0, 1'b1);

    //====================================================
    // Check remaining RX FIFO data
    //====================================================

    // MODIFY-5: Dynamic status register address
    mcu_reg_rd(reg_page, status_offset, status);

    if (status[1:0] !== 2'b01) begin

        `uvm_fatal("MCU_I2C_MASTER",
            $sformatf("I2C not idle after STOP, mcu_sel=%0d, status=0x%02h",
                      mcu_sel, status))
        return;

    end

    if (status[3:2] !== 2'b00) begin

        `uvm_error("MCU_I2C_MASTER",
            $sformatf("Unexpected RX data after reading %0d bytes, mcu_sel=%0d, status=0x%02h",
                      byte_count, mcu_sel, status))

    end

    trigger_cov_host_and_mcu();

    `uvm_info(get_type_name(),
        $sformatf("mcu_i2c_master_read END: mcu_sel=%0d, data_count=%0d",
                  mcu_sel, byte_count), UVM_LOW)

endtask