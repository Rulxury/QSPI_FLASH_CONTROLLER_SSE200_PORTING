// ============================================================================
// Ready-to-Paste Integration Snippets for Arm Corstone SSE-200 (Kria KV260)
// Matches exact conventions from your existing RTC porting:
//   - sse200_kv260_top.v (mstexpl_haddr[31:12], u_ahb_slave_mux0 PORT3 free)
//   - sse200_top_wrapper.v (top-level external QSPI ports)
//
// IMPORTANT ARCHITECTURE CHECK BEFORE CHOOSING BASE ADDRESS:
//   - u_ahb_slave_mux0 sits on the SSE-200 Expansion Master (mstexpl) bus,
//     which in your RTC design decodes 0x400x/0x401x/0x402x and 0x500x/0x501x/0x502x
//     (ARMv8-M Peripheral region: Device, Execute-Never / XN by default!).
//   - If you only need DATA reads (memcpy/const/pointer reads) from QSPI XIP,
//     an 8 MB slot in mstexpl (e.g. 0x4100_0000 - 0x417F_FFFF Non-Secure /
//     0x5100_0000 - 0x517F_FFFF Secure, ONLY IF SSE-200 forwards 0x41xx/0x51xx
//     to mstexpl!) works WITHOUT touching the Code AHB bus.
//   - For TRUE instruction execution (XIP code fetch at 0x0080_0000 - 0x00FF_FFFF),
//     connect qspi_xip_kv260_wrapper to the SSE-200 **AHB5 Code Expansion**
//     master interface instead of mstexpl! (Because 0x0080_0000 is in the Code
//     region, NOT decoded on mstexpl, and Peripheral region is XN by default!)
//   - Always verify your exact SSE-200 address decoder (mstexpl vs CODE_EXP)
//     and TrustZone MPC/IDAU/SAU/MPU rules before synthesis!
// ============================================================================

// ----------------------------------------------------------------------------
// 1. sse200_kv260_top.v — Module Port Additions (around line 37)
// ----------------------------------------------------------------------------
/*
    input  wire        RTCCLK,
    output wire        sysugclk_out,
    // --- QSPI XIP (SST26VF064B 8 MB, 3.3V LVCMOS33) ---
    output wire        qspi_sck,
    output wire        qspi_ce_n,
    inout  wire [3:0]  qspi_sio
*/

// ----------------------------------------------------------------------------
// 2. sse200_kv260_top.v — Signal & Parameter Declarations (around line 401)
// ----------------------------------------------------------------------------
/*
    // --- QSPI XIP AHB-Lite Slave Signals (PORT3 on u_ahb_slave_mux0) ---
    // Calculate RESET_CYCLES from ACTUAL sys_hclk frequency:
    //   RESET_CYCLES = ceil(40us * f_sys_hclk / 2) - 1  (valid range: 21..4095)
    //   50 MHz -> 999 | 100 MHz -> 1999 | 200 MHz -> 3999
    localparam integer QSPI_RESET_CYCLES = 999;

    reg         mstexpl_qspi_hsel;
    wire        mstexpl_qspi_hreadyout;
    wire        mstexpl_qspi_hresp;
    wire [31:0] mstexpl_qspi_hrdata;
*/

// ----------------------------------------------------------------------------
// 3. sse200_kv260_top.v — Address Decoder Update (around line 1078 & 1110)
//    Example 8 MB slot: 0x4100_0000 - 0x417F_FFFF (NS) / 0x5100_0000 - 0x517F_FFFF (S)
//    NOTE: Confirm SSE-200 bus matrix routes 0x41xx_xxxx / 0x51xx_xxxx to mstexpl!
//    If mstexpl only receives 0x4000_0000..0x40FF_FFFF (16 MB), see Option B below.
// ----------------------------------------------------------------------------
/*
    always @(mstexpl_haddr, mstexpl_hsel)
    begin
        mstexpl_ahb_to_apb_hsel     <= 1'b0;
        mstexpl_ahb_to_apb_rtc_hsel <= 1'b0;
        mstexpl_gpio0_hsel          <= 1'b0;
        mstexpl_qspi_hsel           <= 1'b0;   // <--- ADD
        mstexpl_other_hsel          <= 1'b0;

        // Option A: Full 8 MB window at 0x4100_0000..0x417F_FFFF / 0x5100_0000..0x517F_FFFF
        // (Matches top 9 bits [31:23] == 9'b010?_0001_0)
        casez (mstexpl_haddr[31:12])
            20'h400??, 20'h500?? : ;
            20'h40200 : mstexpl_ahb_to_apb_hsel     <= mstexpl_hsel;
            20'h40201 : mstexpl_ahb_to_apb_hsel     <= mstexpl_hsel;
            20'h40202 : mstexpl_ahb_to_apb_hsel     <= mstexpl_hsel;
            20'h40203 : mstexpl_ahb_to_apb_hsel     <= mstexpl_hsel;
            20'h40204 : mstexpl_ahb_to_apb_hsel     <= mstexpl_hsel;
            20'h40100 : mstexpl_gpio0_hsel          <= mstexpl_hsel;
            20'h50200 : mstexpl_ahb_to_apb_hsel     <= mstexpl_hsel;
            20'h50201 : mstexpl_ahb_to_apb_hsel     <= mstexpl_hsel;
            20'h50202 : mstexpl_ahb_to_apb_hsel     <= mstexpl_hsel;
            20'h50203 : mstexpl_ahb_to_apb_hsel     <= mstexpl_hsel;
            20'h50204 : mstexpl_ahb_to_apb_hsel     <= mstexpl_hsel;
            20'h50100 : mstexpl_gpio0_hsel          <= mstexpl_hsel;
            20'h50205 : mstexpl_ahb_to_apb_rtc_hsel <= mstexpl_hsel;

            // --- QSPI XIP 8 MB (0x4100_0000..0x417F_FFFF & 0x5100_0000..0x517F_FFFF) ---
            20'h410??, 20'h411??, 20'h412??, 20'h413??,
            20'h414??, 20'h415??, 20'h416??, 20'h417??,
            20'h510??, 20'h511??, 20'h512??, 20'h513??,
            20'h514??, 20'h515??, 20'h516??, 20'h517?? :
                mstexpl_qspi_hsel <= mstexpl_hsel;

            default   : mstexpl_other_hsel <= mstexpl_hsel;
        endcase
        // Note: Option B if mstexpl only covers 0x4000_0000..0x40FF_FFFF (16 MB):
        //   Use 0x4080_0000..0x40FF_FFFF / 0x5080_0000..0x50FF_FFFF (20'h408??..40F??, 20'h508??..50F??).
        // Note: Option C (RECOMMENDED for true XIP code execution):
        //   Connect qspi_xip_kv260_wrapper to SSE-200 Code Expansion AHB master
        //   decoded at 0x0080_0000..0x00FF_FFFF (8 MB, NS) / 0x1080_0000..0x10FF_FFFF (8 MB, S)!
    end
*/

// ----------------------------------------------------------------------------
// 4. sse200_kv260_top.v — u_ahb_slave_mux0 Update (lines 1127-1156)
//    Enable PORT3 and wire native AHB-Lite QSPI slave signals.
// ----------------------------------------------------------------------------
/*
    cmsdk_ahb_slave_mux #(
        .PORT0_ENABLE(1),
        .PORT1_ENABLE(1),
        .PORT2_ENABLE(1),
        .PORT3_ENABLE(1),    // <--- CHANGED from 0 to 1!
        .PORT4_ENABLE(0),
        .PORT5_ENABLE(0),
        .PORT6_ENABLE(0),
        .PORT7_ENABLE(0),
        .PORT8_ENABLE(0),
        .PORT9_ENABLE(0),
        .DW(32)
    ) u_ahb_slave_mux0 (
        .HCLK      (sys_hclk),
        .HRESETn   (nreset),
        .HREADY    (mstexpl_hreadymux),
        // PORT0: ahb_to_apb (existing)
        // PORT1: gpio0 (existing)
        // PORT2: ahb_to_apb_rtc (existing)
        // PORT3: EF_QSPI_XIP_CTRL_AHBL via qspi_xip_kv260_wrapper
        .HSEL3     (mstexpl_qspi_hsel),
        .HREADYOUT3(mstexpl_qspi_hreadyout),
        .HRESP3    (mstexpl_qspi_hresp),
        .HRDATA3   (mstexpl_qspi_hrdata)
        // ... tie remaining unused ports to default 0/1
    );
*/

// ----------------------------------------------------------------------------
// 5. sse200_kv260_top.v — Instantiate qspi_xip_kv260_wrapper (DIRECT AHB-Lite!)
//    DO NOT connect through u_ahb_to_apb1!
//    CRITICAL: Connect .HREADY(mstexpl_hreadymux) (GLOBAL mux HREADY),
//              NOT .HREADY(mstexpl_qspi_hreadyout)!
// ----------------------------------------------------------------------------
/*
    qspi_xip_kv260_wrapper #(
        .NUM_LINES      (16),
        .LINE_SIZE      (32),
        .RESET_CYCLES   (QSPI_RESET_CYCLES),
        .ERROR_ON_WRITE (1'b0) // Set 1'b1 if you want writes to raise BusFault
    ) u_qspi_xip_wrapper (
        .HCLK      (sys_hclk),
        .HRESETn   (nreset),
        .HSEL      (mstexpl_qspi_hsel),
        .HADDR     (mstexpl_haddr),
        .HTRANS    (mstexpl_htrans),
        .HWRITE    (mstexpl_hwrite),
        .HREADY    (mstexpl_hreadymux),        // Global muxed HREADY!
        .HREADYOUT (mstexpl_qspi_hreadyout),
        .HRDATA    (mstexpl_qspi_hrdata),
        .HRESP     (mstexpl_qspi_hresp),
        .qspi_sck  (qspi_sck),
        .qspi_ce_n (qspi_ce_n),
        .qspi_sio  (qspi_sio)
    );
*/

// ----------------------------------------------------------------------------
// 6. sse200_top_wrapper.v — Top-Level Wrapper Port Pass-Through
//    Add qspi_sck, qspi_ce_n, qspi_sio[3:0] to sse200_top_wrapper ports and
//    connect straight to u_sse200_kv260_top (do NOT add a second IOBUF layer!).
// ----------------------------------------------------------------------------
/*
    module sse200_top_wrapper (
        ...
        output wire        qspi_sck,
        output wire        qspi_ce_n,
        inout  wire [3:0]  qspi_sio
    );
        sse200_kv260_top u_sse200_kv260_top (
            ...
            .qspi_sck  (qspi_sck),
            .qspi_ce_n (qspi_ce_n),
            .qspi_sio  (qspi_sio)
        );
    endmodule
*/
