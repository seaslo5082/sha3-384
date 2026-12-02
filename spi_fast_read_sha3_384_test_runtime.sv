class mcu_trng_test extends host_base_test;
    `uvm_component_utils(mcu_trng_test)

    localparam bit [5:0] TRNG_FIGA_CTRL=6'h04, TRNG_CTRL=6'h05, TRNG_FIGA_OUT_SEL=6'h06, TRNG_SW_FIGA_ENABLE_MODE=6'h07, TRNG_SW_FIGA_LOCAL_ENABLE=6'h08;
    localparam bit [5:0] TRNG_REQ_SW=6'h09, TRNG_CLEAR_FAIL_STATE=6'h0A, TRNG_CLEAR_START_FINISH=6'h0B, TRNG_CLEAR_COND_FINISH=6'h0C, TRNG_BYPASS_START_TEST=6'h0D;
    localparam bit [5:0] TRNG_START_THRESHOLD=6'h0E, TRNG_REP_THRESHOLD=6'h0F, TRNG_ADAPT_THRESHOLD=6'h10, TRNG_SW_RESET=6'h11, TRNG_DEBUG_MODE=6'h12, TRNG_HEALTH_DEBUG_MODE=6'h13, TRNG_COND_DEBUG_MODE=6'h14, TRNG_STATUS=6'h15;
    localparam bit [5:0] TRNG_RANDOM_31_0=6'h18, TRNG_SW_DATA_BASE=6'h20;
    localparam int START_REP_ONE_FAIL_BIT=7, START_REP_ZERO_FAIL_BIT=6, START_ADAPT_FAIL_BIT=5, REP_ONE_FAIL_BIT=4, REP_ZERO_FAIL_BIT=3, ADAPT_FAIL_BIT=2, START_FINISH_BIT=1, COND_FINISH_BIT=0;
    localparam int START_THRESHOLD_VALUE=300, REP_THRESHOLD_VALUE=35, ADAPT_THRESHOLD_VALUE=748, TRNG_TIMEOUT_CYCLE=20000;
    localparam bit [2:0] TRNG_IDLE=3'b000, TRNG_START_TEST=3'b001, TRNG_HEALTH_TEST=3'b010;
    bit [511:0] normal_data, rep_one_data, rep_zero_data, adaptive_data, conditioning_data;
    bit [127:0] conditioning_result;
    int tc_sel=0;

    function new(string name="mcu_trng_test", uvm_component parent=null);
        super.new(name,parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
        super.build_phase(phase);
    endfunction

    virtual task trng_write(input bit [5:0] word_addr, input bit [31:0] data);
        mcu_word_wr(m_host_top_cfg.trng_page_addr_1, {word_addr,2'b00}, data);
    endtask

    virtual task trng_read(input bit [5:0] word_addr, output bit [31:0] data);
        mcu_word_rd(m_host_top_cfg.trng_page_addr_1, {word_addr,2'b00}, data);
    endtask

    task wait_clk(input int n);
        repeat(n) @(posedge `APR_TOP.u_crypto_top.i_trng_top.clk);
    endtask

    virtual task read_status(output bit [31:0] data);
        trng_read(TRNG_STATUS,data);
    endtask

    virtual task print_status(input string tag="TRNG_STATUS");
        bit [31:0] s;
        read_status(s);
        `uvm_info(tag,$sformatf("status=%08h cs=%0d fail=%02h adapt_value=%0d",s,s[26:24],s[7:2],s[18:8]),UVM_LOW)
    endtask

    task check_status(input bit [31:0] mask, input bit [31:0] expected, input string tag);
        bit [31:0] s;
        read_status(s);
        if ((s & mask) !== expected) `uvm_error("TRNG_CHECK",$sformatf("%s status=%08h mask=%08h expected=%08h",tag,s,mask,expected))
    endtask

    task poll_status(input bit [31:0] mask, input bit [31:0] expected, input string tag);
        bit [31:0] s;
        repeat(TRNG_TIMEOUT_CYCLE) begin
            read_status(s);
            if ((s & mask) === expected) return;
            wait_clk(1);
        end
        `uvm_fatal("TRNG_TIMEOUT",$sformatf("%s status=%08h mask=%08h expected=%08h",tag,s,mask,expected))
    endtask

    // NEW: Balanced random data and exact-count patterns
    function automatic bit [511:0] balanced_data(input int ones=256);
        bit [511:0] p;
        int extra, acc, rot;
        extra=(ones>=256)?ones-256:256-ones;
        acc=0;
        for (int i=0;i<256;i++) begin
            p[2*i +: 2]=($urandom_range(1,0))?2'b01:2'b10;
            acc+=extra;
            if (acc>=256) begin
                p[2*i +: 2]=(ones>=256)?2'b11:2'b00;
                acc-=256;
            end
        end
        rot=$urandom_range(63,0)*8;
        if (rot!=0) p=(p>>rot)|(p<<(512-rot));
        return p;
    endfunction

    function automatic bit [511:0] repetition_data(input int n, input bit value, input int offset=16);
        bit [511:0] p;
        p=balanced_data();
        for (int i=0;i<n;i++) p[(offset+i)%512]=value;
        p[(offset+511)%512]=!value;
        p[(offset+n)%512]=!value;
        return p;
    endfunction

    virtual task build_test_pattern();
        normal_data={64{8'hAA}};
        rep_one_data='1;
        rep_zero_data='0;
        adaptive_data={64{8'hEE}};
        for (int i=0;i<16;i++) conditioning_data[i*32 +: 32]=$urandom;
    endtask

    virtual task write_sw_trng_data(input bit [511:0] data);
        for (int i=0;i<16;i++) trng_write(TRNG_SW_DATA_BASE+i,data[i*32 +: 32]);
    endtask

    virtual task load_health_debug_data(input bit [511:0] data);
        trng_write(TRNG_HEALTH_DEBUG_MODE,0); wait_clk(2);
        write_sw_trng_data(data); wait_clk(2);
        trng_write(TRNG_HEALTH_DEBUG_MODE,1); wait_clk(2);
    endtask

    virtual task set_figa_enable(input bit enable);
        trng_write(TRNG_FIGA_CTRL,enable?32'h80:32'h0);
    endtask

    virtual task trng_sw_reset();
        trng_write(TRNG_SW_RESET,1); wait_clk(4);
    endtask

    virtual task clear_fail_state();
        trng_write(TRNG_CLEAR_FAIL_STATE,1);
    endtask

    virtual task clear_start_finish();
        trng_write(TRNG_CLEAR_START_FINISH,1);
    endtask

    virtual task clear_conditioning_finish();
        trng_write(TRNG_CLEAR_COND_FINISH,1);
    endtask

    virtual task clear_all_status();
        clear_fail_state(); clear_start_finish(); clear_conditioning_finish(); wait_clk(3);
    endtask

    virtual task restore_threshold();
        trng_write(TRNG_START_THRESHOLD,START_THRESHOLD_VALUE);
        trng_write(TRNG_REP_THRESHOLD,REP_THRESHOLD_VALUE);
        trng_write(TRNG_ADAPT_THRESHOLD,ADAPT_THRESHOLD_VALUE);
    endtask

    virtual task prepare_case(input bit bypass_start_test);
        set_figa_enable(0); trng_sw_reset();
        trng_write(TRNG_DEBUG_MODE,0); trng_write(TRNG_HEALTH_DEBUG_MODE,0); trng_write(TRNG_COND_DEBUG_MODE,0);
        trng_write(TRNG_CTRL,0); trng_write(TRNG_FIGA_OUT_SEL,0); trng_write(TRNG_SW_FIGA_ENABLE_MODE,0); trng_write(TRNG_SW_FIGA_LOCAL_ENABLE,0);
        restore_threshold(); trng_write(TRNG_BYPASS_START_TEST,bypass_start_test); clear_all_status();
    endtask

    virtual task wait_normal_start_finish();
        poll_status(32'h2,32'h2,"Startup finish");
        check_status(32'h070000FC,32'h02000000,"Normal startup");
    endtask

    virtual task check_health_error_clear();
        check_status(32'hFC,0,"Health flags");
    endtask

    virtual task wait_error_flag(input int fail_bit, input string tag);
        poll_status(32'h1<<fail_bit,32'h1<<fail_bit,tag);
    endtask

    virtual task wait_conditioning_finish();
        poll_status(32'h1,32'h1,"Conditioning finish");
    endtask

    virtual task read_conditioning_result(output bit [127:0] data);
        bit [31:0] word_data;
        for (int i=0;i<4;i++) begin
            trng_read(TRNG_RANDOM_31_0+i,word_data); data[i*32 +: 32]=word_data;
        end
        `uvm_info("TRNG_COND",$sformatf("Result=%032h",data),UVM_LOW)
    endtask

    task start_case(input bit bypass, input bit [511:0] data);
        prepare_case(bypass); load_health_debug_data(data); set_figa_enable(1);
    endtask

    task run_error(input bit bypass, input bit [511:0] data, input int fail_bit);
        start_case(bypass,data); wait_error_flag(fail_bit,"Expected health error");
    endtask

    task stop_and_clear_error(input bit bypass);
        set_figa_enable(0);
        if (!bypass) poll_status(32'h07000000,0,"Startup error return to IDLE");
        else begin
            load_health_debug_data(normal_data); wait_clk(256);
        end
        clear_fail_state(); wait_clk(3); check_health_error_clear();
    endtask

    task request_conditioning();
        clear_conditioning_finish(); wait_clk(3); trng_write(TRNG_REQ_SW,1);
    endtask

    task setup_conditioning();
        start_case(0,normal_data); wait_normal_start_finish();
        trng_write(TRNG_DEBUG_MODE,0); write_sw_trng_data(conditioning_data); trng_write(TRNG_COND_DEBUG_MODE,1);
    endtask

    // TC1-TC9: Original functionality
    virtual task test_health_normal();
        start_case(0,normal_data); wait_normal_start_finish(); check_health_error_clear();
    endtask
    virtual task test_start_rep_one_error();
        run_error(0,rep_one_data,START_REP_ONE_FAIL_BIT); stop_and_clear_error(0);
    endtask
    virtual task test_start_rep_zero_error();
        run_error(0,rep_zero_data,START_REP_ZERO_FAIL_BIT); stop_and_clear_error(0);
    endtask
    virtual task test_start_adaptive_error();
        run_error(0,adaptive_data,START_ADAPT_FAIL_BIT); stop_and_clear_error(0);
    endtask
    virtual task test_rep_one_error();
        run_error(1,rep_one_data,REP_ONE_FAIL_BIT); stop_and_clear_error(1);
    endtask
    virtual task test_rep_zero_error();
        run_error(1,rep_zero_data,REP_ZERO_FAIL_BIT); stop_and_clear_error(1);
    endtask
    virtual task test_adaptive_error();
        run_error(1,adaptive_data,ADAPT_FAIL_BIT); stop_and_clear_error(1);
    endtask
    virtual task test_conditioning();
        setup_conditioning(); request_conditioning(); wait_conditioning_finish(); read_conditioning_result(conditioning_result);
        clear_conditioning_finish(); wait_clk(3); check_status(1,0,"Clear conditioning finish"); trng_write(TRNG_COND_DEBUG_MODE,0);
    endtask
    virtual task test_recovery();
        run_error(1,rep_one_data,REP_ONE_FAIL_BIT); test_health_normal();
    endtask

    // NEW TC10-TC14
    task test_clear_fail();
        run_error(0,adaptive_data,START_ADAPT_FAIL_BIT); stop_and_clear_error(0); check_status(32'h0007FFFC,0,"Clear fail value and flags");
    endtask
    task test_clear_start();
        test_health_normal(); clear_start_finish(); wait_clk(3); check_status(2,0,"Clear startup finish");
    endtask
    task test_clear_cond();
        setup_conditioning(); request_conditioning(); wait_conditioning_finish(); clear_conditioning_finish(); wait_clk(3); check_status(1,0,"Clear conditioning finish");
    endtask
    task test_sw_reset();
        run_error(1,rep_one_data,REP_ONE_FAIL_BIT); set_figa_enable(0); trng_sw_reset(); check_status(32'h0707FFFF,0,"Software reset only");
    endtask
    task test_start_threshold();
        bit [31:0] actual, threshold;
        repeat(3) begin
            threshold=$urandom_range(512,128); prepare_case(0); trng_write(TRNG_START_THRESHOLD,threshold);
            trng_read(TRNG_START_THRESHOLD,actual);
            if (actual[10:0]!==threshold[10:0]) `uvm_error("TRNG_THRESHOLD",$sformatf("Expected=%0d actual=%0d",threshold,actual))
            load_health_debug_data(normal_data); set_figa_enable(1); wait_normal_start_finish();
        end
    endtask

    // NEW TC15-TC20
    task test_rep_boundary(input bit value, input bit cross_byte=0);
        bit [511:0] p;
        int offset, fail_bit;
        for (int n=34;n<=36;n++) begin
            offset=cross_byte?19:16; fail_bit=value?REP_ONE_FAIL_BIT:REP_ZERO_FAIL_BIT;
            p=repetition_data(n,value,offset); start_case(1,p);
            if (n>=REP_THRESHOLD_VALUE) wait_error_flag(fail_bit,$sformatf("Repetition boundary n=%0d",n));
            else begin wait_clk(512); check_health_error_clear(); end
        end
    endtask
    task test_adapt_boundary(input bit upper);
        int count;
        for (int i=-2;i<=2;i+=2) begin
            count=(upper?ADAPT_THRESHOLD_VALUE:1024-ADAPT_THRESHOLD_VALUE)+i;
            start_case(1,balanced_data(count/2));
            if (count>=ADAPT_THRESHOLD_VALUE || count<=1024-ADAPT_THRESHOLD_VALUE) wait_error_flag(ADAPT_FAIL_BIT,$sformatf("Adaptation count=%0d",count));
            else begin wait_clk(512); check_health_error_clear(); end
        end
    endtask
    task test_adapt_value();
        bit [31:0] s;
        int count;
        for (int i=0;i<2;i++) begin
            count=i?256:768; run_error(1,balanced_data(count/2),ADAPT_FAIL_BIT); read_status(s);
            if (s[18:8]!==11'(count)) `uvm_error("TRNG_ADAPT",$sformatf("Expected=%0d actual=%0d",count,s[18:8]))
        end
    endtask

    // NEW TC21-TC24
    task test_fsm();
        bit seen_start;
        prepare_case(0); check_status(32'h07000000,0,"IDLE"); load_health_debug_data(normal_data);
        seen_start=0;
        fork begin
            fork
                begin set_figa_enable(1); wait_normal_start_finish(); end
                begin
                    forever begin
                        @(posedge `APR_TOP.u_crypto_top.i_trng_top.clk);
                        if (`APR_TOP.u_crypto_top.i_trng_top.trng_cs === TRNG_START_TEST) seen_start=1;
                    end
                end
            join_any
            disable fork;
        end join
        if (!seen_start) `uvm_error("TRNG_FSM","START_TEST not observed")
        run_error(0,rep_one_data,START_REP_ONE_FAIL_BIT); set_figa_enable(0); poll_status(32'h07000000,0,"Startup fail IDLE");
        start_case(1,normal_data); poll_status(32'h07000000,32'h02000000,"Bypass HEALTH_TEST");
        run_error(1,rep_one_data,REP_ONE_FAIL_BIT); check_status(32'h07000000,32'h02000000,"Runtime fail HEALTH_TEST");
    endtask
    task test_figa_enable();
        prepare_case(1); load_health_debug_data(normal_data); wait_clk(512); check_status(32'h07000000,0,"FIGA disabled");
        set_figa_enable(1); poll_status(32'h07000000,32'h02000000,"FIGA enabled");
    endtask
    task test_health_capture();
        prepare_case(0); load_health_debug_data(normal_data); write_sw_trng_data(rep_one_data); set_figa_enable(1); wait_normal_start_finish();
    endtask
    task test_health_reload();
        prepare_case(1); load_health_debug_data(normal_data); load_health_debug_data(rep_one_data); set_figa_enable(1); wait_error_flag(REP_ONE_FAIL_BIT,"Reloaded health data");
    endtask

    // NEW TC25-TC28
    task check_conditioning_blocked(input string tag);
        bit seen_valid;
        seen_valid=0;
        fork begin
        fork
            begin request_conditioning(); wait_clk(2048); end
            begin
                forever begin
                    @(posedge `APR_TOP.u_crypto_top.i_trng_top.clk);
                    if (`APR_TOP.u_crypto_top.i_trng_top.i_ring_osc_sca_new.conditioning_valid === 1'b1) seen_valid=1;
                end
            end
        join_any
        disable fork;
        end join
        if (seen_valid) `uvm_error("TRNG_BLOCK",$sformatf("%s: unexpected conditioning_valid",tag))
        check_status(1,0,tag);
    endtask
    task test_block_health();
        run_error(1,rep_one_data,REP_ONE_FAIL_BIT); trng_write(TRNG_COND_DEBUG_MODE,1); check_conditioning_blocked("Health failure blocks conditioning");
    endtask
    task test_block_debug();
        setup_conditioning(); trng_write(TRNG_DEBUG_MODE,1); check_conditioning_blocked("Debug blocks conditioning");
        trng_write(TRNG_DEBUG_MODE,0); request_conditioning(); wait_conditioning_finish();
    endtask
    task test_block_fsm();
        prepare_case(0); load_health_debug_data(normal_data); check_status(32'h07000000,0,"IDLE before request");
        check_conditioning_blocked("IDLE blocks conditioning");
    endtask
    task test_runtime_normal();
        repeat(3) begin
            start_case(1,balanced_data()); wait_clk(512); check_status(32'h070000FC,32'h02000000,"Random normal runtime");
        end
    endtask

    task run_tc(input int tc);
        `uvm_info("TRNG_CASE",$sformatf("TC%0d START",tc),UVM_LOW)
        case(tc)
            1: test_health_normal();
            2: test_start_rep_one_error();
            3: test_start_rep_zero_error();
            4: test_start_adaptive_error();
            5: test_rep_one_error();
            6: test_rep_zero_error();
            7: test_adaptive_error();
            8: test_conditioning();
            9: test_recovery();
            10: test_clear_fail();
            11: test_clear_start();
            12: test_clear_cond();
            13: test_sw_reset();
            14: test_start_threshold();
            15: test_rep_boundary(1);
            16: test_rep_boundary(0);
            17: begin test_rep_boundary(1,1); test_rep_boundary(0,1); end
            18: test_adapt_boundary(1);
            19: test_adapt_boundary(0);
            20: test_adapt_value();
            21: test_fsm();
            22: test_figa_enable();
            23: test_health_capture();
            24: test_health_reload();
            25: test_block_health();
            26: test_block_debug();
            27: test_block_fsm();
            28: test_runtime_normal();
            default: `uvm_fatal("TRNG_CASE",$sformatf("Invalid TC=%0d",tc))
        endcase
        `uvm_info("TRNG_CASE",$sformatf("TC%0d END",tc),UVM_LOW)
    endtask

    virtual task run_phase(uvm_phase phase);
        super.run_phase(phase);
        phase.raise_objection(this);
        mcu_test_preset(); build_test_pattern();
        void'($value$plusargs("TRNG_TC=%d",tc_sel));
        if (tc_sel==0) for (int tc=1;tc<=28;tc++) run_tc(tc);
        else run_tc(tc_sel);
        prepare_case(0);
        phase.drop_objection(this);
    endtask
endclass
