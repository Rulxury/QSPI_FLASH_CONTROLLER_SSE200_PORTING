/*
	Copyright 2020 Mohamed Shalan (mshalan@aucegypt.edu)
	
	Licensed under the Apache License, Version 2.0 (the "License"); 
	you may not use this file except in compliance with the License. 
	You may obtain a copy of the License at:
	http://www.apache.org/licenses/LICENSE-2.0
	Unless required by applicable law or agreed to in writing, software 
	distributed under the License is distributed on an "AS IS" BASIS, 
	WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. 
	See the License for the specific language governing permissions and 
	limitations under the License.
*/

`timescale          1ns/1ps
`default_nettype    none

module EF_QSPI_XIP_CTRL_ahbl_tb;
    wire        sck;
    wire        ce_n;
    wire [3:0]  din;
    wire [3:0]  dout;
    wire [3:0]  douten;    
    reg         HSEL;
    reg         HCLK;
    reg         HRESETn;
    reg [31:0]  HADDR;
    reg [1:0]   HTRANS;
    reg [31:0]  HWDATA;
    reg         HWRITE;
    wire        HREADY;

    wire        HREADYOUT;
    wire [31:0] HRDATA;

    EF_QSPI_XIP_CTRL_AHBL DUV ( // fix: ahbl -> AHBL to match module name
        // AHB-Lite Slave Interface
        .HSEL(HSEL),
        .HCLK(HCLK),
        .HRESETn(HRESETn),
        .HADDR(HADDR),
        .HTRANS(HTRANS),
        //.HWDATA(HWDATA),
        .HWRITE(HWRITE),
        .HREADY(HREADY),
        .HREADYOUT(HREADYOUT),
        .HRDATA(HRDATA),

        // External Interface to Quad I/O
        .sck(sck),
        .ce_n(ce_n),
        .din(din),
        .dout(dout),
        .douten(douten)   
    );    
    
  //  wire [3:0] SIO = (douten==4'b1111) ? dout : 4'bzzzz;
wire [3:0] SIO;
assign SIO[0] = douten[0] ? dout[0] : 1'bz;
assign SIO[1] = douten[1] ? dout[1] : 1'bz;
assign SIO[2] = douten[2] ? dout[2] : 1'bz;
assign SIO[3] = douten[3] ? dout[3] : 1'bz;
    assign din = SIO;

    w25q64jv FLASH (
            .CSn(ce_n),
            .CLK(sck),
            .IO0(SIO[0]),
            .IO1(SIO[1]),
            .IO2(SIO[2]),
            .IO3(SIO[3])
        );

    initial begin
        $dumpfile("EF_QSPI_XIP_CACHE_ahbl_tb.vcd");
        $dumpvars(0, DUV);
        // Initialize flash memory (after time-0 0xFF init inside w25q64jv)
        #1 $readmemh("C:/Users/rulxu/Downloads/EF_QSPI_XIP_CTRL_main_fixed/EF_QSPI_XIP_CTRL-main/verify/vip/init.hex", FLASH.memory); //fix: full path
        // Seed unique patterns above 1 MB and near 8 MB boundary to detect address wrap-around
        #2;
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
        
        #150_000 $display("Timeout, exiting");
        $finish;
    end
    initial begin
    #10;
    $display("CHECK VIP (W25Q64JV): Memsize=%0d ADDR_MSB=%0d JEDEC=0x%02h%02h%02h QE=%b err=%0d",
             FLASH.MEM_SIZE, FLASH.ADDR_MSB,
             FLASH.MFR_ID, FLASH.MEM_TYPE, FLASH.CAPACITY_ID,
             FLASH.QE, FLASH.error_cnt);
    if (FLASH.MEM_SIZE !== 8388608 || FLASH.ADDR_MSB !== 22 ||
        FLASH.MFR_ID !== 8'hEF || FLASH.MEM_TYPE !== 8'h40 || FLASH.CAPACITY_ID !== 8'h17) begin
        $display("FAIL: VIP parameter mismatch!");
        $fatal(1, "VIP parameters do not match Winbond W25Q64JV 8MB");
    end
end

    // Monitor bus contention on SIO[3:0]
    always @(posedge HCLK) begin
        if (HRESETn && !ce_n && ((^SIO) === 1'bx)) begin
            // Only flag after initial reset mask
            if ($realtime > 500)
                $display("WARNING: X/contention detected on SIO=%b at %0t (douten=%b dout=%b)", SIO, $realtime, douten, dout);
        end
    end

    integer pass_cnt = 0;
    integer fail_cnt = 0;

    // resetting and clocking
    event rst_trig, rst_done;
    always #10 HCLK = ~HCLK;
    initial begin
        forever begin
            @(rst_trig);
            @(posedge HCLK);
            HRESETn = 0;
            #75;
            @(posedge HCLK);
            HRESETn = 1;
            -> rst_done;
        end
    end

    assign HREADY = HREADYOUT;

    task ahbl_w_read;
        input [31:0] addr;
        begin
            //@(posedge HCLK);
            wait (HREADY == 1'b1);
            @(posedge HCLK);
            #1;
            HSEL = 1'b1;
            HTRANS = 2'b10;
            // First Phase
            HADDR = addr;
            @(posedge HCLK);
            HSEL = 1'b0;
            HTRANS = 2'b00;
            #2;
            wait (HREADY == 1'b1);
            @(posedge HCLK) 
                #1 $display("Read 0x%8x from 0x%8x", HRDATA, addr);
        end
    endtask

    task ahbl_2w_read;
        input [31:0] addr1, addr2;
        output [31:0] data1, data2;
        begin
            // Wait until bus is ready to accept addr1 address phase
            wait (HREADY == 1'b1);
            @(posedge HCLK);
            #1;
            HSEL   = 1'b1;
            HTRANS = 2'b10;
            HADDR  = addr1;

            // End of addr1 address phase -> enter addr1 data phase & addr2 address phase
            @(posedge HCLK);
            #1;
            HSEL   = 1'b1;
            HTRANS = 2'b10;
            HADDR  = addr2;

            // Wait for addr1 data phase to complete (HREADY == 1) and sample BEFORE posedge updates HRDATA for addr2
            @(posedge HCLK);
            while (HREADY !== 1'b1) @(posedge HCLK);
            data1 = HRDATA;
            $display("Read 0x%08x from 0x%08x (pipelined #1)", data1, addr1);

            // Immediately drop bus request for addr2 data phase
            #1;
            HSEL   = 1'b0;
            HTRANS = 2'b00;

            // Wait for addr2 data phase to complete and sample HRDATA at the sampling edge
            @(posedge HCLK);
            while (HREADY !== 1'b1) @(posedge HCLK);
            data2 = HRDATA;
            $display("Read 0x%08x from 0x%08x (pipelined #2)", data2, addr2);
        end
    endtask

    task check_val;
        input [31:0] actual;
        input [31:0] expected;
        begin
            if (expected === actual) begin
                pass_cnt = pass_cnt + 1;
                $display("Passed (0x%08x)", actual);
            end else begin
                fail_cnt = fail_cnt + 1;
                $display("\nFailed! read 0x%08x expected 0x%08x\n", actual, expected);
            end
        end
    endtask

    task check;
        input [31:0] expected;
        begin
            check_val(HRDATA, expected);
        end
    endtask

    reg [31:0] d1, d2;

    initial begin
        HCLK = 0;
        HSEL = 0;
        HCLK = 0;
        HRESETn = 0;
        HADDR = 0;
        HTRANS = 0;
        HWDATA = 0;
        HWRITE = 0;

        // Release reset after VIP MASK_ERRORS (500 ns) margin
        #550;
        -> rst_trig;
        @(rst_done);

        // perform some transactions
        #100;
        repeat(1) begin
            ahbl_w_read(32'h00000000);
            check(32'h03020100);
            ahbl_w_read(32'h00000004);
            check(32'h07060504);
            ahbl_w_read(32'h00000008);
            check(32'h0b0a0908);
            ahbl_w_read(32'h0000000c);
            check(32'h0f0e0d0c);

            ahbl_w_read(32'h00000010);
            check(32'h13121110);
            ahbl_w_read(32'h00000014);
            check(32'h17161514);
            ahbl_w_read(32'h00000018);
            check(32'h1b1a1918);
            ahbl_w_read(32'h0000001c);
            check(32'h1f1e1d1c);

            ahbl_w_read(32'h00000000);
            check(32'h03020100);
            ahbl_w_read(32'h00000004);
            check(32'h07060504);
            ahbl_w_read(32'h00000008);
            check(32'h0b0a0908);
            ahbl_w_read(32'h0000000c);
            check(32'h0f0e0d0c);
            
            ahbl_w_read(32'h00000020);
            check(32'h23222120);
            ahbl_w_read(32'h00000024);
            check(32'h27262524);
            ahbl_w_read(32'h00000028);
            check(32'h2b2a2928);
            ahbl_w_read(32'h0000002c);
            check(32'h2f2e2d2c);

            // Fixed pipelined 2-word read: addr1=0x24 -> 0x27262524, addr2=0x30 -> 0x33323130
            ahbl_2w_read(32'h00000024, 32'h00000030, d1, d2);
            check_val(d1, 32'h27262524);
            check_val(d2, 32'h33323130);

            // 8 MB SST26VF064B address range verification (no 1 MB wrap-around)
            ahbl_w_read(32'h00100000);
            check(32'hdeadbeef);
            ahbl_w_read(32'h007ffff0);
            check(32'hcafebabe);
            ahbl_w_read(32'h007ffff4);
            check(32'h12345678);
            ahbl_w_read(32'h007ffff8);
            check(32'h01020304);
            ahbl_w_read(32'h007ffffc);
            check(32'haabbccdd);
            // Re-read 0x000000 to verify no corruption/aliasing with 0x100000
            ahbl_w_read(32'h00000000);
            check(32'h03020100);
        end
        $display("SUMMARY: PASS=%0d FAIL=%0d", pass_cnt, fail_cnt);
        #2000;
        $finish;
    end


endmodule
`default_nettype wire // fix for default_nettype none
    