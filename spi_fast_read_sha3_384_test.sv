class i2c_rw_tcon_page_access_block_and_lock_test extends host_i2c_base_test;

    `uvm_component_utils(i2c_rw_tcon_page_access_block_and_lock_test)

    typedef struct packed {

        logic [31:0] first_addr;

        logic [31:0] last_addr;

        bit allow_test_entry;

    } tcon_range_t;

    localparam tcon_range_t TCON_RANGES[10] = '{

        '{32'h1000_0000, 32'h1000_00FF, 1'b0},

        '{32'h1000_0100, 32'h1000_03FF, 1'b1},

        '{32'h1000_0400, 32'h1000_09FF, 1'b0},

        '{32'h1000_0A00, 32'h1000_0BFF, 1'b1},

        '{32'h1000_0D00, 32'h1000_0DFF, 1'b1},

        '{32'h1000_0E00, 32'h1000_44FF, 1'b0},

        '{32'h1000_4500, 32'h1000_45FF, 1'b1},

        '{32'h1000_4600, 32'h1000_51FF, 1'b0},

        '{32'h1000_5200, 32'h1000_52FF, 1'b1},

        '{32'h1000_5800, 32'h1000_67FF, 1'b0}

    };

    typedef enum int {

        BOOT_LOG, AHB_DMA, CRC_REG, MCU_CTRL_REG,

        UART_REG, INT_CTRL, CRYPTO_REG, TIMER_REG

    } non_tcon_region_e;

    localparam int NUM_NON_TCON_REGIONS = int'(TIMER_REG) + 1;

    localparam logic [31:0] NON_TCON_RANGES[NUM_NON_TCON_REGIONS][2] = '{

        '{32'h0020_0000, 32'h0020_0FFF},

        '{32'h0020_2000, 32'h0020_200E}, // MODIFY: DMA byte range / DMA 位元組範圍

        '{32'h0021_2002, 32'h0021_200D}, // MODIFY: CRC byte range / CRC 位元組範圍

        '{32'h1001_0000, 32'h1004_FFFF},

        '{32'h1005_0000, 32'h1005_0FFF},

        '{32'h1005_1000, 32'h1005_1FFF},

        '{32'h1005_2000, 32'h1005_3FFF},

        '{32'h1005_4000, 32'h1005_4FFF}

    };

    localparam int BURST_LEN = 4;

    localparam int MAX_PROBE_TRIES = 128;

    localparam int PAGE_45_RANGE = 6;

    bit tcon_protected_addr[bit [31:0]];

    logic [31:0] tcon_probe[$size(TCON_RANGES)];

    bit tcon_use_amba[$size(TCON_RANGES)]; // MODIFY: I2C32 選到的 data path / Selected I2C32 data path

    logic [31:0] non_tcon_probe[NUM_NON_TCON_REGIONS];

    logic [31:0] burst_addr;

    logic [7:0] burst_rw_mask[BURST_LEN];

    function new(string name, uvm_component parent);

        super.new(name, parent);

    endfunction

    virtual task run_phase(uvm_phase phase);

        logic [6:0] dev32, dev16;

        bit saved_addr_mode;

        int tc;

        super.run_phase(phase);

        phase.raise_objection(this);

        saved_addr_mode = m_host_top_cfg.i2c_32bit_addr_mode;

        if (!$value$plusargs("TC=%d", tc))

            tc = $urandom_range(4, 1);

        if (!(tc inside {[1:4]}))

            `uvm_fatal(get_type_name(), "Use +TC=1, 2, 3, or 4")

        if (tc == 1)

            mcu_test_preset(0, 0, 1);

        else

            mcu_test_preset();

        set_i2c_32bit_mode(dev32);

        #100us;

        force_eff_mcu_debug_en(1'b1);

        if (tc != 4) begin

            foreach (tcon_reg_set_n9.protected_reg[i])

                tcon_protected_addr[tcon_reg_set_n9.protected_reg[i]] = 1'b1;

        end

        case (tc)

            1: begin

                `uvm_info(get_type_name(), "TC1: Page 45 in test mode", UVM_LOW)

                force_allow_list_and_gpio_prot_enable(.i2c_en(0), .aux_en(0), .gpio_en(0));

                set_mcu_scb_compare(0);

                set_allow_test_entry(1'b1);

                select_tcon_probe(PAGE_45_RANGE, bit'($urandom_range(1, 0))); // MODIFY

                set_mcu_scb_compare(1);

                // MODIFY: I2C32 先驗 ENTRY=0 擋寫，再驗 ENTRY=1 放行。

                // MODIFY: In I2C32, check blocked writes at ENTRY=0 and allowed writes at ENTRY=1.

                set_allow_test_entry(1'b0);

                force_eff_mcu_debug_en(1'b0);

                check_single_probe(dev32, tcon_probe[PAGE_45_RANGE],

                                   tcon_use_amba[PAGE_45_RANGE], 1'b0, "TC1 I2C32 ENTRY=0");

                force_eff_mcu_debug_en(1'b1);

                set_allow_test_entry(1'b1);

                force_eff_mcu_debug_en(1'b0);

                check_single_probe(dev32, tcon_probe[PAGE_45_RANGE],

                                   tcon_use_amba[PAGE_45_RANGE], 1'b1, "TC1 I2C32 ENTRY=1");

                // MODIFY: I2C16 沿用同一個位址，單筆固定用 byte。

                // MODIFY: Reuse the address in I2C16 with single-byte data.

                set_i2c_16bit_mode(dev16);

                check_single_probe(dev16, tcon_probe[PAGE_45_RANGE],

                                   1'b0, 1'b1, "TC1 I2C16 ENTRY=1");

                force_eff_mcu_debug_en(1'b1);

                set_allow_test_entry(1'b0);

                force_eff_mcu_debug_en(1'b0);

                check_single_probe(dev16, tcon_probe[PAGE_45_RANGE],

                                   1'b0, 1'b0, "TC1 I2C16 ENTRY=0");

            end

            2: begin

                `uvm_info(get_type_name(), "TC2: Allow-list hit/miss and TCON byte burst", UVM_LOW)

                select_probes(1'b1);

                check_list_access(dev32, 1'b1);

                check_list_access(dev32, 1'b0);

                check_burst_boundary(dev32, 32);

                set_i2c_16bit_mode(dev16);

                check_list_access(dev16, 1'b0);

                check_burst_boundary(dev16, 16);

            end

            3: begin

                `uvm_info(get_type_name(), "TC3: Default Region conditions with allow list disabled", UVM_LOW)

                force_allow_list_and_gpio_prot_enable(.i2c_en(0), .aux_en(0), .gpio_en(0));

                select_probes(1'b0, 1'b1); // MODIFY: 為 I2C32 的 TCON 抽寬度 / Randomize I2C32 TCON width

                check_default_access(dev32, 1'b1);

                check_default_access(dev32, 1'b0);

                set_i2c_16bit_mode(dev16);

                check_default_access(dev16, 1'b0);

            end

            4: begin

                `uvm_info(get_type_name(), "TC4: Allow-list lock", UVM_LOW)

                check_lock();

            end

        endcase

        release_eff_mcu_debug_en();

        if (saved_addr_mode && !m_host_top_cfg.i2c_32bit_addr_mode)

            set_i2c_32bit_mode(dev32);

        m_host_top_cfg.i2c_32bit_addr_mode = saved_addr_mode;

        phase.drop_objection(this);

    endtask : run_phase

    local task set_allow_test_entry(input bit enable);

        localparam logic [7:0] CONTROLS_HIGH_BYTE = 8'h03;

        localparam logic [7:0] ALLOW_TEST_ENTRY_MASK = 8'h08;

        mcu_reg_wr_bits_and_rd_check(m_host_top_cfg.access_blocking_page_addr_1,

                                    CONTROLS_HIGH_BYTE, enable << 3, ALLOW_TEST_ENTRY_MASK);

    endtask

    local task set_i2c_32bit_mode(output logic [6:0] dev_addr);

        m_host_top_cfg.i2c_32bit_addr_mode = 1'b1;

        i2c_test_preset();

        rand_i2c_ffm_dev_addr(dev_addr);

    endtask

    local task set_i2c_16bit_mode(output logic [6:0] dev_addr);

        m_host_top_cfg.i2c_32bit_addr_mode = 1'b0;

        set_i2c_16bit_in_32bit_addr();

        dev_addr = m_host_top_cfg.hw_i2c_slv_dev_addr_0;

    endtask

    local function bit is_probe_allowed(input logic [31:0] addr, input bit use_amba);

        if (addr inside {[32'h1001_A500:32'h1001_A7FF]})

            return 1'b0;

        // 避開 GPIO Function、OTP 等特殊 register。

        // Exclude GPIO Function, OTP, and other special registers.

        if (!use_amba && addr inside {

            32'h1000_0216, [32'h1000_03A6:32'h1000_03B1],

            32'h1000_0762, 32'h1000_0766, [32'h1000_0758:32'h1000_0759],

            [32'h1000_1800:32'h1000_1CFF],

            [32'h1000_4500:32'h1000_4503], 32'h1000_4520, 32'h1000_45DF,

            [32'h1000_4546:32'h1000_454C], [32'h1000_4550:32'h1000_4558],

            [32'h1000_45AD:32'h1000_45C8], [32'h1000_4602:32'h1000_460F],

            [32'h1000_47AC:32'h1000_47AF]})

            return 1'b0;

        for (int i = 0; i < (use_amba ? 4 : 1); i++) begin

            if (w1c_addr.exists(addr+i) || wo_addr.exists(addr+i) || ignore_addr.exists(addr+i))

                return 1'b0;

        end

        return 1'b1;

    endfunction

    local task probe_writable_bits(

        input logic [31:0] addr, input bit use_amba,

        output logic [31:0] mask

    );

        logic [31:0] before_data, changed_data, restored_data;

        logic [7:0] before_byte, changed_byte, restored_byte;

        // 透過 MCU 讀原值、寫反值、讀回，再還原。

        // Read, complement, read back, and restore through the MCU.

        if (use_amba) begin

            mcu_word_rd(addr[31:8], addr[7:0], before_data);

            if ($isunknown(before_data)) begin

                mask = '0;

                return;

            end

            mcu_word_wr(addr[31:8], addr[7:0], ~before_data);

            mcu_word_rd(addr[31:8], addr[7:0], changed_data);

            mcu_word_wr(addr[31:8], addr[7:0], before_data);

            mcu_word_rd(addr[31:8], addr[7:0], restored_data);

        end else begin

            mcu_byte_rd(addr[31:8], addr[7:0], before_byte);

            if ($isunknown(before_byte)) begin

                mask = '0;

                return;

            end

            mcu_byte_wr(addr[31:8], addr[7:0], ~before_byte);

            mcu_byte_rd(addr[31:8], addr[7:0], changed_byte);

            mcu_byte_wr(addr[31:8], addr[7:0], before_byte);

            mcu_byte_rd(addr[31:8], addr[7:0], restored_byte);

            before_data = {24'h0, before_byte};

            changed_data = {24'h0, changed_byte};

            restored_data = {24'h0, restored_byte};

        end

        mask = '0;

        if (!$isunknown({before_data, changed_data, restored_data}) &&

            restored_data === before_data)

            mask = before_data ^ changed_data;

    endtask

    local task randomize_non_tcon_probe(

        input non_tcon_region_e region_id, output logic [31:0] addr

    );

        bit random_ok;

        int data_bytes;

        data_bytes = (region_id == MCU_CTRL_REG) ? 1 : 4;

        case (region_id)

            BOOT_LOG: begin

                random_ok = boot_log_set_n9.randomize() with {

                    data_num == 4;

                    byte_num == 4;

                    addr[1:0] == 2'b00;

                };

                addr = boot_log_set_n9.addr;

            end

            AHB_DMA: begin

                random_ok = ahb_dma_set_n9.randomize() with {

                    data_num == 4;

                    byte_num == 4;

                    addr inside {32'h0020_2000, 32'h0020_2004, 32'h0020_2008};

                };

                addr = ahb_dma_set_n9.addr;

            end

            CRC_REG: begin

                random_ok = crc_set_n9.randomize() with {

                    data_num == 4;

                    byte_num == 4;

                    addr inside {32'h0021_2004, 32'h0021_2008};

                };

                addr = crc_set_n9.addr;

            end

            MCU_CTRL_REG: begin

                random_ok = mcu_reg_set_n9.randomize() with {

                    data_num == 1;

                    byte_num == 1;

                };

                addr = mcu_reg_set_n9.addr;

            end

            UART_REG: begin

                // MODIFY: 0C 與 0D 共用同一個 word。 / 0C and 0D share one word.

                random_ok = uart_set_n9.randomize() with {

                    data_num == 4;

                    byte_num == 4;

                    addr inside {32'h1005_000C, 32'h1005_0010};

                };

                addr = uart_set_n9.addr;

            end

            INT_CTRL: begin

                // MODIFY: 只抽指定的對齊起址。 / Select only the specified aligned starts.

                random_ok = int_control_set_n9.randomize() with {

                    data_num == 4;

                    byte_num == 4;

                    addr[1:0] == 2'b00;

                    addr inside {[32'h1005_1014:32'h1005_10FC]};

                };

                addr = int_control_set_n9.addr;

            end

            CRYPTO_REG: begin

                // MODIFY: 整筆存取留在 page 0x1005_24。 / Keep the full access on page 0x1005_24.

                random_ok = crypto_set_n9.randomize() with {

                    data_num == 4;

                    byte_num == 4;

                    addr[1:0] == 2'b00;

                    addr inside {[32'h1005_2400:32'h1005_24FC]};

                };

                addr = crypto_set_n9.addr;

            end

            TIMER_REG: begin

                // MODIFY: 整筆存取落在 offsets 40–4B。 / Keep the full access within offsets 40–4B.

                random_ok = timer_set_n9.randomize() with {

                    data_num == 4;

                    byte_num == 4;

                    addr inside {32'h1005_4040, 32'h1005_4044, 32'h1005_4048};

                };

                addr = timer_set_n9.addr;

            end

            default: `uvm_fatal(get_type_name(), "Unknown non-TCON region")

        endcase

        if (!random_ok || $isunknown(addr) ||

            addr < NON_TCON_RANGES[region_id][0] ||

            addr > NON_TCON_RANGES[region_id][1] - (data_bytes - 1))

            `uvm_fatal(get_type_name(), $sformatf("Cannot randomize access in %s", region_id.name()))

    endtask

    local task select_probes(input bit select_burst, input bit randomize_tcon_amba = 0);

        logic [31:0] candidate, mask;

        bit found, use_amba;

        set_mcu_scb_compare(0);

        foreach (non_tcon_probe[i]) begin

            use_amba = (i != MCU_CTRL_REG);

            found = 1'b0;

            repeat (MAX_PROBE_TRIES) begin

                randomize_non_tcon_probe(non_tcon_region_e'(i), candidate);

                if (!is_probe_allowed(candidate, use_amba))

                    continue;

                probe_writable_bits(candidate, use_amba, mask);

                if (mask != 0) begin

                    non_tcon_probe[i] = candidate;

                    found = 1'b1;

                    break;

                end

            end

            if (!found)

                `uvm_fatal(get_type_name(),

                           $sformatf("No writable non-TCON probe for region index %0d", i))

        end

        foreach (tcon_probe[i]) begin

            if (i != PAGE_45_RANGE)

                select_tcon_probe(i, randomize_tcon_amba ? bit'($urandom_range(1, 0)) : 1'b0);

        end

        if (select_burst)

            select_burst_probe();

        set_mcu_scb_compare(1);

    endtask

    local function void collect_tcon_candidates(

        input logic [31:0] first_addr, last_addr,

        input int byte_count,

        ref logic [31:0] candidates[$],

        input bit use_amba = 0

    );

        logic [31:0] low_addr, high_addr;

        bit eligible;

        low_addr = (first_addr > tcon_reg_set_n9.tcon_reg_addr_st)

                 ? first_addr : tcon_reg_set_n9.tcon_reg_addr_st;

        high_addr = (last_addr < tcon_reg_set_n9.tcon_reg_addr_ed)

                  ? last_addr : tcon_reg_set_n9.tcon_reg_addr_ed;

        if (low_addr > high_addr || (high_addr - low_addr + 1) < byte_count)

            return;

        for (logic [31:0] addr = low_addr; addr <= high_addr - (byte_count - 1); addr++) begin

            if (!(addr[31:8] inside {

                [24'h100000:24'h100014], [24'h100018:24'h10001C], 24'h100027,

                [24'h100030:24'h100042], [24'h100045:24'h100047], 24'h10004E,

                24'h100052, [24'h100055:24'h100067]

            }) || (int'(addr[7:0]) + byte_count > 256))

                continue;

            if (use_amba && addr[1:0] != 2'b00)

                continue;

            // 每個 byte 都套用排除清單，避免 word 跨進 GPIO register。

            // Filter each byte so a word access cannot overlap an excluded GPIO register.

            eligible = 1'b1;

            for (int i = 0; i < byte_count; i++) begin

                if (tcon_protected_addr.exists(addr+i) || !is_probe_allowed(addr+i, 1'b0)) begin

                    eligible = 1'b0;

                    break;

                end

            end

            if (eligible)

                candidates.push_back(addr);

        end

    endfunction

    local task select_burst_probe();

        logic [31:0] candidates[$];

        logic [31:0] mask;

        bit writable;

        int tries;

        collect_tcon_candidates(32'h1000_0000, 32'h1000_00FF, BURST_LEN, candidates);

        collect_tcon_candidates(32'h1000_3000, 32'h1000_42FF, BURST_LEN, candidates);

        if (candidates.size() == 0)

            `uvm_fatal(get_type_name(), "TC2: No eligible four-byte TCON burst window after address filtering")

        candidates.shuffle();

        tries = 0;

        foreach (candidates[i]) begin

            if (tries == MAX_PROBE_TRIES)

                break;

            tries++;

            burst_addr = candidates[i];

            writable = 1'b1;

            foreach (burst_rw_mask[j]) begin

                probe_writable_bits(burst_addr+j, 1'b0, mask);

                burst_rw_mask[j] = mask[7:0];

                if (burst_rw_mask[j] == 0) begin

                    writable = 1'b0;

                    break;

                end

            end

            if (writable)

                return;

        end

        `uvm_fatal(get_type_name(),

                   $sformatf("TC2: No writable TCON burst window after %0d probes (%0d eligible)",

                             tries, candidates.size()))

    endtask

    local task select_tcon_probe(input int range_index, input bit use_amba);

        logic [31:0] candidates[$];

        logic [31:0] mask, first_addr, last_addr;

        logic [31:0] byte_mask; // MODIFY: 確認共用位址也能走 byte path / Check the shared address in byte mode

        int tries;

        first_addr = TCON_RANGES[range_index].first_addr;

        last_addr = TCON_RANGES[range_index].last_addr;

        collect_tcon_candidates(first_addr, last_addr,

                                use_amba ? 4 : 1, candidates, use_amba);

        if (candidates.size() == 0)

            `uvm_fatal(get_type_name(),

                       $sformatf("No eligible TCON address in %08h-%08h amba=%0b",

                                 first_addr, last_addr, use_amba))

        candidates.shuffle();

        tries = 0;

        foreach (candidates[i]) begin

            if (tries == MAX_PROBE_TRIES)

                break;

            tries++;

            probe_writable_bits(candidates[i], use_amba, mask);

            if (mask != 0) begin

                // MODIFY: Word 有可寫 bit 時，另外確認起始 byte 也可寫，供 I2C16 使用。

                // MODIFY: If the word is writable, verify the first byte separately for I2C16.

                if (use_amba) begin

                    probe_writable_bits(candidates[i], 1'b0, byte_mask);

                    if (byte_mask == '0)

                        continue;

                end

                tcon_probe[range_index] = candidates[i];

                tcon_use_amba[range_index] = use_amba;

                `uvm_info(get_type_name(),

                          $sformatf("TCON range %08h-%08h selected addr=%08h amba32=%0b mask=%08h",

                                    first_addr, last_addr, candidates[i], use_amba, mask),

                          UVM_LOW)

                return;

            end

        end

        `uvm_fatal(get_type_name(),

                   $sformatf("No writable TCON probe in %08h-%08h amba32=%0b after %0d probes (%0d eligible)",

                             first_addr, last_addr, use_amba, tries, candidates.size()))

    endtask

    local task program_probe_entries(input bit non_tcon, input bit hit);

        logic [31:0] probe_addrs[$];

        address_list_entry entries[];

        bit entry_uses_amba;

        if (!hit)

            probe_addrs.push_back(non_tcon ? tcon_probe[0] : non_tcon_probe[0]);

        else if (non_tcon) begin

            foreach (non_tcon_probe[i])

                probe_addrs.push_back(non_tcon_probe[i]);

        end else begin

            foreach (tcon_probe[i]) begin

                if (i != PAGE_45_RANGE)

                    probe_addrs.push_back(tcon_probe[i]);

            end

        end

        entries = new[probe_addrs.size()];

        foreach (entries[i]) begin

            entry_uses_amba = hit ? (non_tcon && i != MCU_CTRL_REG) : !non_tcon;

            entries[i] = new();

            entries[i].start_addr = probe_addrs[i];

            entries[i].end_addr = probe_addrs[i] + (entry_uses_amba ? 3 : 0);

        end

        i2c_allow_list_config(entries.size(), entries);

    endtask

    local task check_list_access(input logic [6:0] dev_addr, input bit non_tcon);

        force_eff_mcu_debug_en(1'b0);

        program_probe_entries(non_tcon, 1'b1);

        check_probe_group(dev_addr, non_tcon, 1'b1, "TC2 HIT at DEBUG=0");

        program_probe_entries(non_tcon, 1'b0);

        check_probe_group(dev_addr, non_tcon, 1'b0, "TC2 MISS at DEBUG=0");

        force_eff_mcu_debug_en(1'b1);

        check_probe_group(dev_addr, non_tcon, 1'b1, "TC2 MISS at DEBUG=1");

    endtask

    local task check_default_access(input logic [6:0] dev_addr, input bit non_tcon);

        force_eff_mcu_debug_en(1'b1);

        set_allow_test_entry(1'b0);

        check_probe_group(dev_addr, non_tcon, 1'b1, "TC3 DEBUG=1 ENTRY=0");

        force_eff_mcu_debug_en(1'b0);

        check_probe_group(dev_addr, non_tcon, 1'b0, "TC3 DEBUG=0 ENTRY=0");

        force_eff_mcu_debug_en(1'b1);

        set_allow_test_entry(1'b1);

        force_eff_mcu_debug_en(1'b0);

        check_probe_group(dev_addr, non_tcon, 1'b0, "TC3 DEBUG=0 ENTRY=1", 1'b1);

        force_eff_mcu_debug_en(1'b1);

        set_allow_test_entry(1'b0);

    endtask

    local task check_probe_group(

        input logic [6:0] dev_addr, input bit non_tcon,

        input bit write_allowed, input string label,

        input bit allow_test_entry = 0

    );

        if (non_tcon) begin

            foreach (non_tcon_probe[i])

                check_single_probe(dev_addr, non_tcon_probe[i],

                                   (i != MCU_CTRL_REG), write_allowed, label);

        end else begin

            foreach (tcon_probe[i]) begin

                if (i != PAGE_45_RANGE) begin

                    // MODIFY: I2C32 採用抽到的寬度，I2C16 一律傳 0。

                    // MODIFY: Use the selected width in I2C32 and force byte data in I2C16.

                    check_single_probe(dev_addr, tcon_probe[i],

                                       m_host_top_cfg.i2c_32bit_addr_mode && tcon_use_amba[i],

                                       write_allowed ||

                                           (allow_test_entry && TCON_RANGES[i].allow_test_entry),

                                       label);

                end

            end

        end

    endtask

    local task check_single_probe(

        input logic [6:0] dev_addr, input logic [31:0] addr, input bit use_amba,

        input bit write_allowed, input string label

    );

        `uvm_info(get_type_name(),

                  $sformatf("%s dev=%02h addr=%08h amba=%0b write_allowed=%0b",

                            label, dev_addr, addr, use_amba, write_allowed),

                  UVM_LOW)

        if (write_allowed)

            i2c_write_valid_check(dev_addr, addr, use_amba);

        else

            i2c_write_fail_check(dev_addr, addr, use_amba);

        i2c_read_valid_check(dev_addr, addr, use_amba);

    endtask

    local task check_burst_boundary(input logic [6:0] dev_addr, input int addr_bits);

        address_list_entry entries[];

        byte payload[$];

        logic [31:0] addr;

        logic [7:0] before_data[BURST_LEN];

        logic [7:0] expected, mcu_rdata, i2c_rdata;

        // 只放行中間兩個 byte，預期順序為擋、放、放、擋。

        // Allow only the middle two bytes. Expect block, allow, allow, block.

        entries = new[1];

        entries[0] = new();

        entries[0].start_addr = burst_addr + 1;

        entries[0].end_addr = burst_addr + 2;

        i2c_allow_list_config(entries.size(), entries);

        force_eff_mcu_debug_en(1'b0);

        set_mcu_scb_compare(0);

        set_i2c_scb_compare(0);

        `uvm_info(get_type_name(),

                  $sformatf("TC2 I2C%0d burst base=%08h START=%08h END=%08h",

                            addr_bits, burst_addr, entries[0].start_addr, entries[0].end_addr),

                  UVM_LOW)

        foreach (before_data[i]) begin

            addr = burst_addr + i;

            mcu_byte_rd(addr[31:8], addr[7:0], before_data[i]);

            if ($isunknown(before_data[i]))

                `uvm_fatal(get_type_name(), $sformatf("Unknown burst baseline addr=%08h", addr))

            payload.push_back(byte'(before_data[i] ^ burst_rw_mask[i]));

        end

        m_i2c_seq.i2c_sequential_byte_write(dev_addr, burst_addr, BURST_LEN,

                                            payload[0:BURST_LEN-1]);

        #20us;

        foreach (before_data[i]) begin

            addr = burst_addr + i;

            expected = is_in_allow_list(addr, entries.size(), entries) ? payload[i] : before_data[i];

            mcu_byte_rd(addr[31:8], addr[7:0], mcu_rdata);

            i2c_byte_rd(dev_addr, addr, i2c_rdata);

            if ((mcu_rdata & burst_rw_mask[i]) !== (expected & burst_rw_mask[i]) ||

                (i2c_rdata & burst_rw_mask[i]) !== (expected & burst_rw_mask[i]))

                `uvm_error(get_type_name(),

                           $sformatf("TC2 I2C%0d burst addr=%08h sent=%02h exp=%02h MCU=%02h I2C=%02h mask=%02h",

                                     addr_bits, addr, payload[i], expected,

                                     mcu_rdata, i2c_rdata, burst_rw_mask[i]))

            mcu_byte_wr(addr[31:8], addr[7:0], before_data[i]);

        end

        set_i2c_scb_compare(1);

        set_mcu_scb_compare(1);

    endtask

    local task check_lock();

        address_list_entry entries[];

        entries = new[4];

        foreach (entries[i]) begin

            entries[i] = new();

            entries[i].start_addr = 32'h1000_0D10 + 8*i;

            entries[i].end_addr = entries[i].start_addr + 3;

        end

        i2c_allow_list_config(entries.size(), entries);

        verify_multi_allow_list_lock();

    endtask

    virtual task verify_multi_allow_list_lock();

        logic [31:0] lock_addr, protected_addr[$];

        lock_addr = {m_host_top_cfg.access_blocking_page_addr_1, 8'h48};

        protected_addr.push_back({m_host_top_cfg.access_blocking_page_addr_1, 8'h4C});

        for (int b = 0; b <= 8'hFF - 8'h50; b++)

            protected_addr.push_back({m_host_top_cfg.access_blocking_page_addr_1, 8'h50} + b);

        for (int b = 0; b < 8'h4F; b++)

            protected_addr.push_back({m_host_top_cfg.access_blocking_page_addr_2, 8'h00} + b);

        mcu_rw_and_rw_after_lock_and_lock_w1s_check(

            lock_addr, 0, protected_addr, '{8'b0011_1111}

        );

    endtask : verify_multi_allow_list_lock

endclass