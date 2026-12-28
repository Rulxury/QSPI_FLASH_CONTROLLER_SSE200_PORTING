# ============================================================================
# Vivado 2025.2 Integration Script for SSE-200 Kria KV260 Project
# Usage (from Vivado Tcl Console with your SSE-200 .xpr project open):
#   source C:/Users/rulxu/Downloads/EF_QSPI_XIP_CTRL_main_fixed/EF_QSPI_XIP_CTRL-main/kv260_sse200_integration/scripts/integrate_qspi_xip.tcl
#
# What this script does:
#   1. Adds EF_QSPI_XIP_CTRL RTL (DMC.v, EF_QSPI_XIP_CTRL.v, EF_QSPI_XIP_CTRL_AHBL.v)
#      and qspi_xip_kv260_wrapper.v to sources_1.
#   2. Removes obsolete sst26wf080b.v from sim_1 if present (prevents duplicate
#      module sst26wfxxxb error!), and adds sst26vf064b.v + init.hex to sim_1.
#   3. Adds qspi_xip_kv260_pins_template.xdc as a reference (DISABLED by default
#      until you resolve the PMOD J2 5-vs-6 pin conflict with D11/B11/C11!).
#   4. Updates compile order.
# ============================================================================

set script_dir [file dirname [file normalize [info script]]]
set pkg_dir    [file normalize [file join $script_dir ..]]
set repo_dir   [file normalize [file join $pkg_dir ..]]

# 1. Verify a Vivado project is open
if {[llength [current_project -quiet]] == 0} {
    error "No Vivado project is open! Open your SSE-200 .xpr project first."
}
puts "Integrating EF_QSPI_XIP_CTRL into project: [current_project]"

# 2. Add RTL sources to sources_1
set rtl_files [list \
    [file join $repo_dir hdl rtl DMC.v] \
    [file join $repo_dir hdl rtl EF_QSPI_XIP_CTRL.v] \
    [file join $repo_dir hdl rtl bus_wrappers EF_QSPI_XIP_CTRL_AHBL.v] \
    [file join $pkg_dir  rtl qspi_xip_kv260_wrapper.v] \
]
add_files -fileset sources_1 -norecurse $rtl_files

# 3. Remove obsolete SST26 VIP models from sim_1 if present
foreach pat {*sst26wf080b* *sst26vf064b*} {
    set old_vip [get_files -quiet -of_objects [get_filesets sim_1] $pat]
    if {[llength $old_vip] > 0} {
        puts "WARNING: Removing obsolete VIP from sim_1: $old_vip"
        remove_files -fileset sim_1 $old_vip
    }
}

# 4. Add Winbond W25Q64JV (8 MB, 3.3V) behavioral VIP and init.hex to sim_1
set sim_files [list \
    [file join $repo_dir verify vip w25q64jv.v] \
    [file join $repo_dir verify vip init.hex] \
]
add_files -fileset sim_1 -norecurse $sim_files
set_property file_type {Memory Initialization Files} [get_files -of_objects [get_filesets sim_1] *init.hex]

# 5. Add constraint template (disabled by default until 6th PMOD pin is resolved)
set xdc_template [file join $pkg_dir constraints qspi_xip_kv260_pins_template.xdc]
add_files -fileset constrs_1 -norecurse $xdc_template
set_property IS_ENABLED false [get_files -of_objects [get_filesets constrs_1] *qspi_xip_kv260_pins_template.xdc]
puts "INFO: Added qspi_xip_kv260_pins_template.xdc (DISABLED by default)."
puts "INFO: Merge into top_pins.xdc or enable AFTER resolving PMOD J2 6th pin (D11/B11/C11)."

# 6. Refresh compile order
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1

puts "=== Done! Next steps: ==="
puts "  1. Paste RTL edits from rtl/sse200_qspi_integration_snippet.vh into sse200_kv260_top.v and sse200_top_wrapper.v"
puts "  2. Paste VIP snippet from sim/tb_sse200_qspi_snippet.v into tb_sse200_system.v"
puts "  3. Set RESET_CYCLES matching actual sys_hclk frequency (50MHz->999, 100MHz->1999, 200MHz->3999)"
puts "  4. Resolve 6th PMOD J2 pin in top_pins.xdc before running impl_1"
