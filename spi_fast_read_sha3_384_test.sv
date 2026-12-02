class spi_fast_read_sha3_384_random_test extends host_mcu_spi_base_test;
    `uvm_component_utils(spi_fast_read_sha3_384_random_test)

    localparam int SHA3_RATE_BYTES = 104;
    localparam int SHA3_DIGEST_BYTES = 48;
    localparam int POLL_MAX = 10000;
    int iterations = 20, total_bytes = 8, tc = 0;
    int spi_wait_ns = 100000;
    int segment_len[$];
    bit [23:0] flash_base;
    bit [31:0] dram_base;
    byte unsigned expected_data[];
    bit [383:0] expected_digest;
    logic [383:0] actual_digest;
    bit jira_vector;
    int pass_cnt, fail_cnt;

    function new(string name="spi_fast_read_sha3_384_random_test",
                 uvm_component parent=null);
        super.new(name, parent);
    endfunction

    task automatic build_pattern();
        int remaining, n;
        bit [63:0] jira = 64'h800e000010020000;
        segment_len.delete();
        remaining = (total_bytes == 0) ? $urandom_range(8,1) : total_bytes;
        case (tc)
            1: segment_len.push_back(8);
            2: begin segment_len.push_back(4); segment_len.push_back(4); end
            3: begin segment_len.push_back(3); segment_len.push_back(3); segment_len.push_back(2); end
            default: begin
                if (remaining == 8 && $urandom_range(4,0) == 0)
                    segment_len.push_back(8);
                else begin
                    n = remaining;
                    while (n > 0) begin
                        int len;
                        len = $urandom_range((n > 4) ? 4 : n, 1);
                        segment_len.push_back(len);
                        n -= len;
                    end
                end
            end
        endcase
        if (tc != 0) remaining = 8;
        expected_data = new[remaining];
        foreach (expected_data[i])
            expected_data[i] = jira_vector ? jira[63-i*8 -: 8] : byte'($urandom);
        `uvm_info("SHA_PATTERN", $sformatf("segments=%p bytes=%0d data=%p",
                  segment_len, remaining, expected_data), UVM_LOW)
    endtask

    task automatic prepare_data();
        int foff, doff, span, msg_len, flash_limit;
        bit [31:0] addr, sentinel;
        span = 0;
        msg_len = expected_data.size();
        flash_limit = m_host_top_cfg.spi_flash_addr_max;
        foreach (segment_len[s]) span += ((segment_len[s]+3)/4)*4;
        if (!reg_set.randomize() with {
            mcu_target_addr[1:0] == 2'b00;
            int'(flash_start_addr) + local::msg_len <= local::flash_limit;
            int'(mcu_target_addr[11:0]) + local::span <= 4096;
        }) `uvm_fatal("SHA_ADDR", "Address randomization failed")
        flash_base = reg_set.flash_start_addr;
        dram_base = reg_set.mcu_target_addr;
        if (({1'b0,flash_base}+expected_data.size()-1)>25'h0ffffff ||
            ({1'b0,dram_base}+span-1)>33'h0ffffffff)
            `uvm_fatal("SHA_ADDR", "Address range wraps")
        foff = 0; doff = 0;
        foreach (segment_len[s]) begin
            // Initialize DLM before SHA reset to detect missing writes.
            for (int j=0; j<segment_len[s]; j+=4) begin
                sentinel = '0;
                for (int k=0; k<4 && j+k<segment_len[s]; k++)
                    sentinel[8*k +: 8] = ~expected_data[foff+j+k];
                addr = dram_base+doff+j;
                mcu_word_wr(addr[31:8],addr[7:0],sentinel);
            end
            for (int j=0; j<segment_len[s]; j++) begin
                m_reg_model.rom[dram_base+doff+j] = expected_data[foff+j];
                m_spi_seq.spi_flash_write_byte(flash_base+foff+j,expected_data[foff+j]);
            end
            foff += segment_len[s];
            doff += ((segment_len[s]+3)/4)*4;
        end
    endtask

    task automatic reset_sha();
        logic [31:0] rd;
        mcu_word_wr(m_host_top_cfg.sha384_page_addr_1,8'hD8,32'h2);
        mcu_word_wr(m_host_top_cfg.sha384_page_addr_1,8'hF0,32'h0);
        mcu_word_wr(m_host_top_cfg.sha384_page_addr_1,8'hFC,32'h40);
        mcu_word_wr(m_host_top_cfg.sha384_page_addr_1,8'hEC,32'h0);
        mcu_word_rd(m_host_top_cfg.sha384_page_addr_1,8'hD8,rd);
        if (rd[1:0] !== 2'b10) `uvm_fatal("SHA_MODE", "Invalid SHA mode")
        mcu_word_rd(m_host_top_cfg.sha384_page_addr_1,8'hFC,rd);
        if (rd[2] !== 1'b0 || rd[5] !== 1'b0)
            `uvm_fatal("SHA_RESET", "Invalid SHA source or stale digest valid")
    endtask

    task automatic spi_fast_read_chunk(input int n,
                                       input bit [23:0] f_addr,
                                       input bit [31:0] t_addr);
        bit [15:0] read_num;
        bit [1:0] wr_num;
        logic [31:0] rd;
        read_num = n-1;
        wr_num = ((n>4) ? 4 : n)-1;
        mcu_spi_preset();
        mcu_reg_wr_bits(m_host_top_cfg.mcu_reg_page_addr_1,8'hD2,8'h00,8'h20);
        mcu_word_rd(m_host_top_cfg.mcu_reg_page_addr_1,8'hD0,rd);
        if (rd[21] !== 1'b0) `uvm_fatal("SPI_RMW", "D2[5] is not cleared")
        mcu_reg_wr(m_host_top_cfg.mcu_reg_page_addr_1,8'h32,read_num[7:0]);
        mcu_reg_wr(m_host_top_cfg.mcu_reg_page_addr_1,8'h33,read_num[15:8]);
        mcu_spi_set_addr(f_addr,t_addr);
        mcu_reg_wr(m_host_top_cfg.mcu_reg_page_addr_1,8'h3D,8'h0B);
        mcu_reg_wr(m_host_top_cfg.mcu_reg_page_addr_1,8'h31,8'h00);
        mcu_word_wr(m_host_top_cfg.sha384_page_addr_1,8'hEC,{30'b0,wr_num});
        mcu_word_rd(m_host_top_cfg.sha384_page_addr_1,8'hEC,rd);
        if (rd[1:0] !== wr_num) `uvm_fatal("SHA_EC", "WR_NUM mismatch")
        `uvm_info("SPI_SHA_READ", $sformatf("len=%0d read_num=%0d wr_num=%0d flash=%06h DLM=%08h",
                  n,read_num,wr_num,f_addr,t_addr), UVM_LOW)
        mcu_reg_wr(m_host_top_cfg.mcu_reg_page_addr_1,8'h30,8'h04);
        // Fixed guard; replace with documented SPI DONE polling when available.
        #(spi_wait_ns * 1ns);
    endtask

    task automatic check_dlm(input int n, input int foff, input bit [31:0] t_addr);
        logic [31:0] rd;
        bit [31:0] addr;
        for (int j=0; j<n; j+=4) begin
            addr = t_addr+j;
            mcu_word_rd(addr[31:8],addr[7:0],rd);
            for (int k=0; k<4 && j+k<n; k++) begin
                if (rd[8*k +: 8] !== expected_data[foff+j+k]) begin
                    `uvm_fatal("SPI_DLM", $sformatf("addr=%08h expected=%02h actual=%02h",
                               addr+k,expected_data[foff+j+k],rd[8*k +: 8]))
                end
            end
        end
    endtask

    task automatic finish_sha();
        logic [31:0] rd;
        bit valid;
        valid = 0;
        mcu_word_wr(m_host_top_cfg.sha384_page_addr_1,8'hFC,32'h08);
        for (int i=0; i<POLL_MAX; i++) begin
            mcu_word_rd(m_host_top_cfg.sha384_page_addr_1,8'hFC,rd);
            if (rd[5] === 1'b1) begin valid=1; break; end
            #100ns;
        end
        if (!valid) `uvm_fatal("SHA_TIMEOUT", "Digest valid timeout")
        for (int i=0; i<12; i++) begin
            mcu_word_rd(m_host_top_cfg.sha384_page_addr_1,byte'(8'hA4+i*4),rd);
            actual_digest[32*i +: 32] = rd;
        end
    endtask

    task run_phase(uvm_phase phase);
        int foff, doff;
        super.run_phase(phase);
        phase.raise_objection(this);
        void'($value$plusargs("SHA_ITER=%d",iterations));
        void'($value$plusargs("SHA_TOTAL_BYTES=%d",total_bytes));
        void'($value$plusargs("SHA_TC=%d",tc));
        void'($value$plusargs("SPI_WAIT_NS=%d",spi_wait_ns));
        jira_vector = $test$plusargs("SHA3_USE_ISSUE_VECTOR");
        if (iterations<1 || !(total_bytes inside {[0:8]}) ||
            !(tc inside {[0:3]}) || spi_wait_ns<1000 ||
            (jira_vector && tc==0 && total_bytes!=8))
            `uvm_fatal("SHA_CFG", "Invalid options")
        mcu_test_preset();
        mcu_set_spi_spd(3'd5);
        #2us;
        check_sha3_golden_model();
        pass_cnt=0; fail_cnt=0;
        for (int iter=0; iter<iterations; iter++) begin
            build_pattern();
            prepare_data();
            sha3_384(expected_data,expected_digest);
            reset_sha();
            foff=0; doff=0;
            foreach (segment_len[s]) begin
                spi_fast_read_chunk(segment_len[s],flash_base+foff,dram_base+doff);
                foff += segment_len[s];
                doff += ((segment_len[s]+3)/4)*4;
            end
            foff=0; doff=0;
            foreach (segment_len[s]) begin
                check_dlm(segment_len[s],foff,dram_base+doff);
                foff += segment_len[s];
                doff += ((segment_len[s]+3)/4)*4;
            end
            finish_sha();
            if (actual_digest !== expected_digest) begin
                fail_cnt++;
                `uvm_error("SHA_DIGEST", $sformatf("iter=%0d expected=%096h actual=%096h",
                           iter,expected_digest,actual_digest))
            end else begin
                pass_cnt++;
                `uvm_info("SHA_PASS", $sformatf("iter=%0d segments=%p digest=%096h",
                          iter,segment_len,actual_digest), UVM_LOW)
            end
        end
        `uvm_info("SHA_REPORT", $sformatf("PASS=%0d FAIL=%0d",pass_cnt,fail_cnt), UVM_NONE)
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
    function automatic bit [63:0]
        rotl64(input bit [63:0] value, input int unsigned sh);
        if (sh == 0) return value;
        return (value << sh) | (value >> (64-sh));
    endfunction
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
    task automatic keccak_f1600(inout bit [63:0] A [0:24]);
        bit [63:0] C [0:4];
        bit [63:0] D [0:4];
        bit [63:0] B [0:24];
        int x;
        int y;
        int new_x;
        int new_y;
        for (int round = 0; round < 24; round++) begin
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
            for (y = 0; y < 5; y++) begin
                for (x = 0; x < 5; x++) begin
                    A[x + 5*y]
                        = B[x + 5*y] ^ (~B[((x+1)%5) + 5*y] & B[((x+2)%5) + 5*y]);
                end
            end
            A[0] ^= keccak_rc(round);
        end
    endtask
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
        while ((msg.size() - offset) >= SHA3_RATE_BYTES) begin
            for (int i = 0; i < SHA3_RATE_BYTES; i++)
                block[i] = msg[offset+i];
            sha3_absorb_block(A, block);
            offset += SHA3_RATE_BYTES;
        end
        for (int i = 0; i < SHA3_RATE_BYTES; i++)
            block[i] = 8'h00;
        remain = msg.size() - offset;
        for (int i = 0; i < remain; i++)
            block[i] = msg[offset+i];
        block[remain] ^= 8'h06;
        block[SHA3_RATE_BYTES-1] ^= 8'h80;
        sha3_absorb_block(A, block);
        for (int i = 0; i < SHA3_DIGEST_BYTES; i++) begin
            lane = i / 8;
            byte_pos = i % 8;
            digest_byte[i] = A[lane][byte_pos*8 +: 8];
        end
        digest = '0;
        for (int i = 0; i < SHA3_DIGEST_BYTES; i++) begin
            digest[383-i*8 -: 8] = digest_byte[i];
        end
    endtask
endclass : spi_fast_read_sha3_384_random_test
