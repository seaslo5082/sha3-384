    task run_phase(uvm_phase phase);
        localparam logic [31:0] BOOT_ADDR = 32'h1000_0762;
        localparam logic [7:0]  KEEP_MASK = 8'h43;
        logic [7:0] saved, pre_rst, post_rst;

        super.run_phase(phase);
        phase.raise_objection(this, "Starting mcu_rw_ctrl_status_and_soft_rst_test");

        mcu_test_preset();
        #100ns;

        no_wr_addr.delete();
        no_wr_addr.push_back({m_host_top_cfg.mcu_ctrl_status_page_addr, 8'h05});
        no_wr_addr.push_back({m_host_top_cfg.mcu_ctrl_status_page_addr, 8'h06});
        no_wr_addr.push_back({m_host_top_cfg.mcu_ctrl_status_page_addr, 8'h07});
        no_wr_addr.push_back({m_host_top_cfg.mcu_ctrl_status_page_addr, 8'h6E}); // Soft reset register
        no_wr_addr.push_back({m_host_top_cfg.mcu_ctrl_status_page_addr, 8'h65});
        no_wr_addr.push_back({m_host_top_cfg.mcu_ctrl_status_page_addr, 8'h66});
        no_wr_addr.push_back({m_host_top_cfg.mcu_ctrl_status_page_addr, 8'h67});

        mcu_read_after_write_data_random_addr({m_host_top_cfg.mcu_ctrl_status_page_addr, 8'h70},
                                             {m_host_top_cfg.mcu_ctrl_status_page_addr, 8'hFB},
                                             8'hFB - 8'h70 + 1);

        // ALISHAN_TCON-31: set FW_LOAD_DIS, USE_ALT_FW and DO_NOT_LOAD.
        mcu_reg_rd_host(BOOT_ADDR[31:8], BOOT_ADDR[7:0], saved);
        if ($isunknown(saved))
            `uvm_fatal("BOOT_ROM_STATUS", "Unknown initial value at 0x10000762")

        mcu_reg_wr(BOOT_ADDR[31:8], BOOT_ADDR[7:0], saved | KEEP_MASK);
        mcu_reg_rd_host(BOOT_ADDR[31:8], BOOT_ADDR[7:0], pre_rst);
        if ((pre_rst & KEEP_MASK) !== KEEP_MASK)
            `uvm_error("BOOT_ROM_STATUS", $sformatf("Preload failed: mask=43 data=%02h", pre_rst))

        data_no_change_after_soft_rst_check({m_host_top_cfg.mcu_ctrl_status_page_addr, 8'h04},
                                           {m_host_top_cfg.mcu_ctrl_status_page_addr, 8'h27},
                                           $urandom_range(2, 5), no_wr_addr);

        // Read before restoring the register. Reuse the reset above.
        mcu_reg_rd_host(BOOT_ADDR[31:8], BOOT_ADDR[7:0], post_rst);
        if ((post_rst & KEEP_MASK) !== KEEP_MASK)
            `uvm_error("BOOT_ROM_STATUS", $sformatf("Soft reset: mask=43 pre=%02h post=%02h", pre_rst, post_rst))
        else if ((pre_rst & KEEP_MASK) === KEEP_MASK)
            `uvm_info("BOOT_ROM_STATUS", $sformatf("Retention PASS: mask=43 pre=%02h post=%02h", pre_rst, post_rst), UVM_LOW)

        mcu_reg_wr(BOOT_ADDR[31:8], BOOT_ADDR[7:0],
                   (post_rst & ~KEEP_MASK) | (saved & KEEP_MASK));

        mcu_read_data_compare_to_fixed_data({m_host_top_cfg.mcu_ctrl_status_page_addr, 8'h70}, 8'hFB - 8'h70 + 1, 0);

        check_i2c_non_reset_fw();

        phase.drop_objection(this, "Finished mcu_rw_ctrl_status_and_soft_rst_test");
    endtask : run_phase


localparam logic [31:0] BOOT_ADDR = 32'h1000_0762;
localparam logic [7:0]  KEEP_MASK = 8'h43;

logic [7:0] saved, pre_rst, post_rst;


// ALISHAN_TCON-31
mcu_reg_rd_host(BOOT_ADDR[31:8],
                BOOT_ADDR[7:0], saved);

if ($isunknown(saved))
    `uvm_fatal("BOOT_ROM_STATUS",
        "Unknown initial value at 0x10000762")

mcu_reg_wr(BOOT_ADDR[31:8],
           BOOT_ADDR[7:0], saved | KEEP_MASK);

mcu_reg_rd_host(BOOT_ADDR[31:8],
                BOOT_ADDR[7:0], pre_rst);

if ((pre_rst & KEEP_MASK) !== KEEP_MASK)
    `uvm_error("BOOT_ROM_STATUS",
        $sformatf("Preload failed: mask=43 data=%02h",
                  pre_rst))

// Original soft reset check
data_no_change_after_soft_rst_check(
    {m_host_top_cfg.mcu_ctrl_status_page_addr, 8'h04},
    {m_host_top_cfg.mcu_ctrl_status_page_addr, 8'h27},
    $urandom_range(2, 5),
    no_wr_addr
);

// ALISHAN_TCON-31 : Check after soft reset
mcu_reg_rd_host(BOOT_ADDR[31:8],
                BOOT_ADDR[7:0], post_rst);

if ((post_rst & KEEP_MASK) !== KEEP_MASK)
    `uvm_error("BOOT_ROM_STATUS",
        $sformatf("Soft reset: mask=43 pre=%02h post=%02h",
                  pre_rst, post_rst))
else if ((pre_rst & KEEP_MASK) === KEEP_MASK)
    `uvm_info("BOOT_ROM_STATUS",
        $sformatf("Retention PASS: mask=43 pre=%02h post=%02h",
                  pre_rst, post_rst), UVM_LOW)

// Restore original sticky bits
mcu_reg_wr(BOOT_ADDR[31:8],
           BOOT_ADDR[7:0],
           (post_rst & ~KEEP_MASK) | (saved & KEEP_MASK));

