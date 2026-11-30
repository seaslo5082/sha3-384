// ============================================================================
// spi_fast_read_sha3_384_test_runtime.sv
// Replace the original class source; do NOT compile both definitions.
// Runtime options: compile once, change simulator plusargs per run.
// Default: diagnostic replay of the previous all-zero 3+3+2 passing case.
// For Jira: preload flash at the selected address, +SHA3_USE_ISSUE_VECTOR.
// For custom data: preload flash, +SHA_EXPECT_DATA=1122334455667788.
// The existing force_flash_data helper is used only by default in replay mode;
// its implementation is not available here. No direct SHA data force is added.
// Expected data never comes from DLM or the SHA monitor.
// ============================================================================
+SHA_TC=3
+SHA_WR_NUM=-1
+SPI_READ_NUM=-1
+SPI_READ_MINUS_ONE=0
+SPI_RMW=0
+SPI_SPEED=5
+DLM_ALIGN=1
+SPI_PRESET_EACH=1
+SHA_WAIT_NS=1000

class spi_fast_read_sha3_384_test extends host_mcu_spi_base_test;
    `uvm_component_utils(spi_fast_read_sha3_384_test)

    localparam int SHA3_RATE_BYTES = 104;
    localparam int SHA3_DIGEST_BYTES = 48;
    localparam int TOTAL_BYTES = 8;
    localparam int POLL_MAX = 10000;
    localparam logic [2:0] LOAD_TARGET_DRAM = 3'b000;

    bit [23:0] flash_base;
    bit [31:0] dram_base;
    byte unsigned expected_data[];
    logic [7:0] downloaded[];
    logic [7:0] sha_accepted[$];
    bit [383:0] expected_digest;
    logic [383:0] actual_digest;
    int unsigned pass_cnt, fail_cnt, active_segment, sha_latch_count;
    int unsigned segment_bytes[0:2], segment_latches[0:2];
    int unsigned segment_len[0:2], flash_offset[0:2], dlm_offset[0:2];
    int unsigned segment_count;
    bit stop_sha_monitor;

    // MODIFY 1: Runtime configuration. -1 means automatic.
    int cfg_tc = 3;
    int cfg_wr_num = -1, cfg_read_num = -1;
    int cfg_wr_each[0:2] = '{-1,-1,-1};
    int cfg_read_each[0:2] = '{-1,-1,-1};
    int cfg_read_minus_one = 0;
    int cfg_rmw = 0, cfg_speed = 5, cfg_preset_each = 1;
    int cfg_align = 0, cfg_wait_ns = 1000;
    int cfg_spi_timeout_ns = 1000000, cfg_wait_early = 1;
    int cfg_force_flash = -1;
    bit cfg_jira, cfg_custom, cfg_baseline;
    bit cfg_has_flash_addr, cfg_has_dlm_addr;
    bit [23:0] cfg_flash_addr;
    bit [31:0] cfg_dlm_addr;
    bit [63:0] cfg_expected_word;

    function new(string name="spi_fast_read_sha3_384_test", uvm_component parent=null);
        super.new(name, parent);
    endfunction

    task automatic get_runtime_options();
        int foff, doff;
        void'($value$plusargs("SHA_TC=%d", cfg_tc));
        void'($value$plusargs("SHA_WR_NUM=%d", cfg_wr_num));
        void'($value$plusargs("SPI_READ_NUM=%d", cfg_read_num));
        for (int s=0; s<3; s++) begin
            void'($value$plusargs($sformatf("SHA_WR_NUM_%0d=%%d", s+1), cfg_wr_each[s]));
            void'($value$plusargs($sformatf("SPI_READ_NUM_%0d=%%d", s+1), cfg_read_each[s]));
        end
        void'($value$plusargs("SPI_READ_MINUS_ONE=%d", cfg_read_minus_one));
        void'($value$plusargs("SPI_RMW=%d", cfg_rmw));
        void'($value$plusargs("SPI_SPEED=%d", cfg_speed));
        void'($value$plusargs("SPI_PRESET_EACH=%d", cfg_preset_each));
        void'($value$plusargs("DLM_ALIGN=%d", cfg_align));
        void'($value$plusargs("SHA_WAIT_NS=%d", cfg_wait_ns));
        void'($value$plusargs("SPI_TIMEOUT_NS=%d", cfg_spi_timeout_ns));
        void'($value$plusargs("SPI_WAIT_EARLY=%d", cfg_wait_early));
        void'($value$plusargs("SHA_FORCE_FLASH=%d", cfg_force_flash));
        cfg_has_flash_addr = $value$plusargs("SHA_FLASH_ADDR=%h", cfg_flash_addr);
        cfg_has_dlm_addr = $value$plusargs("SHA_DLM_ADDR=%h", cfg_dlm_addr);
        cfg_jira = $test$plusargs("SHA3_USE_ISSUE_VECTOR");
        cfg_custom = $value$plusargs("SHA_EXPECT_DATA=%h", cfg_expected_word);
        if (cfg_jira && cfg_custom)
            `uvm_fatal("SHA_CFG", "Select Jira or custom expected data, not both")
        cfg_baseline = !cfg_jira && !cfg_custom;
        if (cfg_jira) cfg_expected_word = 64'h800e000010020000;
        if (cfg_baseline) cfg_expected_word = 64'h0;
        if (cfg_force_flash == -1) cfg_force_flash = int'(cfg_baseline);
        if (!(cfg_tc inside {[1:3]}) || !(cfg_wr_num inside {[-1:3]}) ||
            !(cfg_read_num inside {[-1:65535]}) || !(cfg_speed inside {[0:7]}) ||
            !(cfg_read_minus_one inside {0,1}) || !(cfg_rmw inside {0,1}) ||
            !(cfg_preset_each inside {0,1}) || !(cfg_align inside {0,1}) ||
            !(cfg_wait_early inside {0,1}) || !(cfg_force_flash inside {0,1}) ||
            cfg_wait_ns < 0 || cfg_spi_timeout_ns <= 0)
            `uvm_fatal("SHA_CFG", "Invalid runtime option; see option ranges")
        for (int s=0; s<3; s++) begin
            if (!(cfg_wr_each[s] inside {[-1:3]}) ||
                !(cfg_read_each[s] inside {[-1:65535]}))
                `uvm_fatal("SHA_CFG", "Invalid per-segment register override")
        end
        case (cfg_tc)
            1: begin segment_count=1; segment_len[0]=8; end
            2: begin segment_count=2; segment_len[0]=4; segment_len[1]=4; end
            3: begin segment_count=3; segment_len[0]=3; segment_len[1]=3; segment_len[2]=2; end
        endcase
        foff=0; doff=0;
        for (int s=0; s<segment_count; s++) begin
            flash_offset[s]=foff;
            dlm_offset[s]=doff;
            foff += segment_len[s];
            doff += cfg_align ? ((segment_len[s]+3)/4)*4 : segment_len[s];
        end
        expected_data = new[TOTAL_BYTES];
        for (int i=0; i<TOTAL_BYTES; i++)
            expected_data[i] = cfg_expected_word[63-i*8 -: 8];
        `uvm_info("SHA_CFG", $sformatf("TC=%0d WR_NUM=%0d READ_NUM=%0d N_MINUS_1=%0d RMW=%0d SPEED=%0d PRESET_EACH=%0d DLM_ALIGN=%0d WAIT_NS=%0d EARLY_WAIT=%0d FORCE_FLASH=%0d EXPECT=%016h BASELINE=%0d",
            cfg_tc,cfg_wr_num,cfg_read_num,cfg_read_minus_one,cfg_rmw,cfg_speed,cfg_preset_each,cfg_align,cfg_wait_ns,cfg_wait_early,cfg_force_flash,cfg_expected_word,cfg_baseline), UVM_NONE)
        if (cfg_baseline)
            `uvm_warning("SHA_BASELINE", "All-zero diagnostic replay only; not Jira closure or proof of correct byte order")
    endtask

    // MODIFY 2: Same base helpers and register flow as the recorded PASS.
    task automatic configure_spi();
        bit [31:0] rd;
        mcu_spi_preset();
        mcu_reg_wr_bits(m_host_top_cfg.mcu_reg_page_addr_1, 8'hD2,
                        cfg_rmw ? 8'h20 : 8'h00, 8'h20);
        mcu_word_rd(m_host_top_cfg.mcu_reg_page_addr_1, 8'hD0, rd);
        if (rd[21] !== cfg_rmw[0])
            `uvm_fatal("SPI_RMW", $sformatf("D2[5]=%b expected=%0d",rd[21],cfg_rmw))
    endtask

    task automatic reset_sha3_for_spi();
        bit [31:0] rd;
        mcu_word_wr(m_host_top_cfg.sha384_page_addr_1,8'hD8,32'h2);
        mcu_word_wr(m_host_top_cfg.sha384_page_addr_1,8'hF0,32'h0);
        mcu_word_wr(m_host_top_cfg.sha384_page_addr_1,8'hFC,32'h40);
        mcu_word_wr(m_host_top_cfg.sha384_page_addr_1,8'hEC,32'h0);
        mcu_word_rd(m_host_top_cfg.sha384_page_addr_1,8'hD8,rd);
        if (rd[1:0] !== 2'b10) `uvm_fatal("SHA_MODE", "D8 mode is not SHA3-384")
        mcu_word_rd(m_host_top_cfg.sha384_page_addr_1,8'hFC,rd);
        if (rd[2] !== 1'b0) `uvm_fatal("SHA_PATH", "FC[2] must select SPI input")
    endtask

    // MODIFY 3: Arm the existing completion waiter before command trigger.
    // A bounded timeout prevents a missed CE pulse from hanging the run.
    task automatic trigger_and_wait_spi();
        bit waiter_ready;
        waiter_ready=0;
        fork : spi_guard
            begin
                if (cfg_wait_early) begin
                    fork
                        begin
                            waiter_ready=1;
                            wait_spi_cmd_done();
                        end
                        begin
                            wait (waiter_ready);
                            #0;
                            mcu_reg_wr(m_host_top_cfg.mcu_reg_page_addr_1,8'h30,8'h04);
                        end
                    join
                end else begin
                    mcu_reg_wr(m_host_top_cfg.mcu_reg_page_addr_1,8'h30,8'h04);
                    wait_spi_cmd_done();
                end
            end
            begin
                #(cfg_spi_timeout_ns * 1ns);
                `uvm_fatal("SPI_TIMEOUT", $sformatf("segment=%0d timeout=%0d ns; see SPI CE/CSn waveform",active_segment+1,cfg_spi_timeout_ns))
            end
        join_any
        disable spi_guard;
    endtask

    // MODIFY 4: Read length and SHA bytes-per-latch are independent controls.
    // Per-segment override > global override > automatic calculation.
    task automatic spi_fast_read_chunk(input int s);
        int n, raw_read, raw_wr;
        bit [15:0] read_num;
        bit [1:0] wr_num;
        bit [31:0] rd;
        bit [23:0] flash_addr;
        bit [31:0] target_addr;
        n=segment_len[s];
        raw_read=n-cfg_read_minus_one;
        raw_wr=(n>4 ? 4 : n)-1;
        if (cfg_read_num>=0) raw_read=cfg_read_num;
        if (cfg_wr_num>=0) raw_wr=cfg_wr_num;
        if (cfg_read_each[s]>=0) raw_read=cfg_read_each[s];
        if (cfg_wr_each[s]>=0) raw_wr=cfg_wr_each[s];
        read_num=raw_read[15:0]; wr_num=raw_wr[1:0];
        flash_addr=flash_base+flash_offset[s];
        target_addr=dram_base+dlm_offset[s];
        if (cfg_preset_each) configure_spi();
        mcu_reg_wr(m_host_top_cfg.mcu_reg_page_addr_1,8'h32,read_num[7:0]);
        mcu_reg_wr(m_host_top_cfg.mcu_reg_page_addr_1,8'h33,read_num[15:8]);
        mcu_spi_set_addr(flash_addr,target_addr);
        mcu_reg_wr(m_host_top_cfg.mcu_reg_page_addr_1,8'h3D,8'h0B);
        // Existing base task uses load_target << 3; DRAM is target zero.
        mcu_reg_wr(m_host_top_cfg.mcu_reg_page_addr_1,8'h31,{2'b0,LOAD_TARGET_DRAM,3'b0});
        mcu_word_wr(m_host_top_cfg.sha384_page_addr_1,8'hEC,{30'b0,wr_num});
        mcu_word_rd(m_host_top_cfg.sha384_page_addr_1,8'hEC,rd);
        if (rd[1:0] !== wr_num) `uvm_fatal("SHA_EC", "EC[1:0] readback mismatch")
        `uvm_info("SPI_SHA_READ", $sformatf("SEG=%0d expected_bytes=%0d SPI_READ_NUM=%0d SHA_WR_NUM=%0d flash=%06h target=%08h",s+1,n,read_num,wr_num,flash_addr,target_addr),UVM_NONE)
        trigger_and_wait_spi();
        // SPI CE done can precede the last SHA latch. Keep monitoring during
        // the guard time and report counts before changing the next EC value.
        #(cfg_wait_ns * 1ns);
        @(negedge system.i_NT71801.i01_grp_tcon.i1_apr_top.u_crypto_top.i_sha3_top.clk);
        `uvm_info("SHA_SEGMENT_TRACE", $sformatf("SEG=%0d expected=%0d accepted=%0d latches=%0d total=%0d rcnt=%0d block_cnt=%0d",s+1,n,segment_bytes[s],segment_latches[s],sha_accepted.size(),
            system.i_NT71801.i01_grp_tcon.i1_apr_top.u_crypto_top.i_sha3_top.rcnt_sum,
            system.i_NT71801.i01_grp_tcon.i1_apr_top.u_crypto_top.i_sha3_top.block_cnt),UVM_NONE)
    endtask

    // MODIFY 5: Always-on passive monitor. No DUT force or checker bypass.
    task automatic monitor_sha_spi_input();
        logic [31:0] data_word;
        logic [1:0] wr_num;
        int n;
        while (!stop_sha_monitor) begin
            @(posedge system.i_NT71801.i01_grp_tcon.i1_apr_top.u_crypto_top.i_sha3_top.clk);
            if (stop_sha_monitor) break;
            if (system.i_NT71801.i01_grp_tcon.i1_apr_top.u_crypto_top.i_sha3_top.dlatch === 1'b1) begin
                data_word=system.i_NT71801.i01_grp_tcon.i1_apr_top.u_crypto_top.i_sha3_top.flash_dout;
                wr_num=system.i_NT71801.i01_grp_tcon.i1_apr_top.u_crypto_top.i_sha3_top.block_wr_num;
                if ($isunknown(wr_num)) `uvm_fatal("SHA_MON", "Unknown block_wr_num")
                if (system.i_NT71801.i01_grp_tcon.i1_apr_top.u_crypto_top.i_sha3_top.mcu_access_en !== 1'b0 ||
                    system.i_NT71801.i01_grp_tcon.i1_apr_top.u_crypto_top.i_sha3_top.salt_dlatch !== 1'b0) begin
                    fail_cnt++;
                    `uvm_error("SHA_SOURCE", "Unexpected MCU or salt input")
                end
                n=int'(wr_num)+1;
                sha_latch_count++;
                segment_latches[active_segment]++;
                for (int j=0;j<n;j++) begin
                    sha_accepted.push_back(data_word[j*8 +: 8]);
                    segment_bytes[active_segment]++;
                end
                if (sha_latch_count<=100)
                    `uvm_info("SHA_EVENT", $sformatf("SEG=%0d latch=%0d data=%08h wr_num=%0d bytes=%0d total=%0d",active_segment+1,sha_latch_count,data_word,wr_num,n,sha_accepted.size()),UVM_LOW)
            end
        end
    endtask

    // MODIFY 6: Read only the intended bytes, even for aligned DLM segments.
    // Expected data is independent; DLM is checked, not used as golden input.
    task automatic read_downloaded_bytes();
        bit [31:0] addr, aligned_addr;
        logic [31:0] rd;
        int index;
        downloaded=new[TOTAL_BYTES];
        index=0;
        for (int s=0;s<segment_count;s++) begin
            for (int j=0;j<segment_len[s];j++) begin
                addr=dram_base+dlm_offset[s]+j;
                aligned_addr=addr & 32'hffff_fffc;
                mcu_word_rd(aligned_addr[31:8],aligned_addr[7:0],rd);
                downloaded[index]=rd[8*addr[1:0] +: 8];
                `uvm_info("SPI_DLM", $sformatf("byte[%0d] addr=%08h actual=%02h expected=%02h",index,addr,downloaded[index],expected_data[index]),UVM_LOW)
                index++;
            end
        end
    endtask

    task automatic check_sha_input();
        logic [63:0] rcnt;
        logic [7:0] cnt;
        for (int s=0;s<segment_count;s++) begin
            if (segment_bytes[s]!=segment_len[s]) begin
                fail_cnt++;
                `uvm_error("SHA_SEGMENT", $sformatf("SEG=%0d accepted=%0d expected=%0d",s+1,segment_bytes[s],segment_len[s]))
            end
        end
        if (sha_accepted.size()!=TOTAL_BYTES) begin
            fail_cnt++;
            `uvm_error("SHA_BYTE_COUNT", $sformatf("accepted=%0d expected=%0d latches=%0d",sha_accepted.size(),TOTAL_BYTES,sha_latch_count))
        end
        for (int i=0;i<TOTAL_BYTES;i++) begin
            if (downloaded[i] !== expected_data[i]) begin
                fail_cnt++;
                `uvm_error("DLM_DATA", $sformatf("byte[%0d] actual=%02h expected=%02h",i,downloaded[i],expected_data[i]))
            end
            if (i<sha_accepted.size()) begin
                if (sha_accepted[i] !== expected_data[i]) begin
                    fail_cnt++;
                    `uvm_error("SHA_INPUT", $sformatf("byte[%0d] actual=%02h expected=%02h",i,sha_accepted[i],expected_data[i]))
                end
            end
        end
        rcnt=system.i_NT71801.i01_grp_tcon.i1_apr_top.u_crypto_top.i_sha3_top.rcnt_sum;
        cnt=system.i_NT71801.i01_grp_tcon.i1_apr_top.u_crypto_top.i_sha3_top.block_cnt;
        `uvm_info("SHA_COUNT", $sformatf("rcnt_sum=%0d block_cnt=%0d expected=64/8",rcnt,cnt),UVM_NONE)
        if (rcnt !== 64'd64 || cnt !== 8'd8) begin
            fail_cnt++;
            `uvm_error("SHA_COUNT", "SHA accepted length mismatch before final trigger")
        end
    endtask

    task automatic wait_sha3_digest_valid();
        bit [31:0] fc;
        for (int retry=0;retry<POLL_MAX;retry++) begin
            mcu_word_rd(m_host_top_cfg.sha384_page_addr_1,8'hFC,fc);
            if (fc[5]===1'b1) return;
        end
        `uvm_fatal("SHA_TIMEOUT", $sformatf("FC[5] timeout; FC=%08h",fc))
    endtask

    // Preserve the no-argument digest reader from the recorded PASS version.
    task automatic read_sha3_digest();
        logic [31:0] rd;
        logic [511:0] full_digest;
        actual_digest='0;
        for (int i=0;i<12;i++) begin
            mcu_word_rd(m_host_top_cfg.sha384_page_addr_1,byte'(8'hA4+i*4),rd);
            actual_digest[32*i +: 32]=rd;
        end
        full_digest=system.i_NT71801.i01_grp_tcon.i1_apr_top.u_crypto_top.i_sha3_top.digest;
        if (actual_digest !== full_digest[511 -: 384]) begin
            fail_cnt++;
            `uvm_error("SHA_DIGEST_MAP", $sformatf("AHB=%096h RTL=%096h",actual_digest,full_digest[511 -: 384]))
        end
    endtask

    // MODIFY 7: One reset, N SPI reads, one final trigger.
    task run_phase(uvm_phase phase);
        uvm_report_server report_server;
        bit fixed_flash, fixed_dlm, align_dlm;
        bit [23:0] requested_flash;
        bit [31:0] requested_dlm;
        super.run_phase(phase);
        phase.raise_objection(this);
        pass_cnt=0; fail_cnt=0; sha_latch_count=0; active_segment=0;
        stop_sha_monitor=0; sha_accepted.delete();
        for (int s=0;s<3;s++) begin segment_bytes[s]=0; segment_latches[s]=0; end
        get_runtime_options();
        mcu_test_preset();
        fixed_flash=cfg_has_flash_addr; fixed_dlm=cfg_has_dlm_addr; align_dlm=cfg_align;
        requested_flash=cfg_flash_addr; requested_dlm=cfg_dlm_addr;
        if (!reg_set.randomize() with {
            if (local::fixed_flash) flash_start_addr == local::requested_flash;
            if (local::fixed_dlm) mcu_target_addr == local::requested_dlm;
            if (local::align_dlm) mcu_target_addr[1:0] == 2'b00;
        }) `uvm_fatal("SPI_CFG", "Address randomization failed; check requested addresses")
        flash_base=reg_set.flash_start_addr;
        dram_base=reg_set.mcu_target_addr;
        if (({1'b0,flash_base}+25'd7)>25'h0ffffff ||
            ({1'b0,dram_base}+dlm_offset[segment_count-1]+segment_len[segment_count-1]-1)>33'h0ffffffff)
            `uvm_fatal("SPI_CFG", "Address range wraps")
        mcu_set_spi_spd(cfg_speed[2:0]);
        #2us;
        check_sha3_golden_model();
        sha3_384(expected_data,expected_digest);
        `uvm_info("SHA_STIMULUS", $sformatf("flash=%06h DLM=%08h expected_data=%016h expected_digest=%096h",flash_base,dram_base,cfg_expected_word,expected_digest),UVM_NONE)
        if (cfg_force_flash) begin
            force_flash_data(flash_base,dram_base,TOTAL_BYTES);
        end else begin
            `uvm_info("FLASH_PRELOAD", "Flash must already contain the expected bytes at the logged flash address",UVM_NONE)
        end
        if (!cfg_preset_each) configure_spi();
        reset_sha3_for_spi();
        fork
            monitor_sha_spi_input();
            begin
                for (int s=0;s<segment_count;s++) begin
                    active_segment=s;
                    spi_fast_read_chunk(s);
                end
                read_downloaded_bytes();
                @(negedge system.i_NT71801.i01_grp_tcon.i1_apr_top.u_crypto_top.i_sha3_top.clk);
                stop_sha_monitor=1;
            end
        join
        check_sha_input();
        mcu_word_wr(m_host_top_cfg.sha384_page_addr_1,8'hFC,32'h08);
        wait_sha3_digest_valid();
        read_sha3_digest();
        `uvm_info("SHA_DIGEST", $sformatf("expected=%096h actual=%096h",expected_digest,actual_digest),UVM_NONE)
        if (actual_digest !== expected_digest) begin
            fail_cnt++;
            `uvm_error("SHA3_MISMATCH", "SHA3-384 digest mismatch")
        end
        // A local digest match is not enough if the UVM environment has errors.
        // Raw simulator SVA errors may not be counted by the UVM report server;
        // check the simulator's final status as well.
        report_server=uvm_report_server::get_server();
        if (report_server.get_severity_count(UVM_ERROR)>0 && fail_cnt==0) begin
            fail_cnt++;
            `uvm_error("SHA_ENV_ERROR", "UVM environment reported errors; no local PASS")
        end
        if (fail_cnt==0) begin
            pass_cnt++;
            if (cfg_baseline || cfg_force_flash) begin
                `uvm_info("SHA_BASELINE_MATCH", "Diagnostic PASS only (baseline or unverified force helper); not Jira closure",UVM_NONE)
            end else begin
                `uvm_info("SPI_SHA_PASS", "Independent expected data, DLM, SHA input, length and digest all match",UVM_NONE)
            end
        end
        `uvm_info("SPI_SHA_REPORT", $sformatf("TC=%0d PASS=%0d FAIL=%0d BASELINE=%0d",cfg_tc,pass_cnt,fail_cnt,cfg_baseline),UVM_NONE)
        phase.drop_objection(this);
    endtask

    task automatic check_sha3_golden_model();
        byte unsigned msg[];
        bit [383:0] got;
        msg = new[3]; msg[0]=8'h61; msg[1]=8'h62; msg[2]=8'h63;
        sha3_384(msg, got);
        if (got !== 384'hec01498288516fc926459f58e2c6ad8df9b473cb0fc08c2596da7cf0e49be4b298d88cea927ac7f539f1edf228376d25)
            `uvm_fatal("SHA_GOLDEN", $sformatf("SHA3-384(abc) mismatch: %096h", got))
        msg = new[8];
        msg[0]=8'h80; msg[1]=8'h0e; msg[2]=8'h00; msg[3]=8'h00;
        msg[4]=8'h10; msg[5]=8'h02; msg[6]=8'h00; msg[7]=8'h00;
        sha3_384(msg, got);
        if (got !== 384'hebf9b3b4e7717fd0ed1e70c60093d78fda784516bb663ee002f57ffc3a2244145088db84419ac5659cd78c9558e2d7b5)
            `uvm_fatal("SHA_GOLDEN", $sformatf("SHA3-384(issue vector) mismatch: %096h", got))
        `uvm_info("SHA_GOLDEN", "PASS: abc and Jira issue vectors", UVM_LOW)
    endtask

    // ------------------------------------------------------------------------
    // Independent SHA3-384 golden reference model (Keccak-f[1600]).
    // Copied from the previously reviewed SHA3 test without modifying its math.
    // ------------------------------------------------------------------------
    function automatic bit [63:0]
        rotl64(input bit [63:0] value, input int unsigned sh);

        if (sh == 0) return value;

        return (value << sh) | (value >> (64-sh));

    endfunction

    // ============================================================
    // Keccak Rho offsets
    // ============================================================

    function automatic int unsigned
        rho_offset(input int x, input int y);

        case (y)

            0:
                case (x)
                    0:return 0;
                    1:return 1;
                    2:return 62;
                    3:return 28;
                    4:return 27;
                endcase

            1:
                case (x)
                    0:return 36;
                    1:return 44;
                    2:return 6;
                    3:return 55;
                    4:return 20;
                endcase

            2:
                case (x)
                    0:return 3;
                    1:return 10;
                    2:return 43;
                    3:return 25;
                    4:return 39;
                endcase

            3:
                case (x)
                    0:return 41;
                    1:return 45;
                    2:return 15;
                    3:return 21;
                    4:return 8;
                endcase

            4:
                case (x)
                    0:return 18;
                    1:return 2;
                    2:return 61;
                    3:return 56;
                    4:return 14;
                endcase

        endcase

        return 0;

    endfunction

    // ============================================================
    // Keccak round constants
    // ============================================================

    function automatic bit [63:0]
        keccak_rc(input int r);

        case (r)

             0:return 64'h0000000000000001;
             1:return 64'h0000000000008082;
             2:return 64'h800000000000808A;
             3:return 64'h8000000080008000;
             4:return 64'h000000000000808B;
             5:return 64'h0000000080000001;
             6:return 64'h8000000080008081;
             7:return 64'h8000000000008009;
             8:return 64'h000000000000008A;
             9:return 64'h0000000000000088;
            10:return 64'h0000000080008009;
            11:return 64'h000000008000000A;
            12:return 64'h000000008000808B;
            13:return 64'h800000000000008B;
            14:return 64'h8000000000008089;
            15:return 64'h8000000000008003;
            16:return 64'h8000000000008002;
            17:return 64'h8000000000000080;
            18:return 64'h000000000000800A;
            19:return 64'h800000008000000A;
            20:return 64'h8000000080008081;
            21:return 64'h8000000000008080;
            22:return 64'h0000000080000001;
            23:return 64'h8000000080008008;

        endcase

        return 64'h0;

    endfunction

    // ============================================================
    // Keccak-f[1600]
    // ============================================================

    task automatic keccak_f1600(inout bit [63:0] A [0:24]);

        bit [63:0] C [0:4];
        bit [63:0] D [0:4];
        bit [63:0] B [0:24];

        int x;
        int y;

        int new_x;
        int new_y;

        for (int round = 0; round < 24; round++) begin

            // ---------------- THETA ----------------

            for (x = 0; x < 5; x++) begin

                C[x] = A[x + 5*0] ^ A[x + 5*1] ^ A[x + 5*2] ^ A[x + 5*3] ^ A[x + 5*4];

            end

            for (x = 0; x < 5; x++) begin

                D[x] = C[(x+4)%5] ^ rotl64(C[(x+1)%5], 1);

            end

            for (y = 0; y < 5; y++) begin

                for (x = 0; x < 5; x++) begin

                    A[x + 5*y] ^= D[x];

                end

            end

            // ---------------- RHO + PI ----------------

            for (x = 0; x < 25; x++)
                B[x] = '0;

            for (y = 0; y < 5; y++) begin

                for (x = 0; x < 5; x++) begin

                    new_x = y;

                    new_y = (2*x + 3*y) % 5;

                    B[new_x + 5*new_y]
                        = rotl64(A[x + 5*y], rho_offset(x, y));

                end

            end

            // ---------------- CHI ----------------

            for (y = 0; y < 5; y++) begin

                for (x = 0; x < 5; x++) begin

                    A[x + 5*y]
                        = B[x + 5*y] ^ (~B[((x+1)%5) + 5*y] & B[((x+2)%5) + 5*y]);

                end

            end

            // ---------------- IOTA ----------------

            A[0] ^= keccak_rc(round);

        end

    endtask

    // ============================================================
    // Absorb one 104-byte block
    // ============================================================

    task automatic sha3_absorb_block(inout bit [63:0] A [0:24], input byte unsigned block [0:103]);

        int lane;
        int byte_pos;

        bit [63:0] temp;

        for (int i = 0; i < SHA3_RATE_BYTES; i++) begin

            lane = i / 8;

            byte_pos = i % 8;

            temp = { 56'h0, block[i] };

            A[lane] ^= temp << (byte_pos * 8);

        end

        keccak_f1600(A);

    endtask

    // ============================================================
    // SHA3-384 golden model
    // ============================================================

    task automatic sha3_384(input byte unsigned msg[], output bit [383:0] digest);

        bit [63:0] A [0:24];

        byte unsigned block [0:103];

        byte unsigned digest_byte [0:47];

        int offset;
        int remain;

        int lane;
        int byte_pos;

        for (int i = 0; i < 25; i++)
            A[i] = 64'h0;

        offset = 0;

        // ========================================================
        // Full blocks
        // ========================================================

        while ((msg.size() - offset) >= SHA3_RATE_BYTES) begin

            for (int i = 0; i < SHA3_RATE_BYTES; i++)
                block[i] = msg[offset+i];

            sha3_absorb_block(A, block);

            offset += SHA3_RATE_BYTES;

        end

        // ========================================================
        // Final block
        // ========================================================

        for (int i = 0; i < SHA3_RATE_BYTES; i++)
            block[i] = 8'h00;

        remain = msg.size() - offset;

        for (int i = 0; i < remain; i++)
            block[i] = msg[offset+i];

        // SHA3 domain separator
        block[remain] ^= 8'h06;

        // SHA3 pad10*1
        block[SHA3_RATE_BYTES-1] ^= 8'h80;

        sha3_absorb_block(A, block);

        // ========================================================
        // Squeeze 48 bytes
        // ========================================================

        for (int i = 0; i < SHA3_DIGEST_BYTES; i++) begin

            lane = i / 8;

            byte_pos = i % 8;

            digest_byte[i] = A[lane][byte_pos*8 +: 8];

        end

        // ========================================================
        // Pack exactly like hashlib.hexdigest()
        // ========================================================

        digest = '0;

        for (int i = 0; i < SHA3_DIGEST_BYTES; i++) begin

            digest[383-i*8 -: 8] = digest_byte[i];

        end

    endtask

    // ============================================================

endclass : spi_fast_read_sha3_384_test
