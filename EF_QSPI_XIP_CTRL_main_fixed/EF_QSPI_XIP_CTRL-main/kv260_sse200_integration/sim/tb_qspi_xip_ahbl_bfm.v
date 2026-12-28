// ============================================================================
// Standalone AHB-Lite BFM Testbench for qspi_xip_kv260_wrapper + w25q64jv
// Uses real Xilinx IOBUF primitive (compile with: xelab -L unisims_ver glbl)
// ============================================================================
`timescale 1ns/1ps
`default_nettype wire

module tb_qspi_xip_ahbl_bfm;

`ifdef TEST_ERROR_ON_WRITE
    localparam ERR_ON_WRITE = 1'b1;
`else
    localparam ERR_ON_WRITE = 1'b0;
`endif

    localparam integer NUM_LINES    = 16;
    localparam integer LINE_SIZE    = 32;
    localparam integer RESET_CYCLES = 999; // ~40 us @ 50 MHz HCLK
    localparam integer CACHE_BYTES  = NUM_LINES * LINE_SIZE; // 512 B (0x200)

    // Clock & Reset (50 MHz HCLK = 20 ns period)
    reg         HCLK = 1'b0;
    reg         HRESETn = 1'b0;
    always #10 HCLK = ~HCLK;

    // AHB-Lite Master Signals
    reg         HSEL    = 1'b0;
    reg  [31:0] HADDR   = 32'h0;
    reg  [1:0]  HTRANS  = 2'b00; // IDLE=00, BUSY=01, NONSEQ=10, SEQ=11
    reg         HWRITE  = 1'b0;
    wire        HREADY;
    wire        HREADYOUT;
    wire [31:0] HRDATA;
    wire        HRESP;

    // Simulated slave mux HREADY stall from another slave
    reg         other_slave_sel       = 1'b0;
    reg         other_slave_hreadyout = 1'b1;
    assign HREADY = other_slave_sel ? other_slave_hreadyout : HREADYOUT;

    // External QSPI pins
    wire        qspi_sck;
    wire        qspi_ce_n;
    wire [3:0]  qspi_sio;

    // DUT: KV260 FPGA wrapper (includes EF_QSPI_XIP_CTRL_AHBL + 4x Xilinx IOBUF)
    qspi_xip_kv260_wrapper #(
        .NUM_LINES      (NUM_LINES),
        .LINE_SIZE      (LINE_SIZE),
        .RESET_CYCLES   (RESET_CYCLES),
        .ERROR_ON_WRITE (ERR_ON_WRITE)
    ) dut (
        .HCLK      (HCLK),
        .HRESETn   (HRESETn),
        .HSEL      (HSEL),
        .HADDR     (HADDR),
        .HTRANS    (HTRANS),
        .HWRITE    (HWRITE),
        .HREADY    (HREADY),
        .HREADYOUT (HREADYOUT),
        .HRDATA    (HRDATA),
        .HRESP     (HRESP),
        .qspi_sck  (qspi_sck),
        .qspi_ce_n (qspi_ce_n),
        .qspi_sio  (qspi_sio)
    );

    // Winbond W25Q64JV 8 MB 3.3V Flash VIP (datasheet-derived behavioral model)
    w25q64jv FLASH (
        .CSn (qspi_ce_n),
        .CLK (qspi_sck),
        .IO0 (qspi_sio[0]),
        .IO1 (qspi_sio[1]),
        .IO2 (qspi_sio[2]),
        .IO3 (qspi_sio[3])
    );

    // Counters
    integer pass_cnt = 0;
    integer fail_cnt = 0;
    integer contention_cnt = 0;
    integer qe_zero_cnt = 0;
    integer hrdata_x_cnt = 0;
    integer lat_cold_miss, lat_hit, lat_evict_miss;

    // Initialize Flash memory & verify VIP parameters
    initial begin
        // Wait past time 0 (VIP initializes array to 0xFF at t=0)
        #5;
        $readmemh("C:/Users/rulxu/Downloads/EF_QSPI_XIP_CTRL_main_fixed/EF_QSPI_XIP_CTRL-main/verify/vip/init.hex", FLASH.memory);

        // Unique eviction alias pattern at +0x200 (same index 0, different tag!)
        FLASH.memory[23'h000200 + 0] = 8'h77;
        FLASH.memory[23'h000200 + 1] = 8'h66;
        FLASH.memory[23'h000200 + 2] = 8'h55;
        FLASH.memory[23'h000200 + 3] = 8'h44; // LE word: 0x44556677

        // Back-to-back miss pattern at 0x000040 & 0x000060 (already in init.hex: 43424140, 63626160)
        // Unique patterns above 1 MB (0x100000) and near 8 MB end (0x7FFFF0)
        FLASH.memory[23'h100000 + 0] = 8'hef;
        FLASH.memory[23'h100000 + 1] = 8'hbe;
        FLASH.memory[23'h100000 + 2] = 8'had;
        FLASH.memory[23'h100000 + 3] = 8'hde; // LE word: 0xdeadbeef

        FLASH.memory[23'h7ffff0 + 0] = 8'hbe;
        FLASH.memory[23'h7ffff0 + 1] = 8'hba;
        FLASH.memory[23'h7ffff0 + 2] = 8'hfe;
        FLASH.memory[23'h7ffff0 + 3] = 8'hca; // LE word: 0xcafebabe
        FLASH.memory[23'h7ffff0 + 4] = 8'h78;
        FLASH.memory[23'h7ffff0 + 5] = 8'h56;
        FLASH.memory[23'h7ffff0 + 6] = 8'h34;
        FLASH.memory[23'h7ffff0 + 7] = 8'h12; // LE word: 0x12345678
        FLASH.memory[23'h7ffff0 + 8] = 8'h04;
        FLASH.memory[23'h7ffff0 + 9] = 8'h03;
        FLASH.memory[23'h7ffff0 + 10] = 8'h02;
        FLASH.memory[23'h7ffff0 + 11] = 8'h01; // LE word: 0x01020304
        FLASH.memory[23'h7ffff0 + 12] = 8'hdd;
        FLASH.memory[23'h7ffff0 + 13] = 8'hcc;
        FLASH.memory[23'h7ffff0 + 14] = 8'hbb;
        FLASH.memory[23'h7ffff0 + 15] = 8'haa; // LE word: 0xaabbccdd

        // Verify VIP parameters match Winbond W25Q64JV 8 MB
        #5;
        $display("[VIP] W25Q64JV Memsize=%0d ADDR_MSB=%0d JEDEC=0x%02h%02h%02h DevID=0x%02h QE=%b SR1=0x%02h SR2=0x%02h SR3=0x%02h err=%0d ERR_ON_WRITE=%0d",
                 FLASH.MEM_SIZE, FLASH.ADDR_MSB,
                 FLASH.MFR_ID, FLASH.MEM_TYPE, FLASH.CAPACITY_ID, FLASH.DEV_ID,
                 FLASH.QE, FLASH.sr1, FLASH.sr2, FLASH.sr3, FLASH.error_cnt, ERR_ON_WRITE);
        if (FLASH.MEM_SIZE !== 8388608 || FLASH.ADDR_MSB !== 22 ||
            FLASH.MFR_ID !== 8'hEF || FLASH.MEM_TYPE !== 8'h40 || FLASH.CAPACITY_ID !== 8'h17) begin
            $fatal(1, "[VIP] Parameter mismatch!");
        end

        // Global timeout guard
        #500_000;
        $display("[FAIL] Simulation timeout!");
        $fatal(1, "Timeout");
    end

    // Continuous protocol & electrical monitors (after MASK_ERRORS = 500 ns)
    always @(posedge HCLK) begin
        if (HRESETn && ($realtime > 500.0)) begin
            if (FLASH.QE === 1'b0) begin
                qe_zero_cnt = qe_zero_cnt + 1;
                $display("[ERR] QE=0 detected at %0t!", $realtime);
            end
            // Check SIO for bus contention (X) when CE# is low and SCK is active
            if (!qspi_ce_n && (^qspi_sio === 1'bx)) begin
                contention_cnt = contention_cnt + 1;
                $display("[ERR] SIO contention/X detected at %0t: SIO=%b douten=%b dout=%b",
                         $realtime, qspi_sio, dut.qspi_douten, dut.qspi_dout);
            end
        end
    end

    // Helper: check 32-bit word with X check
    task expect_word;
        input [31:0]  actual;
        input [31:0]  expected;
        input [255:0] label;
        begin
            if (^actual === 1'bx) begin
                hrdata_x_cnt = hrdata_x_cnt + 1;
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] %0s: HRDATA contains X: 0x%08x (exp 0x%08x)", label, actual, expected);
            end else if (actual === expected) begin
                pass_cnt = pass_cnt + 1;
                $display("[PASS] %0s: 0x%08x", label, actual);
            end else begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] %0s: got 0x%08x exp 0x%08x", label, actual, expected);
            end
        end
    endtask

    // Helper: single AHB-Lite read returning data and HCLK wait cycles
    task ahbl_read;
        input  [31:0] addr;
        input  [1:0]  trans;
        output [31:0] rdata;
        output        resp;
        output integer cycles;
        begin
            cycles = 0;
            // Drive address phase while HREADY=1
            while (HREADY !== 1'b1) @(posedge HCLK);
            #1;
            HSEL   = 1'b1;
            HTRANS = trans;
            HWRITE = 1'b0;
            HADDR  = addr;

            // Address phase accepted on this posedge
            @(posedge HCLK);
            cycles = cycles + 1;

            // Deassert address phase (return bus to IDLE)
            #1;
            HSEL   = 1'b0;
            HTRANS = 2'b00;

            // Wait for data phase completion
            @(posedge HCLK);
            while (HREADY !== 1'b1) begin
                cycles = cycles + 1;
                @(posedge HCLK);
            end
            rdata = HRDATA;
            resp  = HRESP;
        end
    endtask

    // Helper: pipelined 2-word AHB-Lite transfer (handles HIT/MISS combinations)
    task ahbl_read2_pipe;
        input  [31:0] addr1;
        input  [1:0]  trans1;
        input  [31:0] addr2;
        input  [1:0]  trans2;
        output [31:0] data1;
        output [31:0] data2;
        begin
            while (HREADY !== 1'b1) @(posedge HCLK);
            #1;
            HSEL   = 1'b1;
            HTRANS = trans1;
            HWRITE = 1'b0;
            HADDR  = addr1;

            // End of addr1 address phase -> drive addr2 address phase
            @(posedge HCLK);
            #1;
            HSEL   = 1'b1;
            HTRANS = trans2;
            HWRITE = 1'b0;
            HADDR  = addr2;

            // Sample data1 at end of addr1 data phase (HREADY==1)
            @(posedge HCLK);
            while (HREADY !== 1'b1) @(posedge HCLK);
            data1 = HRDATA;

            // End of addr2 address phase -> return bus to IDLE
            #1;
            HSEL   = 1'b0;
            HTRANS = 2'b00;

            // Sample data2 at end of addr2 data phase (HREADY==1)
            @(posedge HCLK);
            while (HREADY !== 1'b1) @(posedge HCLK);
            data2 = HRDATA;
        end
    endtask

    // Helper: single AHB-Lite write (to verify read-only protection)
    task ahbl_write;
        input  [31:0] addr;
        output        resp;
        output integer cycles;
        integer saw_err;
        begin
            cycles  = 0;
            saw_err = 0;
            while (HREADY !== 1'b1) @(posedge HCLK);
            #1;
            HSEL   = 1'b1;
            HTRANS = 2'b10;
            HWRITE = 1'b1;
            HADDR  = addr;

            @(posedge HCLK);
            cycles = cycles + 1;
            #1;
            HSEL   = 1'b0;
            HTRANS = 2'b00;
            HWRITE = 1'b0;

            @(posedge HCLK);
            if (HRESP === 1'b1) saw_err = 1;
            while (HREADY !== 1'b1) begin
                cycles = cycles + 1;
                @(posedge HCLK);
                if (HRESP === 1'b1) saw_err = 1;
            end
            resp = HRESP | saw_err;
        end
    endtask

    // Main test sequence
    reg [31:0] rd1, rd2;
    reg        rsp1;
    integer    cyc;

    initial begin
        // Keep HRESETn asserted past VIP MASK_ERRORS (500 ns)
        HRESETn = 1'b0;
        #600;
        @(posedge HCLK);
        #1 HRESETn = 1'b1;
        $display("[INFO] HRESETn released at %0t (past MASK_ERRORS=500ns)", $realtime);

        repeat (5) @(posedge HCLK);

        // 1. Cold miss (includes FLASH_RESET ~40 us + first 0xEB line fill)
        ahbl_read(32'h00000000, 2'b10, rd1, rsp1, lat_cold_miss);
        $display("[TIMING] Cold miss + FLASH_RESET latency = %0d HCLK cycles", lat_cold_miss);
        expect_word(rd1, 32'h03020100, "cold_miss_0x00");
        if (rsp1 !== 1'b0) begin fail_cnt = fail_cnt + 1; $display("[FAIL] HRESP!=0 on read"); end

        // 2. Cache hit latency check (same line 0x00..0x1F)
        ahbl_read(32'h00000004, 2'b10, rd1, rsp1, lat_hit);
        $display("[TIMING] Cache hit latency = %0d HCLK cycle(s)", lat_hit);
        expect_word(rd1, 32'h07060504, "cache_hit_0x04");
        if (lat_hit !== 1) begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] Expected 1-cycle hit latency, got %0d", lat_hit);
        end else begin
            pass_cnt = pass_cnt + 1;
            $display("[PASS] hit_latency_1_cycle");
        end

        // 3. Sub-word address offsets (HADDR[1:0] != 0) must return full aligned 32-bit word
        ahbl_read(32'h00000005, 2'b10, rd1, rsp1, cyc);
        expect_word(rd1, 32'h07060504, "unaligned_lane_0x05");
        ahbl_read(32'h00000006, 2'b10, rd1, rsp1, cyc);
        expect_word(rd1, 32'h07060504, "unaligned_lane_0x06");
        ahbl_read(32'h00000007, 2'b10, rd1, rsp1, cyc);
        expect_word(rd1, 32'h07060504, "unaligned_lane_0x07");

        // 4. Subsequent cache miss (no FLASH_RESET) on line 1 (0x20..0x3F)
        ahbl_read(32'h00000020, 2'b10, rd1, rsp1, cyc);
        $display("[TIMING] Warm cache miss latency (no reset) = %0d HCLK cycles", cyc);
        expect_word(rd1, 32'h23222120, "warm_miss_0x20");

        // 5. Pipelined HIT -> HIT (SEQ burst)
        ahbl_read2_pipe(32'h00000024, 2'b10, 32'h00000030, 2'b11, rd1, rd2);
        expect_word(rd1, 32'h27262524, "pipe_hit_hit_0x24");
        expect_word(rd2, 32'h33323130, "pipe_hit_hit_0x30");

        // 6. BUSY transfer must be ignored cleanly (no spurious fetch)
        ahbl_read(32'h00000040, 2'b01, rd1, rsp1, cyc); // BUSY (HTRANS=01)
        if (cyc !== 1) begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] BUSY transfer stalled for %0d cycles!", cyc);
        end else begin
            pass_cnt = pass_cnt + 1;
            $display("[PASS] busy_ignored_1_cycle");
        end

        // 7. Pipelined HIT -> MISS (0x28 hit, 0x40 miss)
        ahbl_read2_pipe(32'h00000028, 2'b10, 32'h00000040, 2'b10, rd1, rd2);
        expect_word(rd1, 32'h2b2a2928, "pipe_hit_miss_0x28");
        expect_word(rd2, 32'h43424140, "pipe_hit_miss_0x40");

        // 8. Pipelined MISS -> HIT (0x60 miss, 0x44 hit)
        ahbl_read2_pipe(32'h00000060, 2'b10, 32'h00000044, 2'b10, rd1, rd2);
        expect_word(rd1, 32'h63626160, "pipe_miss_hit_0x60");
        expect_word(rd2, 32'h47464544, "pipe_miss_hit_0x44");

        // 9. Pipelined MISS -> MISS (0x80 miss, 0xA0 miss)
        ahbl_read2_pipe(32'h00000080, 2'b10, 32'h000000a0, 2'b10, rd1, rd2);
        expect_word(rd1, 32'h83828180, "pipe_miss_miss_0x80");
        expect_word(rd2, 32'ha3a2a1a0, "pipe_miss_miss_0xa0");

        // 10. Tag mismatch / eviction test (+0x200 aliases index 0)
        ahbl_read(32'h00000200, 2'b10, rd1, rsp1, lat_evict_miss);
        $display("[TIMING] Eviction miss (+0x200) latency = %0d HCLK cycles", lat_evict_miss);
        expect_word(rd1, 32'h44556677, "evict_0x200");
        if (lat_evict_miss <= 1) begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] Expected eviction miss (>1 cycle), got %0d", lat_evict_miss);
        end else begin
            pass_cnt = pass_cnt + 1;
            $display("[PASS] evict_triggered_refill");
        end
        // Re-read 0x000000 -> must refill (evicted by 0x200)
        ahbl_read(32'h00000000, 2'b10, rd1, rsp1, cyc);
        expect_word(rd1, 32'h03020100, "re_read_after_evict_0x00");
        if (cyc <= 1) begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] 0x000000 should have missed after eviction!");
        end else begin
            pass_cnt = pass_cnt + 1;
            $display("[PASS] 0x00_evicted_and_refilled");
        end

        // 11. 8 MB SST26VF064B boundary test (no 1 MB wrap-around!)
        ahbl_read(32'h00100000, 2'b10, rd1, rsp1, cyc);
        expect_word(rd1, 32'hdeadbeef, "above_1MB_0x100000");
        ahbl_read(32'h007ffff0, 2'b10, rd1, rsp1, cyc);
        expect_word(rd1, 32'hcafebabe, "near_8MB_0x7ffff0");
        ahbl_read(32'h007ffff4, 2'b10, rd1, rsp1, cyc);
        expect_word(rd1, 32'h12345678, "near_8MB_0x7ffff4");
        ahbl_read(32'h007ffff8, 2'b10, rd1, rsp1, cyc);
        expect_word(rd1, 32'h01020304, "near_8MB_0x7ffff8");
        ahbl_read(32'h007ffffc, 2'b10, rd1, rsp1, cyc);
        expect_word(rd1, 32'haabbccdd, "near_8MB_0x7ffffc");

        // 12. Simulate other-slave HREADY stall while HSEL=1 (global mux HREADY=0)
        #1;
        other_slave_sel       = 1'b1;
        other_slave_hreadyout = 1'b0;
        HSEL                  = 1'b1;
        HTRANS                = 2'b10;
        HADDR                 = 32'h000000c0;
        repeat (3) @(posedge HCLK);
        #1;
        other_slave_sel       = 1'b0;
        other_slave_hreadyout = 1'b1;
        @(posedge HCLK); // address phase now accepted
        #1;
        HSEL   = 1'b0;
        HTRANS = 2'b00;
        @(posedge HCLK);
        while (HREADY !== 1'b1) @(posedge HCLK);
        expect_word(HRDATA, 32'hc3c2c1c0, "other_slave_stall_0xc0");

        // 13. Read-only HWRITE=1 safety test on uncached address (0x000000E0)
        ahbl_write(32'h000000e0, rsp1, cyc);
        $display("[WRITE] HWRITE=1 @ uncached 0xE0: HRESP=%b cycles=%0d (ERR_ON_WRITE=%0d)", rsp1, cyc, ERR_ON_WRITE);
        if (ERR_ON_WRITE) begin
            if (rsp1 === 1'b1 && cyc === 2) begin
                pass_cnt = pass_cnt + 1;
                $display("[PASS] write_returns_2cyc_ERROR");
            end else begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] Expected 2-cycle ERROR, got resp=%b cyc=%0d", rsp1, cyc);
            end
        end else begin
            if (rsp1 === 1'b0 && cyc === 1) begin
                pass_cnt = pass_cnt + 1;
                $display("[PASS] write_ignored_1cyc_no_flash_read");
            end else begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] Expected 1-cycle OKAY ignore, got resp=%b cyc=%0d", rsp1, cyc);
            end
        end
        // Verify write did NOT corrupt memory OR spuriously populate cache line 0xE0!
        ahbl_read(32'h000000e0, 2'b10, rd1, rsp1, cyc);
        expect_word(rd1, 32'he3e2e1e0, "read_after_write_0xe0");
        if (cyc <= 1) begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] HWRITE=1 spuriously populated cache line 0xE0!");
        end else begin
            pass_cnt = pass_cnt + 1;
            $display("[PASS] write_did_not_fill_cache");
        end

        // Final summary
        if (FLASH.error_cnt !== 32'd0) begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] VIP timing error_cnt=%0d", FLASH.error_cnt);
        end
        if (qe_zero_cnt != 0 || contention_cnt != 0 || hrdata_x_cnt != 0) begin
            fail_cnt = fail_cnt + 1;
        end
        $display("============================================================");
        $display("SUMMARY (W25Q64JV, ERR_ON_WRITE=%0d): PASS=%0d FAIL=%0d | QE0=%0d CONT=%0d HRDATA_X=%0d VIP_ERR=%0d",
                 ERR_ON_WRITE, pass_cnt, fail_cnt, qe_zero_cnt, contention_cnt, hrdata_x_cnt, FLASH.error_cnt);
        $display("============================================================");
        if (fail_cnt != 0) $fatal(1, "Testbench failed with %0d error(s)", fail_cnt);
        $finish;
    end

endmodule
`default_nettype wire
