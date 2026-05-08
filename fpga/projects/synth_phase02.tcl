#============================================================================
# Project:  UFIS_NA AWG System
# File:     synth_phase02.tcl
# Author:   Nils_Achermann
# Date:     2026-03-17
# Version:  1.0
#
# Description:
#   Vivado batch-mode synthesis + implementation script for Phase 02.
#   Adds dac_lvds_output.v and constraints_lvds25.xdc to the project,
#   runs synthesis, implementation, and bitstream generation.
#   Generates utilization and timing reports to verify:
#     - 0 LUT usage (all logic in IOBs)
#     - No timing violations at 200 MHz
#     - IOB packing confirmed for all ODDR instances
#
# License:  Proprietary — All rights reserved
#============================================================================

set proj_dir [pwd]
set rtl_dir  "$proj_dir/reference_hdl/rtl"
set xdc_src  "/home/user/awg_project/mappings/netlists/constraints/constraints_lvds25.xdc"
set report_dir "$proj_dir/reference_hdl/reports"

# Create reports directory if it doesn't exist
file mkdir $report_dir

puts "=== Phase 02: Opening Vivado project ==="
open_project "$proj_dir/ufis_na_awg/ufis_na_awg.xpr"

# -------------------------------------------------------------------------
# Remove old Phase 02 RTL if previously added
# -------------------------------------------------------------------------
remove_files -quiet [get_files -quiet -of_objects [get_filesets sources_1] \
    -filter {NAME =~ *dac_lvds_output*}]

# -------------------------------------------------------------------------
# Add Phase 02 RTL to design sources
# -------------------------------------------------------------------------
puts "=== Adding dac_lvds_output.v to sources ==="
add_files -norecurse "$rtl_dir/dac_lvds_output.v"
set_property top dac_lvds_output [get_filesets sources_1]
update_compile_order -fileset sources_1

# -------------------------------------------------------------------------
# Add LVDS25 XDC constraints
# -------------------------------------------------------------------------
puts "=== Adding constraints_lvds25.xdc ==="
# Remove old XDC if previously added
remove_files -quiet [get_files -quiet -of_objects [get_filesets constrs_1] \
    -filter {NAME =~ *constraints_lvds25*}]
add_files -fileset constrs_1 -norecurse $xdc_src
set_property used_in_synthesis true  [get_files -of_objects [get_filesets constrs_1] \
    -filter {NAME =~ *constraints_lvds25*}]
set_property used_in_implementation true [get_files -of_objects [get_filesets constrs_1] \
    -filter {NAME =~ *constraints_lvds25*}]

# -------------------------------------------------------------------------
# Run Synthesis
# -------------------------------------------------------------------------
puts "=== Running synthesis (Phase 02) ==="
reset_run synth_1
launch_runs synth_1 -jobs 4
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] != "100%"} {
    error "Synthesis failed — check synth_1 logs"
}
puts "=== Synthesis COMPLETE ==="

# Generate synthesis utilization report
open_run synth_1 -name synth_1
report_utilization -file "$report_dir/phase02_synth_utilization.rpt" \
    -name phase02_util
report_timing_summary -file "$report_dir/phase02_synth_timing.rpt" \
    -name phase02_timing -delay_type min_max -report_unconstrained \
    -check_timing_verbose -max_paths 20 -input_pins -routable_nets
puts "=== Synthesis reports written to $report_dir ==="

# Check for IOB packing — all ODDR instances must be in IOBs
set oddr_cells [get_cells -hierarchical -filter {REF_NAME == ODDR}]
puts "=== ODDR instances found: [llength $oddr_cells] ==="
foreach cell $oddr_cells {
    set loc [get_property LOC $cell]
    set iob [get_property IOB $cell]
    puts "  ODDR: $cell  LOC: $loc  IOB: $iob"
}

# -------------------------------------------------------------------------
# Run Implementation
# -------------------------------------------------------------------------
puts "=== Running implementation (Phase 02) ==="
reset_run impl_1
launch_runs impl_1 -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] != "100%"} {
    error "Implementation failed — check impl_1 logs"
}
puts "=== Implementation COMPLETE ==="

# Generate implementation reports
open_run impl_1 -name impl_1
report_utilization -file "$report_dir/phase02_impl_utilization.rpt" \
    -name phase02_impl_util
report_timing_summary -file "$report_dir/phase02_impl_timing.rpt" \
    -name phase02_impl_timing -delay_type min_max -report_unconstrained \
    -check_timing_verbose -max_paths 20 -input_pins -routable_nets
report_io -file "$report_dir/phase02_impl_io.rpt" -name phase02_io
puts "=== Implementation reports written to $report_dir ==="

# Check timing closure
set wns [get_property STATS.WNS [get_runs impl_1]]
set whs [get_property STATS.WHS [get_runs impl_1]]
puts "=== Timing: WNS=$wns  WHS=$whs ==="
if {$wns < 0} {
    puts "WARNING: Timing violation! WNS=$wns — setup constraint not met"
} else {
    puts "PASS: Timing clean — WNS=$wns (positive = margin OK)"
}

# -------------------------------------------------------------------------
# Generate Bitstream
# -------------------------------------------------------------------------
puts "=== Generating bitstream (Phase 02) ==="
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1

set bs_file [glob -nocomplain "$proj_dir/ufis_na_awg/ufis_na_awg.runs/impl_1/*.bit"]
if {[llength $bs_file] > 0} {
    set dest "/home/user/awg_project/fpga/bitstreams/phase02_dac_lvds.bit"
    file mkdir [file dirname $dest]
    file copy -force [lindex $bs_file 0] $dest
    puts "=== Bitstream written to: $dest ==="
} else {
    puts "WARNING: Bitstream not found — check impl_1 run"
}

puts "=== Phase 02 synthesis/implementation/bitstream COMPLETE ==="
close_project
