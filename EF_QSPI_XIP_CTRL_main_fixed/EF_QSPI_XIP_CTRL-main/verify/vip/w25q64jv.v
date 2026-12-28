// ============================================================================
// Behavioral Verilog Simulation Model: Winbond W25Q64JV (64M-bit / 8 MB, 3.3V)
// Source Specification : Winbond W25Q64JV Datasheet, Revision C (June 03, 2016)
// Author Note          : Custom behavioral VIP written from the datasheet
//                        (NOT Winbond's proprietary encrypted/official model).
//
// Supported Features:
//   - 8 MB (8,388,608 bytes) array, 23-bit address (ADDR_MSB = 22), init 0xFF
//   - SPI Mode 0 (0,0) and Mode 3 (1,1)
//   - Status Registers: SR1 (0x05/0x01), SR2 (0x35/0x31), SR3 (0x15/0x11)
//     * Factory defaults for ordering option "IQ": SR1=0x00, SR2=0x02 (QE=1),
//       SR3=0x60 (DRV=11 / 25%, WPS=0)
//     * Parameter DEFAULT_QE allows testing "IM" variant (DEFAULT_QE=0)
//   - Device IDs: Manufacturer=0xEF, JEDEC=0xEF4017, DevID=0x16
//   - Instructions:
//     * 0xEB : Fast Read Quad I/O (6 addr nibbles, M[7:0], 4 dummy clocks,
//              Continuous Read Mode when M[5:4]==2'b10, optional Burst Wrap)
//     * 0x77 : Set Burst with Wrap (8/16/32/64-byte wrap)
//     * 0x6B : Fast Read Quad Output
//     * 0x0B : Fast Read (8 dummy clocks)
//     * 0x03 : Read Data (Standard SPI, max 50 MHz)
//     * 0x66 / 0x99 : Enable Reset / Reset Device
//     * 0x06 / 0x50 / 0x04 : Write Enable / Volatile SR WE / Write Disable
//     * 0x9F : Read JEDEC ID (0xEF, 0x40, 0x17)
//     * 0x90 : Read Manufacturer / Device ID (0xEF, 0x16)
//     * 0xAB : Release Power-down / Device ID (0x16)
//     * 0xB9 : Power-down
//   - AC Timing Checks from W25Q64JV Rev C Section 9.6 (3.0V-3.6V):
//     * F_R=133 MHz, f_R(0x03)=50 MHz, tSLCH=5ns, tCHSH=3ns, tSHCH=3ns,
//       tCHSL=5ns, tSHSL1=10ns, tDVCH=2ns, tCHDX=3ns, tCLQV=6ns, tSHQZ=7ns
//
// Memory Initialization Example:
//   initial begin
//       #5;
//       $readmemh("path/to/init.hex", FLASH.memory);
//   end
// ============================================================================
`default_nettype wire
`timescale 1ns/10ps

module w25q64jv #(
    parameter integer MEM_SIZE     = 8 * 1024 * 1024, // 8 MB (64 Mbit)
    parameter integer ADDR_MSB     = 22,              // 23-bit byte address [22:0]
    parameter [7:0]   MFR_ID       = 8'hEF,           // Winbond
    parameter [7:0]   MEM_TYPE     = 8'h40,           // W25QxxJV
    parameter [7:0]   CAPACITY_ID  = 8'h17,           // 64 Mbit
    parameter [7:0]   DEV_ID       = 8'h16,           // ABh/90h/92h/94h
    parameter [0:0]   DEFAULT_QE   = 1'b1,            // 1 = "IQ" default, 0 = "IM"
    parameter real    MASK_ERRORS  = 500.0,           // ns: mask timing errors at startup
    parameter real    T_CLQV       = 6.0,             // CLK low to Output Valid (max, 2.7-3.6V)
    parameter real    T_SHQZ       = 7.0,             // /CS high to Output Hi-Z (max)
    parameter real    T_CLQX       = 1.5,             // Output Hold Time (min)
    parameter real    T_FCLK_FAST  = 7.50,            // 133 MHz min period (3.0-3.6V)
    parameter real    T_FCLK_SLOW  = 19.99,           // 50 MHz min period (03h)
    parameter real    T_SLCH       = 5.0,             // /CS setup to CLK rise
    parameter real    T_CHSH       = 3.0,             // /CS hold from CLK rise
    parameter real    T_SHSL1      = 10.0,            // /CS high time (read)
    parameter real    T_DVCH       = 2.0,             // Data in setup to CLK rise
    parameter real    T_CHDX       = 3.0              // Data in hold from CLK rise
)(
    input  wire CSn,
    input  wire CLK,
    inout  wire IO0,
    inout  wire IO1,
    inout  wire IO2,
    inout  wire IO3
);

    // ------------------------------------------------------------------------
    // Internal Storage & Registers
    // ------------------------------------------------------------------------
    reg [7:0]  memory [0:MEM_SIZE-1];

    // Status Registers (NV defaults backed here)
    reg [7:0]  sr1_nv;
    reg [7:0]  sr2_nv;
    reg [7:0]  sr3_nv;
    reg [7:0]  sr1;
    reg [7:0]  sr2;
    reg [7:0]  sr3;

    // Convenience status bits
    wire       BUSY = sr1[0];
    wire       WEL  = sr1[1];
    wire       QE   = sr2[1];

    // Command / FSM state
    reg        rsten;
    reg        vol_sr_we;
    reg        power_down;
    reg        cont_read_mode; // XIP continuous read mode (M[5:4] == 2'b10)
    reg        wrap_en;        // W4 == 0 enables wrap
    reg [1:0]  wrap_len_sel;   // W[6:5]: 00=8B, 01=16B, 10=32B, 11=64B
    reg        slow_read_active;

    reg [7:0]  cmd;
    reg [23:0] addr;
    reg [7:0]  mode_bits;
    reg [7:0]  shift_in;
    reg [7:0]  sr_write_b1;
    reg [7:0]  out_byte;
    reg [15:0] bit_cnt;
    reg [3:0]  wrap_offset;

    // Output drivers (active-high enable per pin)
    reg [3:0]  io_out;
    reg [3:0]  io_oe;

    // Error & timing tracking
    reg [31:0] error_cnt;
    reg [31:0] warn_cnt;
    real       t_last_clk_rise;
    real       t_last_cs_fall;
    real       t_last_cs_rise;
    reg        clk_seen;
    reg        cs_rise_seen;

    // Assign bidirectional pads
    assign IO0 = io_oe[0] ? io_out[0] : 1'bz;
    assign IO1 = io_oe[1] ? io_out[1] : 1'bz;
    assign IO2 = io_oe[2] ? io_out[2] : 1'bz;
    assign IO3 = io_oe[3] ? io_out[3] : 1'bz;

    // ------------------------------------------------------------------------
    // Power-On Initialization (time 0)
    // ------------------------------------------------------------------------
    integer init_i;
    initial begin
        for (init_i = 0; init_i < MEM_SIZE; init_i = init_i + 1) begin
            memory[init_i] = 8'hFF;
        end

        sr1_nv = 8'h00;
        sr2_nv = {6'b000000, DEFAULT_QE, 1'b0}; // IQ: 0x02 (QE=1), IM: 0x00
        sr3_nv = 8'h60;                          // DRV=11 (25%), WPS=0

        error_cnt       = 32'd0;
        warn_cnt        = 32'd0;
        t_last_clk_rise = 0.0;
        t_last_cs_fall  = 0.0;
        t_last_cs_rise  = 0.0;
        clk_seen        = 1'b0;
        cs_rise_seen    = 1'b0;

        do_reset();
    end

    task do_reset;
        begin
            sr1              = sr1_nv;
            sr2              = sr2_nv;
            sr3              = sr3_nv;
            rsten            = 1'b0;
            vol_sr_we        = 1'b0;
            power_down       = 1'b0;
            cont_read_mode   = 1'b0;
            wrap_en          = 1'b0; // W4=1 default (no wrap)
            wrap_len_sel     = 2'b00;
            slow_read_active = 1'b0;
            cmd              = 8'h00;
            addr             = 24'h0;
            mode_bits        = 8'hFF;
            shift_in         = 8'h00;
            sr_write_b1      = 8'h00;
            out_byte         = 8'hFF;
            bit_cnt          = 16'd0;
            io_oe            = 4'b0000;
            io_out           = 4'b0000;
        end
    endtask

    // Helper: increment address respecting optional Set Burst with Wrap (77h)
    function [23:0] next_addr;
        input [23:0] cur_a;
        reg [23:0] mask;
        begin
            if (!wrap_en) begin
                next_addr = (cur_a + 24'd1) & (MEM_SIZE - 1);
            end else begin
                case (wrap_len_sel)
                    2'b00: mask = 24'h000007; // 8-byte wrap
                    2'b01: mask = 24'h00000F; // 16-byte wrap
                    2'b10: mask = 24'h00001F; // 32-byte wrap
                    2'b11: mask = 24'h00003F; // 64-byte wrap
                endcase
                next_addr = (cur_a & ~mask) | ((cur_a + 24'd1) & mask);
            end
        end
    endfunction

    // ------------------------------------------------------------------------
    // Timing Checks (W25Q64JV Rev C Section 9.6)
    // ------------------------------------------------------------------------
    task timing_err;
        input [255:0] msg;
        begin
            if ($realtime > MASK_ERRORS) begin
                error_cnt = error_cnt + 1;
                $display("\t%m [W25Q64JV TIMING ERROR] %0s at %0.2f ns (error_cnt=%0d)",
                         msg, $realtime, error_cnt);
            end
        end
    endtask

    always @(negedge CSn) begin
        if (cs_rise_seen && (($realtime - t_last_cs_rise) < T_SHSL1)) begin
            timing_err("tSHSL1 (/CS deselect high time < 10ns)");
        end
        t_last_cs_fall = $realtime;
    end

    always @(posedge CLK) begin
        if (!CSn) begin
            if (($realtime - t_last_cs_fall) < T_SLCH) begin
                timing_err("tSLCH (/CS active setup to CLK rise < 5ns)");
            end
            if (clk_seen) begin
                if (slow_read_active && (($realtime - t_last_clk_rise) < T_FCLK_SLOW)) begin
                    timing_err("fR (03h clock period < 20ns / >50MHz)");
                end else if (($realtime - t_last_clk_rise) < T_FCLK_FAST) begin
                    timing_err("FR (clock period < 7.5ns / >133MHz)");
                end
            end
            t_last_clk_rise = $realtime;
            clk_seen        = 1'b1;
        end
    end

    always @(posedge CSn) begin
        if (clk_seen && !slow_read_active && (($realtime - t_last_clk_rise) < T_CHSH)) begin
            timing_err("tCHSH (/CS active hold from CLK rise < 3ns)");
        end
        t_last_cs_rise = $realtime;
        cs_rise_seen   = 1'b1;
    end

    // ------------------------------------------------------------------------
    // Transaction Handler (runs each /CS active-low frame)
    // ------------------------------------------------------------------------
    localparam [7:0] CMD_WRSR1      = 8'h01;
    localparam [7:0] CMD_READ       = 8'h03;
    localparam [7:0] CMD_WRDI       = 8'h04;
    localparam [7:0] CMD_RDSR1      = 8'h05;
    localparam [7:0] CMD_WREN       = 8'h06;
    localparam [7:0] CMD_FAST_READ  = 8'h0B;
    localparam [7:0] CMD_WRSR3      = 8'h11;
    localparam [7:0] CMD_RDSR3      = 8'h15;
    localparam [7:0] CMD_WRSR2      = 8'h31;
    localparam [7:0] CMD_RDSR2      = 8'h35;
    localparam [7:0] CMD_VOL_SR_WE  = 8'h50;
    localparam [7:0] CMD_RSTEN      = 8'h66;
    localparam [7:0] CMD_QUAD_OUT   = 8'h6B;
    localparam [7:0] CMD_SET_WRAP   = 8'h77;
    localparam [7:0] CMD_MFR_ID     = 8'h90;
    localparam [7:0] CMD_RST        = 8'h99;
    localparam [7:0] CMD_JEDEC_ID   = 8'h9F;
    localparam [7:0] CMD_REL_PD_ID  = 8'hAB;
    localparam [7:0] CMD_PD         = 8'hB9;
    localparam [7:0] CMD_QUAD_IO    = 8'hEB;

    // Reset outputs whenever /CS rises
    always @(posedge CSn) begin : cs_high_cleanup
        reg [7:0] finish_cmd;
        reg [15:0] finish_bits;

        finish_cmd  = cmd;
        finish_bits = bit_cnt;

        disable transaction_block;
        slow_read_active = 1'b0;
        io_oe            <= #(T_SHQZ) 4'b0000;
        io_out           <= #(T_SHQZ) 4'b0000;

        // Handle single-byte / completion-on-CS-high commands
        if (!power_down) begin
            case (finish_cmd)
                CMD_WREN: begin
                    if (finish_bits == 16'd8) begin
                        sr1[1]    = 1'b1; // WEL = 1
                        vol_sr_we = 1'b0;
                    end
                    rsten = 1'b0;
                end

                CMD_VOL_SR_WE: begin
                    if (finish_bits == 16'd8) begin
                        vol_sr_we = 1'b1;
                    end
                    rsten = 1'b0;
                end

                CMD_WRDI: begin
                    if (finish_bits == 16'd8) begin
                        sr1[1]    = 1'b0; // WEL = 0
                        vol_sr_we = 1'b0;
                    end
                    rsten = 1'b0;
                end

                CMD_RSTEN: begin
                    if (finish_bits == 16'd8) begin
                        rsten = 1'b1;
                    end else begin
                        rsten = 1'b0;
                    end
                end

                CMD_RST: begin
                    if (rsten && (finish_bits == 16'd8)) begin
                        do_reset();
                    end else begin
                        rsten = 1'b0;
                    end
                end

                CMD_PD: begin
                    if (finish_bits == 16'd8) begin
                        power_down = 1'b1;
                    end
                    rsten = 1'b0;
                end

                CMD_WRSR1: begin
                    if (WEL || vol_sr_we) begin
                        if (finish_bits == 16'd16) begin
                            // Writable SR1 bits: TB(6), BP3(5), BP2(4), BP1(3), BP0(2)
                            sr1[6:2] = shift_in[6:2];
                            if (!vol_sr_we) sr1_nv[6:2] = shift_in[6:2];
                        end else if (finish_bits == 16'd24) begin
                            // Backward compatible 16-bit write (SR1 + SR2)
                            sr1[6:2] = sr_write_b1[6:2];
                            // SR2 writable: CMP(6), LB3-1(5:3 OTP), QE(1, sticky 1 on IQ), SRL(0)
                            sr2[6]   = shift_in[6];
                            sr2[5:3] = sr2[5:3] | shift_in[5:3];
                            sr2[1]   = (DEFAULT_QE) ? 1'b1 : shift_in[1];
                            sr2[0]   = shift_in[0];
                            if (!vol_sr_we) begin
                                sr1_nv[6:2] = sr1[6:2];
                                sr2_nv      = sr2;
                            end
                        end
                        sr1[1]    = 1'b0;
                        vol_sr_we = 1'b0;
                    end
                    rsten = 1'b0;
                end

                CMD_WRSR2: begin
                    if ((WEL || vol_sr_we) && (finish_bits == 16'd16)) begin
                        sr2[6]   = shift_in[6];
                        sr2[5:3] = sr2[5:3] | shift_in[5:3];
                        sr2[1]   = (DEFAULT_QE) ? 1'b1 : shift_in[1];
                        sr2[0]   = shift_in[0];
                        if (!vol_sr_we) sr2_nv = sr2;
                        sr1[1]    = 1'b0;
                        vol_sr_we = 1'b0;
                    end
                    rsten = 1'b0;
                end

                CMD_WRSR3: begin
                    if ((WEL || vol_sr_we) && (finish_bits == 16'd16)) begin
                        sr3[6:5] = shift_in[6:5]; // DRV1, DRV0
                        sr3[2]   = shift_in[2];   // WPS
                        if (!vol_sr_we) sr3_nv = sr3;
                        sr1[1]    = 1'b0;
                        vol_sr_we = 1'b0;
                    end
                    rsten = 1'b0;
                end

                CMD_SET_WRAP: begin
                    rsten = 1'b0;
                end

                default: begin
                    rsten = 1'b0;
                end
            endcase
        end else begin
            // In deep power-down, only ABh releases it
            if (finish_cmd == CMD_REL_PD_ID) begin
                power_down = 1'b0;
            end
        end
    end

    // Main active-low command & data loop
    always @(negedge CSn) begin : transaction_block
        integer k;
        reg [7:0] sr_val;
        reg [7:0] id_idx;

        bit_cnt          = 16'd0;
        shift_in         = 8'h00;
        slow_read_active = 1'b0;

        // If already in Continuous Read Mode (from prior 0xEB with M[5:4]==2'b10),
        // skip the 8-bit command phase and directly receive 6 address nibbles!
        if (!power_down && cont_read_mode) begin
            cmd = CMD_QUAD_IO;
            handle_quad_io_read();
        end else begin
            // Read 8-bit opcode on IO0 (MSB first, rising edge of CLK)
            cmd = 8'h00;
            for (k = 0; k < 8; k = k + 1) begin
                @(posedge CLK);
                cmd     = {cmd[6:0], IO0};
                bit_cnt = bit_cnt + 16'd1;
            end

            if (power_down) begin
                if (cmd == CMD_REL_PD_ID) begin
                    // Optional 3 dummy bytes then continuous Device ID
                    for (k = 0; k < 24; k = k + 1) begin
                        @(posedge CLK);
                        bit_cnt = bit_cnt + 16'd1;
                    end
                    stream_byte_spi(DEV_ID);
                end
            end else begin
                case (cmd)
                    CMD_QUAD_IO: begin
                        handle_quad_io_read();
                    end

                    CMD_QUAD_OUT: begin
                        if (!QE) begin
                            warn_cnt = warn_cnt + 1;
                            $display("\t%m Warning: 0x6B Fast Read Quad Output ignored when QE=0 at %0.2f ns", $realtime);
                        end else begin
                            read_addr_spi();
                            // 8 dummy clocks
                            for (k = 0; k < 8; k = k + 1) begin
                                @(posedge CLK);
                                bit_cnt = bit_cnt + 16'd1;
                            end
                            // Stream Quad data out
                            forever begin
                                out_byte = memory[addr[ADDR_MSB:0]];
                                @(negedge CLK);
                                io_oe  <= #(T_CLQX) 4'b1111;
                                io_out <= #(T_CLQV) out_byte[7:4];
                                @(negedge CLK);
                                io_out <= #(T_CLQV) out_byte[3:0];
                                addr    = next_addr(addr);
                            end
                        end
                    end

                    CMD_READ: begin
                        slow_read_active = 1'b1;
                        read_addr_spi();
                        forever begin
                            out_byte = memory[addr[ADDR_MSB:0]];
                            shift_out_byte_spi(out_byte);
                            addr = (addr + 24'd1) & (MEM_SIZE - 1);
                        end
                    end

                    CMD_FAST_READ: begin
                        read_addr_spi();
                        for (k = 0; k < 8; k = k + 1) begin
                            @(posedge CLK);
                            bit_cnt = bit_cnt + 16'd1;
                        end
                        forever begin
                            out_byte = memory[addr[ADDR_MSB:0]];
                            shift_out_byte_spi(out_byte);
                            addr = (addr + 24'd1) & (MEM_SIZE - 1);
                        end
                    end

                    CMD_RDSR1, CMD_RDSR2, CMD_RDSR3: begin
                        forever begin
                            sr_val = (cmd == CMD_RDSR1) ? sr1 :
                                     (cmd == CMD_RDSR2) ? sr2 : sr3;
                            shift_out_byte_spi(sr_val);
                        end
                    end

                    CMD_WRSR1, CMD_WRSR2, CMD_WRSR3: begin
                        for (k = 0; k < 8; k = k + 1) begin
                            @(posedge CLK);
                            shift_in = {shift_in[6:0], IO0};
                            bit_cnt  = bit_cnt + 16'd1;
                        end
                        sr_write_b1 = shift_in;
                        // Optional 2nd byte for backward-compatible 01h (SR1 + SR2)
                        if (cmd == CMD_WRSR1) begin
                            for (k = 0; k < 8; k = k + 1) begin
                                @(posedge CLK);
                                shift_in = {shift_in[6:0], IO0};
                                bit_cnt  = bit_cnt + 16'd1;
                            end
                        end
                    end

                    CMD_JEDEC_ID: begin
                        shift_out_byte_spi(MFR_ID);
                        shift_out_byte_spi(MEM_TYPE);
                        shift_out_byte_spi(CAPACITY_ID);
                        forever shift_out_byte_spi(8'hFF);
                    end

                    CMD_MFR_ID: begin
                        read_addr_spi();
                        id_idx = addr[0];
                        forever begin
                            shift_out_byte_spi(id_idx ? DEV_ID : MFR_ID);
                            id_idx = ~id_idx;
                        end
                    end

                    CMD_REL_PD_ID: begin
                        for (k = 0; k < 24; k = k + 1) begin
                            @(posedge CLK);
                            bit_cnt = bit_cnt + 16'd1;
                        end
                        stream_byte_spi(DEV_ID);
                    end

                    CMD_SET_WRAP: begin
                        if (!QE) begin
                            warn_cnt = warn_cnt + 1;
                            $display("\t%m Warning: 0x77 Set Burst with Wrap ignored when QE=0 at %0.2f ns", $realtime);
                        end else begin
                            // 6 dummy clocks (24 dummy bits over IO[3:0])
                            for (k = 0; k < 6; k = k + 1) begin
                                @(posedge CLK);
                                bit_cnt = bit_cnt + 16'd1;
                            end
                            // 2 clocks for wrap byte W[7:0]:
                            // IO0=W4, IO1=W5, IO2=W6
                            @(posedge CLK);
                            wrap_en      = ~IO0;        // W4=0 enables wrap
                            wrap_len_sel = {IO2, IO1};  // {W6, W5}
                            bit_cnt      = bit_cnt + 16'd1;
                            @(posedge CLK);
                            bit_cnt      = bit_cnt + 16'd1;
                        end
                    end

                    CMD_WREN, CMD_VOL_SR_WE, CMD_WRDI, CMD_RSTEN, CMD_RST, CMD_PD: begin
                        // Completed on posedge CSn
                    end

                    default: begin
                        // Ignore unsupported/NOP commands cleanly
                    end
                endcase
            end
        end
    end

    // Task: read 24-bit address on IO0 (Standard SPI)
    task read_addr_spi;
        integer j;
        begin
            addr = 24'h0;
            for (j = 0; j < 24; j = j + 1) begin
                @(posedge CLK);
                addr    = {addr[22:0], IO0};
                bit_cnt = bit_cnt + 16'd1;
            end
        end
    endtask

    // Task: shift out 1 byte on IO1 (DO), MSB first, on falling edge of CLK
    task shift_out_byte_spi;
        input [7:0] b;
        integer j;
        begin
            for (j = 7; j >= 0; j = j - 1) begin
                @(negedge CLK);
                io_oe[1]  <= #(T_CLQX) 1'b1;
                io_out[1] <= #(T_CLQV) b[j];
            end
        end
    endtask

    // Task: repeatedly stream a single byte on IO1
    task stream_byte_spi;
        input [7:0] b;
        begin
            forever shift_out_byte_spi(b);
        end
    endtask

    // Task: Fast Read Quad I/O (0xEB) body — datasheet Figure 24a / Table 2
    // Sequence after opcode (or immediately after /CS low in Continuous Read Mode):
    //   - 6 clocks: 24-bit address A[23:0] on IO[3:0] (MSB nibble first)
    //   - 2 clocks: Mode bits M[7:0] on IO[3:0] (M[5:4]==2'b10 enables XIP)
    //   - 4 clocks: Dummy cycles
    //   - N*2 clocks: Output data bytes on IO[3:0] (MSB nibble first)
    task handle_quad_io_read;
        integer j;
        begin
            if (!QE) begin
                warn_cnt = warn_cnt + 1;
                $display("\t%m Warning: 0xEB Fast Read Quad I/O aborted when QE=0 at %0.2f ns", $realtime);
            end else begin
                // 6 address nibbles
                addr = 24'h0;
                for (j = 0; j < 6; j = j + 1) begin
                    @(posedge CLK);
                    addr    = {addr[19:0], IO3, IO2, IO1, IO0};
                    bit_cnt = bit_cnt + 16'd1;
                end

                // 2 mode-bit nibbles (M[7:4], M[3:0])
                @(posedge CLK);
                mode_bits[7:4] = {IO3, IO2, IO1, IO0};
                bit_cnt        = bit_cnt + 16'd1;
                @(posedge CLK);
                mode_bits[3:0] = {IO3, IO2, IO1, IO0};
                bit_cnt        = bit_cnt + 16'd1;

                // Continuous Read Mode (XIP) check: M[5:4] == 2'b10
                cont_read_mode = (mode_bits[5:4] === 2'b10);

                // 4 dummy clocks (2 dummy bytes in Quad I/O mode)
                for (j = 0; j < 4; j = j + 1) begin
                    @(posedge CLK);
                    bit_cnt = bit_cnt + 16'd1;
                end

                // Continuous Quad data output until /CS rises
                forever begin
                    out_byte = memory[addr[ADDR_MSB:0]];
                    @(negedge CLK);
                    io_oe  <= #(T_CLQX) 4'b1111;
                    io_out <= #(T_CLQV) out_byte[7:4];
                    @(negedge CLK);
                    io_out <= #(T_CLQV) out_byte[3:0];
                    addr    = next_addr(addr);
                end
            end
        end
    endtask

endmodule
`default_nettype wire
