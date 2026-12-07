class mcu_rw_ctrl_status_and_soft_rst_test extends host_i2c_base_test;
    `uvm_component_utils(mcu_rw_ctrl_status_and_soft_rst_test)

    logic [31:0] no_wr_addr[$];

    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        `uvm_info(get_type_name(), "mcu_rw_ctrl_status_and_soft_rst_test build_phase START", UVM_LOW)
    endfunction

    task run_phase(uvm_phase phase);
        super.run_phase(phase);
        phase.raise_objection(this, "Starting mcu_rw_ctrl_status_and_soft_rst_test");

        mcu_test_preset();
        #100ns;

        no_wr_addr.delete();
        no_wr_addr.push_back({m_host_top_cfg.mcu_ctrl_status_page_addr, 8'h6E}); // Soft reset register
        no_wr_addr.push_back({m_host_top_cfg.mcu_ctrl_status_page_addr, 8'h65});
        no_wr_addr.push_back({m_host_top_cfg.mcu_ctrl_status_page_addr, 8'h66});
        no_wr_addr.push_back({m_host_top_cfg.mcu_ctrl_status_page_addr, 8'h67});

        mcu_read_after_write_data_random_addr({m_host_top_cfg.mcu_ctrl_status_page_addr, 8'h70},
                                             {m_host_top_cfg.mcu_ctrl_status_page_addr, 8'hFB},
                                             8'hFB - 8'h70 + 1);

        data_no_change_after_soft_rst_check({m_host_top_cfg.mcu_ctrl_status_page_addr, 8'h04},
                                           {m_host_top_cfg.mcu_ctrl_status_page_addr, 8'h27},
                                           $urandom_range(2, 5), no_wr_addr);

        mcu_read_data_compare_to_fixed_data({m_host_top_cfg.mcu_ctrl_status_page_addr, 8'h70}, 8'hFB - 8'h70 + 1, 0);

        check_i2c_non_reset_fw();

        phase.drop_objection(this, "Finished mcu_rw_ctrl_status_and_soft_rst_test");
    endtask : run_phase

    local task check_i2c_non_reset_fw();
        logic [6:0] dev_addr;
        logic [31:0] addr;
        logic [7:0] addr_offset, rdata, wdata, last_allowed;
        logic [7:0] fw_data[16];
        bit saved_addr_mode;

        saved_addr_mode = m_host_top_cfg.i2c_32bit_addr_mode;
        m_host_top_cfg.i2c_32bit_addr_mode = 1'b1;
        i2c_test_preset();
        rand_i2c_ffm_dev_addr(dev_addr);
        force_eff_mcu_debug_en(1'b0);
        set_mcu_scb_compare(0);
        set_i2c_scb_compare(0);

        foreach (fw_data[i]) begin
            addr_offset = 8'h18 + 8'(i);
            fw_data[i] = 8'hA0 + 8'(i);
            mcu_byte_wr(m_host_top_cfg.mcu_ctrl_status_page_addr, addr_offset, fw_data[i]);
        end
        check_non_reset_fw_data(fw_data, "MCU preload");

        for (int addr_bits = 32; addr_bits >= 16; addr_bits -= 16) begin
            if (addr_bits == 16) begin
                dev_addr = m_host_top_cfg.hw_i2c_slv_dev_addr_0;
                m_host_top_cfg.i2c_32bit_addr_mode = 1'b0;
                set_i2c_16bit_in_32bit_addr();
            end

            `uvm_info(get_type_name(), $sformatf("NON_RESET_FW I2C %0d-bit address mode, dev=0x%02h", addr_bits, dev_addr), UVM_LOW)

            // Replay writes immediately below the protected range.
            for (int offset = 'h15; offset <= 'h17; offset++) begin
                addr_offset = 8'(offset);
                addr = {m_host_top_cfg.mcu_ctrl_status_page_addr, addr_offset};
                wdata = (addr_bits == 32 ? 8'h74 : 8'h54) + 8'(offset - 'h15);
                mcu_byte_wr(addr[31:8], addr[7:0], ~wdata);
                i2c_byte_wr(dev_addr, addr, wdata);
                #20us;
                mcu_byte_rd(addr[31:8], addr[7:0], rdata);
                if (rdata !== wdata)
                    `uvm_error(get_type_name(), $sformatf("Allowed write %0d-bit addr=0x%08h exp=0x%02h got=0x%02h", addr_bits, addr, wdata, rdata))
                last_allowed = wdata;
            end
            check_non_reset_fw_data(fw_data, $sformatf("%0d-bit adjacent writes", addr_bits));

            // Keep the allowed read directly ahead of the denied reads.
            addr = {m_host_top_cfg.mcu_ctrl_status_page_addr, 8'h17};
            rdata = 'x;
            i2c_byte_rd(dev_addr, addr, rdata);
            if (rdata !== last_allowed)
                `uvm_error(get_type_name(), $sformatf("Allowed read %0d-bit addr=0x%08h exp=0x%02h got=0x%02h", addr_bits, addr, last_allowed, rdata))

            foreach (fw_data[i]) begin
                addr_offset = 8'h18 + 8'(i);
                addr = {m_host_top_cfg.mcu_ctrl_status_page_addr, addr_offset};
                rdata = 'x;
                i2c_byte_rd(dev_addr, addr, rdata);
                if (rdata !== 8'h00)
                    `uvm_error(get_type_name(), $sformatf("Denied read %0d-bit addr=0x%08h exp=0x00 got=0x%02h", addr_bits, addr, rdata))
            end

            addr = {m_host_top_cfg.mcu_ctrl_status_page_addr, 8'h17};
            rdata = 'x;
            i2c_byte_rd(dev_addr, addr, rdata);
            if (rdata !== last_allowed)
                `uvm_error(get_type_name(), $sformatf("Read after deny %0d-bit addr=0x%08h exp=0x%02h got=0x%02h", addr_bits, addr, last_allowed, rdata))

            foreach (fw_data[i]) begin
                addr_offset = 8'h18 + 8'(i);
                addr = {m_host_top_cfg.mcu_ctrl_status_page_addr, addr_offset};
                i2c_byte_wr(dev_addr, addr, ~fw_data[i]);
                #20us;
            end
            check_non_reset_fw_data(fw_data, $sformatf("%0d-bit denied writes", addr_bits));
        end

        release_eff_mcu_debug_en();
        m_host_top_cfg.i2c_32bit_addr_mode = saved_addr_mode;
        set_i2c_scb_compare(1);
        set_mcu_scb_compare(1);

        perform_soft_reset();
        check_non_reset_fw_data(fw_data, "after soft reset");
    endtask : check_i2c_non_reset_fw

    local task check_non_reset_fw_data(input logic [7:0] expected[16], input string stage);
        logic [7:0] addr_offset, rdata;

        foreach (expected[i]) begin
            addr_offset = 8'h18 + 8'(i);
            rdata = 'x;
            mcu_byte_rd(m_host_top_cfg.mcu_ctrl_status_page_addr, addr_offset, rdata);
            if (rdata !== expected[i])
                `uvm_error(get_type_name(), $sformatf("%s NON_RESET_FW addr=0x%08h exp=0x%02h got=0x%02h", stage, {m_host_top_cfg.mcu_ctrl_status_page_addr, addr_offset}, expected[i], rdata))
        end
    endtask : check_non_reset_fw_data
endclass : mcu_rw_ctrl_status_and_soft_rst_test
