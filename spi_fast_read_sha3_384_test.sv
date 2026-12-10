// Replace the existing test class definition with this file.
// The two same-named virtual tasks are implemented in this test class.
class mcu_i2c0_mst_rw_test extends host_mcu_i2c_base_test;
    `uvm_component_utils(mcu_i2c0_mst_rw_test)

    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
    endfunction

    virtual function void connect_phase(uvm_phase phase);
        super.connect_phase(phase);
    endfunction

    virtual task run_phase(uvm_phase phase);
        logic [7:0] write_data[$];
        logic [7:0] read_data[$];
        logic [31:0] burst_addr;
        logic [7:0] prenack_cfg;
        int burst_len;
        int speed_option;

        super.run_phase(phase);
        phase.raise_objection(this);
        mcu_test_preset();

        slv_dev_addr = m_host_top_cfg.eeprom_i2c_slv_dev_addr;
        mcu_sel = 0;
        mcu_i2c_test_preset(mcu_sel, "MASTER");

        // MODIFY: Enable I2C0 master pre-NACK; preserve DMA controls and write zero to clear-command bits.
        mcu_reg_rd(m_host_top_cfg.mcu_reg_page_addr_1, 8'h1B, prenack_cfg);
        prenack_cfg = (prenack_cfg & 8'h70) | 8'h80;
        `uvm_info(get_type_name(), $sformatf("Enable I2C0 master pre-NACK: offset=0x1B, write=0x%02h", prenack_cfg), UVM_LOW)
        mcu_reg_wr(m_host_top_cfg.mcu_reg_page_addr_1, 8'h1B, prenack_cfg);
        mcu_reg_rd(m_host_top_cfg.mcu_reg_page_addr_1, 8'h1B, prenack_cfg);
        `uvm_info(get_type_name(), $sformatf("I2C0 pre-NACK enable readback: offset=0x1B, data=0x%02h, enable=%0b", prenack_cfg, prenack_cfg[7]), UVM_LOW)
        if (prenack_cfg[7] !== 1'b1)
            `uvm_fatal("MCU_I2C_PRENACK", "I2C0 master pre-NACK enable did not read back as 1")

        if ($test$plusargs("scl_spd=")) begin
            if (!$value$plusargs("scl_spd=%d", speed_option) || speed_option < 0 || speed_option > 5)
                `uvm_fatal("MCU_I2C_OPTION", "Use +scl_spd=<0~5>")
        end else begin
            speed_option = $urandom_range(5, 0);
        end
        scl_spd = speed_option;

        if ($test$plusargs("byte_count=")) begin
            if (!$value$plusargs("byte_count=%d", burst_len) || burst_len < 1 || burst_len > 16)
                `uvm_fatal("MCU_I2C_OPTION", "Use +byte_count=<1~16>")
        end else begin
            burst_len = $urandom_range(16, 1);
        end
        burst_addr = {16'h0000, i2c_eeprom_mem.addr[0][15:0]};

        repeat (burst_len)
            write_data.push_back($urandom_range(255, 0));
        read_data = write_data;

        `uvm_info(get_type_name(), $sformatf("MCU I2C burst: mcu_sel=%0d, dev=0x%02h, addr=0x%04h, len=%0d, scl_spd=%0d, data=%p", mcu_sel, slv_dev_addr, burst_addr[15:0], burst_len, scl_spd, write_data), UVM_LOW)

        mcu_i2c_master_write_and_compare(mcu_sel, slv_dev_addr, burst_addr, 1'b0, write_data, scl_spd);
        `uvm_info(get_type_name(), $sformatf("MCU I2C master write done !!!, mcu_sel=%0d", mcu_sel), UVM_LOW)

        #($urandom_range(300, 100) * 1us);

        mcu_i2c_master_read_and_compare(mcu_sel, slv_dev_addr, burst_addr, 1'b0, read_data, scl_spd);
        `uvm_info(get_type_name(), $sformatf("MCU I2C master read done !!!, mcu_sel=%0d", mcu_sel), UVM_LOW)
        phase.drop_objection(this);
    endtask

    virtual task mcu_i2c_master_write_and_compare(bit [2:0] mcu_sel, logic [6:0] slv_dev_addr, logic [31:0] addr, logic i2c_32bit_addr, logic [7:0] data[], bit [2:0] scl_spd);
        if (data.size() < 1 || data.size() > 16) begin
            `uvm_fatal("MCU_I2C_MASTER", $sformatf("Invalid write length=%0d, expected 1~16", data.size()))
            return;
        end
        if (i2c_32bit_addr !== 1'b0) begin
            `uvm_fatal("MCU_I2C_MASTER", "Use 16-bit internal address mode")
            return;
        end

        `uvm_info(get_type_name(), $sformatf("MCU_I2C master WRITE START: mcu_sel=%0d, slv_dev_addr=0x%02h, addr=0x%08h, data[]=%p, i2c_32bit_addr=%0b, data_count=%0d", mcu_sel, slv_dev_addr, addr, data, i2c_32bit_addr, data.size()), UVM_LOW)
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

        `uvm_info(get_type_name(), $sformatf("Writing data items from data[] queue (%p) for mcu_sel=%0d START...", data, mcu_sel), UVM_LOW)
        foreach (data[i]) begin
            `uvm_info(get_type_name(), $sformatf("Polling 1st TX FIFO null status before data[%0d] for mcu_sel=%0d", i, mcu_sel), UVM_LOW)
            polling_mcu_i2c_status_reg(mcu_sel, 5, 1'b1);
            `uvm_info(get_type_name(), $sformatf("Writing TX data[%0d] = 0x%02h for mcu_sel=%0d START...", i, data[i], mcu_sel), UVM_LOW)
            write_mcu_i2c_tx_data(mcu_sel, data[i]);
            #1us;
        end

        `uvm_info(get_type_name(), $sformatf("Polling 1st TX FIFO null status before STOP for mcu_sel=%0d", mcu_sel), UVM_LOW)
        polling_mcu_i2c_status_reg(mcu_sel, 5, 1'b1);
        `uvm_info(get_type_name(), $sformatf("Polling 2nd TX FIFO null status before STOP for mcu_sel=%0d", mcu_sel), UVM_LOW)
        polling_mcu_i2c_status_reg(mcu_sel, 4, 1'b1);

        `uvm_info(get_type_name(), $sformatf("Setting config reg (conf[1]: master mode, conf[5]: STOP bit) for mcu_sel=%0d", mcu_sel), UVM_LOW)
        write_mcu_i2c_config_reg(mcu_sel, 8'h2E);
        #1us;
        `uvm_info(get_type_name(), $sformatf("Polling for STOP (conf[5]) finish for mcu_sel=%0d", mcu_sel), UVM_LOW)
        polling_mcu_i2c_config_reg(mcu_sel, 5, 1'b0);
        `uvm_info(get_type_name(), $sformatf("Polling I2C idle status for mcu_sel=%0d", mcu_sel), UVM_LOW)
        polling_mcu_i2c_status_reg(mcu_sel, 0, 1'b1);
        trigger_cov_host_and_mcu();
        `uvm_info(get_type_name(), $sformatf("mcu_i2c_master_write END: mcu_sel=%0d", mcu_sel), UVM_LOW)
    endtask

    virtual task mcu_i2c_master_read_and_compare(bit [2:0] mcu_sel, logic [6:0] slv_dev_addr, logic [31:0] addr, logic i2c_32bit_addr, logic [7:0] data[], bit [2:0] scl_spd);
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
        if (data.size() == 1) begin
            `uvm_info(get_type_name(), $sformatf("Setting config reg (master, repeat start, ACK, pre-NACK) for single-byte read for mcu_sel=%0d", mcu_sel), UVM_LOW)
            write_mcu_i2c_config_reg(mcu_sel, 8'hDE);
        end else begin
            `uvm_info(get_type_name(), $sformatf("Setting config reg (conf[1]: master, conf[4]: repeat start, conf[6]: ACK) for mcu_sel=%0d", mcu_sel), UVM_LOW)
            write_mcu_i2c_config_reg(mcu_sel, 8'h5E);
        end
        #1us;

        `uvm_info(get_type_name(), $sformatf("Reading data items from RX data for mcu_sel=%0d START...", mcu_sel), UVM_LOW)
        foreach (data[i]) begin
            `uvm_info(get_type_name(), $sformatf("Polling RX FIFO full status (2nd RX FIFO is full), data[%0d] for mcu_sel=%0d", i, mcu_sel), UVM_LOW)
            polling_mcu_i2c_status_reg(mcu_sel, 3, 1'b1);

            // MODIFY: Keep pre-NACK armed until the ninth clock while requesting STOP.
            if (data.size() == 1) begin
                `uvm_info(get_type_name(), $sformatf("Setting STOP with ACK/pre-NACK preserved (config=0xEE) before reading single-byte RXDATA for mcu_sel=%0d", mcu_sel), UVM_LOW)
                write_mcu_i2c_config_reg(mcu_sel, 8'hEE);
            end

            // Arm the final NACK before popping the penultimate byte from Q2.
            if (data.size() > 1 && i == data.size() - 2) begin
                `uvm_info(get_type_name(), $sformatf("Setting config reg (master, ACK, pre-NACK) before popping penultimate data[%0d], final data[%0d] for mcu_sel=%0d", i, i + 1, mcu_sel), UVM_LOW)
                write_mcu_i2c_config_reg(mcu_sel, 8'hCE);
            end

            `uvm_info(get_type_name(), $sformatf("Reading RX data[%0d] and comparing to golden data=0x%02h for mcu_sel=%0d", i, data[i], mcu_sel), UVM_LOW)
            read_mcu_i2c_rx_data_compare(mcu_sel, data[i]);
            #1us;
        end

        // MODIFY: The single-byte STOP was requested with pre-NACK preserved above.
        if (data.size() > 1) begin
            `uvm_info(get_type_name(), $sformatf("Setting config reg (conf[1]: master mode, conf[5]: STOP bit) for mcu_sel=%0d", mcu_sel), UVM_LOW)
            write_mcu_i2c_config_reg(mcu_sel, 8'h2E);
        end
        #1us;
        `uvm_info(get_type_name(), $sformatf("Polling for STOP (conf[5]) finish for mcu_sel=%0d", mcu_sel), UVM_LOW)
        polling_mcu_i2c_config_reg(mcu_sel, 5, 1'b0);
        `uvm_info(get_type_name(), $sformatf("Polling I2C idle status for mcu_sel=%0d", mcu_sel), UVM_LOW)
        polling_mcu_i2c_status_reg(mcu_sel, 0, 1'b1);
        trigger_cov_host_and_mcu();
        `uvm_info(get_type_name(), $sformatf("mcu_i2c_master_read END: mcu_sel=%0d", mcu_sel), UVM_LOW)
    endtask

endclass
