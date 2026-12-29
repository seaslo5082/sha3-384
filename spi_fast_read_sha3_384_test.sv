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
    localparam int I2C_ALLOW_LIST_SLOTS = 32;
    localparam logic [31:0] I2C_ALLOW_FILL_BASE = 32'h1000_6800; // Outside all probe ranges.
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

        // MODIFY: Use +TC=1 through +TC=6 to select a scenario. Without it, the test randomly selects one TC.
        if (!$value$plusargs("TC=%d", tc))
            tc = $urandom_range(6, 1);
        if (!(tc inside {[1:6]}))
            `uvm_fatal(get_type_name(), "Use +TC=1, 2, 3, 4, 5, or 6")

        // Use normal initialization for page 45 and the other ranges.
        mcu_test_preset();

        set_i2c_32bit_mode(dev32);
        #100us;
        force_eff_mcu_debug_en(1'b1);
        if (!(tc inside {5,6})) begin // MODIFY: TC6 uses dedicated targets.
            // Build a lookup of protected addresses from the class so TCON candidate selection can skip them.
            foreach (tcon_reg_set_n9.protected_reg[i])
                tcon_protected_addr[tcon_reg_set_n9.protected_reg[i]] = 1'b1;
        end

        case (tc)
            1: check_allow_test_entry_access(dev32);
            // Program separate I2C32 and I2C16 lists.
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
            6: check_page27(dev32); // MODIFY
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
        // MODIFY: Never select RGB capture for ordinary allow-list probes.
        if (addr <= 32'h1000_27ff && addr + (use_amba ? 3 : 0) >= 32'h1000_2700)
            return 1'b0;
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

            if (!probe_amba || !allow_byte_fallback) begin // Make the conditional break explicit.
                break;
            end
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
    // Place the real entries at random indices in the active hardware prefix.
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
        program_random_allow_list_slots(2, entries);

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
        // Guarantee a single-byte I2C16 entry in a random slot.
        // Preserve the full 0x1000 prefix when programming the MCU registers.
        entries = new[1];
        entries[0] = new();
        entries[0].start_addr = tcon_probe[tcon_indices[0]];
        entries[0].end_addr   = entries[0].start_addr;
        program_random_allow_list_slots(2, entries);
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

    // Generate inclusive byte ranges or whole words according to the mode.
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
        entries[0].end_addr = list_base + (last_allowed + 1) * unit_bytes - 1; // Inclusive END.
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
        word_mode = (addr_bits == 32); // I2C16 uses bytes, I2C32 uses words.
        max_len = (addr_bits == 32) ? MAX_I2C32_BURST_BYTES : MAX_I2C16_BURST_BYTES;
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
        program_random_allow_list_slots(3, entries);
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

        // Compare each data byte, using the inclusive bounds in both modes.
        foreach (before_data[i]) begin
            addr = burst_addr + i;
            match_addr = addr;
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
            entries[i].end_addr = entries[i].start_addr + 32'd3;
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
        for (int b = 0; b <= 8'h4F; b++) // Include END[31][31:24].
            protected_addr.push_back({m_host_top_cfg.access_blocking_page_addr_2, 8'h00} + b);

        mcu_rw_and_rw_after_lock_and_lock_w1s_check(lock_addr, 0, protected_addr, '{8'b0011_1111});
    endtask : verify_multi_allow_list_lock

    // MODIFY BEGIN: TC6 RGB capture. Keep the capture engine idle during the RO checks.
    // P27_PATH: 0=I2C16 byte, 1=I2C32 byte, 2=I2C32 AMBA. MCU runs on every seed.
    localparam logic [7:0] P27_BLOCK_BYTE = 8'h00; // MODIFY: Blocked MCU and I2C reads return zero.
    localparam logic [31:0] P27_BASE = 32'h1000_2700;

    `define P27_RGB_REG `APR_TOP.i09_rgb_capture.u_rgb_capture_reg
    local function logic [7:0] p27_peek(input logic [7:0] off);
        case (off)
            8'h00: return `P27_RGB_REG.reg_00_ctrl[7:0];
            8'h01: return `P27_RGB_REG.reg_01_ctrl[7:0];
            8'h02: return `P27_RGB_REG.reg_02_ctrl[7:0];
            8'h03: return `P27_RGB_REG.reg_03_ctrl[7:0];
            8'h04: return `P27_RGB_REG.reg_04_ctrl[7:0];
            8'h05: return `P27_RGB_REG.reg_05_ctrl[7:0];
            8'h06: return `P27_RGB_REG.reg_06_ctrl[7:0];
            8'h07: return `P27_RGB_REG.reg_07_ctrl[7:0];
            8'h08: return `P27_RGB_REG.reg_08_ctrl[7:0];
            8'h09: return `P27_RGB_REG.reg_09_ctrl[7:0];
            8'h0a: return `P27_RGB_REG.reg_0a_ctrl[7:0];
            8'h0b: return `P27_RGB_REG.reg_0b_ctrl[7:0];
            8'h0c: return `P27_RGB_REG.reg_0c_ctrl[7:0];
            8'h0d: return `P27_RGB_REG.reg_0d_ctrl[7:0];
            8'h0e: return `P27_RGB_REG.reg_0e_ctrl[7:0];
            8'h0f: return `P27_RGB_REG.reg_0f_ctrl[7:0];
            8'h12: return `P27_RGB_REG.stored_green1[7:0];
            8'h17: return `P27_RGB_REG.stored_green2[7:0];
            8'h1c: return `P27_RGB_REG.stored_green3[7:0];
            default: return 'x;
        endcase
    endfunction
    `undef P27_RGB_REG

    local function logic [31:0] p27_ctrl(input logic [7:0] off, input bit wide);
        logic [31:0] data;
        data = '0;
        for (int j = 0; j < (wide ? 4 : 1); j++)
            data[j*8 +: 8] = p27_peek(off + j);
        return data;
    endfunction


    // MODIFY: No monitor hookup or ACK tracking.
    // Use frontdoor requests only for stimulus. Never use MCU readback as a golden value.
    local task p27_access(input bit via_i2c, wide, wr, input logic [6:0] dev,
                          input logic [31:0] addr, data, output logic [31:0] rd);
        logic [7:0] b;
        rd = 'x;
        if (!via_i2c) begin
            if (wide) begin
                if (wr) mcu_word_wr(addr[31:8], addr[7:0], data);
                else    mcu_word_rd(addr[31:8], addr[7:0], rd);
            end else begin
                if (wr) mcu_reg_wr_host(addr[31:8], addr[7:0], data[7:0]);
                else    mcu_reg_rd_host(addr[31:8], addr[7:0], b);
            end
        end else if (wide) begin
            if (!m_host_top_cfg.i2c_32bit_addr_mode)
                `uvm_fatal("TC6", "I2C16 cannot issue AMBA requests")
            if (wr) m_i2c_seq.i2c_over_amba_write(dev, addr, data);
            else    m_i2c_seq.i2c_over_amba_read(dev, addr, rd);
        end else begin
            if (wr) i2c_byte_wr(dev, addr, data[7:0]);
            else    i2c_byte_rd(dev, addr, b);
        end
        if (!wide && !wr) rd = {24'b0, b};
        #1us;
    endtask

    local task check_page27(input logic [6:0] dev32);
        address_list_entry entries[];
        int path, rw, ro, lane;
        int ro_offsets[3] = '{'h12, 'h17, 'h1c};
        logic [6:0] dev;
        logic [7:0] green, green_after;
        logic [31:0] original, mask, baseline, sent, actual, expected, rd, ignore_data;
        bit wide, dbg;
        string label;
        if (!$value$plusargs("P27_PATH=%d", path)) path = $urandom_range(2,0);
        if (!$value$plusargs("P27_RW=%h", rw)) rw = $urandom_range(15,0);
        if (!$value$plusargs("P27_RO=%h", ro)) ro = ro_offsets[$urandom_range(2,0)];
        if (!(path inside {[0:2]}) || !(rw inside {[0:15]}) ||
            !(ro inside {'h12,'h17,'h1c}))
            `uvm_fatal("TC6","Use P27_PATH=0/1/2, P27_RW=00..0F, P27_RO=12/17/1C")
        dev = dev32;
        if (path == 0) set_i2c_16bit_mode(dev);
        if (m_host_top_cfg.i2c_32bit_addr_mode !== (path != 0))
            `uvm_fatal("TC6","Unexpected I2C address mode")
        wide = (path == 2);
        if (wide) rw = rw & 'hfc;
        lane = wide ? (ro & 3) : 0;
        mask = wide ? '1 : 32'hff;
        set_mcu_scb_compare(0);
        set_i2c_scb_compare(0);
        original = p27_ctrl(rw, wide);
        if ($isunknown(original))
            `uvm_fatal("TC6","Unknown initial control bits")
        `uvm_info("TC6",$sformatf("path=%0d RW=%02h RO=%02h blocked_byte=%02h",
                                  path, rw, ro, P27_BLOCK_BYTE),UVM_LOW)

        // The hit covers the entire page. The miss is outside page 27.
        // Use the same targets for OFF, HIT and MISS to isolate the list effect.
        for (int state = 0; state < 3; state++) begin
            force_eff_mcu_debug_en(1'b1);
            if (state == 0) begin
                force_allow_list_and_gpio_prot_enable(.i2c_en(0),.aux_en(0),.gpio_en(0));
            end else begin
                entries = new[1];
                entries[0] = new();
                entries[0].start_addr = (state == 1) ? P27_BASE : 32'h1000_5800;
                entries[0].end_addr = entries[0].start_addr + 32'hff;
                program_random_allow_list_slots(6, entries);
            end

            for (int d = 0; d < 2; d++) begin
                dbg = bit'(d);
                // Preload a distinctive value through MCU only while debug is enabled.
                force_eff_mcu_debug_en(1'b1);
                #1us;
                baseline = '0;
                for (int k = 0; k < (wide ? 4 : 1); k++)
                    baseline[k*8 +: 8] = P27_BLOCK_BYTE ^ $urandom_range(254,1);
                p27_access(0,wide,1,dev,P27_BASE+rw,baseline,ignore_data);
                if (p27_ctrl(rw,wide) !== baseline)
                    `uvm_fatal("TC6",$sformatf("Preload failed addr=%08h exp=%08h rtl=%08h",
                        P27_BASE+rw,baseline,p27_ctrl(rw,wide)))
                force_eff_mcu_debug_en(dbg);
                #1us;

                for (int bus = 0; bus < 2; bus++) begin
                    label = $sformatf("%s path=%0d list=%s debug=%0b",
                        bus ? "I2C" : "MCU",path,state==0 ? "OFF" : (state==1 ? "HIT" : "MISS"),dbg);
                    `uvm_info("TC6",label,UVM_LOW)
                    baseline = p27_ctrl(rw,wide);
                    if ($isunknown(baseline) || (!dbg && baseline == ({4{P27_BLOCK_BYTE}} & mask)))
                        `uvm_fatal("TC6",{label," invalid RW baseline"})
                    sent = (~baseline) & mask;
                    p27_access(bus,wide,1,dev,P27_BASE+rw,sent,ignore_data);
                    actual = p27_ctrl(rw,wide);
                    expected = dbg ? sent : baseline;
                    if (actual !== expected)
                        `uvm_error("TC6",$sformatf("%s WRITE addr=%08h sent=%08h exp=%08h rtl=%08h",
                            label,P27_BASE+rw,sent,expected,actual))
                    p27_access(bus,wide,0,dev,P27_BASE+rw,'0,rd);
                    expected = dbg ? expected : ({4{P27_BLOCK_BYTE}} & mask);
                    if (rd !== expected)
                        `uvm_error("TC6",$sformatf("%s READ addr=%08h exp=%08h got=%08h",
                            label,P27_BASE+rw,expected,rd))

                    // All lanes of each selected RO word are inside 0x10..0xC3.
                    // Check only the named green lane. No force is active on its storage.
                    green = p27_peek(ro);
                    if ($isunknown(green))
                        `uvm_fatal("TC6",{label," unknown stored_green"})
                    sent = {4{~green}};
                    p27_access(bus,wide,1,dev,P27_BASE+ro-lane,sent,ignore_data);
                    green_after = p27_peek(ro);
                    if (green_after !== green)
                        `uvm_error("TC6",$sformatf("%s RO changed addr=%08h old=%02h rtl=%02h",
                            label,P27_BASE+ro,green,green_after))
                    p27_access(bus,wide,0,dev,P27_BASE+ro-lane,'0,rd);
                    if (p27_peek(ro) !== green_after)
                        `uvm_error("TC6",{label," RO changed during read; keep RGB capture idle"})
                    // MODIFY: A blocked AMBA read must return zero in ALL lanes.
                    if (!dbg && rd !== 32'h0)
                        `uvm_error("TC6",$sformatf("%s blocked RO addr=%08h exp=0 got=%08h",label,P27_BASE+ro-lane,rd))
                    if (dbg && rd[8*lane +: 8] !== green)
                        `uvm_error("TC6",$sformatf("%s RO READ addr=%08h lane=%0d exp=%02h got=%02h",
                            label,P27_BASE+ro,lane,green,rd[8*lane +: 8]))
                    if (green == P27_BLOCK_BYTE && !dbg)
                        `uvm_warning("TC6",{label," RO data equals blocked value; seed distinct RGB data to prove gating"})
                end
            end
        end
        force_eff_mcu_debug_en(1'b1);
        #1us;
        p27_access(0,wide,1,dev,P27_BASE+rw,original,ignore_data);
        if (p27_ctrl(rw,wide) !== original)
            `uvm_error("TC6","Failed to restore control data")
        set_mcu_scb_compare(1);
        set_i2c_scb_compare(1);
    endtask
    // MODIFY END: TC6
endclass
