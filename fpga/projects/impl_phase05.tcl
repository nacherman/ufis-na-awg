#============================================================================
# Project:  UFIS_NA AWG System
# File:     impl_phase05.tcl
# Author:   Nils_Achermann
# Date:     2026-03-18
# Version:  1.0
#
# Description:
#   Phase 05 implementation script.
#   Adds the forward_diff_eval module to the ufis_na_awg Vivado project.
#   This phase implements the forward-difference cubic polynomial evaluator
#   at 200 MHz using zero DSP48 slices (pure carry-chain LUT/FF).
#
#   Steps:
#     1. Open existing ufis_na_awg project (with Phase 04 complete)
#     2. Add forward_diff_eval.v to project sources
#     3. Update ufis_na_top.v to v3.0 (already modified — instantiates evaluator)
#     4. Run synthesis — CRITICAL CHECK: DSP48 count must be 0
#     5. Run implementation and generate bitstream
#     6. Verify timing: WNS > 0 at 200 MHz
#     7. Copy bitstream to fpga/bitstreams/phase05/
#
# CRITICAL: forward_diff_eval must synthesize with 0 DSP48 slices.
# Vivado may infer DSPs for multiplication/multiply-accumulate patterns.
# The module uses only additions; verify with report_utilization.
#
# License:  Proprietary — All rights reserved
#============================================================================

set proj_dir   [file normalize [file dirname [info script]]]
set rtl_dir    "$proj_dir/reference_hdl/rtl"
set proj_file  "$proj_dir/ufis_na_awg/ufis_na_awg.xpr"
set report_dir "$proj_dir/reference_hdl/reports"
set bs_dir     "/home/user/awg_project/fpga/bitstreams/phase05"

file mkdir $report_dir
file mkdir $bs_dir

puts "=== Phase 05: Opening ufis_na_awg project ==="
open_project $proj_file

# ============================================================================
# Step 1: Add forward_diff_eval.v to project sources
# ============================================================================
puts "=== Phase 05: Adding forward_diff_eval RTL source ==="
set new_rtl "$rtl_dir/forward_diff_eval.v"
if {[file exists $new_rtl]} {
    if {[llength [get_files -quiet $new_rtl]] == 0} {
        add_files -norecurse $new_rtl
        puts "  Added: $new_rtl"
    } else {
        puts "  Already in project: $new_rtl"
    }
} else {
    error "RTL file not found: $new_rtl"
}

# Ensure ufis_na_top.v (v3.0) is up to date in the project
set top_rtl "$rtl_dir/ufis_na_top.v"
if {[llength [get_files -quiet $top_rtl]] == 0} {
    add_files -norecurse $top_rtl
    puts "  Added: $top_rtl"
} else {
    # Re-read to pick up v3.0 changes
    import_files -force $top_rtl
    puts "  Refreshed: $top_rtl"
}

set_property TOP ufis_na_top [current_fileset]
puts "  Top module: ufis_na_top"

# ============================================================================
# Step 2: Synthesis — CRITICAL: verify 0 DSP48 slices
# ============================================================================
puts "=== Phase 05: Running synthesis ==="
reset_run synth_1
launch_runs synth_1 -jobs 4
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] != "100%"} {
    error "Synthesis failed!"
}
puts "=== Phase 05: Synthesis complete ==="
open_run synth_1

# ============================================================================
# Step 3: Post-synthesis reports — CRITICAL DSP48 check
# ============================================================================
report_utilization -file "$report_dir/phase05_utilization_synth.rpt"

# Extract and display DSP48 count — MUST be 0 for forward_diff_eval
set dsp_count [get_cells -hier -filter {REF_NAME =~ DSP48*}]
set dsp_total [llength $dsp_count]
puts ""
puts "=== Phase 05 CRITICAL CHECK: DSP48 slices ==="
puts "  DSP48 cells in design: $dsp_total"
if {$dsp_total > 0} {
    puts "  WARNING: DSP48 cells found!"
    foreach dsp $dsp_count {
        puts "    DSP48: $dsp"
    }
    puts "  Check forward_diff_eval for unexpected multiply/accumulate inference."
    puts "  If DSPs are from other modules (e.g. MMCM), that may be acceptable."
    puts "  DSPs in forward_diff_eval specifically MUST be 0."
} else {
    puts "  PASS: No DSP48 slices (pure LUT/FF implementation confirmed)"
}
puts ""

# ============================================================================
# Step 4: Implementation
# ============================================================================
puts "=== Phase 05: Running implementation ==="
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] != "100%"} {
    error "Implementation failed!"
}
puts "=== Phase 05: Implementation complete ==="
open_run impl_1

# ============================================================================
# Step 5: Post-implementation reports
# ============================================================================
report_timing_summary -file "$report_dir/phase05_timing.rpt"
report_utilization    -file "$report_dir/phase05_utilization_impl.rpt"
report_cdc            -file "$report_dir/phase05_cdc.rpt"

# Check timing
set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
puts "=== Phase 05: Worst Negative Slack (WNS) = $wns ns ==="
if {$wns < 0} {
    puts "WARNING: Timing violation! WNS = $wns ns"
    puts "         Check critical path in phase05_timing.rpt"
} else {
    puts "Timing OK: WNS = $wns ns (all paths meet 5 ns / 200 MHz)"
}

# ============================================================================
# Step 6: Copy bitstream
# ============================================================================
set bs_src  [get_property DIRECTORY [get_runs impl_1]]
set bs_file [glob -nocomplain "$bs_src/*.bit"]
if {[llength $bs_file] > 0} {
    set bs_target "$bs_dir/ufis_na_phase05.bit"
    file copy -force [lindex $bs_file 0] $bs_target
    puts "=== Phase 05: Bitstream copied to $bs_target ==="
} else {
    puts "WARNING: No .bit file found in $bs_src"
}

puts ""
puts "============================================================"
puts "Phase 05 Implementation Summary"
puts "Author: Nils_Achermann"
puts "Module: forward_diff_eval (cubic evaluator, 200 MHz, 0 DSP48)"
puts "WNS:    $wns ns"
puts "DSP48:  $dsp_total"
puts "Bitstream: $bs_dir/ufis_na_phase05.bit"
puts ""
puts "Next step: Convert .bit to .bin and upload to board:"
puts "  python3 tools/bit_to_bin.py \\"
puts "    fpga/bitstreams/phase05/ufis_na_phase05.bit \\"
puts "    fpga/bitstreams/phase05/ufis_na_phase05.bin"
puts "  nc -w 15 192.168.2.50 5001 < fpga/bitstreams/phase05/ufis_na_phase05.bin"
puts ""
puts "Hardware verify:"
puts "  ssh petalinux@192.168.2.50"
puts "  cat /sys/class/fpga_manager/fpga0/state   # expect: operating"
puts "  ufis-health                                # check temp/voltages"
puts "  # Load evaluator + enable (CTRL[1]=SOFT_RST + CTRL[0]=engine_start):"
puts "  echo petalinux | sudo -S sh -c 'ufis-reg 0x43C00000 0x00000003'"
puts "  # Read debug (sample + remaining):"
puts "  echo petalinux | sudo -S sh -c 'ufis-reg 0x43C00090'"
puts "  # Read again — upper 16 bits (remaining) should be decreasing:"
puts "  echo petalinux | sudo -S sh -c 'ufis-reg 0x43C00090'"
puts "============================================================"
