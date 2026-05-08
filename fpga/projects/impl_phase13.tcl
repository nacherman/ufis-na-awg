#============================================================================
# Project:  UFIS_NA AWG System
# File:     impl_phase13.tcl
# Author:   Nils_Achermann
# Date:     2026-03-22
# Version:  1.0
#
# Description:
#   Phase 13 implementation script.
#   Synthesizes the SINE opcode extensions to instruction_decoder
#   and checks DSP48 usage.
#
# License:  Proprietary -- All rights reserved
#============================================================================

set proj_dir   [file normalize [file dirname [info script]]]
set rtl_dir    "$proj_dir/reference_hdl/rtl"
set proj_file  "$proj_dir/ufis_na_awg/ufis_na_awg.xpr"
set report_dir "$proj_dir/reference_hdl/reports"
set bs_dir     "/home/user/awg_project/fpga/bitstreams/phase13"

file mkdir $report_dir
file mkdir $bs_dir

puts "=== Phase 13: Opening ufis_na_awg project ==="
open_project $proj_file

# ============================================================================
# Step 1: Refresh RTL
# ============================================================================
puts "=== Phase 13: Refreshing RTL source files ==="
import_files -force "$rtl_dir/instruction_decoder.v"
import_files -force "$rtl_dir/ufis_na_top.v"
import_files -force "$rtl_dir/cordic_sincos.v"
import_files -force "$rtl_dir/primitive_tables.hex"
import_files -force "$rtl_dir/gain_offset.v"
set_property TOP ufis_na_top [current_fileset]

# ============================================================================
# Step 2: Synthesis
# ============================================================================
puts "=== Phase 13: Running synthesis ==="
set_property AUTO_INCREMENTAL_CHECKPOINT 0 [get_runs synth_1]
set_property INCREMENTAL_CHECKPOINT "" [get_runs synth_1]
set_property -name {STEPS.SYNTH_DESIGN.ARGS.MORE OPTIONS} -value {} -objects [get_runs synth_1]
reset_run synth_1
launch_runs synth_1 -jobs 4
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] != "100%"} {
    error "Synthesis failed!"
}
puts "=== Phase 13: Synthesis complete ==="
open_run synth_1

# ============================================================================
# Step 3: Post-synthesis resource check
# ============================================================================
report_utilization -file "$report_dir/phase13_utilization_synth.rpt"

set dsp_count [llength [get_cells -hier -filter {REF_NAME =~ DSP48E1}]]
puts "=== Phase 13 DSP48 check ==="
puts "Total DSP48: $dsp_count (Expected: 12)"

if {$dsp_count > 12} {
    puts "WARNING: DSP48 count exceeded 12! $dsp_count used."
}

# ============================================================================
# Step 4: Implementation & Bitstream
# ============================================================================
puts "=== Phase 13: Running implementation ==="
reset_run impl_1
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] != "100%"} {
    error "Implementation failed!"
}
puts "=== Phase 13: Implementation complete ==="
open_run impl_1

# ============================================================================
# Step 5: Post-implementation reports
# ============================================================================
report_timing_summary -file "$report_dir/phase13_timing_impl.rpt"
report_utilization -file "$report_dir/phase13_utilization_impl.rpt"

set src_bit "$proj_dir/ufis_na_awg/ufis_na_awg.runs/impl_1/ufis_na_top.bit"
set dest_bit "$bs_dir/ufis_na_phase13.bit"

if {[file exists $src_bit]} {
    file copy -force $src_bit $dest_bit
    puts "Copied bitstream to $dest_bit"
}

close_project
puts "=== Phase 13 implementation script finished successfully ==="
