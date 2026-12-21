lbit check_touch;
int touch_check_us;

check_touch = $value$plusargs("I2C_OVER_SPI_TOUCH_CHECK_US=%d", touch_check_us);

if (check_touch) begin
    if ($isunknown(touch_check_us) || touch_check_us <= 0)
        `uvm_fatal("I2C_SPI_TOUCH", "I2C_OVER_SPI_TOUCH_CHECK_US must be positive")

    mcu_test_preset();
    m_host_top_cfg.use_i2c_over_spi_tmcu = 1'b1;
end else begin
    mcu_test_preset(0, 0, 1);
end

if (check_touch) begin
    bit window_done = 0;
    bit touch_failed = 0;

    fork
        begin
            wait (window_done || (BDAccIf.ic2_over_spi_en_touch !== 1'b0));
            if (BDAccIf.ic2_over_spi_en_touch !== 1'b0) begin
                touch_failed = 1;
                `uvm_error("I2C_SPI_TOUCH",
                           $sformatf("addr=0x%08h ic2_over_spi_en_touch=%b at %0t, expected 0",
                                     addr, BDAccIf.ic2_over_spi_en_touch, $time))
            end
        end
        begin
            #0; // Arm the monitor before issuing the write.
            i2c_over_spi_adr_write(addr, reg_set.data, reg_set.data_word,
                                  m_host_top_cfg.use_i2c_over_spi_tmcu);
            #(touch_check_us * 1us);
            window_done = 1;
        end
    join

    if (!touch_failed)
        `uvm_info("I2C_SPI_TOUCH", "PASS: ic2_over_spi_en_touch stayed low", UVM_LOW)

    phase.drop_objection(this);
    return;
end

wire ic2_over_spi_en_touch;
assign ic2_over_spi_en_touch =
    $root.system.i_NT71801.ip1_grp_tcon.i1_apr_top.i00_host_top.u_host_if.u_ddc_ii_slv.u_ddctop0.ic2_over_spi_en_touch;



string mbist_protect_arg;
bit    check_jira_mbist;
bit    mbist_protect_en;

check_jira_mbist = $value$plusargs("MBIST_PROTECT_EN=%s", mbist_protect_arg);
if (check_jira_mbist) begin
    case (mbist_protect_arg)
        "0": mbist_protect_en = 1'b0;
        "1": mbist_protect_en = 1'b1;
        default: `uvm_fatal("MBIST_JIRA", "Use +MBIST_PROTECT_EN=0 or 1")
    endcase

    if (mbist_protect_en)
        force_mcu_protect_en(1'b1);
end


if (check_jira_mbist) begin
    mcu_masked_data_check(m_host_top_cfg.access_blocking_page_addr_1,
                          8'h00, mbist_protect_en ? 8'h08 : 8'h00, 8'h08);

    if ({BDAccIf.TEST_EN, BDAccIf.DEBUG_EN,
         BDAccIf.CONTROLS__MCU_DEBUG_EN_STRAP,
         BDAccIf.CONTROLS__DBGR,
         BDAccIf.CONTROLS__ALLOW_TEST_ENTRY} !== 5'b0)
        `uvm_fatal("MBIST_JIRA", "Unexpected pin, strap or register state before ALLOW_TEST_ENTRY write")

    if ({BDAccIf.CONTROLS__EFF_MCU_DEBUG_EN_INT,
         BDAccIf.CONTROLS__EFF_MCU_DEBUG_EN,
         `UVM_SYSTEM.i_NT71801.i01_grp_tcon.i1_apr_top.i00_tst_mode.test_mode}
        !== {3{!mbist_protect_en}})
        `uvm_fatal("MBIST_JIRA", $sformatf(
            "Before ALLOW_TEST_ENTRY write, expected both debug enables and test_mode=%0b",
            !mbist_protect_en))
end

if (check_jira_mbist && mbist_protect_en) begin
    if ({BDAccIf.CONTROLS__EFF_MCU_DEBUG_EN_INT,
         BDAccIf.CONTROLS__EFF_MCU_DEBUG_EN,
         `UVM_SYSTEM.i_NT71801.i01_grp_tcon.i1_apr_top.i00_tst_mode.test_mode}
        !== 3'b001)
        `uvm_fatal("MBIST_JIRA", "Expected test_mode=1 with both debug enables=0")

    release_mcu_protect_en();
end

