// Replace run_i2c_rw_test inside host_arbiter_base_test.
// amba_arbiter_test: run_i2c_rw_test(.include_i2c16(1'b1));
// Caller presets I2C32 before fork. Dual-mode runs finish in I2C16.
// Non-TCON branches are copied from arbiter_tasks_update.svh; retain any newer local versions.
virtual task run_i2c_rw_test(
    input arb_i2c_target_e target = ARB_I2C_TCON,
    input bit stress_en = 0,
    input int unsigned repeat_count = 100,
    input bit include_i2c16 = 0
);
    logic [31:0] addr_q[$];
    logic [31:0] addr;
    logic [6:0] dev_addr;
    logic [31:0] selected[$];
    int unsigned loops;
    loops = arb_iterations(stress_en, repeat_count);

    if (target == ARB_I2C_TCON) begin
        if (include_i2c16 && m_host_top_cfg.i2c_32bit_addr_mode !== 1'b1)
            `uvm_fatal("ARB_I2C", "Initialize I2C32 before starting both modes")
        for (int i = 'h00; i <= 'h17; i++)
            addr_q.push_back({24'h10001C, 8'(i)});
        for (int i = 'h6C; i <= 'hFB; i++)
            addr_q.push_back({24'h10001C, 8'(i)});
        if (!amba_to_reg_set.randomize())
            `uvm_fatal("ARB_I2C", "amba_to_reg_set randomize failed")

        for (int unsigned iter = 0; iter < loops; iter++) begin
            addr_q.shuffle();
            for (int i = 0; i < 5; i++) selected.push_back(addr_q[i]);
        end

        // Finish all I2C32 traffic before switching once to I2C16.
        dev_addr = slv_dev_addr;
        for (int pass_idx = 0; pass_idx < (include_i2c16 ? 2 : 1); pass_idx++) begin
            if (pass_idx == 1) begin
                m_host_top_cfg.i2c_32bit_addr_mode = 1'b0;
                set_i2c_16bit_in_32bit_addr();
                dev_addr = m_host_top_cfg.hw_i2c_slv_dev_addr_0;
            end
            for (int unsigned iter = 0; iter < loops; iter++) begin
                if (include_i2c16 && pass_idx == 0) rand_i2c_ffm_dev_addr(dev_addr);
                `uvm_info("ARB_I2C", $sformatf("I2C%0d iter=%0d/%0d dev=%02h addr=%p", m_host_top_cfg.i2c_32bit_addr_mode ? 32 : 16, iter+1, loops, dev_addr, selected[iter*5:iter*5+4]), UVM_LOW)
                for (int i = 0; i < 5; i++) begin
                    m_i2c_seq.i2c_byte_write(dev_addr, selected[iter*5+i], 8'($urandom));
                    #($urandom_range(15, 5) * 1us);
                end
                for (int i = 0; i < 5; i++) begin
                    m_i2c_seq.i2c_byte_read(dev_addr, selected[iter*5+i]); // I2C SCB
                    #($urandom_range(15, 5) * 1us);
                end
            end
        end
        `uvm_info("ARB_I2C", "TCON I2C traffic completed", UVM_LOW)
        return;
    end

    for (int unsigned iter = 0; iter < loops; iter++) begin
        case (target)
            ARB_I2C_DLM, ARB_I2C_ILM, ARB_I2C_DLM_ILM: begin
                if (target inside {ARB_I2C_DLM, ARB_I2C_DLM_ILM}) begin
                    if (!mcu_dmem.randomize())
                        `uvm_fatal("ARB_I2C", "mcu_dmem randomize failed")
                    i2c_random_data_rw_amba(slv_dev_addr, mcu_dmem.addr);
                end
                if (target inside {ARB_I2C_ILM, ARB_I2C_DLM_ILM}) begin
                    if (!mcu_imem.randomize())
                        `uvm_fatal("ARB_I2C", "mcu_imem randomize failed")
                    i2c_random_data_rw_amba(slv_dev_addr, mcu_imem.addr);
                end
            end
            ARB_I2C_N9: begin
                for (int i = 0; i <= 64; i++) begin
                    addr = m_host_top_cfg.andes_reg_addr_st + i;
                    i2c_random_data_rw_amba(slv_dev_addr, addr);
                end
            end
            default: `uvm_fatal("ARB_I2C", "Invalid I2C target")
        endcase
        `uvm_info("ARB_I2C", $sformatf(
            "%s iteration %0d/%0d completed",
            target.name(), iter + 1, loops), UVM_LOW)
    end
endtask
