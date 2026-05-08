#============================================================================
# Project:  UFIS_NA AWG System
# File:     impl_phase09.tcl
# Author:   Nils_Achermann
# Date:     2026-03-21
# Version:  1.0
#
# Description:
#   Phase 09 implementation script.
#   Adds waveform_primitives.v (Enhancement B BRAM primitive player) and
#   updates instruction_decoder.v to v2.0 (RAW_PLAY/PRIMITIVE/KEYFRAME/SPLINE)
#   and ufis_na_top.v to v7.0 (4x primitives, output mux, VERSION=0x0900).
#
#   RTL changes:
#     - instruction_decoder.v  : v2.0, 4-bit FSM, opcodes 0xC/0xD/0xE/0x2
#     - waveform_primitives.v  : new, Phase 09 Enhancement B BRAM player
#     - ufis_na_top.v          : v7.0 (4x waveform_primitives, DAC mux)
#
#   Steps:
#     1. Open ufis_na_awg project
#     2. Add waveform_primitives.v; refresh instruction_decoder.v + ufis_na_top.v
#     3. Synthesis
#     4. Implementation + bitstream
#     5. Post-impl reports
#     6. Copy bitstream to fpga/bitstreams/phase09/
#
# License:  Proprietary -- All rights reserved
#============================================================================

set proj_dir   [file normalize [file dirname [info script]]]
set rtl_dir    "$proj_dir/reference_hdl/rtl"
set proj_file  "$proj_dir/ufis_na_awg/ufis_na_awg.xpr"
set report_dir "$proj_dir/reference_hdl/reports"
set bs_dir     "/home/user/awg_project/fpga/bitstreams/phase09"

file mkdir $report_dir
file mkdir $bs_dir

puts "=== Phase 09: Opening ufis_na_awg project ==="
open_project $proj_file

# ============================================================================
# Step 1: Add waveform_primitives.v; refresh decoder and top
# ============================================================================
puts "=== Phase 09: Adding RTL source files ==="

# New file: waveform_primitives.v
set prim_rtl "$rtl_dir/waveform_primitives.v"
if {[file exists $prim_rtl]} {
    if {[llength [get_files -quiet $prim_rtl]] == 0} {
        add_files -norecurse $prim_rtl
        puts "  Added: $prim_rtl"
    } else {
        import_files -force $prim_rtl
        puts "  Refreshed: $prim_rtl"
    }
} else {
    error "RTL file not found: $prim_rtl"
}

# Also add primitive_tables.hex to the project sources
set hex_file "$rtl_dir/primitive_tables.hex"
if {[file exists $hex_file]} {
    if {[llength [get_files -quiet $hex_file]] == 0} {
        add_files -norecurse $hex_file
        puts "  Added: $hex_file"
    }
}

# Refresh instruction_decoder.v (v2.0)
set dec_rtl "$rtl_dir/instruction_decoder.v"
if {[file exists $dec_rtl]} {
    import_files -force $dec_rtl
    puts "  Refreshed: $dec_rtl"
} else {
    error "RTL file not found: $dec_rtl"
}

# Refresh ufis_na_top.v (v7.0)
set top_rtl "$rtl_dir/ufis_na_top.v"
if {[file exists $top_rtl]} {
    import_files -force $top_rtl
    puts "  Refreshed: $top_rtl"
} else {
    error "RTL file not found: $top_rtl"
}

set_property TOP ufis_na_top [current_fileset]

# ============================================================================
# Step 2: Synthesis  (with retiming enabled to relax DSP48 timing)
# ============================================================================
puts "=== Phase 09: Running synthesis ==="
reset_run synth_1
launch_runs synth_1 -jobs 4
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] != "100%"} {
    error "Synthesis failed!"
}
puts "=== Phase 09: Synthesis complete ==="
open_run synth_1

# ============================================================================
# Step 3: Post-synthesis resource check
# ============================================================================
report_utilization -file "$report_dir/phase09_utilization_synth.rpt"

set lut_count  [llength [get_cells -hier -filter {REF_NAME =~ LUT*}]]
set ff_count   [llength [get_cells -hier -filter {REF_NAME =~ FD*}]]
set bram_count [llength [get_cells -hier -filter {REF_NAME =~ RAMB36*}]]
set dsp_count  [llength [get_cells -hier -filter {REF_NAME =~ DSP48*}]]

puts ""
puts "=== Phase 09 CHECK: Post-synthesis resource usage ==="
puts "  LUT:    $lut_count"
puts "  FF:     $ff_count"
puts "  BRAM36: $bram_count  (expect ~10: 8 from Phase07 + ~2 prim player)"
puts "  DSP48:  $dsp_count   (expect ~4 for amplitude scaling)"
puts ""

# ============================================================================
# Step 4: Implementation + bitstream  (post-route phys opt for DSP timing)
# ============================================================================
puts "=== Phase 09: Running implementation ==="
set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.IS_ENABLED true [get_runs impl_1]
set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.ARGS.DIRECTIVE AggressiveExplore [get_runs impl_1]
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] != "100%"} {
    error "Implementation failed!"
}
puts "=== Phase 09: Implementation complete ==="
open_run impl_1

# ============================================================================
# Step 5: Post-implementation reports
# ============================================================================
report_timing_summary  -file "$report_dir/phase09_timing.rpt"
report_utilization     -file "$report_dir/phase09_utilization_impl.rpt"
report_cdc             -file "$report_dir/phase09_cdc.rpt"

set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
puts "=== Phase 09: WNS = $wns ns ==="
if {$wns < 0} {
    puts "WARNING: Timing violation! WNS = $wns ns"
} else {
    puts "Timing OK: WNS = $wns ns"
}

# ============================================================================
# Step 6: Copy bitstream
# ============================================================================
set bs_src  [get_property DIRECTORY [get_runs impl_1]]
set bs_file [glob -nocomplain "$bs_src/*.bit"]
if {[llength $bs_file] > 0} {
    set bs_target "$bs_dir/ufis_na_phase09.bit"
    file copy -force [lindex $bs_file 0] $bs_target
    puts "=== Phase 09: Bitstream copied to $bs_target ==="
} else {
    puts "WARNING: No .bit file found in $bs_src"
}

puts ""
puts "============================================================"
puts "Phase 09 Implementation Summary"
puts "Author: Nils_Achermann"
puts "Modules: instruction_decoder v2.0 (RAW/PRIM/KFRAME/SPLINE)"
puts "         waveform_primitives (4 channels, BRAM primitive player)"
puts "WNS:    $wns ns"
puts "BRAM:   $bram_count"
puts "DSP48:  $dsp_count"
puts "Bitstream: $bs_dir/ufis_na_phase09.bit"
puts ""
puts "Next steps:"
puts "  1. python3 tools/bit_to_bin.py \\"
puts "       fpga/bitstreams/phase09/ufis_na_phase09.bit \\"
puts "       fpga/bitstreams/phase09/ufis_na_phase09.bin"
puts "  2. nc -w 15 192.168.2.50 5001 < fpga/bitstreams/phase09/ufis_na_phase09.bin"
puts "  3. Verify VERSION=0x09000001, test RAW_PLAY/PRIMITIVE/KEYFRAME/SPLINE"
puts "============================================================"
