# ============================================================================
# Kria KV260 PMOD J2 Pin Constraints Template for QSPI XIP (3.3V / LVCMOS33)
# ============================================================================
# IMPORTANT PIN SHORTAGE WARNING:
#   Kria KV260 carrier card has ONLY ONE 12-pin PMOD connector (J2) with
#   8 PL signal pins (3.3V, LVCMOS33):
#     Pin 1 (HDA11) = H12    Pin 2 (HDA15) = B10
#     Pin 3 (HDA12) = E10    Pin 4 (HDA16) = E12 (CC)
#     Pin 5 (HDA13) = D10    Pin 6 (HDA17) = D11   <-- USED BY PWM BUZZER
#     Pin 7 (HDA14) = C11    Pin 8 (HDA18) = B11   <-- C11=SERVO, B11=LED
#
#   Because D11, B11, and C11 are already occupied by the PWM demo, ONLY 5 pins
#   remain free on PMOD J2 (H12, B10, E10, E12, D10). QSPI XIP requires 6 pins
#   (SCK, CE_N, SIO[3:0]).
#
#   ACTION REQUIRED BEFORE RUNNING IMPLEMENTATION:
#   - Option A (Recommended for QSPI bring-up): Disable/remove one PWM pin
#     (e.g., C11 / servo) or all three PWM pins in top_pins.xdc, then uncomment
#     and set the 6th pin below (qspi_sio[3]).
#   - Option B: Keep D11/B11/C11 on PMOD J2 and move 1 signal (e.g. buzzer/LED
#     or qspi) to another confirmed 3.3V PL header/pin (if available on your
#     carrier modification).
#
# DO NOT uncomment D11/B11/C11 while the PWM demo is active!
# ============================================================================

# 5 guaranteed-free PMOD J2 pins (NOT D11, B11, C11)
set_property PACKAGE_PIN H12 [get_ports qspi_ce_n]     ;# PMOD J2 Pin 1 (HDA11)
set_property PACKAGE_PIN E10 [get_ports {qspi_sio[0]}] ;# PMOD J2 Pin 3 (HDA12) - SI / IO0
set_property PACKAGE_PIN D10 [get_ports {qspi_sio[1]}] ;# PMOD J2 Pin 5 (HDA13) - SO / IO1
set_property PACKAGE_PIN B10 [get_ports {qspi_sio[2]}] ;# PMOD J2 Pin 2 (HDA15) - WP# / IO2
set_property PACKAGE_PIN E12 [get_ports qspi_sck]      ;# PMOD J2 Pin 4 (HDA16_CC) - SCK

# 6th pin REQUIRED: UNCOMMENT ONLY AFTER resolving PMOD J2 5-vs-6 pin shortage!
# (e.g., if C11 / servo is released for QSPI testing:)
# set_property PACKAGE_PIN C11 [get_ports {qspi_sio[3]}] ;# PMOD J2 Pin 7 (HDA14) - HOLD# / IO3

# Electrical standard for KV260 PMOD J2 (3.3V HD Bank)
set_property IOSTANDARD LVCMOS33 [get_ports {qspi_sck qspi_ce_n qspi_sio[*]}]
set_property DRIVE 8             [get_ports {qspi_sck qspi_ce_n qspi_sio[*]}]
set_property SLEW FAST           [get_ports {qspi_sck}]
set_property SLEW SLOW           [get_ports {qspi_ce_n qspi_sio[*]}]

# Optional weak pull-ups to keep CE# deasserted and IO lines idle-high when Hi-Z
# (Also add external 10 kOhm pull-ups on CE#, WP#/IO2, HOLD#/IO3 on PCB/breadboard!)
set_property PULLUP true         [get_ports {qspi_ce_n qspi_sio[*]}]

# Generated clock & I/O timing constraints (adjust HCLK source net in SSE-200!)
# Replace [get_ports pl_clk0] with the actual clock pin driving sys_hclk in SSE-200
# e.g., [get_pins u_sse200_top/.../sys_hclk_buf/O] or clock object [get_clocks sys_hclk].
# create_generated_clock -name QSPI_SCK -source [get_pins <SYS_HCLK_SOURCE_PIN>] -divide_by 2 [get_ports qspi_sck]
# set_output_delay -clock QSPI_SCK -max 3.0  [get_ports {qspi_ce_n qspi_sio[*]}]
# set_output_delay -clock QSPI_SCK -min -4.0 [get_ports {qspi_ce_n qspi_sio[*]}]
# set_input_delay  -clock QSPI_SCK -max 8.0  [get_ports {qspi_sio[*]}]
# set_input_delay  -clock QSPI_SCK -min 1.5  [get_ports {qspi_sio[*]}]
