local task build_burst_allow_list(
    input burst_pattern_e pattern,
    input logic [31:0] burst_addr,
    input int unit_count,
    input bit word_mode,
    output address_list_entry entries[]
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
        BURST_ALLOW_BLOCK:
            last_allowed = $urandom_range(unit_count - 2, 0);

        BURST_BLOCK_ALLOW:
            first_allowed = $urandom_range(unit_count - 1, 1);

        BURST_ALL_ALLOW: begin
        end

        BURST_ALL_BLOCK: begin
            dummy_addr = tc3_allow_list_addr(32'h1000_0003, word_mode);
            if (dummy_addr >= list_base &&
                dummy_addr < list_base + unit_count * unit_bytes)
                dummy_addr = tc3_allow_list_addr(32'h1000_5200, word_mode);

            entries[0].start_addr = dummy_addr;
            entries[0].end_addr = dummy_addr + (unit_bytes - 1); // MODIFY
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
    entries[0].end_addr = list_base + last_allowed * unit_bytes
                        + (unit_bytes - 1); // MODIFY

    if (second_start >= 0) begin
        entries[1].start_addr = list_base + second_start * unit_bytes;
        entries[1].end_addr = list_base + (unit_count - 1) * unit_bytes
                            + (unit_bytes - 1); // MODIFY
        entries.shuffle();
    end
endtask


entries = new[2];

entries[0] = new();
// MODIFY: Align the TCON hit entry to a complete word.
entries[0].start_addr = {tcon_probe[tcon_indices[0]][31:2], 2'b00};
entries[0].end_addr   = entries[0].start_addr + 32'd3;

entries[1] = new();
// MODIFY: Align the non-TCON hit entry, including MCU_CTRL_REG.
entries[1].start_addr = {non_tcon_probe[non_tcon_indices[0]][31:2], 2'b00};
entries[1].end_addr   = entries[1].start_addr + 32'd3;

i2c_allow_list_config(entries.size(), entries);