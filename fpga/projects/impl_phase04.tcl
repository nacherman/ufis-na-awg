#============================================================================
# Project:  UFIS_NA AWG System
# File:     impl_phase04.tcl
# Author:   Nils_Achermann
# Date:     2026-03-17
# Version:  1.0
#
# Description:
#   Phase 04 integration script.
#   Adds the awg_registers AXI-Lite slave to the ufis_na_awg Vivado project.
#
#   Steps:
#     1. Open existing ufis_na_awg project
#     2. Add AXI Interconnect to block design (PS GP0 → slave port)
#     3. Expose AXI-Lite slave interface as BD external ports (clk-domain: clk_200)
#     4. Regenerate BD wrapper (system_wrapper.v updated with new ports)
#     5. Add awg_registers.v to project sources
#     6. Update ufis_na_top.v: instantiate awg_registers, wire AXI + SPI + status
#     7. Run synthesis, implementation, write_bitstream
#     8. Verify: no critical warnings on awg_registers, MAGIC reads 0xDEA7FACE
#
# Register block base address: 0x43C00000 (AXI GP0 address space)
# AXI-Lite address width: 32 bits from PS (decoded by 8-bit slave address [7:0])
#
# License:  Proprietary — All rights reserved
#============================================================================

set proj_dir   [file normalize [file dirname [info script]]]
set rtl_dir    "$proj_dir/reference_hdl/rtl"
set proj_file  "$proj_dir/ufis_na_awg/ufis_na_awg.xpr"
set report_dir "$proj_dir/reference_hdl/reports"
set bs_dir     "/home/user/awg_project/fpga/bitstreams/phase04"

file mkdir $report_dir
file mkdir $bs_dir

puts "=== Phase 04: Opening ufis_na_awg project ==="
open_project $proj_file

# ============================================================================
# Step 1: Update block design — add AXI Interconnect, connect GP0, expose slave
# ============================================================================
puts "=== Phase 04: Updating block design for AXI register slave ==="
open_bd_design [get_files system.bd]

# Add AXI Interconnect (1 master, 1 slave)
if {[llength [get_bd_cells -quiet axi_interconnect_0]] == 0} {
    create_bd_cell -type ip -vlnv xilinx.com:ip:axi_interconnect:2.1 axi_interconnect_0
    set_property -dict [list \
        CONFIG.NUM_MI {1} \
        CONFIG.NUM_SI {1} \
    ] [get_bd_cells axi_interconnect_0]
    puts "  Created axi_interconnect_0"
} else {
    puts "  axi_interconnect_0 already exists"
}

# Export clk_100 and rst_100_n if not already present
if {[llength [get_bd_ports -quiet clk_100_out]] == 0} {
    create_bd_port -dir O -type clk clk_100_out
    connect_bd_net [get_bd_pins clk_wiz_0/clk_out2] [get_bd_ports clk_100_out]
    puts "  Added clk_100_out port"
} else {
    puts "  clk_100_out port already exists"
}

if {[llength [get_bd_ports -quiet rst_100_n]] == 0} {
    create_bd_port -dir O -type rst rst_100_n
    connect_bd_net [get_bd_pins rst_100/peripheral_aresetn] [get_bd_ports rst_100_n]
    puts "  Added rst_100_n port"
} else {
    puts "  rst_100_n port already exists"
}

# Connect clocks and resets to interconnect
# M_AXI_GP0 runs on clk_out2 (100 MHz) — interconnect must use same clock
# First disconnect any existing connections (guard against re-run)
catch { disconnect_bd_net [get_bd_nets -of_objects [get_bd_pins axi_interconnect_0/ACLK]] \
    [get_bd_pins axi_interconnect_0/ACLK] }
catch { disconnect_bd_net [get_bd_nets -of_objects [get_bd_pins axi_interconnect_0/S00_ACLK]] \
    [get_bd_pins axi_interconnect_0/S00_ACLK] }
catch { disconnect_bd_net [get_bd_nets -of_objects [get_bd_pins axi_interconnect_0/M00_ACLK]] \
    [get_bd_pins axi_interconnect_0/M00_ACLK] }
catch { disconnect_bd_net [get_bd_nets -of_objects [get_bd_pins axi_interconnect_0/ARESETN]] \
    [get_bd_pins axi_interconnect_0/ARESETN] }
catch { disconnect_bd_net [get_bd_nets -of_objects [get_bd_pins axi_interconnect_0/S00_ARESETN]] \
    [get_bd_pins axi_interconnect_0/S00_ARESETN] }
catch { disconnect_bd_net [get_bd_nets -of_objects [get_bd_pins axi_interconnect_0/M00_ARESETN]] \
    [get_bd_pins axi_interconnect_0/M00_ARESETN] }

connect_bd_net [get_bd_pins clk_wiz_0/clk_out2] \
    [get_bd_pins axi_interconnect_0/ACLK] \
    [get_bd_pins axi_interconnect_0/S00_ACLK] \
    [get_bd_pins axi_interconnect_0/M00_ACLK]

connect_bd_net [get_bd_pins rst_100/peripheral_aresetn] \
    [get_bd_pins axi_interconnect_0/ARESETN] \
    [get_bd_pins axi_interconnect_0/S00_ARESETN] \
    [get_bd_pins axi_interconnect_0/M00_ARESETN]

# Connect PS7 M_AXI_GP0 → interconnect slave port
connect_bd_intf_net \
    [get_bd_intf_pins processing_system7_0/M_AXI_GP0] \
    [get_bd_intf_pins axi_interconnect_0/S00_AXI]

# Expose the interconnect master port (M00_AXI) as external interface
if {[llength [get_bd_intf_ports -quiet M00_AXI]] == 0} {
    create_bd_intf_port -mode Master -vlnv xilinx.com:interface:aximm_rtl:1.0 M00_AXI
    set_property -dict [list \
        CONFIG.PROTOCOL {AXI4LITE} \
        CONFIG.ADDR_WIDTH {32} \
        CONFIG.DATA_WIDTH {32} \
        CONFIG.HAS_BURST {0} \
        CONFIG.HAS_LOCK {0} \
        CONFIG.HAS_CACHE {0} \
        CONFIG.HAS_QOS {0} \
        CONFIG.HAS_REGION {0} \
    ] [get_bd_intf_ports M00_AXI]
    connect_bd_intf_net \
        [get_bd_intf_pins axi_interconnect_0/M00_AXI] \
        [get_bd_intf_ports M00_AXI]
    puts "  Created and connected M00_AXI external interface"
} else {
    puts "  M00_AXI port already exists"
}

# Address assignment: awg_registers at 0x43C00000, size 4KB
catch {
    assign_bd_address -offset 0x43C00000 -range 0x00001000 \
        [get_bd_addr_segs M00_AXI/Reg]
}

save_bd_design
puts "=== Phase 04: Block design saved ==="

# ============================================================================
# Step 2: Regenerate BD wrapper
# ============================================================================
puts "=== Phase 04: Regenerating system_wrapper.v ==="
generate_target all [get_files system.bd]
make_wrapper -files [get_files system.bd] -top
set wrapper [glob -nocomplain \
    "$proj_dir/ufis_na_awg/ufis_na_awg.gen/sources_1/bd/system/hdl/system_wrapper.v"]
if {[llength $wrapper] > 0} {
    add_files -norecurse [lindex $wrapper 0]
    set_property TOP system_wrapper [current_fileset]
    puts "  Wrapper regenerated: [lindex $wrapper 0]"
}

# ============================================================================
# Step 3: Add RTL sources
# ============================================================================
puts "=== Phase 04: Adding RTL sources ==="
set rtl_files [list \
    "$rtl_dir/awg_registers.v" \
    "$rtl_dir/ufis_na_top.v"   \
    "$rtl_dir/spi_master.v"    \
    "$rtl_dir/dac_lvds_output.v" \
]
foreach f $rtl_files {
    if {[file exists $f]} {
        if {[llength [get_files -quiet $f]] == 0} {
            add_files -norecurse $f
            puts "  Added: $f"
        } else {
            puts "  Already in project: $f"
        }
    } else {
        puts "  WARNING: File not found: $f"
    }
}

set_property TOP ufis_na_top [current_fileset]
puts "  Top module set to: ufis_na_top"

# ============================================================================
# Step 4: Synthesis
# ============================================================================
puts "=== Phase 04: Running synthesis ==="
reset_run synth_1
launch_runs synth_1 -jobs 4
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] != "100%"} {
    error "Synthesis failed!"
}
puts "=== Phase 04: Synthesis complete ==="
open_run synth_1

# ============================================================================
# Step 5: Reports (post-synthesis)
# ============================================================================
report_utilization -file "$report_dir/phase04_utilization_synth.rpt"
report_cdc         -file "$report_dir/phase04_cdc.rpt"

# ============================================================================
# Step 6: Implementation
# ============================================================================
puts "=== Phase 04: Running implementation ==="
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] != "100%"} {
    error "Implementation failed!"
}
puts "=== Phase 04: Implementation complete ==="
open_run impl_1

# ============================================================================
# Step 7: Timing and utilization reports
# ============================================================================
report_timing_summary -file "$report_dir/phase04_timing.rpt"
report_utilization    -file "$report_dir/phase04_utilization_impl.rpt"
report_io             -file "$report_dir/phase04_io.rpt"

# Check for timing violations
set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
puts "=== Phase 04: Worst Negative Slack (WNS) = $wns ns ==="
if {$wns < 0} {
    puts "WARNING: Timing violation! WNS = $wns ns"
} else {
    puts "Timing OK: WNS = $wns ns"
}

# ============================================================================
# Step 8: Copy bitstream
# ============================================================================
set bs_src [get_property DIRECTORY [get_runs impl_1]]
set bs_file [glob -nocomplain "$bs_src/*.bit"]
if {[llength $bs_file] > 0} {
    file copy -force [lindex $bs_file 0] "$bs_dir/ufis_na_phase04.bit"
    puts "=== Phase 04: Bitstream copied to $bs_dir/ufis_na_phase04.bit ==="
}

# Write BIN format for fpgautil (use -bin_file flag with write_bitstream and the .bit output)
set_property BITSTREAM.CONFIG.SPI_BUSWIDTH 4 [current_design]
write_bitstream -force -bin_file "$bs_dir/ufis_na_phase04.bit"
puts "=== Phase 04: BIN file written ==="

puts ""
puts "============================================================"
puts "Phase 04 Implementation Complete"
puts "Author: Nils_Achermann"
puts "Bitstream: $bs_dir/ufis_na_phase04.bit"
puts "============================================================"
