#============================================================================
# Project:  UFIS_NA AWG System
# File:     impl_phase12.tcl
# Author:   Nils_Achermann
# Date:     2026-03-22
# Version:  1.0
#
# Description:
#   Phase 12 implementation script.
#   Adds cordic_sincos.v and updates ufis_na_top.v to v10.0
#   (4 x cordic_sincos instances, VERSION=0x0C00).
#
#   Steps:
#     1. Open ufis_na_awg project
#     2. Add cordic_sincos.v; refresh ufis_na_top.v
#     3. Synthesis
#     4. Implementation + bitstream
#     5. Post-impl reports
#     6. Copy bitstream to fpga/bitstreams/phase12/
#
# License:  Proprietary -- All rights reserved
#============================================================================

set proj_dir   [file normalize [file dirname [info script]]]
set rtl_dir    "$proj_dir/reference_hdl/rtl"
set proj_file  "$proj_dir/ufis_na_awg/ufis_na_awg.xpr"
set report_dir "$proj_dir/reference_hdl/reports"
set bs_dir     "/home/user/awg_project/fpga/bitstreams/phase12"

file mkdir $report_dir
file mkdir $bs_dir

puts "=== Phase 12: Opening ufis_na_awg project ==="
open_project $proj_file

# ============================================================================
# Step 1: Add cordic_sincos.v; refresh top
# ============================================================================
puts "=== Phase 12: Adding RTL source files ==="

# New file: cordic_sincos.v
set cordic_rtl "$rtl_dir/cordic_sincos.v"
if {[file exists $cordic_rtl]} {
    if {[llength [get_files -quiet $cordic_rtl]] == 0} {
        add_files -norecurse $cordic_rtl
        puts "  Added: $cordic_rtl"
    } else {
        import_files -force $cordic_rtl
        puts "  Refreshed: $cordic_rtl"
    }
} else {
    error "RTL file not found: $cordic_rtl"
}

# Refresh ufis_na_top.v (v10.0)
set top_rtl "$rtl_dir/ufis_na_top.v"
if {[file exists $top_rtl]} {
    import_files -force $top_rtl
    puts "  Refreshed: $top_rtl"
} else {
    error "RTL file not found: $top_rtl"
}

set_property TOP ufis_na_top [current_fileset]

# ============================================================================
# Step 2: Synthesis
# ============================================================================
puts "=== Phase 12: Running synthesis ==="
set_property AUTO_INCREMENTAL_CHECKPOINT 0 [get_runs synth_1]
set_property INCREMENTAL_CHECKPOINT "" [get_runs synth_1]
set_property -name {STEPS.SYNTH_DESIGN.ARGS.MORE OPTIONS} -value {} -objects [get_runs synth_1]
reset_run synth_1
launch_runs synth_1 -jobs 4
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] != "100%"} {
    error "Synthesis failed!"
}
puts "=== Phase 12: Synthesis complete ==="
open_run synth_1

# ============================================================================
# Step 3: Post-synthesis resource check
# ============================================================================
report_utilization -file "$report_dir/phase12_utilization_synth.rpt"

set dsp_count [llength [get_cells -hier -filter {REF_NAME =~ DSP48E1}]]
puts "=== Phase 12 DSP48 check ==="
puts "Total DSP48: $dsp_count"

# ============================================================================
# Step 4: Implementation & Bitstream
# ============================================================================
puts "=== Phase 12: Running implementation ==="
reset_run impl_1
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] != "100%"} {
    error "Implementation failed!"
}
puts "=== Phase 12: Implementation complete ==="
open_run impl_1

# ============================================================================
# Step 5: Post-implementation reports
# ============================================================================
report_timing_summary -file "$report_dir/phase12_timing_impl.rpt"
report_utilization -file "$report_dir/phase12_utilization_impl.rpt"

# Extract WNS
set wns [get_property SETUP_SLACK [get_timing_paths -setup]]
puts "=== Phase 12 Timing ==="
puts "WNS: $wns ns"

# ============================================================================
# Step 6: Export bitstream
# ============================================================================
set src_bit "$proj_dir/ufis_na_awg/ufis_na_awg.runs/impl_1/ufis_na_top.bit"
set dest_bit "$bs_dir/ufis_na_phase12.bit"

if {[file exists $src_bit]} {
    file copy -force $src_bit $dest_bit
    puts "Copied bitstream to $dest_bit"
} else {
    puts "WARNING: Bitstream not found at $src_bit"
}

close_project
puts "=== Phase 12 implementation script finished successfully ==="
