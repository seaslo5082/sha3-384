virtual task mcu_i2c_master_read_and_compare(
    bit   [2:0]  mcu_sel,
    logic [6:0]  slv_dev_addr,
    logic [31:0] addr,
    logic        i2c_32bit_addr,
    logic [7:0]  data[],
    bit   [2:0]  scl_spd
);
    int byte_count;
    logic [23:0] reg_page;
    logic [7:0] status_offset, int_flag_offset;
    logic [7:0] status, int_flag;
    time deadline;

    byte_count = data.size();

    if (byte_count < 1 || byte_count > 16) begin
        `uvm_fatal("MCU_I2C_MASTER",
            $sformatf("Invalid read length=%0d, expected 1~16", byte_count))
        return;
    end

    if (i2c_32bit_addr !== 1'b0) begin
        `uvm_fatal("MCU_I2C_MASTER", "Use 16-bit internal address mode")
        return;
    end

    case (mcu_sel)
        0: {reg_page, status_offset, int_flag_offset} =
               {m_host_top_cfg.mcu_reg_page_addr_1, 8'h11, 8'h13};
        1: {reg_page, status_offset, int_flag_offset} =
               {m_host_top_cfg.mcu_reg_page_addr_1, 8'h21, 8'h23};
        2: {reg_page, status_offset, int_flag_offset} =
               {m_host_top_cfg.mcu_reg_page_addr_2, 8'h0C, 8'h0E};
        3: {reg_page, status_offset, int_flag_offset} =
               {m_host_top_cfg.mcu_reg_page_addr_2, 8'h1C, 8'h1E};
        4: {reg_page, status_offset, int_flag_offset} =
               {m_host_top_cfg.mcu_reg_page_addr_2, 8'h2A, 8'h2C};
        default: begin
            `uvm_fatal("MCU_I2C_MASTER",
                $sformatf("Invalid mcu_sel=%0d", mcu_sel))
            return;
        end
    endcase

    `uvm_info(get_type_name(),
        $sformatf("MCU I2C master READ START mcu_sel=%0d dev=0x%02h addr=0x%04h count=%0d scl_spd=%0d status_addr=0x%08h",
                  mcu_sel, slv_dev_addr, addr[15:0], byte_count,
                  scl_spd, {reg_page, status_offset}), UVM_LOW)

    mcu_set_i2c_scl_spd(mcu_sel, scl_spd);
    write_mcu_i2c_config_reg_bits(mcu_sel, 8'h02, 8'h02);

    `uvm_info(get_type_name(),
        $sformatf("TX SLA+W=0x%02h", {slv_dev_addr, 1'b0}), UVM_LOW)
    write_mcu_i2c_tx_data(mcu_sel, {slv_dev_addr, 1'b0});
    #1us;
    polling_mcu_i2c_status_reg(mcu_sel, 5, 1'b1);

    `uvm_info(get_type_name(),
        $sformatf("TX addr[15:8]=0x%02h", addr[15:8]), UVM_LOW)
    write_mcu_i2c_tx_data(mcu_sel, addr[15:8]);
    #1us;
    polling_mcu_i2c_status_reg(mcu_sel, 5, 1'b1);

    `uvm_info(get_type_name(),
        $sformatf("TX addr[7:0]=0x%02h", addr[7:0]), UVM_LOW)
    write_mcu_i2c_tx_data(mcu_sel, addr[7:0]);
    #1us;
    polling_mcu_i2c_status_reg(mcu_sel, 5, 1'b1);
    polling_mcu_i2c_status_reg(mcu_sel, 4, 1'b1);

    `uvm_info(get_type_name(), "Request repeated START", UVM_LOW)
    write_mcu_i2c_config_reg(mcu_sel, 8'h1E);
    #1us;
    polling_mcu_i2c_status_reg(mcu_sel, 5, 1'b1);

    `uvm_info(get_type_name(),
        $sformatf("TX SLA+R=0x%02h mcu_sel=%0d",
                  {slv_dev_addr, 1'b1}, mcu_sel), UVM_LOW)
    write_mcu_i2c_tx_data(mcu_sel, {slv_dev_addr, 1'b1});

    if (byte_count == 1) begin
        // MODIFY-1: Restore the previously passing single-byte sequence.
        polling_mcu_i2c_status_reg(mcu_sel, 6, 1'b1);
        polling_mcu_i2c_status_reg(mcu_sel, 4, 1'b1);
        write_mcu_i2c_config_reg(mcu_sel, 8'hCE);
        polling_mcu_i2c_status_reg(mcu_sel, 3, 1'b1);

        `uvm_info(get_type_name(),
            $sformatf("Read RX data[0], expected=0x%02h", data[0]), UVM_LOW)
        read_mcu_i2c_rx_data_compare(mcu_sel, data[0]);
        #1us;
    end else begin
        // MODIFY-2: Restore repeated START + ACK for all burst lengths.
        `uvm_info(get_type_name(), "Burst read: write CFG=0x5E", UVM_LOW)
        write_mcu_i2c_config_reg(mcu_sel, 8'h5E);

        foreach (data[i]) begin
            deadline = $time + 1ms;
            do begin
                mcu_reg_rd(reg_page, status_offset, status);

                if (status[3] !== 1'b1 && $time >= deadline) begin
                    mcu_reg_rd(reg_page, int_flag_offset, int_flag);
                    `uvm_fatal("MCU_I2C_MASTER",
                        $sformatf("RX Q2 timeout mcu_sel=%0d index=%0d count=%0d scl_spd=%0d status=0x%02h int_flag=0x%02h",
                                  mcu_sel, i, byte_count, scl_spd, status, int_flag))
                    return;
                end
            end while (status[3] !== 1'b1);

            // MODIFY-3: Arm pre-NACK before popping the penultimate byte.
            if (i == byte_count - 2) begin
                write_mcu_i2c_config_reg(mcu_sel, 8'hCE);
                `uvm_info(get_type_name(),
                    $sformatf("Pre-NACK armed before popping data[%0d], final index=%0d",
                              i, byte_count - 1), UVM_LOW)
            end

            `uvm_info(get_type_name(),
                $sformatf("Read RX data[%0d], expected=0x%02h", i, data[i]), UVM_LOW)
            read_mcu_i2c_rx_data_compare(mcu_sel, data[i]);
        end
    end

    `uvm_info(get_type_name(), "Request STOP and wait for idle", UVM_LOW)
    write_mcu_i2c_config_reg(mcu_sel, 8'h2E);
    polling_mcu_i2c_config_reg(mcu_sel, 1, 1'b0);
    polling_mcu_i2c_status_reg(mcu_sel, 0, 1'b1);

    mcu_reg_rd(reg_page, status_offset, status);

    if (status[1:0] !== 2'b01) begin
        `uvm_fatal("MCU_I2C_MASTER",
            $sformatf("I2C not idle after STOP mcu_sel=%0d status=0x%02h",
                      mcu_sel, status))
        return;
    end

    if (status[3:2] !== 2'b00)
        `uvm_error("MCU_I2C_MASTER",
            $sformatf("Unexpected RX data after STOP mcu_sel=%0d count=%0d status=0x%02h",
                      mcu_sel, byte_count, status))

    trigger_cov_host_and_mcu();
    `uvm_info(get_type_name(),
        $sformatf("MCU I2C master READ END mcu_sel=%0d count=%0d",
                  mcu_sel, byte_count), UVM_LOW)
endtask



// 中文：驗證 TCON 與其他 Host region 的 I2C 讀寫權限、allow-list 邊界與 lock。先從 run_phase 的 case (tc) 看每個測試怎麼進入。
// EN: Checks I2C read/write permissions for TCON and other Host regions, allow-list boundaries, and locking. Start at case (tc) in run_phase.
class i2c_rw_tcon_page_access_block_and_lock_test extends host_i2c_base_test;
    `uvm_component_utils(i2c_rw_tcon_page_access_block_and_lock_test)

    typedef struct packed {
        logic [31:0] first_addr;
        logic [31:0] last_addr;
        bit allow_test_entry;
    } tcon_range_t;

    // 中文：每列是起始位址、含尾端的 byte 位址，以及該區間是否受 ALLOW_TEST_ENTRY 影響。Page 45 由 TC1 單獨驗證。
    // EN: Each row holds the start address, inclusive last byte address, and whether ALLOW_TEST_ENTRY affects the range. TC1 tests page 45 separately.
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
        '{32'h1000_5600, 32'h1000_67FF, 1'b0} // MODIFY: Include page 56 slices.
    };

    typedef enum int {BOOT_LOG, AHB_DMA, CRC_REG, MCU_CTRL_REG, UART_REG, INT_CTRL, CRYPTO_REG, TIMER_REG} non_tcon_region_e;
    localparam int NUM_NON_TCON_REGIONS = int'(TIMER_REG) + 1;
    // 中文：這張表的上限是最後一個可涵蓋的 byte。4-byte access 從 addr 到 addr+3，四個 byte 都要在範圍內。
    // EN: The upper bound is the last covered byte. A four-byte access spans addr through addr+3, and all four bytes must fit.
    localparam logic [31:0] NON_TCON_RANGES[NUM_NON_TCON_REGIONS][2] = '{
        '{32'h0020_0000, 32'h0020_0FFF},
        '{32'h0020_2000, 32'h0020_200E}, // MODIFY: AHB_DMA byte range / AHB_DMA 位元組範圍
        '{32'h0021_2002, 32'h0021_200D}, // MODIFY: CRC_REG byte range / CRC_REG 位元組範圍
        '{32'h1001_F530, 32'h1001_F5D8}, // MODIFY: MCU register probe envelope.
        '{32'h1005_0000, 32'h1005_0FFF},
        '{32'h1005_1000, 32'h1005_1FFF},
        '{32'h1005_2000, 32'h1005_3FFF},
        '{32'h1005_4000, 32'h1005_4FFF}
    };
    // MODIFY: 允許選址的實際區段，完整 access 都必須在同一段內。
    // Exact probe windows. Each entire access must fit inside a window.
    localparam logic [31:0] TCON_PROBE_WINDOWS[32][2] = '{
        '{32'h1000_0003, 32'h1000_0006},
        '{32'h1000_0008, 32'h1000_000B},
        '{32'h1000_002B, 32'h1000_002E},
        '{32'h1000_0064, 32'h1000_0067},
        '{32'h1000_0210, 32'h1000_021F},
        '{32'h1000_027A, 32'h1000_0280},
        '{32'h1000_0402, 32'h1000_0406},
        '{32'h1000_0799, 32'h1000_07A0},
        '{32'h1000_07B2, 32'h1000_07BF},
        '{32'h1000_0ABF, 32'h1000_0AC3},
        '{32'h1000_0B05, 32'h1000_0B08},
        '{32'h1000_0BA8, 32'h1000_0BAF},
        '{32'h1000_0D00, 32'h1000_0D08},
        '{32'h1000_1950, 32'h1000_19FF},
        '{32'h1000_1A00, 32'h1000_1AFF},
        '{32'h1000_1B00, 32'h1000_1B4F},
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
    localparam int MAX_BURST_LEN = 8; // MODIFY: Randomize from 2 to 8 bytes, depending on pattern.
    localparam int MAX_PROBE_TRIES = 128;
    localparam int PAGE_45_RANGE = 6;

    bit tcon_protected_addr[bit [31:0]];
    logic [31:0] tcon_probe[$size(TCON_RANGES)];
    // 中文：每個 TCON 區間記住選址時抽到的資料寬度，後續各個權限條件與 I2C 位址模式都沿用該值。
    // EN: Stores the data-width choice per TCON range and reuses it across permission conditions and I2C address modes.
    bit tcon_use_amba[$size(TCON_RANGES)]; // MODIFY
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

        // 中文：用 +TC=1～5 指定情境。沒有指定時，隨機挑一個 TC。
        // EN: Use +TC=1 through +TC=5 to select a scenario. Without it, the test randomly selects one TC.
        if (!$value$plusargs("TC=%d", tc))
            tc = $urandom_range(5, 1);
        if (!(tc inside {[1:5]}))
            `uvm_fatal(get_type_name(), "Use +TC=1, 2, 3, 4, or 5")

        // 中文：TC1 的 preset 在初始化時帶入 test mode，供 page 45 使用。
        // EN: TC1 passes the test-mode argument during initialization for page 45.
        if (tc == 1)
            mcu_test_preset(0, 0, 1);
        else
            mcu_test_preset();

        set_i2c_32bit_mode(dev32);
        #100us;
        force_eff_mcu_debug_en(1'b1);
        if (tc != 5) begin
            // 中文：把 class 提供的 protected 位址做成查詢表，供 TCON 選址時跳過。
            // EN: Build a lookup of protected addresses from the class so TCON candidate selection can skip them.
            foreach (tcon_reg_set_n9.protected_reg[i])
                tcon_protected_addr[tcon_reg_set_n9.protected_reg[i]] = 1'b1;
        end

        case (tc)
            1: begin
                `uvm_info(get_type_name(), "TC1: Page 45 in test mode", UVM_LOW)
                force_allow_list_and_gpio_prot_enable(.i2c_en(0), .aux_en(0), .gpio_en(0));
                set_mcu_scb_compare(0);
                set_allow_test_entry(1'b1);
                select_tcon_probe(PAGE_45_RANGE, bit'($urandom_range(1, 0)));
                set_mcu_scb_compare(1);

                set_allow_test_entry(1'b0);
                force_eff_mcu_debug_en(1'b0);
                check_single_probe(dev32, tcon_probe[PAGE_45_RANGE],
                                   tcon_use_amba[PAGE_45_RANGE], 1'b0, "TC1 I2C32 ENTRY=0");
                force_eff_mcu_debug_en(1'b1);
                set_allow_test_entry(1'b1);
                force_eff_mcu_debug_en(1'b0);
                check_single_probe(dev32, tcon_probe[PAGE_45_RANGE],
                                   tcon_use_amba[PAGE_45_RANGE], 1'b1, "TC1 I2C32 ENTRY=1");

                set_i2c_16bit_mode(dev16);
                check_single_probe(dev16, tcon_probe[PAGE_45_RANGE], 1'b0, 1'b1, "TC1 I2C16 ENTRY=1");
                force_eff_mcu_debug_en(1'b1);
                set_allow_test_entry(1'b0);
                force_eff_mcu_debug_en(1'b0);
                check_single_probe(dev16, tcon_probe[PAGE_45_RANGE], 1'b0, 1'b0, "TC1 I2C16 ENTRY=0");
            end
            // MODIFY: 單筆 hit/miss 使用同一份 allow list。 / Single accesses share one allow list.
            2: check_list_access(dev32);
            // MODIFY: 每場抽一種圖樣、長度和位址模式。 / Draw one burst pattern, length and address mode.
            3: begin
                if ($urandom_range(1, 0)) begin
                    set_i2c_16bit_mode(dev16);
                    check_burst_boundary(dev16, 16);
                end else begin
                    check_burst_boundary(dev32, 32);
                end
            end
            // MODIFY: 原 TC3 改為 TC4。 / Move the default-region test to TC4.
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
            // MODIFY: 原 TC4 改為 TC5。 / Move the lock test to TC5.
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

    // 中文：由 MCU 寫入 controls high byte 的 bit 3，使用既有 helper 讀回確認。
    // EN: The MCU writes bit 3 of the control register's high byte and verifies it through the existing readback helper.
    local task set_allow_test_entry(input bit enable);
        localparam logic [7:0] CONTROLS_HIGH_BYTE = 8'h03;
        localparam logic [7:0] ALLOW_TEST_ENTRY_MASK = 8'h08;

        mcu_reg_wr_bits_and_rd_check(m_host_top_cfg.access_blocking_page_addr_1, CONTROLS_HIGH_BYTE, enable << 3, ALLOW_TEST_ENTRY_MASK);
    endtask

    // 中文：這裡切換的是 I2C 內部位址長度。每筆資料寬度由傳給檢查 task 的 use_amba 決定。
    // EN: This changes the internal I2C address length. The data width is selected through use_amba in the check task.
    local task set_i2c_32bit_mode(output logic [6:0] dev_addr);
        m_host_top_cfg.i2c_32bit_addr_mode = 1'b1;
        i2c_test_preset();
        rand_i2c_ffm_dev_addr(dev_addr);
    endtask

    // 中文：切到 16-bit 內部位址後，使用硬體設定的 I2C slave address 0。
    // EN: After selecting 16-bit internal addressing, use the hardware-configured I2C slave address 0.
    local task set_i2c_16bit_mode(output logic [6:0] dev_addr);
        m_host_top_cfg.i2c_32bit_addr_mode = 1'b0;
        set_i2c_16bit_in_32bit_addr();
        dev_addr = m_host_top_cfg.hw_i2c_slv_dev_addr_0;
    endtask

    // 中文：避開已知特殊位址及 W1C、write-only、ignore 清單的 byte，讓後續讀寫比對有可預期的基準。
    // EN: Exclude known special addresses and bytes listed as W1C, write-only, or ignored so later read/write checks have a predictable baseline.
    local function bit is_probe_allowed(input logic [31:0] addr, input bit use_amba);
        if (addr inside {[32'h1001_A500:32'h1001_A7FF]})
            return 1'b0;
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

    // 中文：由 MCU 讀原值、嘗試寫反值、讀取變化後再還原。還原確認成功時，以 XOR 得到實際改變的 bit mask。
    // EN: Read the baseline through the MCU, try its complement, read back the changes, then restore the baseline. When restoration is confirmed, XOR identifies the bits that changed.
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
        if (!$isunknown({before_data, changed_data, restored_data}) && restored_data === before_data)
            mask = before_data ^ changed_data;
    endtask

    local task randomize_non_tcon_probe(input non_tcon_region_e region_id, output logic [31:0] addr);
        bit random_ok;
        int data_bytes;
        data_bytes = (region_id == MCU_CTRL_REG) ? 1 : 4;
        // 中文：一般 non-TCON 區間抽 4-byte 對齊的 word 起址。MCU_CTRL_REG 走 byte path，所以允許 1-byte 位址。
        // EN: Most non-TCON regions select a four-byte-aligned word start. MCU_CTRL_REG uses the byte path and allows single-byte addresses.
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
                // MODIFY: 限制在 F5 指定的 byte 區段。 / Use only the specified F5 byte slices.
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
                random_ok = uart_set_n9.randomize() with { // MODIFY
                    data_num == 4;
                    byte_num == 4;
                    addr inside {32'h1005_000C, 32'h1005_0010};
                };
                addr = uart_set_n9.addr;
            end
            INT_CTRL: begin
                random_ok = int_control_set_n9.randomize() with { // MODIFY
                    data_num == 4;
                    byte_num == 4;
                    addr[1:0] == 2'b00;
                    addr inside {[32'h1005_1014:32'h1005_10FC]};
                };
                addr = int_control_set_n9.addr;
            end
            CRYPTO_REG: begin
                random_ok = crypto_set_n9.randomize() with { // MODIFY
                    data_num == 4;
                    byte_num == 4;
                    addr[1:0] == 2'b00;
                    addr inside {[32'h1005_2400:32'h1005_24FC]};
                };
                addr = crypto_set_n9.addr;
            end
            TIMER_REG: begin
                random_ok = timer_set_n9.randomize() with { // MODIFY
                    data_num == 4;
                    byte_num == 4;
                    addr inside {32'h1005_4040, 32'h1005_4044, 32'h1005_4048};
                };
                addr = timer_set_n9.addr;
            end
            default: `uvm_fatal(get_type_name(), "Unknown non-TCON region")
        endcase
        // 中文：同時檢查 randomize 的回傳值、位址是否有效，以及整筆 access 是否落在 byte 範圍內。
        // EN: Check the randomize result, verify that the address is known, and ensure the whole access fits inside the byte range.
        if (!random_ok || $isunknown(addr) ||
            addr < NON_TCON_RANGES[region_id][0] || addr > NON_TCON_RANGES[region_id][1] - (data_bytes - 1))
            `uvm_fatal(get_type_name(), $sformatf("Cannot randomize access in %s", region_id.name()))
    endtask

    // MODIFY: TC2 只找抽到的 non-TCON 區間，TC4 逐區找。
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

    // MODIFY: 整筆 word 或 burst 必須落在一個指定區段與同一個 page。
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
            // MODIFY: TC4 可改用 byte 繼續驗該區間的權限。
            // TC4 can fall back to byte access to keep checking the region's permissions.
            `uvm_warning(get_type_name(),
                         $sformatf("TC4: No shared AMBA/byte probe in %08h-%08h after %0d tries, retrying byte mode",
                                   first_addr, last_addr, tries))
            probe_amba = 1'b0;
        end while (1);

        `uvm_fatal(get_type_name(),
                   $sformatf("No writable TCON probe in %08h-%08h amba32=%0b after %0d probes (%0d eligible)",
                             first_addr, last_addr, probe_amba, tries, candidates.size()))
    endtask

    // MODIFY: 沿用舊流程，依全部 entry 判定單筆 hit/miss。
    // Use the original approach of classifying each single access against all entries.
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
        entries[0].start_addr = tcon_probe[tcon_indices[0]];
        entries[0].end_addr = entries[0].start_addr;
        entries[1] = new();
        entries[1].start_addr = non_tcon_probe[non_tcon_indices[0]];
        entries[1].end_addr = entries[1].start_addr +
                              ((non_tcon_indices[0] == MCU_CTRL_REG) ? 0 : 3);
        i2c_allow_list_config(entries.size(), entries);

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

    // MODIFY: 固定 ENTRY=0，隔離有效 DEBUG 的擋寫條件。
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

    // MODIFY: 在送 I2C burst 前，用 MCU 連續寫入、整段讀回，再還原整段。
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
            mcu_byte_rd(addr[31:8], addr[7:0], original[i]);
            if ($isunknown(original[i]))
                return;
        end

        foreach (original[i]) begin
            addr = base_addr + i;
            mcu_byte_wr(addr[31:8], addr[7:0], original[i] ^ masks[i]);
        end

        valid = 1'b1;
        foreach (original[i]) begin
            addr = base_addr + i;
            mcu_byte_rd(addr[31:8], addr[7:0], actual);
            if ((actual & masks[i]) !== ((original[i] ^ masks[i]) & masks[i]))
                valid = 1'b0;
        end

        foreach (original[i]) begin
            addr = base_addr + i;
            mcu_byte_wr(addr[31:8], addr[7:0], original[i]);
        end
        foreach (original[i]) begin
            addr = base_addr + i;
            mcu_byte_rd(addr[31:8], addr[7:0], actual);
            if (actual !== original[i])
                `uvm_fatal(get_type_name(),
                           $sformatf("TC3: MCU could not restore addr=%08h exp=%02h got=%02h",
                                     addr, original[i], actual))
        end
    endtask

    // MODIFY: 按 page 搜尋，並重用已測過的 byte mask。
    // Search page by page and reuse masks for bytes already probed.
    local task select_burst_probe(
        input int burst_len,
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
                                    burst_len, candidates);
            candidates.shuffle();
            foreach (candidates[i]) begin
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

    // MODIFY: 隨機選邊界和 entry 順序，保留兩筆重疊 entry 給 DUT 比對。
    // Randomize boundaries and entry order while programming both overlapping entries into the DUT.
    local task build_burst_allow_list(
        input burst_pattern_e pattern, input logic [31:0] burst_addr, input int burst_len,
        output address_list_entry entries[]
    );
        int first_allowed, last_allowed, second_start;
        logic [31:0] dummy_addr;

        entries = new[(pattern inside {BURST_OVERLAP, BURST_GAP}) ? 2 : 1];
        foreach (entries[i])
            entries[i] = new();

        first_allowed = 0;
        last_allowed = burst_len - 1;
        second_start = -1;

        case (pattern)
            BURST_ALLOW_BLOCK: last_allowed = $urandom_range(burst_len - 2, 0);
            BURST_BLOCK_ALLOW: first_allowed = $urandom_range(burst_len - 1, 1);
            BURST_ALL_ALLOW: begin end
            BURST_ALL_BLOCK: begin
                dummy_addr = 32'h1000_0003;
                if (dummy_addr >= burst_addr && dummy_addr < burst_addr + burst_len)
                    dummy_addr = 32'h1000_5200;
                entries[0].start_addr = dummy_addr;
                entries[0].end_addr = dummy_addr;
                return;
            end
            BURST_OVERLAP: begin
                second_start = $urandom_range(burst_len - 2, 1);
                last_allowed = $urandom_range(burst_len - 2, second_start);
            end
            BURST_GAP: begin
                last_allowed = $urandom_range(burst_len - 3, 0);
                second_start = $urandom_range(burst_len - 1, last_allowed + 2);
            end
            BURST_BLOCK_ALLOW_BLOCK: begin
                first_allowed = $urandom_range(burst_len - 2, 1);
                last_allowed = $urandom_range(burst_len - 2, first_allowed);
            end
            default: `uvm_fatal(get_type_name(), "TC3: Unknown burst pattern")
        endcase

        entries[0].start_addr = burst_addr + first_allowed;
        entries[0].end_addr = burst_addr + last_allowed;
        if (second_start >= 0) begin
            entries[1].start_addr = burst_addr + second_start;
            entries[1].end_addr = burst_addr + burst_len - 1;
            entries.shuffle();
        end
    endtask

    local task check_burst_boundary(input logic [6:0] dev_addr, input int addr_bits);
        address_list_entry entries[];
        byte payload[$];
        logic [31:0] addr, burst_addr;
        logic [7:0] before_data[], burst_rw_mask[];
        logic [7:0] expected, mcu_rdata, i2c_rdata;
        burst_pattern_e pattern;
        int min_len, burst_len;
        bit hit;

        pattern = burst_pattern_e'($urandom_range(int'(BURST_BLOCK_ALLOW_BLOCK), 0));
        case (pattern)
            BURST_GAP: min_len = 6;
            BURST_OVERLAP: min_len = 4;
            BURST_BLOCK_ALLOW_BLOCK: min_len = 3;
            default: min_len = 2;
        endcase
        burst_len = $urandom_range(MAX_BURST_LEN, min_len);
        before_data = new[burst_len];

        set_allow_test_entry(1'b0);
        set_mcu_scb_compare(0);
        set_i2c_scb_compare(0);
        select_burst_probe(burst_len, burst_addr, burst_rw_mask);
        build_burst_allow_list(pattern, burst_addr, burst_len, entries);
        i2c_allow_list_config(entries.size(), entries);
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
            mcu_byte_rd(addr[31:8], addr[7:0], before_data[i]);
            if ($isunknown(before_data[i]))
                `uvm_fatal(get_type_name(), $sformatf("TC3: Unknown burst baseline addr=%08h", addr))
            payload.push_back(byte'(before_data[i] ^ burst_rw_mask[i]));
        end

        m_i2c_seq.i2c_sequential_byte_write(dev_addr, burst_addr, burst_len,
                                           payload[0:burst_len-1]);
        #20us;

        // 每個 byte 獨立依所有 entry 的聯集比對，等整段比完再還原。
        // Check each byte against the union of all entries before restoring the entire span.
        foreach (before_data[i]) begin
            addr = burst_addr + i;
            hit = is_in_allow_list(addr, entries.size(), entries);
            expected = hit ? payload[i] : before_data[i];
            mcu_byte_rd(addr[31:8], addr[7:0], mcu_rdata);
            i2c_byte_rd(dev_addr, addr, i2c_rdata);
            if ((mcu_rdata & burst_rw_mask[i]) !== (expected & burst_rw_mask[i]) ||
                (i2c_rdata & burst_rw_mask[i]) !== (expected & burst_rw_mask[i]))
                `uvm_error(get_type_name(),
                           $sformatf("TC3 %s addr=%08h hit=%0b sent=%02h exp=%02h MCU=%02h I2C=%02h mask=%02h",
                                     pattern.name(), addr, hit, payload[i], expected,
                                     mcu_rdata, i2c_rdata, burst_rw_mask[i]))
        end
        foreach (before_data[i]) begin
            addr = burst_addr + i;
            mcu_byte_wr(addr[31:8], addr[7:0], before_data[i]);
        end

        force_eff_mcu_debug_en(1'b1);
        set_i2c_scb_compare(1);
        set_mcu_scb_compare(1);
    endtask

    // 中文：先配置四筆 allow-list entry，再交給既有 lock 驗證流程。
    // EN: Configure four allow-list entries and run the existing lock verification flow.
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
        // 中文：收集 lock register 和受鎖保護的資料位址，交由 helper 檢查鎖前、鎖後以及 W1S 行為。
        // EN: Collect the lock register and protected data addresses for the helper's before-lock, after-lock, and W1S checks.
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
