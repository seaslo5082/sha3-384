local task check_page27(input logic [6:0] dev32);

    address_list_entry entries[];

    int path, rw, ro, lane;
    int ro_offsets[3] = '{'h12, 'h17, 'h1c};

    logic [6:0] dev;
    logic [7:0] green, green_after;

    // MODIFY
    logic [7:0] pattern, forced_pre, forced_post;

    logic [31:0] original, mask, baseline;
    logic [31:0] sent, actual, expected, rd, ignore_data;

    bit wide, dbg;
    string label;

    // Randomize access path and register offsets.
    if (!$value$plusargs("P27_PATH=%d", path))
        path = $urandom_range(2,0);

    if (!$value$plusargs("P27_RW=%h", rw))
        rw = $urandom_range(15,0);

    if (!$value$plusargs("P27_RO=%h", ro))
        ro = ro_offsets[$urandom_range(2,0)];

    if (!(path inside {[0:2]}) ||
        !(rw inside {[0:15]}) ||
        !(ro inside {'h12,'h17,'h1c}))

        `uvm_fatal("TC6",
            "Use P27_PATH=0/1/2, P27_RW=00..0F, P27_RO=12/17/1C")

    dev = dev32;

    if (path == 0)
        set_i2c_16bit_mode(dev);

    if (m_host_top_cfg.i2c_32bit_addr_mode !== (path != 0))
        `uvm_fatal("TC6","Unexpected I2C address mode")

    wide = (path == 2);

    if (wide)
        rw = rw & 'hfc;

    lane = wide ? (ro & 3) : 0;
    mask = wide ? '1 : 32'hff;

    set_mcu_scb_compare(0);
    set_i2c_scb_compare(0);

    // Save the original RW register value.
    original = p27_ctrl(rw, wide);

    if ($isunknown(original))
        `uvm_fatal("TC6","Unknown initial control bits")

    `uvm_info("TC6",
        $sformatf(
            "path=%0d RW=%02h RO=%02h blocked_byte=%02h",
            path, rw, ro, P27_BLOCK_BYTE
        ), UVM_LOW)

    // Test allow-list OFF, HIT and MISS.
    for (int state = 0; state < 3; state++) begin

        force_eff_mcu_debug_en(1'b1);

        if (state == 0) begin

            force_allow_list_and_gpio_prot_enable(
                .i2c_en(0),
                .aux_en(0),
                .gpio_en(0)
            );

        end
        else begin

            entries = new[1];
            entries[0] = new();

            entries[0].start_addr =
                (state == 1) ? P27_BASE : 32'h1000_5800;

            entries[0].end_addr =
                entries[0].start_addr + 32'hff;

            program_random_allow_list_slots(6, entries);

        end

        // Test DEBUG=0 and DEBUG=1.
        for (int d = 0; d < 2; d++) begin

            dbg = bit'(d);

            // Preload non-zero data through MCU.
            force_eff_mcu_debug_en(1'b1);

            #1us;

            baseline = '0;

            for (int k = 0; k < (wide ? 4 : 1); k++)
                baseline[k*8 +: 8] =
                    P27_BLOCK_BYTE ^ $urandom_range(254,1);

            p27_access(
                0, wide, 1, dev,
                P27_BASE+rw,
                baseline, ignore_data
            );

            if (p27_ctrl(rw,wide) !== baseline)

                `uvm_fatal("TC6",
                    $sformatf(
                        "Preload failed addr=%08h exp=%08h rtl=%08h",
                        P27_BASE+rw,
                        baseline,
                        p27_ctrl(rw,wide)
                    ))

            force_eff_mcu_debug_en(dbg);

            #1us;

            // bus=0: MCU
            // bus=1: I2C
            for (int bus = 0; bus < 2; bus++) begin

                label = $sformatf(
                    "%s path=%0d list=%s debug=%0b",
                    bus ? "I2C" : "MCU",
                    path,
                    state == 0 ? "OFF" :
                    (state == 1 ? "HIT" : "MISS"),
                    dbg
                );

                `uvm_info("TC6",label,UVM_LOW)

                // ====================================
                // RW register write check
                // ====================================

                baseline = p27_ctrl(rw,wide);

                if ($isunknown(baseline) ||
                    (!dbg &&
                     baseline == ({4{P27_BLOCK_BYTE}} & mask)))

                    `uvm_fatal("TC6",
                        {label," invalid RW baseline"})

                sent = (~baseline) & mask;

                p27_access(
                    bus, wide, 1, dev,
                    P27_BASE+rw,
                    sent, ignore_data
                );

                actual = p27_ctrl(rw,wide);

                expected = dbg ? sent : baseline;

                if (actual !== expected)

                    `uvm_error("TC6",
                        $sformatf(
                            "%s WRITE addr=%08h sent=%08h exp=%08h rtl=%08h",
                            label,
                            P27_BASE+rw,
                            sent,
                            expected,
                            actual
                        ))

                // ====================================
                // RW register read check
                // ====================================

                p27_access(
                    bus, wide, 0, dev,
                    P27_BASE+rw,
                    '0, rd
                );

                expected = dbg ?
                           expected :
                           ({4{P27_BLOCK_BYTE}} & mask);

                if (rd !== expected)

                    `uvm_error("TC6",
                        $sformatf(
                            "%s READ addr=%08h exp=%08h got=%08h",
                            label,
                            P27_BASE+rw,
                            expected,
                            rd
                        ))

                // ====================================
                // RO register write check
                // No force during write verification.
                // ====================================

                green = p27_peek(ro);

                if ($isunknown(green))
                    `uvm_fatal("TC6",
                        {label," unknown stored_green"})

                sent = {4{~green}};

                p27_access(
                    bus, wide, 1, dev,
                    P27_BASE+ro-lane,
                    sent, ignore_data
                );

                green_after = p27_peek(ro);

                if (green_after !== green)

                    `uvm_error("TC6",
                        $sformatf(
                            "%s RO changed addr=%08h old=%02h rtl=%02h",
                            label,
                            P27_BASE+ro,
                            green,
                            green_after
                        ))

                // ====================================
                // MODIFY BEGIN
                // Force non-zero RO data for read check.
                // ====================================

                case (ro)

                    8'h12: begin
                        pattern = 8'hA5;

                        force `APR_TOP.i09_rgb_capture.u_rgb_capture_reg.stored_green1[7:0] = 8'hA5;
                    end

                    8'h17: begin
                        pattern = 8'h5A;

                        force `APR_TOP.i09_rgb_capture.u_rgb_capture_reg.stored_green2[7:0] = 8'h5A;
                    end

                    8'h1C: begin
                        pattern = 8'hC3;

                        force `APR_TOP.i09_rgb_capture.u_rgb_capture_reg.stored_green3[7:0] = 8'hC3;
                    end

                endcase

                #100ns;

                // Confirm the forced RTL value.
                forced_pre = p27_peek(ro);

                // Perform MCU or I2C frontdoor read.
                p27_access(
                    bus, wide, 0, dev,
                    P27_BASE+ro-lane,
                    '0, rd
                );

                forced_post = p27_peek(ro);

                // Release before reporting errors.
                case (ro)

                    8'h12:
                        release `APR_TOP.i09_rgb_capture.u_rgb_capture_reg.stored_green1[7:0];

                    8'h17:
                        release `APR_TOP.i09_rgb_capture.u_rgb_capture_reg.stored_green2[7:0];

                    8'h1C:
                        release `APR_TOP.i09_rgb_capture.u_rgb_capture_reg.stored_green3[7:0];

                endcase

                #100ns;

                // Verify force before and after read.
                if (forced_pre !== pattern ||
                    forced_post !== pattern)

                    `uvm_error("TC6",
                        $sformatf(
                            "%s RO force addr=%08h exp=%02h pre=%02h post=%02h",
                            label,
                            P27_BASE+ro,
                            pattern,
                            forced_pre,
                            forced_post
                        ))

                // DEBUG=0: All read data must be zero.
                if (!dbg && rd !== 32'h0000_0000)

                    `uvm_error("TC6",
                        $sformatf(
                            "%s blocked RO addr=%08h exp=0 got=%08h",
                            label,
                            P27_BASE+ro-lane,
                            rd
                        ))

                // DEBUG=1: Check the selected byte lane.
                if (dbg && rd[8*lane +: 8] !== pattern)

                    `uvm_error("TC6",
                        $sformatf(
                            "%s RO READ addr=%08h lane=%0d exp=%02h got=%02h",
                            label,
                            P27_BASE+ro,
                            lane,
                            pattern,
                            rd[8*lane +: 8]
                        ))

                // ====================================
                // MODIFY END
                // ====================================

            end
        end
    end

    // Restore original RW register data.
    force_eff_mcu_debug_en(1'b1);

    #1us;

    p27_access(
        0, wide, 1, dev,
        P27_BASE+rw,
        original, ignore_data
    );

    if (p27_ctrl(rw,wide) !== original)
        `uvm_error("TC6","Failed to restore control data")

    set_mcu_scb_compare(1);
    set_i2c_scb_compare(1);

endtask