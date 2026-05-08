#============================================================================
# Project:  UFIS_NA AWG System
# File:     impl_phase10.tcl
# Author:   Nils_Achermann
# Date:     2026-03-21
# Version:  1.0
#
# Description:
#   Phase 10 implementation script.
#   Adds trigger_system.v and updates instruction_decoder.v to v2.1
#   and ufis_na_top.v to v8.0 (trigger_system instantiation,
#   trigger_in_pin port, VERSION=0x0A00).
#
#   RTL changes:
#     - trigger_system.v      : new, Phase 10 external trigger + per-channel delay
#     - instruction_decoder.v : v2.1, adds OP_TRIGGER (0x8) → S_IDLE
#     - ufis_na_top.v         : v8.0 (trigger_system, trigger_in_pin, VERSION=0x0A00)
#     - constraints_lvds25.xdc: added TRIGGER_IN on W14 (Bank 34, LVCMOS25)
#
#   Steps:
#     1. Open ufis_na_awg project
#     2. Add trigger_system.v; refresh instruction_decoder.v + ufis_na_top.v
#     3. Synthesis
#     4. Implementation + bitstream
#     5. Post-impl reports
#     6. Copy bitstream to fpga/bitstreams/phase10/
#
# License:  Proprietary -- All rights reserved
#============================================================================

set proj_dir   [file normalize [file dirname [info script]]]
set rtl_dir    "$proj_dir/reference_hdl/rtl"
set proj_file  "$proj_dir/ufis_na_awg/ufis_na_awg.xpr"
set report_dir "$proj_dir/reference_hdl/reports"
set bs_dir     "/home/user/awg_project/fpga/bitstreams/phase10"

file mkdir $report_dir
file mkdir $bs_dir

puts "=== Phase 10: Opening ufis_na_awg project ==="
open_project $proj_file

# ============================================================================
# Step 1: Add trigger_system.v; refresh decoder and top
# ============================================================================
puts "=== Phase 10: Adding RTL source files ==="

# New file: trigger_system.v
set trig_rtl "$rtl_dir/trigger_system.v"
if {[file exists $trig_rtl]} {
    if {[llength [get_files -quiet $trig_rtl]] == 0} {
        add_files -norecurse $trig_rtl
        puts "  Added: $trig_rtl"
    } else {
        import_files -force $trig_rtl
        puts "  Refreshed: $trig_rtl"
    }
} else {
    error "RTL file not found: $trig_rtl"
}

# Refresh instruction_decoder.v (v2.1)
set dec_rtl "$rtl_dir/instruction_decoder.v"
if {[file exists $dec_rtl]} {
    import_files -force $dec_rtl
    puts "  Refreshed: $dec_rtl"
} else {
    error "RTL file not found: $dec_rtl"
}

# Refresh ufis_na_top.v (v8.0)
set top_rtl "$rtl_dir/ufis_na_top.v"
if {[file exists $top_rtl]} {
    import_files -force $top_rtl
    puts "  Refreshed: $top_rtl"
} else {
    error "RTL file not found: $top_rtl"
}

# Refresh XDC (added TRIGGER_IN W14)
set xdc_file "/home/user/awg_project/mappings/netlists/hw/constraints_lvds25.xdc"
if {[file exists $xdc_file]} {
    import_files -force $xdc_file
    puts "  Refreshed: $xdc_file"
}

set_property TOP ufis_na_top [current_fileset]

# ============================================================================
# Step 2: Synthesis
# ============================================================================
puts "=== Phase 10: Running synthesis ==="
reset_run synth_1
launch_runs synth_1 -jobs 4
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] != "100%"} {
    error "Synthesis failed!"
}
puts "=== Phase 10: Synthesis complete ==="
open_run synth_1

# ============================================================================
# Step 3: Post-synthesis resource check
# ============================================================================
report_utilization -file "$report_dir/phase10_utilization_synth.rpt"

set lut_count  [llength [get_cells -hier -filter {REF_NAME =~ LUT*}]]
set ff_count   [llength [get_cells -hier -filter {REF_NAME =~ FD*}]]
set bram_count [llength [get_cells -hier -filter {REF_NAME =~ RAMB36*}]]
set dsp_count  [llength [get_cells -hier -filter {REF_NAME =~ DSP48*}]]

puts ""
puts "=== Phase 10 CHECK: Post-synthesis resource usage ==="
puts "  LUT:    $lut_count"
puts "  FF:     $ff_count"
puts "  BRAM36: $bram_count  (expect ~8: unchanged from Phase 09)"
puts "  DSP48:  $dsp_count   (expect ~4, unchanged)"
puts ""

# ============================================================================
# Step 4: Implementation + bitstream
# ============================================================================
puts "=== Phase 10: Running implementation ==="
set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.IS_ENABLED true [get_runs impl_1]
set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.ARGS.DIRECTIVE AggressiveExplore [get_runs impl_1]
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] != "100%"} {
    error "Implementation failed!"
}
puts "=== Phase 10: Implementation complete ==="
open_run impl_1

# ============================================================================
# Step 5: Post-implementation reports
# ============================================================================
report_timing_summary  -file "$report_dir/phase10_timing.rpt"
report_utilization     -file "$report_dir/phase10_utilization_impl.rpt"
report_cdc             -file "$report_dir/phase10_cdc.rpt"

set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
puts "=== Phase 10: WNS = $wns ns ==="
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
    set bs_target "$bs_dir/ufis_na_phase10.bit"
    file copy -force [lindex $bs_file 0] $bs_target
    puts "=== Phase 10: Bitstream copied to $bs_target ==="
} else {
    puts "WARNING: No .bit file found in $bs_src"
}

puts ""
puts "============================================================"
puts "Phase 10 Implementation Summary"
puts "Author: Nils_Achermann"
puts "Modules: trigger_system (3-FF sync, edge, debounce, 4x delay)"
puts "         instruction_decoder v2.1 (OP_TRIGGER 0x8 → S_IDLE)"
puts "         ufis_na_top v8.0 (trigger_in_pin W14)"
puts "WNS:    $wns ns"
puts "BRAM:   $bram_count"
puts "DSP48:  $dsp_count"
puts "Bitstream: $bs_dir/ufis_na_phase10.bit"
puts ""
puts "Next steps:"
puts "  1. python3 tools/bit_to_bin.py \\"
puts "       fpga/bitstreams/phase10/ufis_na_phase10.bit \\"
puts "       fpga/bitstreams/phase10/ufis_na_phase10.bin"
puts "  2. nc -w 15 192.168.2.50 5001 < fpga/bitstreams/phase10/ufis_na_phase10.bin"
puts "  3. Verify VERSION=0x0A000001, test SW trigger via TRIGGER_CFG[6]"
puts "============================================================"
