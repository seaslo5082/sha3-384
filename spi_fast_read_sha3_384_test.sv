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

    if (mcu_sel != 0) begin
        `uvm_fatal("MCU_I2C_MASTER",
                   "Direct status polling currently supports MCU I2C0")
        return;
    end

    `uvm_info(get_type_name(),
        $sformatf("MCU I2C master READ START: mcu_sel=%0d, slv_dev_addr=0x%02h, addr=0x%08h, data=%p, data_count=%0d, scl_spd=%0d",
                  mcu_sel, slv_dev_addr, addr, data,
                  byte_count, scl_spd), UVM_LOW)

    //====================================================
    // Master mode
    //====================================================

    mcu_set_i2c_scl_spd(mcu_sel, scl_spd);

    `uvm_info(get_type_name(),
        $sformatf("Setting master mode for mcu_sel=%0d",
                  mcu_sel), UVM_LOW)

    write_mcu_i2c_config_reg_bits(mcu_sel, 8'h02, 8'h02);

    //====================================================
    // Device address + W
    //====================================================

    `uvm_info(get_type_name(),
        $sformatf("TX device address (write bit), mcu_sel=%0d",
                  mcu_sel), UVM_LOW)

    write_mcu_i2c_tx_data(mcu_sel, {slv_dev_addr, 1'b0});

    #1us;

    `uvm_info(get_type_name(),
        "Polling TX FIFO null status", UVM_LOW)

    polling_mcu_i2c_status_reg(mcu_sel, 5, 1'b1);

    //====================================================
    // 16-bit internal address
    //====================================================

    `uvm_info(get_type_name(),
        $sformatf("Write TX addr[15:8]=0x%02h",
                  addr[15:8]), UVM_LOW)

    write_mcu_i2c_tx_data(mcu_sel, addr[15:8]);

    #1us;

    polling_mcu_i2c_status_reg(mcu_sel, 5, 1'b1);

    `uvm_info(get_type_name(),
        $sformatf("Write TX addr[7:0]=0x%02h",
                  addr[7:0]), UVM_LOW)

    write_mcu_i2c_tx_data(mcu_sel, addr[7:0]);

    #1us;

    // MODIFY-1: Wait for both TX queues to drain.
    polling_mcu_i2c_status_reg(mcu_sel, 5, 1'b1);
    polling_mcu_i2c_status_reg(mcu_sel, 4, 1'b1);

    //====================================================
    // Repeated START
    //====================================================

    `uvm_info(get_type_name(),
        $sformatf("Setting repeated START, mcu_sel=%0d",
                  mcu_sel), UVM_LOW)

    write_mcu_i2c_config_reg(mcu_sel, 8'h1E);

    #1us;

    polling_mcu_i2c_status_reg(mcu_sel, 5, 1'b1);

    // MODIFY-2: Clear previous ACK flag for 2-byte read.
    if (byte_count == 2) begin
        `uvm_info(get_type_name(),
            "Clear previous ACK interrupt", UVM_LOW)

        mcu_i2c_int_clear(mcu_sel, 8'h04);
    end

    //====================================================
    // Device address + R
    //====================================================

    `uvm_info(get_type_name(),
        $sformatf("TX device address (read bit), mcu_sel=%0d",
                  mcu_sel), UVM_LOW)

    write_mcu_i2c_tx_data(mcu_sel, {slv_dev_addr, 1'b1});

    //====================================================
    // MODIFY-3: Single-byte read
    //====================================================

    if (byte_count == 1) begin

        `uvm_info(get_type_name(),
            "Single-byte read: prepare pre-NACK",
            UVM_LOW)

        write_mcu_i2c_config_reg(mcu_sel, 8'hCE);

    end

    //====================================================
    // MODIFY-4: Burst read
    //====================================================

    else begin

        `uvm_info(get_type_name(),
            $sformatf("Burst read: enable ACK, count=%0d",
                      byte_count), UVM_LOW)

        write_mcu_i2c_config_reg(mcu_sel, 8'h4E);

        // MODIFY-5: Two-byte read.
        if (byte_count == 2) begin

            `uvm_info(get_type_name(),
                "Waiting for read device address ACK",
                UVM_LOW)

            deadline = $time + 1ms;

            do begin

                mcu_reg_rd(m_host_top_cfg.mcu_reg_page_addr_1,
                           8'h13, int_flag);

                if ($time >= deadline &&
                    int_flag[2] !== 1'b1) begin

                    `uvm_fatal("MCU_I2C_MASTER",
                        $sformatf("Read address ACK timeout, int_flag=%02h",
                                  int_flag))
                    return;
                end

            end while (int_flag[2] !== 1'b1);

            `uvm_info(get_type_name(),
                "Two-byte read: prepare pre-NACK",
                UVM_LOW)

            write_mcu_i2c_config_reg(mcu_sel, 8'hCE);

        end
    end

    //====================================================
    // RX data
    //====================================================

    foreach (data[i]) begin

        `uvm_info(get_type_name(),
            $sformatf("Polling RX Q2 full for data[%0d], mcu_sel=%0d",
                      i, mcu_sel), UVM_LOW)

        // MODIFY-6: Fast polling without extra 10us delay.
        deadline = $time + 1ms;

        do begin

            mcu_reg_rd(m_host_top_cfg.mcu_reg_page_addr_1,
                       8'h11, status);

            if ($time >= deadline &&
                status[3] !== 1'b1) begin

                `uvm_fatal("MCU_I2C_MASTER",
                    $sformatf("RX timeout: index=%0d, count=%0d, status=0x%02h",
                              i, byte_count, status))
                return;
            end

        end while (status[3] !== 1'b1);

        `uvm_info(get_type_name(),
            $sformatf("Reading RX data[%0d], expected=0x%02h, mcu_sel=%0d",
                      i, data[i], mcu_sel), UVM_LOW)

        read_mcu_i2c_rx_data_compare(mcu_sel, data[i]);

        // MODIFY-7: Arm pre-NACK after byte N-2.
        if (byte_count >= 3 && i == byte_count - 3) begin

            `uvm_info(get_type_name(),
                $sformatf("Prepare pre-NACK after data[%0d], final index=%0d",
                          i, byte_count-1), UVM_LOW)

            write_mcu_i2c_config_reg(mcu_sel, 8'hCE);

        end

    end

    //====================================================
    // MODIFY-8: STOP and completion
    //====================================================

    `uvm_info(get_type_name(),
        $sformatf("Request STOP after reading %0d bytes",
                  byte_count), UVM_LOW)

    write_mcu_i2c_config_reg(mcu_sel, 8'h2E);

    `uvm_info(get_type_name(),
        "Polling master mode clear after STOP",
        UVM_LOW)

    polling_mcu_i2c_config_reg(mcu_sel, 1, 1'b0);

    `uvm_info(get_type_name(),
        "Polling I2C idle status",
        UVM_LOW)

    polling_mcu_i2c_status_reg(mcu_sel, 0, 1'b1);

    // MODIFY-9: Check unexpected remaining RX data.
    mcu_reg_rd(m_host_top_cfg.mcu_reg_page_addr_1,
               8'h11, status);

    if (status[1:0] !== 2'b01) begin

        `uvm_fatal("MCU_I2C_MASTER",
            $sformatf("I2C not idle after STOP, status=0x%02h",
                      status))
        return;

    end

    if (status[3:2] !== 2'b00) begin

        `uvm_error("MCU_I2C_MASTER",
            $sformatf("Unexpected RX data after reading %0d bytes, status=0x%02h",
                      byte_count, status))

    end

    trigger_cov_host_and_mcu();

    `uvm_info(get_type_name(),
        $sformatf("mcu_i2c_master_read END: mcu_sel=%0d, count=%0d",
                  mcu_sel, byte_count), UVM_LOW)

endtask