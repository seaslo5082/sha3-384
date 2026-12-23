`define STRETCH_IF  `HOST_TOP.u_host_if.i_ddc_ii_0_ffm
`define STRETCH_DDC `HOST_TOP.u_host_if.i_ddc_ii_0_ffm.u_ddctop0_ffm

// MODIFY: 216MHz RTL clock
`define STRETCH_CLK `STRETCH_IF.clk

task configure_stretch_delay(int delay_cycle, string operation);

`ifndef POST

    bit is_write;
    bit trigger_hit;
    bit stretch_seen;
    bit ahb_seen;
    bit delay_done;

    realtime start_time;
    realtime end_time;

    trigger_hit  = 0;
    stretch_seen = 0;
    ahb_seen     = 0;
    delay_done   = 0;

    if (delay_cycle <= 0)
        return;

    if (operation != "WRITE" && operation != "READ") begin
        `uvm_error(get_type_name(),
            $sformatf("Invalid operation = %s", operation))
        return;
    end

    is_write = (operation == "WRITE");

    `uvm_info(get_type_name(),
        $sformatf(
            "Configure clock stretching START: delay=%0d cycles, operation=%s",
            delay_cycle, operation),
        UVM_LOW)

    // MODIFY: Wait for matching AHB transaction
    fork
        begin
            fork
                begin
                    forever begin

                        @(posedge `STRETCH_CLK);

                        if ((`STRETCH_IF.ahb_htrans[1] === 1'b1) &&
                            (`STRETCH_IF.ahb_hwrite   === is_write) &&
                            (`STRETCH_IF.ahb_hready   === 1'b1)) begin

                            ahb_seen = 1;

                            `uvm_info(get_type_name(),
                                $sformatf(
                                    "AHB %s detected, addr=0x%08h",
                                    operation,
                                    `STRETCH_IF.ahb_haddr),
                                UVM_LOW)

                            @(negedge `STRETCH_CLK);

                            if (`HOST_TOP.ahb_hready === 1'b0) begin
                                trigger_hit = 1;
                                break;
                            end

                        end
                    end
                end

                begin
                    #2ms;
                end

            join_any
            disable fork;
        end
    join

    if (!trigger_hit) begin

        if (!ahb_seen) begin
            `uvm_error(get_type_name(),
                $sformatf("%s: No matching AHB transaction",
                          operation))
        end
        else begin
            `uvm_error(get_type_name(),
                $sformatf("%s: No ahb_hready low detected",
                          operation))
        end

        return;
    end

    // MODIFY: Force HREADY
    `uvm_info(get_type_name(),
        $sformatf("%s: Force ahb_hready = 0", operation),
        UVM_LOW)

    force `HOST_TOP.ahb_hready = 1'b0;

    start_time = $realtime;

    // MODIFY: Count actual 216MHz RTL clock cycles
    fork
        begin
            fork
                begin

                    repeat (delay_cycle) begin

                        @(posedge `STRETCH_CLK);

                        if (is_write) begin

                            if ((`STRETCH_DDC.read_wait === 1'b1) &&
                                (`STRETCH_DDC.sclko     === 1'b0)) begin

                                stretch_seen = 1;

                            end

                        end
                        else begin

                            if ((`STRETCH_DDC.write_wait === 1'b1) &&
                                (`STRETCH_DDC.sclko      === 1'b0)) begin

                                stretch_seen = 1;

                            end

                        end
                    end

                    // Avoid release at sampling edge
                    @(negedge `STRETCH_CLK);

                    delay_done = 1;

                end

                // MODIFY: Prevent clock gating deadlock
                begin
                    #1ms;
                end

            join_any
            disable fork;
        end
    join

    // MODIFY: Always release HREADY
    release `HOST_TOP.ahb_hready;

    end_time = $realtime;

    `uvm_info(get_type_name(),
        $sformatf(
            "%s: Release ahb_hready, delay=%0d cycles, actual_time=%0.3f ns",
            operation,
            delay_cycle,
            (end_time - start_time) / 1ns),
        UVM_LOW)

    if (!delay_done) begin
        `uvm_error(get_type_name(),
            $sformatf("%s: RTL clock delay timeout", operation))
        return;
    end

    // Check clock stretching
    if (!stretch_seen) begin

        `uvm_error(get_type_name(),
            $sformatf(
                "%s: No clock stretching detected, delay=%0d cycles",
                operation, delay_cycle))

    end
    else begin

        `uvm_info(get_type_name(),
            $sformatf(
                "%s: Clock stretching detected, delay=%0d cycles",
                operation, delay_cycle),
            UVM_LOW)

    end

    `uvm_info(get_type_name(),
        $sformatf("Configure clock stretching END: %s",
                  operation),
        UVM_LOW)

`else

    `uvm_warning(get_type_name(),
                 "Clock stretch injection skipped in POST")

`endif

endtask : configure_stretch_delay

`undef STRETCH_CLK
`undef STRETCH_IF
`undef STRETCH_DDC