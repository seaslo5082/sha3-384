class i2c_rw_mcu_mem_access_block_test extends host_i2c_base_test;

    `uvm_component_utils(i2c_rw_mcu_mem_access_block_test)

    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
    endfunction

    virtual function void connect_phase(uvm_phase phase);
        super.connect_phase(phase);
    endfunction

    // One aligned word in each writable memory region.
    localparam logic [31:0] FW_DLM_ADDR   = 32'h0010_2100;
    localparam logic [31:0] FW_ILM_ADDR   = 32'h0001_0100;
    localparam logic [31:0] BOOT_DLM_ADDR = 32'h0010_0110;
    localparam logic [31:0] NON_SALT_ADDR = 32'h001F_D100;

    task run_phase(uvm_phase phase);
        address_list_entry mem_entries[];
        logic [31:0] mem_addrs[4] = '{FW_DLM_ADDR, FW_ILM_ADDR, BOOT_DLM_ADDR, NON_SALT_ADDR};

        super.run_phase(phase);
        phase.raise_objection(this);

        mcu_test_preset();
        i2c_test_preset();
        #100us;

        mem_entries = new[$size(mem_addrs)];
        foreach (mem_addrs[i]) begin
            mem_entries[i] = new();
            mem_entries[i].start_addr = mem_addrs[i];
            mem_entries[i].end_addr = mem_addrs[i] + 32'd3;
        end
        i2c_allow_list_config(mem_entries.size(), mem_entries);

        force_allow_list_and_gpio_prot_enable(.i2c_en(0), .aux_en(0), .gpio_en(0));
        #100ns;
        check_mem_permissions("LIST_OFF");

        force_allow_list_and_gpio_prot_enable(.i2c_en(1), .aux_en(0), .gpio_en(0));
        #100ns;
        check_mem_permissions("LIST_ON_HIT");

        // Move each entry one word forward and retest the original words.
        foreach (mem_addrs[i]) begin
            mem_entries[i].start_addr = mem_addrs[i] + 32'd4;
            mem_entries[i].end_addr = mem_addrs[i] + 32'd7;
        end
        i2c_allow_list_config(mem_entries.size(), mem_entries);
        #100ns;
        check_mem_permissions("LIST_ON_MISS");

        force_allow_list_and_gpio_prot_enable(.i2c_en(0), .aux_en(0), .gpio_en(0));

        phase.phase_done.display_objections();
        phase.drop_objection(this);
        phase.phase_done.display_objections();
    endtask : run_phase

    local task check_mem_permissions(input string list_state);
        run_mem_access_case(list_state, "DEBUG",         1'b1, 1'b0, 1'b0, 1'b1);
        run_mem_access_case(list_state, "FW_LOAD",       1'b0, 1'b1, 1'b1, 1'b0);
        run_mem_access_case(list_state, "FW_LOAD_DIS_0", 1'b0, 1'b0, 1'b1, 1'b0);
        run_mem_access_case(list_state, "HOST_ACCESS_0", 1'b0, 1'b1, 1'b0, 1'b0);
        run_mem_access_case(list_state, "DO_NOT_LOAD_1", 1'b0, 1'b1, 1'b1, 1'b1);
    endtask

    local task run_mem_access_case(
        input string list_state,
        input string case_name,
        input bit debug_en,
        input bit fw_load_dis,
        input bit host_access_en,
        input bit do_not_load
    );
        bit fw_access_allowed;

        fw_access_allowed = debug_en || (fw_load_dis && host_access_en && !do_not_load);
        set_host_access_rules_sig(1'b0, 1'b0, debug_en, fw_load_dis, host_access_en, do_not_load);
        #100ns;

        `uvm_info(get_type_name(), $sformatf("%s %s: DEBUG=%0b FW_LOAD_DIS=%0b HOST_ACCESS_EN=%0b DO_NOT_LOAD=%0b", list_state, case_name, debug_en, fw_load_dis, host_access_en, do_not_load), UVM_LOW)
        check_mem_word_access("FW DLM", FW_DLM_ADDR, fw_access_allowed);
        check_mem_word_access("FW ILM", FW_ILM_ADDR, fw_access_allowed);
        check_mem_word_access("Boot DLM", BOOT_DLM_ADDR, debug_en);
        check_mem_word_access("Non-salt", NON_SALT_ADDR, debug_en);
    endtask

    local task check_mem_word_access(
        input string region_name,
        input logic [31:0] addr,
        input bit access_allowed
    );
        `uvm_info(get_type_name(), $sformatf("%s addr=0x%08h expected R/W=%s", region_name, addr, access_allowed ? "ALLOW" : "BLOCK"), UVM_LOW)
        if (access_allowed) begin
            i2c_write_valid_check(slv_dev_addr, addr, 1'b1);
            i2c_read_valid_check(slv_dev_addr, addr, 1'b1);
        end else begin
            i2c_write_fail_check(slv_dev_addr, addr, 1'b1);
            i2c_read_fail_check(slv_dev_addr, addr, 1'b1);
        end
    endtask

endclass
