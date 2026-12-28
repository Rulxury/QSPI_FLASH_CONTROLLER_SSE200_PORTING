# ============================================================================
# Vivado 2025.2 Out-of-Context (OOC) Synthesis Script
# Synthesizes qspi_xip_kv260_wrapper for Kria KV260 (xck26-sfvc784-2LV-c)
# Run with:
#   vivado -mode batch -source ooc_synth_qspi_wrapper.tcl
# ============================================================================

set script_dir [file dirname [file normalize [info script]]]
set pkg_dir    [file normalize [file join $script_dir ..]]
set repo_dir   [file normalize [file join $pkg_dir ..]]
set out_dir    [file join $pkg_dir ooc_reports]
file mkdir $out_dir

set part_name  "xck26-sfvc784-2LV-c"

puts "=== OOC Synthesis: qspi_xip_kv260_wrapper on $part_name ==="

# Read RTL sources (original IP unmodified + KV260 wrapper)
read_verilog [list \
    [file join $repo_dir hdl rtl DMC.v] \
    [file join $repo_dir hdl rtl EF_QSPI_XIP_CTRL.v] \
    [file join $repo_dir hdl rtl bus_wrappers EF_QSPI_XIP_CTRL_AHBL.v] \
    [file join $pkg_dir  rtl qspi_xip_kv260_wrapper.v] \
]

# Read OOC timing constraints
read_xdc [file join $pkg_dir constraints qspi_xip_timing_ooc.xdc]

# Run Out-of-Context synthesis (keeps hierarchy so warnings/clocks stay visible)
synth_design \
    -top qspi_xip_kv260_wrapper \
    -part $part_name \
    -mode out_of_context \
    -flatten_hierarchy rebuilt

# Reports
report_utilization        -file [file join $out_dir utilization.rpt]
report_timing_summary     -file [file join $out_dir timing_summary.rpt] -max_paths 10
check_timing              -verbose -file [file join $out_dir check_timing.rpt]
report_clocks             -file [file join $out_dir clocks.rpt]
report_clock_interaction  -file [file join $out_dir clock_interaction.rpt]
report_methodology        -file [file join $out_dir methodology.rpt]
report_drc                -file [file join $out_dir drc.rpt]

# Write synthesized DCP checkpoint for inspection
write_checkpoint -force [file join $out_dir qspi_xip_kv260_wrapper_ooc.dcp]

puts "=== OOC Synthesis COMPLETE. Reports written to: $out_dir ==="
