#============================================================================
# Project:  UFIS_NA AWG System
# File:     synth_phase02_ooc.tcl
# Author:   Nils_Achermann
# Date:     2026-03-17
# Version:  1.0
#
# Description:
#   Out-of-context (OOC) synthesis script for Phase 02 — dac_lvds_output.
#   Creates a new project for standalone synthesis of the dac_lvds_output
#   module to verify IOB packing and timing without block design dependencies.
#   This is a validation step before full system integration.
#
# License:  Proprietary — All rights reserved
#============================================================================

set proj_dir [pwd]
set rtl_dir  "$proj_dir/reference_hdl/rtl"
set xdc_src  "/home/user/awg_project/mappings/netlists/constraints/constraints_lvds25.xdc"
set report_dir "$proj_dir/reference_hdl/reports"

# Create reports directory
file mkdir $report_dir

# Create a temporary OOC project
set ooc_proj "$proj_dir/phase02_ooc"
file mkdir $ooc_proj

create_project -force phase02_ooc $ooc_proj -part xc7z010clg400-1

# Add RTL source
add_files -norecurse "$rtl_dir/dac_lvds_output.v"
set_property top dac_lvds_output [get_filesets sources_1]

# Add XDC constraints
add_files -fileset constrs_1 -norecurse $xdc_src

# Set synthesis options for OOC mode
set_property STEPS.SYNTH_DESIGN.ARGS.FLATTEN_HIERARCHY none [get_runs synth_1]
set_property STEPS.SYNTH_DESIGN.ARGS.KEEP_EQUIVALENT_REGISTERS true [get_runs synth_1]

# Run synthesis
puts "=== Running OOC synthesis for dac_lvds_output ==="
launch_runs synth_1 -jobs 4
wait_on_run synth_1

if {[get_property PROGRESS [get_runs synth_1]] != "100%"} {
    error "OOC Synthesis failed"
}

puts "=== OOC Synthesis COMPLETE ==="

# Generate reports
open_run synth_1 -name synth_1
report_utilization -file "$report_dir/phase02_ooc_utilization.rpt" -name ooc_util
report_timing_summary -file "$report_dir/phase02_ooc_timing.rpt" -name ooc_timing \
    -delay_type min_max -max_paths 20

# Check ODDR instances and IOB packing
set oddr_cells [get_cells -hierarchical -filter {REF_NAME == ODDR}]
puts "=== ODDR instances found: [llength $oddr_cells] ==="
foreach cell $oddr_cells {
    set loc [get_property LOC $cell]
    puts "  ODDR: $cell  LOC: $loc"
}

# Check for LUT usage (should be minimal/zero for pure ODDR outputs)
set lut_cells [get_cells -hierarchical -filter {REF_NAME =~ LUT*}]
puts "=== LUT cells found: [llength $lut_cells] ==="
if {[llength $lut_cells] > 0} {
    foreach cell $lut_cells {
        puts "  LUT: $cell"
    }
} else {
    puts "  PASS: Zero LUT usage for LVDS I/O paths"
}

puts "=== OOC reports written to $report_dir ==="
close_project

puts "=== Phase 02 OOC synthesis validation COMPLETE ==="
