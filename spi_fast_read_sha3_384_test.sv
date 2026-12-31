// Preserve pin-control and reserved bits in byte and AMBA accesses.
local function bit [7:0] gpio_rw_mask(input bit [31:0] addr);

    case (addr)

        {m_host_top_cfg.dig_reg_page_addr_0, 8'h1C}:
            return 8'h38;

        {m_host_top_cfg.test_mode_page_addr_0, 8'hAF}:
            return 8'hD1;

        {m_host_top_cfg.test_mode_page_addr_1, 8'h0B}:
            return 8'h03;

        // MODIFY: Exclude bit[0] from write and readback checks.
        {m_host_top_cfg.test_mode_page_addr_0, 8'h76}:
            return 8'hFE;

        // MODIFY: Exclude bit[7] from write and readback checks.
        {m_host_top_cfg.test_mode_page_addr_0, 8'h77}:
            return 8'h7F;

        default:
            return 8'hFF;

    endcase

endfunction