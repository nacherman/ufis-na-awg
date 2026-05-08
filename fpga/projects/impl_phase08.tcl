#============================================================================
# Project:  UFIS_NA AWG System
# File:     impl_phase08.tcl
# Author:   Nils_Achermann
# Date:     2026-03-21
# Version:  1.0
#
# Description:
#   Phase 08 implementation script.
#   Adds instruction_decoder.v (per-channel micro-instruction FSM) and
#   updates ufis_na_top.v to v6.0 (4x decoder integration).
#
#   No block design changes (AXI DMA already added in Phase 07).
#
#   RTL changes:
#     - instruction_decoder.v  : new, Phase 08 FSM (HOLD/RAMP/END)
#     - ufis_na_top.v          : v6.0 (4x decoder, VERSION=0x0800)
#
#   Steps:
#     1. Open ufis_na_awg project
#     2. Add instruction_decoder.v; refresh ufis_na_top.v
#     3. Synthesis
#     4. Implementation + bitstream
#     5. Post-impl reports
#     6. Copy bitstream to fpga/bitstreams/phase08/
#
# License:  Proprietary -- All rights reserved
#============================================================================

set proj_dir   [file normalize [file dirname [info script]]]
set rtl_dir    "$proj_dir/reference_hdl/rtl"
set proj_file  "$proj_dir/ufis_na_awg/ufis_na_awg.xpr"
set report_dir "$proj_dir/reference_hdl/reports"
set bs_dir     "/home/user/awg_project/fpga/bitstreams/phase08"

file mkdir $report_dir
file mkdir $bs_dir

puts "=== Phase 08: Opening ufis_na_awg project ==="
open_project $proj_file

# ============================================================================
# Step 1: Add instruction_decoder.v
# ============================================================================
puts "=== Phase 08: Adding RTL source files ==="

set new_rtl "$rtl_dir/instruction_decoder.v"
if {[file exists $new_rtl]} {
    if {[llength [get_files -quiet $new_rtl]] == 0} {
        add_files -norecurse $new_rtl
        puts "  Added: $new_rtl"
    } else {
        import_files -force $new_rtl
        puts "  Refreshed: $new_rtl"
    }
} else {
    error "RTL file not found: $new_rtl"
}

# Refresh ufis_na_top.v (v6.0)
set top_rtl "$rtl_dir/ufis_na_top.v"
if {[llength [get_files -quiet $top_rtl]] == 0} {
    add_files -norecurse $top_rtl
    puts "  Added: $top_rtl"
} else {
    import_files -force $top_rtl
    puts "  Refreshed: $top_rtl"
}

set_property TOP ufis_na_top [current_fileset]

# ============================================================================
# Step 2: Synthesis
# ============================================================================
puts "=== Phase 08: Running synthesis ==="
reset_run synth_1
launch_runs synth_1 -jobs 4
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] != "100%"} {
    error "Synthesis failed!"
}
puts "=== Phase 08: Synthesis complete ==="
open_run synth_1

# ============================================================================
# Step 3: Post-synthesis resource check
# ============================================================================
report_utilization -file "$report_dir/phase08_utilization_synth.rpt"

set lut_count  [llength [get_cells -hier -filter {REF_NAME =~ LUT*}]]
set ff_count   [llength [get_cells -hier -filter {REF_NAME =~ FD*}]]
set bram_count [llength [get_cells -hier -filter {REF_NAME =~ RAMB36*}]]
set dsp_count  [llength [get_cells -hier -filter {REF_NAME =~ DSP48*}]]

puts ""
puts "=== Phase 08 CHECK: Post-synthesis resource usage ==="
puts "  LUT:    $lut_count"
puts "  FF:     $ff_count"
puts "  BRAM36: $bram_count  (expect ~8 from Phase 07)"
puts "  DSP48:  $dsp_count   (expect 0)"
puts ""

# ============================================================================
# Step 4: Implementation + bitstream
# ============================================================================
puts "=== Phase 08: Running implementation ==="
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] != "100%"} {
    error "Implementation failed!"
}
puts "=== Phase 08: Implementation complete ==="
open_run impl_1

# ============================================================================
# Step 5: Post-implementation reports
# ============================================================================
report_timing_summary  -file "$report_dir/phase08_timing.rpt"
report_utilization     -file "$report_dir/phase08_utilization_impl.rpt"
report_cdc             -file "$report_dir/phase08_cdc.rpt"

set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
puts "=== Phase 08: WNS = $wns ns ==="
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
    set bs_target "$bs_dir/ufis_na_phase08.bit"
    file copy -force [lindex $bs_file 0] $bs_target
    puts "=== Phase 08: Bitstream copied to $bs_target ==="
} else {
    puts "WARNING: No .bit file found in $bs_src"
}

puts ""
puts "============================================================"
puts "Phase 08 Implementation Summary"
puts "Author: Nils_Achermann"
puts "Module: instruction_decoder (HOLD/RAMP/END FSM, 4 channels)"
puts "WNS:    $wns ns"
puts "BRAM:   $bram_count"
puts "DSP48:  $dsp_count"
puts "Bitstream: $bs_dir/ufis_na_phase08.bit"
puts ""
puts "Next steps:"
puts "  1. python3 tools/bit_to_bin.py \\"
puts "       fpga/bitstreams/phase08/ufis_na_phase08.bit \\"
puts "       fpga/bitstreams/phase08/ufis_na_phase08.bin"
puts "  2. nc -w 15 192.168.2.50 5001 < fpga/bitstreams/phase08/ufis_na_phase08.bin"
puts "  3. Verify VERSION=0x08000001, DBG_CH0_INSTR increments after DMA+enable"
puts "============================================================"
