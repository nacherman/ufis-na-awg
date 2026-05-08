#============================================================================
# Project:  UFIS_NA AWG System
# File:     impl_phase06.tcl
# Author:   Nils_Achermann
# Date:     2026-03-20
# Version:  1.0
#
# Description:
#   Phase 06 implementation script.
#   Adds waveform_engine_4ch.v (4-channel wrapper) to the ufis_na_awg project.
#   Phase 06 instantiates 4 x forward_diff_eval (Phase 05) plus Enhancement C
#   (symmetric flag per channel). Outputs wire to dac_lvds_output (Phase 02).
#
#   Steps:
#     1. Open ufis_na_awg project (Phase 05 baseline)
#     2. Add waveform_engine_4ch.v (Phase 06 module)
#     3. Refresh ufis_na_top.v (must already reference waveform_engine_4ch)
#     4. Run synthesis — verify DSP48 = 0 for all evaluators
#     5. Run implementation + bitstream
#     6. Check timing: WNS >= 0 at 200 MHz
#     7. Copy bitstream to fpga/bitstreams/phase06/
#
# License:  Proprietary — All rights reserved
#============================================================================

set proj_dir   [file normalize [file dirname [info script]]]
set rtl_dir    "$proj_dir/reference_hdl/rtl"
set proj_file  "$proj_dir/ufis_na_awg/ufis_na_awg.xpr"
set report_dir "$proj_dir/reference_hdl/reports"
set bs_dir     "/home/user/awg_project/fpga/bitstreams/phase06"

file mkdir $report_dir
file mkdir $bs_dir

puts "=== Phase 06: Opening ufis_na_awg project ==="
open_project $proj_file

# ============================================================================
# Step 1: Add waveform_engine_4ch.v
# ============================================================================
puts "=== Phase 06: Adding waveform_engine_4ch RTL source ==="
set new_rtl "$rtl_dir/waveform_engine_4ch.v"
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

# Refresh ufis_na_top.v (must reference waveform_engine_4ch)
set top_rtl "$rtl_dir/ufis_na_top.v"
if {[llength [get_files -quiet $top_rtl]] == 0} {
    add_files -norecurse $top_rtl
    puts "  Added: $top_rtl"
} else {
    import_files -force $top_rtl
    puts "  Refreshed: $top_rtl"
}

set_property TOP ufis_na_top [current_fileset]
puts "  Top module: ufis_na_top"

# ============================================================================
# Step 2: Synthesis
# ============================================================================
puts "=== Phase 06: Running synthesis ==="
reset_run synth_1
launch_runs synth_1 -jobs 4
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] != "100%"} {
    error "Synthesis failed!"
}
puts "=== Phase 06: Synthesis complete ==="
open_run synth_1

# ============================================================================
# Step 3: Post-synthesis reports — DSP48 check (must be 0 for evaluators)
# ============================================================================
report_utilization -file "$report_dir/phase06_utilization_synth.rpt"

set dsp_count [get_cells -hier -filter {REF_NAME =~ DSP48*}]
set dsp_total [llength $dsp_count]
puts ""
puts "=== Phase 06 CHECK: DSP48 slices (4-channel evaluator must be 0) ==="
puts "  DSP48 cells total: $dsp_total"
if {$dsp_total > 0} {
    puts "  WARNING: DSP48 cells found — check if from evaluator or other modules"
    foreach dsp $dsp_count {
        puts "    DSP48: $dsp"
    }
} else {
    puts "  PASS: 0 DSP48 (all 4 channels pure LUT/FF)"
}
puts ""

# ============================================================================
# Step 4: Implementation
# ============================================================================
puts "=== Phase 06: Running implementation ==="
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] != "100%"} {
    error "Implementation failed!"
}
puts "=== Phase 06: Implementation complete ==="
open_run impl_1

# ============================================================================
# Step 5: Post-implementation reports
# ============================================================================
report_timing_summary -file "$report_dir/phase06_timing.rpt"
report_utilization    -file "$report_dir/phase06_utilization_impl.rpt"
report_cdc            -file "$report_dir/phase06_cdc.rpt"

set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
puts "=== Phase 06: WNS = $wns ns ==="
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
    set bs_target "$bs_dir/ufis_na_phase06.bit"
    file copy -force [lindex $bs_file 0] $bs_target
    puts "=== Phase 06: Bitstream copied to $bs_target ==="
} else {
    puts "WARNING: No .bit file found in $bs_src"
}

puts ""
puts "============================================================"
puts "Phase 06 Implementation Summary"
puts "Author: Nils_Achermann"
puts "Module: waveform_engine_4ch (4 x forward_diff_eval, Enhancement C)"
puts "WNS:    $wns ns"
puts "DSP48:  $dsp_total"
puts "Bitstream: $bs_dir/ufis_na_phase06.bit"
puts ""
puts "Next step: Convert .bit to .bin and upload to board:"
puts "  python3 tools/bit_to_bin.py \\"
puts "    fpga/bitstreams/phase06/ufis_na_phase06.bit \\"
puts "    fpga/bitstreams/phase06/ufis_na_phase06.bin"
puts "  nc -w 15 192.168.2.50 5001 < fpga/bitstreams/phase06/ufis_na_phase06.bin"
puts ""
puts "Hardware verify:"
puts "  ssh petalinux@192.168.2.50"
puts "  cat /sys/class/fpga_manager/fpga0/state   # expect: operating"
puts "  ufis-health                                # check temp/voltages"
puts "============================================================"
