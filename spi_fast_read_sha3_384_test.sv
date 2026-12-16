virtual task mcu_i2c_master_read_and_compare(
    bit   [2:0]  mcu_sel,
    logic [6:0]  slv_dev_addr,
    logic [31:0] addr,
    logic        i2c_32bit_addr,
    logic [7:0]  data[],
    bit   [2:0]  scl_spd
);
    int byte_count;
    logic [23:0] reg_page;
    logic [7:0] status_offset, int_flag_offset;
    logic [7:0] status, int_flag;
    bit read_phase_seen;
    time deadline;

    byte_count = data.size();
    read_phase_seen = 0;

    if (byte_count < 1 || byte_count > 16) begin
        `uvm_fatal("MCU_I2C_MASTER",
            $sformatf("Invalid read length=%0d, expected 1~16", byte_count))
        return;
    end

    if (i2c_32bit_addr !== 1'b0) begin
        `uvm_fatal("MCU_I2C_MASTER", "Use 16-bit internal address mode")
        return;
    end

    case (mcu_sel)
        0: {reg_page, status_offset, int_flag_offset} =
               {m_host_top_cfg.mcu_reg_page_addr_1, 8'h11, 8'h13};
        1: {reg_page, status_offset, int_flag_offset} =
               {m_host_top_cfg.mcu_reg_page_addr_1, 8'h21, 8'h23};
        2: {reg_page, status_offset, int_flag_offset} =
               {m_host_top_cfg.mcu_reg_page_addr_2, 8'h0C, 8'h0E};
        3: {reg_page, status_offset, int_flag_offset} =
               {m_host_top_cfg.mcu_reg_page_addr_2, 8'h1C, 8'h1E};
        4: {reg_page, status_offset, int_flag_offset} =
               {m_host_top_cfg.mcu_reg_page_addr_2, 8'h2A, 8'h2C};
        default: begin
            `uvm_fatal("MCU_I2C_MASTER", $sformatf("Invalid mcu_sel=%0d", mcu_sel))
            return;
        end
    endcase

    `uvm_info(get_type_name(),
        $sformatf("MCU I2C master READ START mcu_sel=%0d dev=0x%02h addr=0x%04h count=%0d scl_spd=%0d status_addr=0x%08h int_flag_addr=0x%08h",
                  mcu_sel, slv_dev_addr, addr[15:0], byte_count, scl_spd,
                  {reg_page, status_offset}, {reg_page, int_flag_offset}), UVM_LOW)

    mcu_set_i2c_scl_spd(mcu_sel, scl_spd);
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
    polling_mcu_i2c_status_reg(mcu_sel, 5, 1'b1);
    polling_mcu_i2c_status_reg(mcu_sel, 4, 1'b1);

    `uvm_info(get_type_name(), "Request repeated START", UVM_LOW)
    write_mcu_i2c_config_reg(mcu_sel, 8'h1E);
    #1us;
    polling_mcu_i2c_status_reg(mcu_sel, 5, 1'b1);

    if (byte_count == 2)
        mcu_i2c_int_clear(mcu_sel, 8'h04);

    `uvm_info(get_type_name(),
        $sformatf("TX device address with read bit, SLA+R=0x%02h", {slv_dev_addr, 1'b1}),
        UVM_LOW)
    write_mcu_i2c_tx_data(mcu_sel, {slv_dev_addr, 1'b1});

    if (byte_count == 1) begin
        `uvm_info(get_type_name(), "Single-byte read, arm pre-NACK", UVM_LOW)
        write_mcu_i2c_config_reg(mcu_sel, 8'hCE);
    end else begin
        `uvm_info(get_type_name(), "Burst read, enable ACK", UVM_LOW)
        write_mcu_i2c_config_reg(mcu_sel, 8'h4E);

        if (byte_count == 2) begin
            deadline = $time + 1ms;
            do begin
                mcu_reg_rd(reg_page, int_flag_offset, int_flag);
                if (int_flag[2] !== 1'b1 && $time >= deadline) begin
                    mcu_reg_rd(reg_page, status_offset, status);
                    `uvm_fatal("MCU_I2C_MASTER",
                        $sformatf("SLA+R ACK timeout mcu_sel=%0d dev=0x%02h status=0x%02h int_flag=0x%02h",
                                  mcu_sel, slv_dev_addr, status, int_flag))
                    return;
                end
            end while (int_flag[2] !== 1'b1);

            `uvm_info(get_type_name(), "Two-byte read, arm pre-NACK", UVM_LOW)
            write_mcu_i2c_config_reg(mcu_sel, 8'hCE);
        end
    end

    foreach (data[i]) begin
        deadline = $time + 1ms;
        do begin
            mcu_reg_rd(reg_page, status_offset, status);

            // MODIFY: Observe READ phase using the existing RX polling read.
            if (!read_phase_seen && status[6] === 1'b1) begin
                read_phase_seen = 1;
                `uvm_info(get_type_name(),
                    $sformatf("READ phase observed mcu_sel=%0d status=0x%02h",
                              mcu_sel, status), UVM_LOW)
            end

            if (status[3] !== 1'b1 && $time >= deadline) begin
                mcu_reg_rd(reg_page, int_flag_offset, int_flag);
                `uvm_fatal("MCU_I2C_MASTER",
                    $sformatf("RX Q2 timeout mcu_sel=%0d index=%0d count=%0d status_addr=0x%08h status=0x%02h int_flag=0x%02h doread_seen=%0b",
                              mcu_sel, i, byte_count, {reg_page, status_offset},
                              status, int_flag, read_phase_seen))
                return;
            end
        end while (status[3] !== 1'b1);

        `uvm_info(get_type_name(),
            $sformatf("Read RX data[%0d], expected=0x%02h", i, data[i]), UVM_LOW)
        read_mcu_i2c_rx_data_compare(mcu_sel, data[i]);

        if (byte_count >= 3 && i == byte_count - 3) begin
            `uvm_info(get_type_name(),
                $sformatf("Arm pre-NACK after data[%0d]", i), UVM_LOW)
            write_mcu_i2c_config_reg(mcu_sel, 8'hCE);
        end
    end

    `uvm_info(get_type_name(), "Request STOP and wait for idle", UVM_LOW)
    write_mcu_i2c_config_reg(mcu_sel, 8'h2E);
    polling_mcu_i2c_config_reg(mcu_sel, 1, 1'b0);
    polling_mcu_i2c_status_reg(mcu_sel, 0, 1'b1);

    mcu_reg_rd(reg_page, status_offset, status);
    if (status[1:0] !== 2'b01) begin
        `uvm_fatal("MCU_I2C_MASTER",
            $sformatf("I2C not idle after STOP mcu_sel=%0d status=0x%02h",
                      mcu_sel, status))
        return;
    end

    if (status[3:2] !== 2'b00)
        `uvm_error("MCU_I2C_MASTER",
            $sformatf("Unexpected RX data after STOP mcu_sel=%0d count=%0d status=0x%02h",
                      mcu_sel, byte_count, status))

    trigger_cov_host_and_mcu();
    `uvm_info(get_type_name(),
        $sformatf("MCU I2C master READ END mcu_sel=%0d count=%0d", mcu_sel, byte_count),
        UVM_LOW)
endtask