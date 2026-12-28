// ============================================================================
// Ready-to-Paste Snippet for tb_sse200_system.v
// Uses Winbond W25Q64JV 8 MB 3.3V behavioral VIP (verify/vip/w25q64jv.v)
// Matches your RTC porting structure:
//   - tb_clk (50 MHz: always #10 tb_clk = ~tb_clk)
//   - tb_reset_n (HOLD >= 600 ns so release passes VIP MASK_ERRORS = 500 ns!)
//   - sse200_kv260_top dut (...)
//   - cmsdk_uart_capture u_uart_capture0 (...)
// ============================================================================

/*
    // 1. Add QSPI wires in tb_sse200_system (near line 27):
    wire        qspi_sck;
    wire        qspi_ce_n;
    wire [3:0]  qspi_sio;

    // 2. Extend reset hold past VIP MASK_ERRORS (500 ns)!
    //    Replace `#300; tb_reset_n = 1;` with:
    //      #600;
    //      tb_reset_n = 1;

    // 3. Connect QSPI ports to dut (sse200_kv260_top):
    sse200_kv260_top dut (
        .pl_clk0      (tb_clk),
        .nreset       (tb_reset_n),
        .sys_uart_tx  (sys_uart_tx),
        .rtc1_RTCINT  (rtc1_RTCINT),
        .EXTGPIO      (EXTGPIO),
        .i_SWCLKTCK   (tb_swclktck),
        .ext_swdiotms (tb_swdiotms),
        .i_SWDOEN     (),
        .i_SWDO       (),
        .i_SWDIOTMS   (),
        .sysugclk_out (sysugclk_out),
        .RTCCLK       (rtc_clk_gen),
        // --- ADD THESE 3 PORTS ---
        .qspi_sck     (qspi_sck),
        .qspi_ce_n    (qspi_ce_n),
        .qspi_sio     (qspi_sio)
    );

    // 4. Instantiate Winbond W25Q64JV 8 MB 3.3V Flash VIP
    w25q64jv u_flash_vip (
        .CSn (qspi_ce_n),
        .CLK (qspi_sck),
        .IO0 (qspi_sio[0]),
        .IO1 (qspi_sio[1]),
        .IO2 (qspi_sio[2]),
        .IO3 (qspi_sio[3])
    );

    // 5. Load hex image AFTER #5 delay (so time-0 0xFF init does not overwrite!)
    //    Use ABSOLUTE path so Vivado xsim finds the file regardless of xsim cwd.
    initial begin
        #5;
        $readmemh("C:/Users/rulxu/Downloads/EF_QSPI_XIP_CTRL_main_fixed/EF_QSPI_XIP_CTRL-main/verify/vip/init.hex",
                  u_flash_vip.memory);

        // Seed unique words for eviction (+0x200) and 8 MB boundary verification
        u_flash_vip.memory[23'h000200 + 0] = 8'h77;
        u_flash_vip.memory[23'h000200 + 1] = 8'h66;
        u_flash_vip.memory[23'h000200 + 2] = 8'h55;
        u_flash_vip.memory[23'h000200 + 3] = 8'h44; // 0x44556677

        u_flash_vip.memory[23'h100000 + 0] = 8'hef;
        u_flash_vip.memory[23'h100000 + 1] = 8'hbe;
        u_flash_vip.memory[23'h100000 + 2] = 8'had;
        u_flash_vip.memory[23'h100000 + 3] = 8'hde; // 0xDEADBEEF

        u_flash_vip.memory[23'h7ffff0 + 0] = 8'hbe;
        u_flash_vip.memory[23'h7ffff0 + 1] = 8'hba;
        u_flash_vip.memory[23'h7ffff0 + 2] = 8'hfe;
        u_flash_vip.memory[23'h7ffff0 + 3] = 8'hca; // 0xCAFEBABE

        #5;
        $display("[VIP] W25Q64JV Memsize=%0d ADDR_MSB=%0d JEDEC=0x%02h%02h%02h QE=%b",
                 u_flash_vip.MEM_SIZE, u_flash_vip.ADDR_MSB,
                 u_flash_vip.MFR_ID, u_flash_vip.MEM_TYPE, u_flash_vip.CAPACITY_ID,
                 u_flash_vip.QE);
    end

    // 6. Bus contention & QE monitor
    always @(posedge sysugclk_out) begin
        if (tb_reset_n && ($realtime > 500.0)) begin
            if (u_flash_vip.QE === 1'b0)
                $display("[ERR] Flash VIP QE=0 at %0t!", $realtime);
            if (!qspi_ce_n && (^qspi_sio === 1'bx))
                $display("[ERR] QSPI SIO contention/X at %0t: %b", $realtime, qspi_sio);
        end
    end
*/
