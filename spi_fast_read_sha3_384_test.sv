// MODIFY: Create backpressure through AHB HREADY
`define STRETCH_IF  `HOST_TOP.u_host_if.i_ddc_ii_0_ffm
`define STRETCH_DDC `HOST_TOP.u_host_if.i_ddc_ii_0_ffm.u_ddctop0_ffm

task configure_stretch_delay(int delay_cycle, string operation);

`ifndef POST

    bit is_write;
    bit trigger_hit;
    bit stretch_seen;
    bit ahb_seen;

    trigger_hit  = 0;
    stretch_seen = 0;
    ahb_seen     = 0;

    if (delay_cycle <= 0)
        return;

    if (operation != "WRITE" && operation != "READ") begin
        `uvm_error(get_type_name(),
                   $sformatf("Invalid operation = %s", operation))
        return;
    end

    is_write = (operation == "WRITE");

    `uvm_info(get_type_name(),
        $sformatf("Configure clock stretching: %0d ns, operation=%s",
                  delay_cycle, operation), UVM_LOW)

    // MODIFY: Wait for matching AHB transfer
    fork
        begin
            fork
                begin
                    forever begin

                        @(posedge `STRETCH_IF.clk);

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

                            // Check HREADY in data phase
                            @(negedge `STRETCH_IF.clk);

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

        if (!ahb_seen)
            `uvm_error(get_type_name(),
                $sformatf("%s: No matching AHB transfer", operation))
        else
            `uvm_error(get_type_name(),
                $sformatf("%s: No AHB HREADY low detected", operation))

        return;
    end

    // MODIFY: Follow DD's HREADY stall method
    `uvm_info(get_type_name(),
        $sformatf("%s: Force ahb_hready = 0", operation),
        UVM_LOW)

    force `HOST_TOP.ahb_hready = 1'b0;

    // MODIFY: Monitor stretching throughout the stall
    fork
        begin
            fork
                begin
                    forever begin

                        @(posedge `STRETCH_IF.clk);

                        if (is_write) begin
                            if ((`STRETCH_DDC.read_wait === 1'b1) &&
                                (`STRETCH_DDC.sclko     === 1'b0))
                                stretch_seen = 1;
                        end
                        else begin
                            if ((`STRETCH_DDC.write_wait === 1'b1) &&
                                (`STRETCH_DDC.sclko      === 1'b0))
                                stretch_seen = 1;
                        end

                    end
                end

                begin
                    #(delay_cycle * 1ns);
                end

            join_any
            disable fork;
        end
    join

    // MODIFY: Always release before reporting errors
    release `HOST_TOP.ahb_hready;

    `uvm_info(get_type_name(),
        $sformatf("%s: Released ahb_hready", operation),
        UVM_LOW)

    if (!stretch_seen) begin
        `uvm_error(get_type_name(),
            $sformatf("%s: No clock stretching detected",
                      operation))
    end
    else begin
        `uvm_info(get_type_name(),
            $sformatf("%s: Clock stretching detected",
                      operation), UVM_LOW)
    end

`else
    `uvm_warning(get_type_name(),
                 "Clock stretch injection skipped in POST")
`endif

endtask : configure_stretch_delay

`undef STRETCH_IF
`undef STRETCH_DDC

virtual task i2c_random_data_rw_clock_stretch(
    input logic [6:0]  slv_dev_addr,
    input logic [31:0] addr_que[$],
    input int          stretch_delay_cycle,
    input int          count = 5
);

    int loop;

    loop = 0;

    `uvm_info(get_type_name(),
        $sformatf(
            "i2c_random_data_rw_clock_stretch START: slv_dev_addr=0x%02h, addr_que=%p, stretch_delay=%0d",
            slv_dev_addr, addr_que, stretch_delay_cycle),
        UVM_LOW)

    enable_clock_stretching(1);
    #1us;

    // WRITE
    fork
        begin
            foreach (addr_que[i]) begin
                if (loop < count) begin

                    m_i2c_seq.i2c_byte_write(
                        slv_dev_addr,
                        addr_que[i],
                        $urandom
                    );

                    #($urandom_range(15,5) * 1us);
                    loop++;

                end
            end
        end

        begin
            if (stretch_delay_cycle > 0) begin

                // MODIFY: Remove #1us
                configure_stretch_delay(
                    stretch_delay_cycle, "WRITE"
                );

            end
        end
    join

    loop = 0;

    // READ
    fork
        begin
            foreach (addr_que[i]) begin
                if (loop < count) begin

                    m_i2c_seq.i2c_byte_read(
                        slv_dev_addr,
                        addr_que[i]
                    ); // Compare in I2C SCB

                    #($urandom_range(15,5) * 1us);
                    loop++;

                end
            end
        end

        begin
            if (stretch_delay_cycle > 0) begin

                // MODIFY: Enable READ stretching
                configure_stretch_delay(
                    stretch_delay_cycle, "READ"
                );

            end
        end
    join

    `uvm_info(get_type_name(),
        "i2c_random_data_rw_clock_stretch END",
        UVM_LOW)

endtask : i2c_random_data_rw_clock_stretch
