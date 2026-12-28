# ============================================================================
# Out-of-Context (OOC) and Integration Timing Constraints
# Target: qspi_xip_kv260_wrapper on AMD/Xilinx Kria KV260 (xck26-sfvc784-2LV-c)
# ============================================================================
# Default HCLK assumptions (ADJUST to actual SSE-200 sys_hclk frequency!)
#   50 MHz  -> period 20.000 ns (RESET_CYCLES = 999  -> ~40 us)
#   100 MHz -> period 10.000 ns (RESET_CYCLES = 1999 -> ~40 us)
#   200 MHz -> period  5.000 ns (RESET_CYCLES = 3999 -> ~40 us)
# Note: SCK toggles at HCLK/2, so max HCLK for SST26VF064B (104 MHz SCK) is ~208 MHz.
# Note: FLASH_RESET generates sck via combinational gate (ck & ~ce_n) and
#       FLASH_READER_QSPI registers sck, muxed onto qspi_sck. Vivado will report
#       combinational/gated-clock methodology warnings (TIMING-14/TIMING-17/LUTAR-1).
#       In full system integration, replace create_clock on HCLK with the SSE-200
#       sys_hclk clock definition and attach create_generated_clock to qspi_sck.
# ============================================================================

# Primary clock (OOC standalone; remove/comment if already defined in parent SSE-200 XDC)
create_clock -name HCLK -period 20.000 [get_ports HCLK]

# Generated output clock on qspi_sck (HCLK / 2 = 25 MHz at 50 MHz HCLK)
# In full integration, reference get_pins u_qspi_xip_wrapper/u_qspi_xip_ahbl/FC/READER/sck_reg/Q
# or attach directly to the output port qspi_sck as a forwarded clock constraint.
create_generated_clock -name QSPI_SCK \
    -source [get_ports HCLK] \
    -divide_by 2 \
    [get_ports qspi_sck]

# Conservative Winbond W25Q64JV (Rev C, 3.0V-3.6V, 133 MHz) I/O delays
# Verify against actual board trace + PMOD wire delay!
#   tDVCH (data in setup)  = 2 ns
#   tCHDX (data in hold)   = 3 ns
#   tCLQV (output valid)   = 6 ns (CL=30 pF)
#   tCLQX (output hold)    = 1.5 ns
set_output_delay -clock QSPI_SCK -max 2.0 [get_ports {qspi_ce_n qspi_sio[*]}]
set_output_delay -clock QSPI_SCK -min -3.0 [get_ports {qspi_ce_n qspi_sio[*]}]
set_input_delay  -clock QSPI_SCK -max 6.0 [get_ports {qspi_sio[*]}]
set_input_delay  -clock QSPI_SCK -min 1.5 [get_ports {qspi_sio[*]}]
