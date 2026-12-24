localparam int I2C_ALLOW_LIST_SLOTS = 32; // MODIFY
localparam logic [31:0] I2C_ALLOW_FILL_BASE = 32'h1000_6800; // MODIFY

// TC2: inside check_list_access()
program_random_allow_list_slots(2, entries); // MODIFY

// TC3: inside check_burst_boundary()
program_random_allow_list_slots(3, entries); // MODIFY



// Checks I2C read/write permissions for TCON and other Host regions, allow-list boundaries, and locking. Start at case (tc) in run_phase.
class i2c_rw_tcon_page_access_block_and_lock_test extends host_i2c_base_test;
    `uvm_component_utils(i2c_rw_tcon_page_access_block_and_lock_test)

    typedef struct packed {
        logic [31:0] first_addr;
        logic [31:0] last_addr;
        bit allow_test_entry;
    } tcon_range_t;

    // Each row holds the start address, inclusive last byte address, and whether ALLOW_TEST_ENTRY affects the range. TC1 tests page 45 separately.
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
        '{32'h1000_5600, 32'h1000_67FF, 1'b0} // Include page 56 slices.
    };

    typedef enum int {BOOT_LOG, AHB_DMA, CRC_REG, MCU_CTRL_REG, UART_REG, INT_CTRL, CRYPTO_REG, TIMER_REG} non_tcon_region_e;
    localparam int NUM_NON_TCON_REGIONS = int'(TIMER_REG) + 1;
    // The upper bound is the last covered byte. A four-byte access spans addr through addr+3, and all four bytes must fit.
    localparam logic [31:0] NON_TCON_RANGES[NUM_NON_TCON_REGIONS][2] = '{
        '{32'h0020_0000, 32'h0020_0FFF},
        '{32'h0020_2000, 32'h0020_200E}, // AHB_DMA byte range
        '{32'h0021_2002, 32'h0021_200D}, // CRC_REG byte range
        '{32'h1001_F530, 32'h1001_F5D8}, // MCU register probe envelope.
        '{32'h1005_0000, 32'h1005_0FFF},
        '{32'h1005_1000, 32'h1005_1FFF},
        '{32'h1005_2000, 32'h1005_3FFF},
        '{32'h1005_4000, 32'h1005_4FFF}
    };
    // Exact probe windows. Each entire access must fit inside a window.
    localparam logic [31:0] TCON_PROBE_WINDOWS[30][2] = '{
        '{32'h1000_0003, 32'h1000_0006},
        '{32'h1000_0008, 32'h1000_000B},
        '{32'h1000_002B, 32'h1000_002E},
        '{32'h1000_0064, 32'h1000_0067},
        '{32'h1000_0210, 32'h1000_0214}, // Narrow page 02 offsets to 10-14.
        '{32'h1000_023A, 32'h1000_0247}, // Add page 02 offsets 3A-47.
        '{32'h1000_027A, 32'h1000_0280},
        '{32'h1000_0402, 32'h1000_0406},
        '{32'h1000_0799, 32'h1000_07A0},
        '{32'h1000_07B2, 32'h1000_07BF},
        '{32'h1000_0ABF, 32'h1000_0AC3},
        '{32'h1000_0B05, 32'h1000_0B08},
        '{32'h1000_0BA8, 32'h1000_0BAF},
        '{32'h1000_0D00, 32'h1000_0D08},
        '{32'h1000_3219, 32'h1000_322B},
        '{32'h1000_3243, 32'h1000_3257},
        '{32'h1000_3361, 32'h1000_336A},
        '{32'h1000_33A0, 32'h1000_33B7},
        '{32'h1000_4200, 32'h1000_4229},
        '{32'h1000_4240, 32'h1000_4269},
        '{32'h1000_4500, 32'h1000_45FF},
        '{32'h1000_4650, 32'h1000_46AF},
        '{32'h1000_5200, 32'h1000_5206},
        '{32'h1000_5212, 32'h1000_5218},
        '{32'h1000_5236, 32'h1000_523F},
        '{32'h1000_524E, 32'h1000_5255},
        '{32'h1000_5600, 32'h1000_5605},
        '{32'h1000_5608, 32'h1000_560D},
        '{32'h1000_5610, 32'h1000_5615},
        '{32'h1000_5800, 32'h1000_67FF}
    };

    typedef enum int {
        BURST_ALLOW_BLOCK, BURST_BLOCK_ALLOW, BURST_ALL_ALLOW, BURST_ALL_BLOCK,
        BURST_OVERLAP, BURST_GAP, BURST_BLOCK_ALLOW_BLOCK
    } burst_pattern_e;
    // Limit both modes by byte count for this regression.
    localparam int MAX_I2C16_BURST_BYTES = 8;
    localparam int MAX_I2C32_BURST_BYTES = 16;
    localparam int MAX_PROBE_TRIES = 128;
    localparam int I2C_ALLOW_LIST_SLOTS = 32; // MODIFY
    localparam logic [31:0] I2C_ALLOW_FILL_BASE = 32'h1000_6800; // MODIFY: Outside all probe ranges.
    localparam int PAGE_45_RANGE = 6;

    bit tcon_protected_addr[bit [31:0]];
    logic [31:0] tcon_probe[$size(TCON_RANGES)];
    // Stores the data-width choice per TCON range and reuses it across permission conditions and I2C address modes.
    bit tcon_use_amba[$size(TCON_RANGES)];
    logic [31:0] non_tcon_probe[NUM_NON_TCON_REGIONS];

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

        // Use +TC=1 through +TC=5 to select a scenario. Without it, the test randomly selects one TC.
        if (!$value$plusargs("TC=%d", tc))
            tc = $urandom_range(5, 1);
        if (!(tc inside {[1:5]}))
            `uvm_fatal(get_type_name(), "Use +TC=1, 2, 3, 4, or 5")

        // Use normal initialization for page 45 and the other ranges.
        mcu_test_preset();

        set_i2c_32bit_mode(dev32);
        #100us;
        force_eff_mcu_debug_en(1'b1);
        if (tc != 5) begin
            // Build a lookup of protected addresses from the class so TCON candidate selection can skip them.
            foreach (tcon_reg_set_n9.protected_reg[i])
                tcon_protected_addr[tcon_reg_set_n9.protected_reg[i]] = 1'b1;
        end

        case (tc)
            1: check_allow_test_entry_access(dev32);
            // Single accesses share one allow list.
            2: check_list_access(dev32);
            // Draw one burst pattern, length and address mode.
            3: begin
                if ($urandom_range(1, 0)) begin
                    set_i2c_16bit_mode(dev16);
                    check_burst_boundary(dev16, 16);
                end else begin
                    check_burst_boundary(dev32, 32);
                end
            end
            // Move the default-region test to TC4.
            4: begin
                `uvm_info(get_type_name(), "TC4: Default region with allow list disabled", UVM_LOW)
                force_allow_list_and_gpio_prot_enable(.i2c_en(0), .aux_en(0), .gpio_en(0));
                set_allow_test_entry(1'b0);
                select_default_probes();
                check_default_access(dev32, 1'b1);
                check_default_access(dev32, 1'b0);
                set_i2c_16bit_mode(dev16);
                check_default_access(dev16, 1'b0);
            end
            // Move the lock test to TC5.
            5: begin
                `uvm_info(get_type_name(), "TC5: Allow-list lock", UVM_LOW)
                check_lock();
            end
        endcase

        release_eff_mcu_debug_en();
        if (saved_addr_mode && !m_host_top_cfg.i2c_32bit_addr_mode)
            set_i2c_32bit_mode(dev32);
        m_host_top_cfg.i2c_32bit_addr_mode = saved_addr_mode;
        phase.drop_objection(this);
    endtask : run_phase

    // Pick one writable probe per TCON range controlled by ALLOW_TEST_ENTRY.
    local task check_allow_test_entry_access(input logic [6:0] dev32);
        logic [6:0] dev_addr;
        bit use_amba;
        string label;

        `uvm_info(get_type_name(), "TC1: ALLOW_TEST_ENTRY write permission", UVM_LOW)
        force_allow_list_and_gpio_prot_enable(.i2c_en(0), .aux_en(0), .gpio_en(0));

        force_eff_mcu_debug_en(1'b1);
        set_mcu_scb_compare(0);
        foreach (tcon_probe[i]) begin
            if (TCON_RANGES[i].allow_test_entry)
                select_tcon_probe(i, bit'($urandom_range(1, 0)), 1'b1);
        end
        set_mcu_scb_compare(1);

        dev_addr = dev32;
        for (int addr_bits = 32; addr_bits >= 16; addr_bits -= 16) begin
            if (addr_bits == 16)
                set_i2c_16bit_mode(dev_addr);

            // Enable DEBUG while programming ENTRY. All I2C checks run with DEBUG=0.
            for (int entry = 0; entry <= 1; entry++) begin
                force_eff_mcu_debug_en(1'b1);
                set_allow_test_entry(bit'(entry));
                force_eff_mcu_debug_en(1'b0);

                label = $sformatf("TC1 I2C%0d DEBUG=0 ENTRY=%0d", addr_bits, entry);
                foreach (tcon_probe[i]) begin
                    if (TCON_RANGES[i].allow_test_entry) begin
                        use_amba = (addr_bits == 32) && tcon_use_amba[i];
                        check_single_probe(dev_addr, tcon_probe[i], use_amba, bit'(entry), label);
                    end
                end
            end
        end

        force_eff_mcu_debug_en(1'b1);
        set_allow_test_entry(1'b0);
    endtask

    // The MCU writes bit 3 of the control register's high byte and verifies it through the existing readback helper.
    local task set_allow_test_entry(input bit enable);
        localparam logic [7:0] CONTROLS_HIGH_BYTE = 8'h03;
        localparam logic [7:0] ALLOW_TEST_ENTRY_MASK = 8'h08;

        mcu_reg_wr_bits_and_rd_check(m_host_top_cfg.access_blocking_page_addr_1, CONTROLS_HIGH_BYTE, enable << 3, ALLOW_TEST_ENTRY_MASK);
    endtask

    // This changes the internal I2C address length. The data width is selected through use_amba in the check task.
    local task set_i2c_32bit_mode(output logic [6:0] dev_addr);
        m_host_top_cfg.i2c_32bit_addr_mode = 1'b1;
        i2c_test_preset();
        rand_i2c_ffm_dev_addr(dev_addr);
    endtask

    // After selecting 16-bit internal addressing, use the hardware-configured I2C slave address 0.
    local task set_i2c_16bit_mode(output logic [6:0] dev_addr);
        m_host_top_cfg.i2c_32bit_addr_mode = 1'b0;
        set_i2c_16bit_in_32bit_addr();
        dev_addr = m_host_top_cfg.hw_i2c_slv_dev_addr_0;
    endtask

    // Exclude known special addresses and bytes listed as W1C, write-only, or ignored so later read/write checks have a predictable baseline.
    local function bit is_probe_allowed(input logic [31:0] addr, input bit use_amba);
        if (addr inside {[32'h1001_A500:32'h1001_A7FF]})
            return 1'b0;
        if (!use_amba && addr inside {
            32'h1000_0216, [32'h1000_021C:32'h1000_021F],
            [32'h1000_03A6:32'h1000_03B3],
            [32'h1000_4544:32'h1000_454C], [32'h1000_4550:32'h1000_4558],
            [32'h1000_45AC:32'h1000_45CB], [32'h1000_4600:32'h1000_460F],
            [32'h1000_451C:32'h1000_452F], [32'h1000_453C:32'h1000_453F],
            [32'h1000_45DC:32'h1000_45DF],
            [32'h1000_0758:32'h1000_0759], 32'h1000_0762, 32'h1000_0766,
            [32'h1000_1800:32'h1000_1CFF], [32'h1000_4500:32'h1000_4503],
            [32'h1000_47AC:32'h1000_47AF]})
            return 1'b0;
        for (int i = 0; i < (use_amba ? 4 : 1); i++) begin
            if (w1c_addr.exists(addr+i) || wo_addr.exists(addr+i) || ignore_addr.exists(addr+i))
                return 1'b0;
        end
        return 1'b1;
    endfunction

    // Read the baseline through the MCU, try its complement, read back the changes, then restore the baseline. When restoration is confirmed, XOR identifies the bits that changed.
    local task probe_writable_bits(
        input logic [31:0] addr, input bit use_amba,
        output logic [31:0] mask
    );
        logic [31:0] before_data, changed_data, restored_data;
        logic [7:0] before_byte, changed_byte, restored_byte;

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
            mcu_reg_rd_host(addr[31:8], addr[7:0], before_byte);
            if ($isunknown(before_byte)) begin
                mask = '0;
                return;
            end
            mcu_reg_wr_host(addr[31:8], addr[7:0], ~before_byte);
            mcu_reg_rd_host(addr[31:8], addr[7:0], changed_byte);
            mcu_reg_wr_host(addr[31:8], addr[7:0], before_byte);
            mcu_reg_rd_host(addr[31:8], addr[7:0], restored_byte);
            before_data = {24'h0, before_byte};
            changed_data = {24'h0, changed_byte};
            restored_data = {24'h0, restored_byte};
        end
        mask = '0;
        if (!$isunknown({before_data, changed_data, restored_data}) && restored_data === before_data)
            mask = before_data ^ changed_data;
    endtask

    local task randomize_non_tcon_probe(input non_tcon_region_e region_id, output logic [31:0] addr);
        bit random_ok;
        int data_bytes;
        data_bytes = (region_id == MCU_CTRL_REG) ? 1 : 4;
        // Most non-TCON regions select a four-byte-aligned word start. MCU_CTRL_REG uses the byte path and allows single-byte addresses.
        case (region_id)
            BOOT_LOG: begin
                random_ok = boot_log_set_n9.randomize() with { data_num == 4; byte_num == 4; addr[1:0] == 0; };
                addr = boot_log_set_n9.addr;
            end
            AHB_DMA: begin
                random_ok = ahb_dma_set_n9.randomize() with { data_num == 4; byte_num == 4; addr inside {32'h0020_2000, 32'h0020_2004, 32'h0020_2008}; };
                addr = ahb_dma_set_n9.addr;
            end
            CRC_REG: begin
                random_ok = crc_set_n9.randomize() with { data_num == 4; byte_num == 4; addr inside {32'h0021_2004, 32'h0021_2008}; };
                addr = crc_set_n9.addr;
            end
            MCU_CTRL_REG: begin
                // Use only the specified F5 byte slices.
                random_ok = mcu_reg_set_n9.randomize() with {
                    data_num == 1;
                    byte_num == 1;
                    addr inside {
                        [32'h1001_F530:32'h1001_F536], [32'h1001_F538:32'h1001_F53B],
                        [32'h1001_F548:32'h1001_F54B], [32'h1001_F558:32'h1001_F55F],
                        [32'h1001_F570:32'h1001_F576], [32'h1001_F5D4:32'h1001_F5D8]
                    };
                };
                addr = mcu_reg_set_n9.addr;
            end
            UART_REG: begin
                random_ok = uart_set_n9.randomize() with {
                    data_num == 4;
                    byte_num == 4;
                    addr inside {32'h1005_000C, 32'h1005_0010};
                };
                addr = uart_set_n9.addr;
            end
            INT_CTRL: begin
                random_ok = int_control_set_n9.randomize() with {
                    data_num == 4;
                    byte_num == 4;
                    addr[1:0] == 2'b00;
                    addr inside {[32'h1005_1014:32'h1005_10FC]};
                };
                addr = int_control_set_n9.addr;
            end
            CRYPTO_REG: begin
                random_ok = crypto_set_n9.randomize() with {
                    data_num == 4;
                    byte_num == 4;
                    addr[1:0] == 2'b00;
                    addr inside {[32'h1005_2400:32'h1005_24FC]};
                };
                addr = crypto_set_n9.addr;
            end
            TIMER_REG: begin
                random_ok = timer_set_n9.randomize() with {
                    data_num == 4;
                    byte_num == 4;
                    addr inside {32'h1005_4040, 32'h1005_4044, 32'h1005_4048};
                };
                addr = timer_set_n9.addr;
            end
            default: `uvm_fatal(get_type_name(), "Unknown non-TCON region")
        endcase
        // Check the randomize result, verify that the address is known, and ensure the whole access fits inside the byte range.
        if (!random_ok || $isunknown(addr) ||
            addr < NON_TCON_RANGES[region_id][0] || addr > NON_TCON_RANGES[region_id][1] - (data_bytes - 1))
            `uvm_fatal(get_type_name(), $sformatf("Cannot randomize access in %s", region_id.name()))
    endtask

    // TC2 probes only the selected non-TCON regions. TC4 probes every region.
    local task select_non_tcon_probe(input int region_index);
        logic [31:0] candidate, mask;
        bit use_amba;
        non_tcon_region_e region_id;

        use_amba = (region_index != MCU_CTRL_REG);
        region_id = non_tcon_region_e'(region_index);
        repeat (MAX_PROBE_TRIES) begin
            randomize_non_tcon_probe(region_id, candidate);
            if (!is_probe_allowed(candidate, use_amba))
                continue;
            probe_writable_bits(candidate, use_amba, mask);
            if (mask != 0) begin
                non_tcon_probe[region_index] = candidate;
                return;
            end
        end
        `uvm_fatal(get_type_name(), $sformatf("No writable non-TCON probe in %s", region_id.name()))
    endtask

    local task select_default_probes();
        bit use_amba;

        set_mcu_scb_compare(0);
        foreach (non_tcon_probe[i])
            select_non_tcon_probe(i);

        foreach (tcon_probe[i]) begin
            if (i == PAGE_45_RANGE)
                continue;
            use_amba = 1'b0;
            if (TCON_RANGES[i].first_addr != 32'h1000_0000)
                use_amba = bit'($urandom_range(1, 0));
            select_tcon_probe(i, use_amba, 1'b1);
        end
        set_mcu_scb_compare(1);
    endtask

    // The full word or burst must fit within one specified window and one page.
    local function void collect_tcon_candidates(
        input logic [31:0] first_addr, last_addr,
        input int byte_count,
        ref logic [31:0] candidates[$],
        input bit use_amba = 0
    );
        logic [31:0] low_addr, high_addr, win_low, win_high;
        bit eligible;

        low_addr = (first_addr > tcon_reg_set_n9.tcon_reg_addr_st)
                 ? first_addr : tcon_reg_set_n9.tcon_reg_addr_st;
        high_addr = (last_addr < tcon_reg_set_n9.tcon_reg_addr_ed)
                  ? last_addr : tcon_reg_set_n9.tcon_reg_addr_ed;
        foreach (TCON_PROBE_WINDOWS[w]) begin
            win_low = (low_addr > TCON_PROBE_WINDOWS[w][0]) ? low_addr : TCON_PROBE_WINDOWS[w][0];
            win_high = (high_addr < TCON_PROBE_WINDOWS[w][1]) ? high_addr : TCON_PROBE_WINDOWS[w][1];
            if (win_low > win_high || win_high - win_low + 1 < byte_count)
                continue;

            for (logic [31:0] addr = win_low; addr <= win_high - (byte_count - 1); addr++) begin
                if ((use_amba && addr[1:0] != 2'b00) ||
                    int'(addr[7:0]) + byte_count > 256)
                    continue;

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
        end
    endfunction

    local task select_tcon_probe(
        input int range_index, input bit use_amba, input bit allow_byte_fallback = 0
    );
        logic [31:0] candidates[$];
        logic [31:0] mask, byte_mask, first_addr, last_addr;
        int tries;
        bit probe_amba;

        first_addr = TCON_RANGES[range_index].first_addr;
        last_addr = TCON_RANGES[range_index].last_addr;
        probe_amba = use_amba;
        do begin
            candidates.delete();
            collect_tcon_candidates(first_addr, last_addr,
                                    probe_amba ? 4 : 1, candidates, probe_amba);
            candidates.shuffle();
            tries = 0;
            foreach (candidates[i]) begin
                if (tries == MAX_PROBE_TRIES)
                    break;
                tries++;
                probe_writable_bits(candidates[i], probe_amba, mask);
                if (mask == '0)
                    continue;

                if (probe_amba) begin
                    probe_writable_bits(candidates[i], 1'b0, byte_mask);
                    if (byte_mask == '0)
                        continue;
                end

                tcon_probe[range_index] = candidates[i];
                tcon_use_amba[range_index] = probe_amba;
                `uvm_info(get_type_name(),
                          $sformatf("TCON range %08h-%08h selected addr=%08h amba32=%0b mask=%08h",
                                    first_addr, last_addr, candidates[i], probe_amba, mask), UVM_LOW)
                return;
            end

            if (!probe_amba || !allow_byte_fallback)
                break;
            // TC1 and TC4 can fall back to byte access to keep checking the region's permissions.
            `uvm_warning(get_type_name(),
                         $sformatf("No shared AMBA/byte probe in %08h-%08h after %0d tries, retrying byte mode",
                                   first_addr, last_addr, tries))
            probe_amba = 1'b0;
        end while (1);

        `uvm_fatal(get_type_name(),
                   $sformatf("No writable TCON probe in %08h-%08h amba32=%0b after %0d probes (%0d eligible)",
                             first_addr, last_addr, probe_amba, tries, candidates.size()))
    endtask

    // Use the original approach of classifying each single access against all entries.
    // MODIFY: Place the real entries at random indices in the active hardware prefix.
    local task program_random_allow_list_slots(
        input int tc,
        input address_list_entry active_entries[]
    );
        int slots[$];
        int last_slot;
        address_list_entry programmed_entries[];

        if (active_entries.size() < 1 || active_entries.size() > I2C_ALLOW_LIST_SLOTS)
            `uvm_fatal(get_type_name(), "Invalid number of active I2C allow-list entries")

        for (int slot = 0; slot < I2C_ALLOW_LIST_SLOTS; slot++)
            slots.push_back(slot);
        slots.shuffle();

        last_slot = slots[0];
        foreach (active_entries[i]) begin
            if (slots[i] > last_slot)
                last_slot = slots[i];
        end

        programmed_entries = new[last_slot + 1];
        foreach (active_entries[i]) begin
            programmed_entries[slots[i]] = active_entries[i];
            `uvm_info(get_type_name(),
                      $sformatf("TC%0d allow-list slot=%0d START=%08h END=%08h NUM_ENTRIES=%0d",
                                tc, slots[i], active_entries[i].start_addr,
                                active_entries[i].end_addr, programmed_entries.size()), UVM_LOW)
        end

        foreach (programmed_entries[i]) begin
            if (programmed_entries[i] == null) begin
                programmed_entries[i] = new();
                programmed_entries[i].start_addr = I2C_ALLOW_FILL_BASE + 4 * i;
                programmed_entries[i].end_addr = programmed_entries[i].start_addr + 32'd3;
            end
        end

        i2c_allow_list_config(programmed_entries.size(), programmed_entries);
    endtask

    local task check_list_access(input logic [6:0] dev32);
        int tcon_indices[$], non_tcon_indices[$];
        address_list_entry entries[];
        logic [31:0] addr;
        logic [6:0] dev16;
        bit use_amba, hit;

        foreach (tcon_probe[i]) begin
            if (i != PAGE_45_RANGE)
                tcon_indices.push_back(i);
        end
        foreach (non_tcon_probe[i])
            non_tcon_indices.push_back(i);
        tcon_indices.shuffle();
        non_tcon_indices.shuffle();

        set_allow_test_entry(1'b0);
        set_mcu_scb_compare(0);
        for (int i = 0; i < 2; i++) begin
            select_tcon_probe(tcon_indices[i], 1'b0);
            select_non_tcon_probe(non_tcon_indices[i]);
        end
        set_mcu_scb_compare(1);

        entries = new[2];
        entries[0] = new();
        entries[0].start_addr = {tcon_probe[tcon_indices[0]][31:2], 2'b00};
        entries[0].end_addr = entries[0].start_addr + 32'd3;
        entries[1] = new();
        entries[1].start_addr = {non_tcon_probe[non_tcon_indices[0]][31:2], 2'b00};
        entries[1].end_addr = entries[1].start_addr + 32'd3;
        program_random_allow_list_slots(2, entries); // MODIFY

        force_eff_mcu_debug_en(1'b0);
        for (int i = 0; i < 2; i++) begin
            addr = tcon_probe[tcon_indices[i]];
            hit = is_in_allow_list(addr, entries.size(), entries);
            check_single_probe(dev32, addr, 1'b0, hit,
                               hit ? "TC2 I2C32 TCON HIT DEBUG=0" : "TC2 I2C32 TCON MISS DEBUG=0");
            addr = non_tcon_probe[non_tcon_indices[i]];
            use_amba = (non_tcon_indices[i] != MCU_CTRL_REG);
            hit = is_in_allow_list(addr, entries.size(), entries);
            check_single_probe(dev32, addr, use_amba, hit,
                               hit ? "TC2 I2C32 non-TCON HIT DEBUG=0" : "TC2 I2C32 non-TCON MISS DEBUG=0");
        end

        force_eff_mcu_debug_en(1'b1);
        check_single_probe(dev32, tcon_probe[tcon_indices[1]], 1'b0, 1'b1, "TC2 I2C32 TCON MISS DEBUG=1");
        check_single_probe(dev32, non_tcon_probe[non_tcon_indices[1]],
                           non_tcon_indices[1] != MCU_CTRL_REG, 1'b1, "TC2 I2C32 non-TCON MISS DEBUG=1");

        set_i2c_16bit_mode(dev16);
        force_eff_mcu_debug_en(1'b0);
        for (int i = 0; i < 2; i++) begin
            addr = tcon_probe[tcon_indices[i]];
            hit = is_in_allow_list(addr, entries.size(), entries);
            check_single_probe(dev16, addr, 1'b0, hit,
                               hit ? "TC2 I2C16 TCON HIT DEBUG=0" : "TC2 I2C16 TCON MISS DEBUG=0");
        end
        force_eff_mcu_debug_en(1'b1);
        check_single_probe(dev16, tcon_probe[tcon_indices[1]], 1'b0, 1'b1, "TC2 I2C16 TCON MISS DEBUG=1");
    endtask

    // Hold ENTRY at zero to isolate the effect of effective DEBUG.
    local task check_default_access(input logic [6:0] dev_addr, input bit non_tcon);
        force_eff_mcu_debug_en(1'b1);
        check_probe_group(dev_addr, non_tcon, 1'b1, "TC4 DEBUG=1 ENTRY=0");

        force_eff_mcu_debug_en(1'b0);
        check_probe_group(dev_addr, non_tcon, 1'b0, "TC4 DEBUG=0 ENTRY=0");
        force_eff_mcu_debug_en(1'b1);
    endtask

    local task check_probe_group(
        input logic [6:0] dev_addr, input bit non_tcon, input bit write_allowed, input string label
    );
        if (non_tcon) begin
            foreach (non_tcon_probe[i])
                check_single_probe(dev_addr, non_tcon_probe[i], (i != MCU_CTRL_REG), write_allowed, label);
        end else begin
            foreach (tcon_probe[i]) begin
                if (i != PAGE_45_RANGE)
                    check_single_probe(dev_addr, tcon_probe[i],
                                       m_host_top_cfg.i2c_32bit_addr_mode && tcon_use_amba[i],
                                       write_allowed, label);
            end
        end
    endtask

    local task check_single_probe(
        input logic [6:0] dev_addr, input logic [31:0] addr, input bit use_amba,
        input bit write_allowed, input string label
    );
        `uvm_info(get_type_name(), $sformatf("%s dev=%02h addr=%08h amba=%0b write_allowed=%0b", label, dev_addr, addr, use_amba, write_allowed), UVM_LOW)
        if (write_allowed)
            i2c_write_valid_check(dev_addr, addr, use_amba);
        else
            i2c_write_fail_check(dev_addr, addr, use_amba);
        i2c_read_valid_check(dev_addr, addr, use_amba);
    endtask

    // Prove that the consecutive bytes can be written and restored together before the I2C burst.
    local task confirm_mcu_burst_window(
        input logic [31:0] base_addr,
        const ref logic [7:0] masks[],
        output bit valid
    );
        logic [7:0] original[], actual;
        logic [31:0] addr;

        valid = 1'b0;
        original = new[masks.size()];
        foreach (original[i]) begin
            addr = base_addr + i;
            mcu_reg_rd_host(addr[31:8], addr[7:0], original[i]);
            if ($isunknown(original[i]))
                return;
        end

        foreach (original[i]) begin
            addr = base_addr + i;
            mcu_reg_wr_host(addr[31:8], addr[7:0], original[i] ^ masks[i]);
        end

        valid = 1'b1;
        foreach (original[i]) begin
            addr = base_addr + i;
            mcu_reg_rd_host(addr[31:8], addr[7:0], actual);
            if ((actual & masks[i]) !== ((original[i] ^ masks[i]) & masks[i]))
                valid = 1'b0;
        end

        foreach (original[i]) begin
            addr = base_addr + i;
            mcu_reg_wr_host(addr[31:8], addr[7:0], original[i]);
        end
        foreach (original[i]) begin
            addr = base_addr + i;
            mcu_reg_rd_host(addr[31:8], addr[7:0], actual);
            if (actual !== original[i])
                `uvm_fatal(get_type_name(),
                           $sformatf("TC3: MCU could not restore addr=%08h exp=%02h got=%02h",
                                     addr, original[i], actual))
        end
    endtask

    // Search page by page and reuse masks for bytes already probed.
    // Count every word touched, including a partial first or last word.
    local function int tc3_burst_unit_count(
        input logic [31:0] burst_addr, input int burst_len, input bit word_mode
    );
        if (word_mode)
            return (int'(burst_addr[1:0]) + burst_len + 3) / 4;
        return burst_len;
    endfunction

    local task select_burst_probe(
        // Pass the address mode into burst probe selection.
        input int burst_len, input bit word_mode, input int min_units,
        output logic [31:0] burst_addr,
        output logic [7:0] burst_rw_mask[]
    );
        logic [23:0] pages[$];
        bit page_seen[logic [23:0]];
        logic [31:0] candidates[$];
        logic [7:0] mask_by_addr[logic [31:0]];
        logic [31:0] addr, mask;
        bit writable;

        burst_rw_mask = new[burst_len];
        foreach (TCON_PROBE_WINDOWS[i]) begin
            for (logic [23:0] page = TCON_PROBE_WINDOWS[i][0][31:8];
                 page <= TCON_PROBE_WINDOWS[i][1][31:8]; page++) begin
                if (page != 24'h100045 && !page_seen.exists(page)) begin
                    pages.push_back(page);
                    page_seen[page] = 1'b1;
                end
            end
        end
        pages.shuffle();

        foreach (pages[p]) begin
            candidates.delete();
            collect_tcon_candidates({pages[p], 8'h00}, {pages[p], 8'hFF},
                                    burst_len, candidates); // Allow unaligned I2C32 burst starts.
            candidates.shuffle();
            foreach (candidates[i]) begin
                if (tc3_burst_unit_count(candidates[i], burst_len, word_mode) < min_units)
                    continue; // Keep enough touched words for the selected pattern.
                writable = 1'b1;
                foreach (burst_rw_mask[j]) begin
                    addr = candidates[i] + j;
                    if (!mask_by_addr.exists(addr)) begin
                        probe_writable_bits(addr, 1'b0, mask);
                        mask_by_addr[addr] = mask[7:0];
                    end
                    burst_rw_mask[j] = mask_by_addr[addr];
                    if (burst_rw_mask[j] == '0) begin
                        writable = 1'b0;
                        break;
                    end
                end
                if (!writable)
                    continue;
                confirm_mcu_burst_window(candidates[i], burst_rw_mask, writable);
                if (writable) begin
                    burst_addr = candidates[i];
                    return;
                end
            end
        end
        `uvm_fatal(get_type_name(),
                   $sformatf("TC3: No MCU-verified TCON burst window for %0d bytes", burst_len))
    endtask

    // Match the full register address for I2C16, including the 0x1000 prefix.
    local function logic [31:0] tc3_allow_list_addr(
        input logic [31:0] addr, input bit word_mode
    );
        if (word_mode)
            return {addr[31:2], 2'b00};
        return addr; // Program and compare the full byte address.
    endfunction

    // Generate boundaries in words for I2C32 and bytes for I2C16.
    local task build_burst_allow_list(
        input burst_pattern_e pattern, input logic [31:0] burst_addr,
        input int unit_count, input bit word_mode, output address_list_entry entries[]
    );
        int first_allowed, last_allowed, second_start;
        int unit_bytes;
        logic [31:0] list_base, dummy_addr;

        unit_bytes = word_mode ? 4 : 1;
        list_base = tc3_allow_list_addr(burst_addr, word_mode);

        entries = new[(pattern inside {BURST_OVERLAP, BURST_GAP}) ? 2 : 1];
        foreach (entries[i])
            entries[i] = new();

        first_allowed = 0;
        last_allowed = unit_count - 1;
        second_start = -1;

        case (pattern)
            BURST_ALLOW_BLOCK: last_allowed = $urandom_range(unit_count - 2, 0);
            BURST_BLOCK_ALLOW: first_allowed = $urandom_range(unit_count - 1, 1);
            BURST_ALL_ALLOW: begin end
            BURST_ALL_BLOCK: begin
                dummy_addr = tc3_allow_list_addr(32'h1000_0003, word_mode);
                if (dummy_addr >= list_base && dummy_addr < list_base + unit_count * unit_bytes)
                    dummy_addr = tc3_allow_list_addr(32'h1000_5200, word_mode);
                entries[0].start_addr = dummy_addr;
                entries[0].end_addr = dummy_addr + (unit_bytes - 1);
                return;
            end
            BURST_OVERLAP: begin
                second_start = $urandom_range(unit_count - 2, 1);
                last_allowed = $urandom_range(unit_count - 2, second_start);
            end
            BURST_GAP: begin
                last_allowed = $urandom_range(unit_count - 3, 0);
                second_start = $urandom_range(unit_count - 1, last_allowed + 2);
            end
            BURST_BLOCK_ALLOW_BLOCK: begin
                first_allowed = $urandom_range(unit_count - 2, 1);
                last_allowed = $urandom_range(unit_count - 2, first_allowed);
            end
            default: `uvm_fatal(get_type_name(), "TC3: Unknown burst pattern")
        endcase

        entries[0].start_addr = list_base + first_allowed * unit_bytes;
        entries[0].end_addr = list_base + last_allowed * unit_bytes + (unit_bytes - 1);
        if (second_start >= 0) begin
            entries[1].start_addr = list_base + second_start * unit_bytes;
            entries[1].end_addr = list_base + unit_count * unit_bytes - 1;
            entries.shuffle();
        end
    endtask

    local task check_burst_boundary(input logic [6:0] dev_addr, input int addr_bits);
        address_list_entry entries[];
        byte payload[$];
        // Track the register address and its allow-list comparison address.
        logic [31:0] addr, burst_addr, match_addr;
        logic [7:0] before_data[], burst_rw_mask[];
        logic [7:0] expected, mcu_rdata, i2c_rdata;
        burst_pattern_e pattern;
        int min_units, min_len, max_len, unit_count, burst_len;
        bit word_mode, hit;

        // Randomize byte length, then derive the word count from the selected start.
        pattern = burst_pattern_e'($urandom_range(int'(BURST_BLOCK_ALLOW_BLOCK), 0));
        word_mode = (addr_bits == 32);
        max_len = word_mode ? MAX_I2C32_BURST_BYTES : MAX_I2C16_BURST_BYTES;
        case (pattern)
            BURST_GAP: min_units = word_mode ? 3 : 6;
            BURST_OVERLAP: min_units = word_mode ? 3 : 4;
            BURST_BLOCK_ALLOW_BLOCK: min_units = 3;
            BURST_ALL_ALLOW, BURST_ALL_BLOCK: min_units = word_mode ? 1 : 2;
            default: min_units = 2;
        endcase
        min_len = min_units;
        if (word_mode && min_units > 1)
            min_len = 4 * (min_units - 2) + 2; // Shortest span if the burst starts at byte offset 3.
        burst_len = $urandom_range(max_len, min_len);
        before_data = new[burst_len];

        set_allow_test_entry(1'b0);
        set_mcu_scb_compare(0);
        set_i2c_scb_compare(0);
        select_burst_probe(burst_len, word_mode, min_units, burst_addr, burst_rw_mask);
        unit_count = tc3_burst_unit_count(burst_addr, burst_len, word_mode);
        build_burst_allow_list(pattern, burst_addr, unit_count, word_mode, entries);
        program_random_allow_list_slots(3, entries); // MODIFY
        force_eff_mcu_debug_en(1'b0);

        `uvm_info(get_type_name(),
                  $sformatf("TC3 I2C%0d burst pattern=%s base=%08h len=%0d",
                            addr_bits, pattern.name(), burst_addr, burst_len), UVM_LOW)
        foreach (entries[i])
            `uvm_info(get_type_name(),
                      $sformatf("TC3 entry %0d: %08h-%08h",
                                i, entries[i].start_addr, entries[i].end_addr), UVM_LOW)

        foreach (before_data[i]) begin
            addr = burst_addr + i;
            mcu_reg_rd_host(addr[31:8], addr[7:0], before_data[i]);
            if ($isunknown(before_data[i]))
                `uvm_fatal(get_type_name(), $sformatf("TC3: Unknown burst baseline addr=%08h", addr))
            payload.push_back(byte'(before_data[i] ^ burst_rw_mask[i]));
        end

        m_i2c_seq.i2c_sequential_byte_write(dev_addr, burst_addr, burst_len,
                                           payload[0:burst_len-1]);
        #20us;

        // Compare each data byte, using one allow-list result per word in I2C32 mode.
        foreach (before_data[i]) begin
            addr = burst_addr + i;
            match_addr = tc3_allow_list_addr(addr, word_mode);
            hit = is_in_allow_list(match_addr, entries.size(), entries);
            expected = hit ? payload[i] : before_data[i];
            mcu_reg_rd_host(addr[31:8], addr[7:0], mcu_rdata);
            i2c_byte_rd(dev_addr, addr, i2c_rdata);
            if ((mcu_rdata & burst_rw_mask[i]) !== (expected & burst_rw_mask[i]) ||
                (i2c_rdata & burst_rw_mask[i]) !== (expected & burst_rw_mask[i]))
                `uvm_error(get_type_name(),
                           $sformatf("TC3 I2C%0d %s addr=%08h match_addr=%08h hit=%0b sent=%02h exp=%02h MCU=%02h I2C=%02h mask=%02h",
                                     addr_bits, pattern.name(), addr, match_addr, hit, payload[i], expected,
                                     mcu_rdata, i2c_rdata, burst_rw_mask[i]))
        end
        foreach (before_data[i]) begin
            addr = burst_addr + i;
            mcu_reg_wr_host(addr[31:8], addr[7:0], before_data[i]);
        end

        force_eff_mcu_debug_en(1'b1);
        set_i2c_scb_compare(1);
        set_mcu_scb_compare(1);
    endtask

    // Configure four allow-list entries and run the existing lock verification flow.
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
        // Collect the lock register and protected data addresses for the helper's before-lock, after-lock, and W1S checks.
        logic [31:0] lock_addr, protected_addr[$];
        lock_addr = {m_host_top_cfg.access_blocking_page_addr_1, 8'h48};
        protected_addr.push_back({m_host_top_cfg.access_blocking_page_addr_1, 8'h4C});
        for (int b = 0; b <= 8'hFF - 8'h50; b++)
            protected_addr.push_back({m_host_top_cfg.access_blocking_page_addr_1, 8'h50} + b);
        for (int b = 0; b < 8'h4F; b++)
            protected_addr.push_back({m_host_top_cfg.access_blocking_page_addr_2, 8'h00} + b);

        mcu_rw_and_rw_after_lock_and_lock_w1s_check(lock_addr, 0, protected_addr, '{8'b0011_1111});
    endtask : verify_multi_allow_list_lock
endclass

`define TRNG_RING_HIE `APR_TOP.u_crypto_top.i_trng_top.i_ring_osc_sca_new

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

    // NEW: TC29-TC39
    localparam string TRNG_OTP_PATH="system.i_NT71801.i01_grp_tcon.i1_apr_top.i00_tst_mode.i_efuse_ctrl";
    bit otp_sampling_forced=0, otp_clkdiv_forced=0;

    task set_sampling_otp(input bit [15:0] rate, input bit [7:0] div=0);
        set_figa_enable(0); wait_clk(8);
        if (!uvm_hdl_force({TRNG_OTP_PATH,".TRNG_CLKDIV"},div)) `uvm_fatal("TRNG_OTP","CLKDIV force failed")
        otp_clkdiv_forced=1;
        if (!uvm_hdl_force({TRNG_OTP_PATH,".TRNG_SAMPLING_RATE"},rate)) `uvm_fatal("TRNG_OTP","SAMPLING_RATE force failed")
        otp_sampling_forced=1;
        wait_clk(16);
        if (`TRNG_RING_HIE.sampling_rate !== rate) `uvm_fatal("TRNG_OTP",$sformatf("rate exp=%04h got=%04h",rate,`TRNG_RING_HIE.sampling_rate))
        `uvm_info("TRNG_OTP",$sformatf("CLKDIV=%02h SAMPLING_RATE=%04h interval=%0d",div,rate,int'(rate)+1),UVM_LOW)
    endtask

    task release_sampling_otp();
        set_figa_enable(0); wait_clk(8);
        if (otp_sampling_forced) begin
            if (!uvm_hdl_release({TRNG_OTP_PATH,".TRNG_SAMPLING_RATE"})) `uvm_fatal("TRNG_OTP","SAMPLING_RATE release failed")
            otp_sampling_forced=0;
        end
        if (otp_clkdiv_forced) begin
            if (!uvm_hdl_release({TRNG_OTP_PATH,".TRNG_CLKDIV"})) `uvm_fatal("TRNG_OTP","CLKDIV release failed")
            otp_clkdiv_forced=0;
        end
        wait_clk(16);
    endtask

    task check_sampling_interval(input bit [15:0] rate, input int intervals=2);
        int expected, last_cycle, checked;
        expected=int'(rate)+1; last_cycle=-1; checked=0;
        for (int cycle=0;cycle<65536+(intervals+1)*expected;cycle++) begin
            @(posedge `TRNG_RING_HIE.clk);
            if (`TRNG_RING_HIE.rst_n !== 1'b1 || $isunknown(`TRNG_RING_HIE.trg_sample)) `uvm_fatal("TRNG_SAMPLE","Reset active or unknown sample event")
            if (`TRNG_RING_HIE.trg_sample === 1'b1) begin
                if (last_cycle>=0) begin
                    if (cycle-last_cycle!=expected) `uvm_error("TRNG_SAMPLE",$sformatf("interval exp=%0d got=%0d",expected,cycle-last_cycle))
                    checked++;
                    if (checked==intervals) begin
                        `uvm_info("TRNG_SAMPLE",$sformatf("rate=%04h checked=%0d intervals expected=%0d",rate,checked,expected),UVM_LOW)
                        return;
                    end
                end
                last_cycle=cycle;
            end
        end
        `uvm_fatal("TRNG_SAMPLE","Sampling event timeout")
    endtask

    task prepare_sampling(input bit [15:0] rate, input bit enable, input bit [7:0] div=0);
        set_sampling_otp(rate,div); prepare_case(1); load_health_debug_data(normal_data); set_figa_enable(enable); wait_clk(16);
        if (`TRNG_RING_HIE.figa_enable !== enable) `uvm_fatal("TRNG_SAMPLE","FIGA enable mismatch")
        check_sampling_interval(rate,1);
    endtask

    task check_sampling_data(input bit enable, input bit [15:0] rate, input int samples=4);
        logic [1023:0] before_data, expected;
        logic [7:0] raw;
        logic sample_event, actual_enable;
        int captures, holds, events;
        captures=0; holds=0; events=0;
        repeat((int'(rate)+1)*(samples+1)) begin
            @(posedge `TRNG_RING_HIE.clk);
            before_data=`TRNG_RING_HIE.trng_data0; raw=`TRNG_RING_HIE.random;
            sample_event=`TRNG_RING_HIE.trg_sample; actual_enable=`TRNG_RING_HIE.figa_enable;
            if (`TRNG_RING_HIE.rst_n !== 1'b1 || actual_enable !== enable || $isunknown(sample_event)) `uvm_fatal("TRNG_DATA","Invalid sampling control")
            expected=before_data;
            if (sample_event) events++;
            if (actual_enable && sample_event) begin
                if ($isunknown(raw)) `uvm_error("TRNG_DATA","Unknown raw sample")
                expected={before_data[1015:0],raw}; captures++;
            end else holds++;
            @(negedge `TRNG_RING_HIE.clk);
            if (`TRNG_RING_HIE.trng_data0 !== expected) `uvm_error("TRNG_DATA",$sformatf("enable=%b sample=%b exp=%h got=%h",actual_enable,sample_event,expected,`TRNG_RING_HIE.trng_data0))
        end
        if (events<samples || (enable && captures<samples) || (!enable && holds==0) || (rate!=0 && holds==0)) `uvm_error("TRNG_DATA","Insufficient capture/hold coverage")
        `uvm_info("TRNG_DATA",$sformatf("events=%0d captures=%0d holds=%0d",events,captures,holds),UVM_LOW)
    endtask

    task test_sampling_default();
        prepare_sampling(0,1); check_sampling_data(1,0);
    endtask
    task test_sampling_random();
        bit [15:0] rate;
        repeat(3) begin rate=$urandom_range(255,1); prepare_sampling(rate,1); check_sampling_interval(rate); end
    endtask
    task test_sampling_boundary();
        bit [15:0] rates[7]='{16'h0000,16'h0001,16'h0002,16'h7FFF,16'h8000,16'hFFFE,16'hFFFF};
        foreach(rates[i]) begin set_sampling_otp(rates[i]); check_sampling_interval(rates[i],1); end
    endtask
    task test_sampling_capture();
        bit [15:0] rate;
        rate=$urandom_range(15,1); prepare_sampling(rate,1); check_sampling_data(1,rate,8);
    endtask
    task test_sampling_hold();
        bit [15:0] rate;
        rate=$urandom_range(31,3); prepare_sampling(rate,1); check_sampling_data(1,rate,4);
    endtask
    task test_sampling_figa();
        bit [15:0] rate;
        rate=$urandom_range(15,1); prepare_sampling(rate,0); check_sampling_data(0,rate);
        set_figa_enable(1); wait_clk(16); check_sampling_data(1,rate);
        set_figa_enable(0); wait_clk(16); check_sampling_data(0,rate);
    endtask
    task test_sampling_reset();
        set_sampling_otp(7); prepare_case(1);
        repeat(16) begin @(negedge `TRNG_RING_HIE.clk); if (`TRNG_RING_HIE.sample_cnt inside {[16'd1:16'd7]}) break; end
        if ($isunknown(`TRNG_RING_HIE.sample_cnt) || `TRNG_RING_HIE.sample_cnt==0) `uvm_fatal("TRNG_RESET","Counter did not start")
        force `TRNG_RING_HIE.rst_n=1'b0;
        repeat(4) @(negedge `TRNG_RING_HIE.clk);
        if (`TRNG_RING_HIE.sample_cnt !== 16'h0) `uvm_error("TRNG_RESET","Counter not zero")
        release `TRNG_RING_HIE.rst_n;
        repeat(16) begin @(negedge `TRNG_RING_HIE.clk); if (`TRNG_RING_HIE.rst_n===1'b1) break; end
        if (`TRNG_RING_HIE.rst_n!==1'b1) `uvm_fatal("TRNG_RESET","Reset did not release")
        check_sampling_interval(7);
    endtask
    task test_sampling_mapping();
        set_sampling_otp(16'h0000); set_sampling_otp(16'hFFFF);
        for(int i=0;i<16;i++) set_sampling_otp(16'h0001<<i);
        repeat(3) set_sampling_otp(16'($urandom));
    endtask

    task test_conditioning_path(input bit debug_mode);
        bit seen_valid, seen_req;
        logic [1023:0] snapshot;
        logic [511:0] expected;
        bit [15:0] rate;
        rate=$urandom_range(7,1); set_sampling_otp(rate); start_case(0,normal_data); wait_normal_start_finish();
        repeat(128*(int'(rate)+1)) @(posedge `TRNG_RING_HIE.clk);
        for(int i=0;i<16;i++) conditioning_data[i*32+:32]=$urandom;
        write_sw_trng_data(conditioning_data); trng_write(TRNG_COND_DEBUG_MODE,debug_mode); wait_clk(8);
        if (`TRNG_RING_HIE.conditioning_random_number_debug_mode !== debug_mode) `uvm_fatal("TRNG_PATH","Conditioning mode mismatch")
        if (`TRNG_RING_HIE.trng_data_sel !== 1'b0) `uvm_fatal("TRNG_PATH","Raw data selection not enabled")
        seen_valid=0; seen_req=0;
        fork begin
            fork
                begin request_conditioning(); wait_conditioning_finish(); wait_clk(2); end
                begin
                    forever begin
                        @(posedge `TRNG_RING_HIE.clk);
                        if (`TRNG_RING_HIE.conditioning_valid === 1'b1) begin
                            seen_valid=1; expected=debug_mode?conditioning_data:`TRNG_RING_HIE.trng_data[511:0];
                            if (`TRNG_RING_HIE.trng_data_select !== expected) `uvm_error("TRNG_PATH","Conditioning input mismatch")
                        end
                        if (`TRNG_RING_HIE.trng_req === 1'b1) begin
                            seen_req=1; snapshot=`TRNG_RING_HIE.trng_data0;
                            @(negedge `TRNG_RING_HIE.clk);
                            if (`TRNG_RING_HIE.trng_data !== snapshot) `uvm_error("TRNG_PATH","Raw snapshot mismatch")
                        end
                    end
                end
            join_any
            disable fork;
        end join
        if (!seen_req || !seen_valid) `uvm_error("TRNG_PATH","Request or conditioning valid not observed")
        read_conditioning_result(conditioning_result); clear_conditioning_finish(); wait_clk(3); check_status(1,0,"Clear conditioning finish");
        trng_write(TRNG_COND_DEBUG_MODE,0);
    endtask
    task test_sampling_combined();
        bit [7:0] divs[9]='{8'h00,8'h01,8'h02,8'h04,8'h08,8'h10,8'h20,8'h40,8'h80};
        bit [15:0] rate;
        repeat(3) begin
            rate=$urandom_range(63,1); prepare_sampling(rate,1,divs[$urandom_range(8,0)]); check_sampling_data(1,rate);
        end
    endtask

    task run_sampling_tc(input int tc);
        fork begin
            fork
                begin run_tc(tc); end
                begin #20ms; `uvm_fatal("TRNG_SAMPLE","New TC watchdog timeout") end
            join_any
            disable fork;
        end join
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
            // NEW
            29: test_sampling_default();
            30: test_sampling_random();
            31: test_sampling_boundary();
            32: test_sampling_capture();
            33: test_sampling_hold();
            34: test_sampling_figa();
            35: test_sampling_reset();
            36: test_sampling_mapping();
            37: test_conditioning_path(0);
            38: test_conditioning_path(1);
            39: test_sampling_combined();
            default: `uvm_fatal("TRNG_CASE",$sformatf("Invalid TC=%0d",tc))
        endcase
        if (tc>=29 && tc<=39) release_sampling_otp(); // NEW
        `uvm_info("TRNG_CASE",$sformatf("TC%0d END",tc),UVM_LOW)
    endtask

    virtual task run_phase(uvm_phase phase);
        super.run_phase(phase);
        phase.raise_objection(this);
        mcu_test_preset(); build_test_pattern();
        void'($value$plusargs("TRNG_TC=%d",tc_sel));
        if (tc_sel==0) for (int tc=1;tc<=39;tc++) begin if(tc<=28) run_tc(tc); else run_sampling_tc(tc); end // MODIFY
        else if (tc_sel==100) for (int tc=29;tc<=39;tc++) run_sampling_tc(tc); // NEW: sampling group
        else if (tc_sel>=29 && tc_sel<=39) run_sampling_tc(tc_sel);
        else run_tc(tc_sel);
        prepare_case(0);
        phase.drop_objection(this);
    endtask
endclass

`undef TRNG_RING_HIE

