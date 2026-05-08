#============================================================================
# Project:  UFIS_NA AWG System
# File:     impl_phase11.tcl
# Author:   Nils_Achermann
# Date:     2026-03-21
# Version:  1.0
#
# Description:
#   Phase 11 implementation script.
#   Adds gain_offset.v and updates instruction_decoder.v to v2.2
#   and ufis_na_top.v to v9.0 (4 x gain_offset instances,
#   SET_GAIN opcode 0xB, VERSION=0x0B00).
#
#   RTL changes:
#     - gain_offset.v          : new, Phase 11 DSP48-inferred gain/offset
#     - instruction_decoder.v  : v2.2, adds OP_GAIN (0xB), ch_gain/ch_offset ports
#     - ufis_na_top.v          : v9.0 (4 x gain_offset, VERSION=0x0B00)
#
#   Steps:
#     1. Open ufis_na_awg project
#     2. Add gain_offset.v; refresh instruction_decoder.v + ufis_na_top.v
#     3. Synthesis
#     4. Implementation + bitstream
#     5. Post-impl reports
#     6. Copy bitstream to fpga/bitstreams/phase11/
#
# License:  Proprietary -- All rights reserved
#============================================================================

set proj_dir   [file normalize [file dirname [info script]]]
set rtl_dir    "$proj_dir/reference_hdl/rtl"
set proj_file  "$proj_dir/ufis_na_awg/ufis_na_awg.xpr"
set report_dir "$proj_dir/reference_hdl/reports"
set bs_dir     "/home/user/awg_project/fpga/bitstreams/phase11"

file mkdir $report_dir
file mkdir $bs_dir

puts "=== Phase 11: Opening ufis_na_awg project ==="
open_project $proj_file

# ============================================================================
# Step 1: Add gain_offset.v; refresh decoder and top
# ============================================================================
puts "=== Phase 11: Adding RTL source files ==="

# New file: gain_offset.v
set go_rtl "$rtl_dir/gain_offset.v"
if {[file exists $go_rtl]} {
    if {[llength [get_files -quiet $go_rtl]] == 0} {
        add_files -norecurse $go_rtl
        puts "  Added: $go_rtl"
    } else {
        import_files -force $go_rtl
        puts "  Refreshed: $go_rtl"
    }
} else {
    error "RTL file not found: $go_rtl"
}

# Refresh instruction_decoder.v (v2.2)
set dec_rtl "$rtl_dir/instruction_decoder.v"
if {[file exists $dec_rtl]} {
    import_files -force $dec_rtl
    puts "  Refreshed: $dec_rtl"
} else {
    error "RTL file not found: $dec_rtl"
}

# Refresh ufis_na_top.v (v9.0)
set top_rtl "$rtl_dir/ufis_na_top.v"
if {[file exists $top_rtl]} {
    import_files -force $top_rtl
    puts "  Refreshed: $top_rtl"
} else {
    error "RTL file not found: $top_rtl"
}

# Add (or refresh) Phase 11 XDC timing constraints
set xdc_file "$proj_dir/../constraints/xdc/constraints/phase11_timing.xdc"
if {[file exists $xdc_file]} {
    if {[llength [get_files -quiet $xdc_file]] == 0} {
        add_files -fileset constrs_1 -norecurse $xdc_file
        puts "  Added XDC: $xdc_file"
    } else {
        import_files -fileset constrs_1 -force $xdc_file
        puts "  Refreshed XDC: $xdc_file"
    }
} else {
    error "XDC file not found: $xdc_file"
}

set_property TOP ufis_na_top [current_fileset]

# ============================================================================
# Step 2: Synthesis
# ============================================================================
puts "=== Phase 11: Running synthesis ==="
reset_run synth_1
launch_runs synth_1 -jobs 4
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] != "100%"} {
    error "Synthesis failed!"
}
puts "=== Phase 11: Synthesis complete ==="
open_run synth_1

# ============================================================================
# Step 3: Post-synthesis resource check
# ============================================================================
report_utilization -file "$report_dir/phase11_utilization_synth.rpt"

set lut_count  [llength [get_cells -hier -filter {REF_NAME =~ LUT*}]]
set ff_count   [llength [get_cells -hier -filter {REF_NAME =~ FD*}]]
set bram_count [llength [get_cells -hier -filter {REF_NAME =~ RAMB36*}]]
set dsp_count  [llength [get_cells -hier -filter {REF_NAME =~ DSP48*}]]

puts ""
puts "=== Phase 11 CHECK: Post-synthesis resource usage ==="
puts "  LUT:    $lut_count"
puts "  FF:     $ff_count"
puts "  BRAM36: $bram_count  (expect ~8: unchanged from Phase 10)"
puts "  DSP48:  $dsp_count   (expect ~8: +4 from gain_offset)"
puts ""

# ============================================================================
# Step 4: Implementation + bitstream
# ============================================================================
puts "=== Phase 11: Running implementation with aggressive optimization ==="

# ---- Synthesis: enable register retiming across boundaries ----
# (STEPS.SYNTH_DESIGN.ARGS.RETIMING deprecated in 2025.x; use MORE OPTIONS)
set_property -name {STEPS.SYNTH_DESIGN.ARGS.MORE OPTIONS} \
    -value {-global_retiming} \
    -objects [get_runs synth_1]

# ---- opt_design: allow area-based restructuring for better P&R ----
set_property STEPS.OPT_DESIGN.ARGS.DIRECTIVE ExploreArea \
    [get_runs impl_1]

# ---- place_design: Explore ----
# ExplorePostRoutePhysOpt is a *strategy* name, not a valid place directive.
# Explore is the strongest valid place_design directive for timing closure.
set_property STEPS.PLACE_DESIGN.ARGS.DIRECTIVE Explore \
    [get_runs impl_1]

# ---- phys_opt_design (pre-route): AggressiveExplore ----
# Performs more iterations of critical-path fanout/replication before routing.
set_property STEPS.PHYS_OPT_DESIGN.IS_ENABLED true          [get_runs impl_1]
set_property STEPS.PHYS_OPT_DESIGN.ARGS.DIRECTIVE AggressiveExplore \
    [get_runs impl_1]

# ---- route_design: AggressiveExplore ----
# Allows router to rip-up and reroute more aggressively to reduce congestion.
set_property STEPS.ROUTE_DESIGN.ARGS.DIRECTIVE AggressiveExplore \
    [get_runs impl_1]

# ---- post-route phys_opt: AggressiveExplore ----
set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.IS_ENABLED true [get_runs impl_1]
set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.ARGS.DIRECTIVE AggressiveExplore \
    [get_runs impl_1]

launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] != "100%"} {
    error "Implementation failed!"
}
puts "=== Phase 11: Implementation complete ==="
open_run impl_1

# ============================================================================
# Step 5: Post-implementation reports
# ============================================================================
report_timing_summary  -file "$report_dir/phase11_timing.rpt"
report_utilization     -file "$report_dir/phase11_utilization_impl.rpt"
report_cdc             -file "$report_dir/phase11_cdc.rpt"

set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
puts "=== Phase 11: WNS = $wns ns ==="
if {$wns < 0} {
    error "FAIL: Timing violation! WNS = $wns ns -- do not program this bitstream."
} else {
    puts "Timing OK: WNS = $wns ns"
}

# ============================================================================
# Step 6: Copy bitstream
# ============================================================================
set bs_src  [get_property DIRECTORY [get_runs impl_1]]
set bs_file [glob -nocomplain "$bs_src/*.bit"]
if {[llength $bs_file] > 0} {
    set bs_target "$bs_dir/ufis_na_phase11.bit"
    file copy -force [lindex $bs_file 0] $bs_target
    puts "=== Phase 11: Bitstream copied to $bs_target ==="
} else {
    puts "WARNING: No .bit file found in $bs_src"
}

puts ""
puts "============================================================"
puts "Phase 11 Implementation Summary"
puts "Author: Nils_Achermann"
puts "Modules: gain_offset (DSP48 1x per channel, 4 total)"
puts "         instruction_decoder v2.2 (OP_GAIN 0xB, ch_gain/ch_offset)"
puts "         ufis_na_top v9.0 (VERSION=0x0B00)"
puts "WNS:    $wns ns"
puts "BRAM:   $bram_count"
puts "DSP48:  $dsp_count  (expect 8)"
puts "Bitstream: $bs_dir/ufis_na_phase11.bit"
puts ""
puts "Next steps:"
puts "  1. python3 tools/bit_to_bin.py \\"
puts "       fpga/bitstreams/phase11/ufis_na_phase11.bit \\"
puts "       fpga/bitstreams/phase11/ufis_na_phase11.bin"
puts "  2. nc -w 15 192.168.2.50 5001 < fpga/bitstreams/phase11/ufis_na_phase11.bin"
puts "  3. Verify VERSION=0x0B000001; test SET_GAIN via OP_GAIN instruction"
puts "============================================================"
