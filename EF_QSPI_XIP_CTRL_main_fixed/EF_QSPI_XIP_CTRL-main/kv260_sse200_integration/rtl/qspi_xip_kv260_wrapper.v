// ============================================================================
// Module      : qspi_xip_kv260_wrapper
// Description : AMD/Xilinx Kria KV260 FPGA wrapper for EF_QSPI_XIP_CTRL_AHBL
//               (native AMBA AHB-Lite read-only XIP slave, 8 MB SST26VF064B).
//
// Key Integration Details:
//   1. EF_QSPI_XIP_CTRL_AHBL exposes a 4-bit ACTIVE-HIGH douten[3:0]
//      (assigned as {4{doe}} from 1-bit EF_QSPI_XIP_CTRL.douten).
//      Note: Upstream README.md / YAML mistakenly describe douten as Active Low.
//      Xilinx IOBUF.T is active-HIGH tristate (T=1 -> Hi-Z/input, T=0 -> drive),
//      so we connect .T(~qspi_douten[i]).
//   2. Read-only protection: EF_QSPI_XIP_CTRL_AHBL latches HWRITE into
//      last_HWRITE without using it, so writes would otherwise trigger spurious
//      Flash reads and cache fills. This wrapper masks HSEL with ~HWRITE.
//      - ERROR_ON_WRITE = 1'b0 (default): safe silent ignore (HREADYOUT=1, HRESP=0).
//      - ERROR_ON_WRITE = 1'b1: compliant 2-cycle AHB-Lite ERROR (HRESP=1).
//   3. HREADY MUST be driven by the global AHB slave mux HREADYOUT (e.g.
//      mstexpl_hreadymux in sse200_kv260_top.v), NOT locally tied to HREADYOUT.
//   4. RESET_CYCLES must satisfy 21 <= RESET_CYCLES <= 4095 (12-bit counter in
//      FLASH_RESET). Software reset duration = 2 * (RESET_CYCLES + 1) / f_HCLK.
//      Examples for ~40 us: 50 MHz -> 999, 100 MHz -> 1999, 200 MHz -> 3999.
//   5. Hardware note for non-BA SST26VF064B (3.3V): FLASH_RESET drives
//      dout[3:1] = 3'b000 with douten = 1'b1. The physical chip MUST have
//      Configuration Register bit CR[1] (IOC) = 1 programmed before use so
//      SIO[3] (HOLD#) does not stall SCK.
// ============================================================================
`timescale 1ns/1ps
`default_nettype none

module qspi_xip_kv260_wrapper #(
    parameter integer NUM_LINES      = 16,
    parameter integer LINE_SIZE      = 32,
    parameter integer RESET_CYCLES   = 999,
    parameter         ERROR_ON_WRITE = 1'b0
)(
    // AMBA AHB-Lite Slave Interface (connect directly to AHB decoder / mux)
    input  wire        HCLK,
    input  wire        HRESETn,
    input  wire        HSEL,
    input  wire [31:0] HADDR,
    input  wire [1:0]  HTRANS,
    input  wire        HWRITE,
    input  wire        HREADY,      // Global muxed HREADY from interconnect
    output wire        HREADYOUT,
    output wire [31:0] HRDATA,
    output wire        HRESP,       // 1-bit CMSDK/AHB-Lite: 0=OKAY, 1=ERROR

    // External Quad SPI Flash Interface (Kria KV260 PMOD 3.3V / LVCMOS33)
    output wire        qspi_sck,
    output wire        qspi_ce_n,
    inout  wire [3:0]  qspi_sio
);

    // Parameter sanity checks (simulation-only)
    // synthesis translate_off
    initial begin
        if (RESET_CYCLES < 21 || RESET_CYCLES > 4095) begin
            $fatal(1, "qspi_xip_kv260_wrapper: RESET_CYCLES=%0d outside 12-bit valid range [21..4095]", RESET_CYCLES);
        end
        if ((NUM_LINES < 2) || ((NUM_LINES & (NUM_LINES - 1)) != 0)) begin
            $fatal(1, "qspi_xip_kv260_wrapper: NUM_LINES=%0d must be a power of 2 >= 2", NUM_LINES);
        end
        if ((LINE_SIZE < 16) || (LINE_SIZE > 64) || ((LINE_SIZE & (LINE_SIZE - 1)) != 0)) begin
            $fatal(1, "qspi_xip_kv260_wrapper: LINE_SIZE=%0d must be a power of 2 in [16..64]", LINE_SIZE);
        end
    end
    // synthesis translate_on

    // Internal QSPI wires between EF_QSPI_XIP_CTRL_AHBL and Xilinx IOBUFs
    wire [3:0] qspi_din;
    wire [3:0] qspi_dout;
    wire [3:0] qspi_douten;

    // Mask writes so the read-only controller never starts a Flash read on HWRITE=1
    wire       wr_addr_phase = HSEL & HTRANS[1] & HWRITE & HREADY;
    wire       ahbl_hsel     = HSEL & ~HWRITE;
    wire [1:0] ahbl_htrans   = HWRITE ? 2'b00 : HTRANS;
    wire       ahbl_hreadyout;

    // Optional 2-cycle AHB-Lite ERROR response generator for writes
    generate
        if (ERROR_ON_WRITE == 1'b1) begin : gen_err_on_write
            localparam [1:0] ERR_IDLE = 2'b00;
            localparam [1:0] ERR_CYC1 = 2'b01;
            localparam [1:0] ERR_CYC2 = 2'b10;

            reg [1:0] err_state;

            always @(posedge HCLK or negedge HRESETn) begin
                if (!HRESETn) begin
                    err_state <= ERR_IDLE;
                end else begin
                    case (err_state)
                        ERR_IDLE: err_state <= wr_addr_phase ? ERR_CYC1 : ERR_IDLE;
                        ERR_CYC1: err_state <= ERR_CYC2;
                        ERR_CYC2: err_state <= wr_addr_phase ? ERR_CYC1 : ERR_IDLE;
                        default : err_state <= ERR_IDLE;
                    endcase
                end
            end

            assign HREADYOUT = (err_state == ERR_CYC1) ? 1'b0 :
                               (err_state == ERR_CYC2) ? 1'b1 :
                                                         ahbl_hreadyout;
            assign HRESP     = (err_state == ERR_CYC1) || (err_state == ERR_CYC2);
        end else begin : gen_ignore_write
            assign HREADYOUT = ahbl_hreadyout;
            assign HRESP     = 1'b0;
        end
    endgenerate

    // Instantiate native AHB-Lite QSPI XIP Controller (zero-extended 24-bit offset)
    EF_QSPI_XIP_CTRL_AHBL #(
        .NUM_LINES    (NUM_LINES),
        .LINE_SIZE    (LINE_SIZE),
        .RESET_CYCLES (RESET_CYCLES)
    ) u_qspi_xip_ahbl (
        .HCLK      (HCLK),
        .HRESETn   (HRESETn),
        .HSEL      (ahbl_hsel),
        .HADDR     ({8'h00, HADDR[23:0]}),
        .HTRANS    (ahbl_htrans),
        .HWRITE    (1'b0),
        .HREADY    (HREADY),
        .HREADYOUT (ahbl_hreadyout),
        .HRDATA    (HRDATA),

        .sck       (qspi_sck),
        .ce_n      (qspi_ce_n),
        .din       (qspi_din),
        .dout      (qspi_dout),
        .douten    (qspi_douten)
    );

    // Four separate Xilinx IOBUF primitives for bidirectional Quad I/O pins
    // Note: qspi_douten is ACTIVE-HIGH -> invert for IOBUF.T (active-HIGH tristate).
    genvar i;
    generate
        for (i = 0; i < 4; i = i + 1) begin : gen_qspi_iobuf
            IOBUF u_iobuf_qspi_io (
                .O  (qspi_din[i]),       // Buffer output (Flash -> FPGA controller)
                .IO (qspi_sio[i]),       // Package pad (connected to SST26VF064B SIO[i])
                .I  (qspi_dout[i]),      // Buffer input  (FPGA controller -> Flash)
                .T  (~qspi_douten[i])    // Tristate: 1 = Hi-Z/input, 0 = output enabled
            );
        end
    endgenerate

endmodule
`default_nettype wire
