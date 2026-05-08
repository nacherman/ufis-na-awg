#============================================================================
# Project:  UFIS_NA AWG System
# File:     tools/optimized_build.tcl
# Author:   Nils_Achermann
# Date:     2026-03-25
# Version:  1.0
#
# Description:
#   Master optimized build script.  Combines three timing-closure strategies:
#     1. Pblock floorplan  (pblock_setup.tcl)
#     2. Multi-seed placement exploration  (N parallel runs, pick best WNS)
#     3. Automated post-route timing budget analysis
#
#   Steps:
#     a) Synthesise once (shared)
#     b) Apply pblock constraints (channel isolation)
#     c) Run N impl seeds in parallel, each with AggressiveExplore phys_opt
#     d) Report WNS per seed, select best
#     e) Run timing_budget_analysis on winning run
#     f) Write final bitstream to impl_1/
#
# Usage:
#   cd /home/user/awg_project
#   vivado -mode batch -source tools/optimized_build.tcl \
#          -tclargs 4 16
#   argv[0] = n_seeds (default 4)
#   argv[1] = phase_id (default XX)
#
# License:  Proprietary -- All rights reserved
#============================================================================

set n_seeds  [expr {[llength $argv] > 0 ? [lindex $argv 0] : 4}]
set phase_id [expr {[llength $argv] > 1 ? [lindex $argv 1] : "XX"}]
set xpr_path "fpga/projects/ufis_na_awg/ufis_na_awg.xpr"

puts "======================================================================"
puts "UFIS_NA AWG — Optimized Build"
puts "  phase=$phase_id  seeds=$n_seeds"
puts "======================================================================"

# --------------------------------------------------------------------------
# Step 1: Open project and synthesise
# --------------------------------------------------------------------------
open_project $xpr_path

reset_run synth_1
launch_runs synth_1 -jobs 8
wait_on_run synth_1

if {[get_property PROGRESS [get_runs synth_1]] != "100%"} {
    puts "ERROR: Synthesis failed — check synth log"
    exit 1
}
puts "Step 1 DONE: Synthesis complete"

# --------------------------------------------------------------------------
# Step 2: Apply pblock floorplan on the synthesised netlist
# --------------------------------------------------------------------------
open_run synth_1 -name synth_netlist
source tools/pblock_setup.tcl
close_design

puts "Step 2 DONE: Pblock constraints applied"

# --------------------------------------------------------------------------
# Step 3: Create and launch N impl runs with different seeds
# --------------------------------------------------------------------------
set run_names {}
set seed_values {42 101 255 317}

for {set s 0} {$s < $n_seeds} {incr s} {
    set run_name "impl_opt_s${s}"
    set seed_val [lindex $seed_values [expr {$s % [llength $seed_values]}]]

    if {[llength [get_runs $run_name -quiet]] == 0} {
        create_run $run_name -parent_run synth_1 -flow {Vivado Implementation 2024}
    }

    set_property strategy "Performance_ExplorePostRoutePhysOpt" [get_runs $run_name]
    set_property STEPS.OPT_DESIGN.ARGS.DIRECTIVE     Explore            [get_runs $run_name]
    set_property STEPS.PLACE_DESIGN.ARGS.DIRECTIVE   Explore            [get_runs $run_name]
    set_property STEPS.PHYS_OPT_DESIGN.ARGS.DIRECTIVE AggressiveExplore [get_runs $run_name]
    set_property STEPS.ROUTE_DESIGN.ARGS.DIRECTIVE   AggressiveExplore  [get_runs $run_name]
    set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.IS_ENABLED true       [get_runs $run_name]
    set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.ARGS.DIRECTIVE AggressiveExplore [get_runs $run_name]
    set_property STEPS.PLACE_DESIGN.ARGS.MORE_OPTIONS "-seed $seed_val"  [get_runs $run_name]

    lappend run_names $run_name
}

puts "Step 3: Launching $n_seeds parallel impl runs..."
foreach run_name $run_names {
    reset_run $run_name
    launch_runs $run_name -to_step write_bitstream -jobs 8
}
foreach run_name $run_names {
    wait_on_run $run_name
}
puts "Step 3 DONE: All impl runs complete"

# --------------------------------------------------------------------------
# Step 4: Collect WNS, pick best run
# --------------------------------------------------------------------------
set best_run ""
set best_wns -999.0
set results  {}

foreach run_name $run_names {
    if {[get_property PROGRESS [get_runs $run_name]] != "100%"} {
        puts "WARNING: $run_name incomplete — skip"
        continue
    }
    open_run $run_name
    set rpt "/tmp/ufis_p${phase_id}_${run_name}_timing.rpt"
    report_timing_summary -file $rpt -warn_on_violation

    # Parse WNS
    set wns -999.0
    set fh [open $rpt r]
    while {[gets $fh line] >= 0} {
        if {[regexp {WNS\(ns\)\s+([-\d.]+)} $line -> w]} { set wns $w; break }
    }
    close $fh

    lappend results [list $run_name $wns]
    puts "  $run_name  WNS=$wns"
    if {$wns > $best_wns} { set best_wns $wns; set best_run $run_name }
    close_design
}

# --------------------------------------------------------------------------
# Step 5: Run timing budget analysis on winning run
# --------------------------------------------------------------------------
puts "Step 5: Timing budget analysis on $best_run..."
open_run $best_run
source tools/timing_budget_analysis.tcl

# Generate final reports
report_utilization   -file "/tmp/ufis_p${phase_id}_opt_util.rpt"
report_timing_summary -file "/tmp/ufis_p${phase_id}_opt_timing.rpt" -warn_on_violation

# --------------------------------------------------------------------------
# Step 6: Promote winning bitstream
# --------------------------------------------------------------------------
set bit_src "fpga/projects/ufis_na_awg/ufis_na_awg.runs/${best_run}/ufis_na_top.bit"
set bit_dst "fpga/projects/ufis_na_awg/ufis_na_awg.runs/impl_1/ufis_na_top.bit"
if {[file exists $bit_src]} {
    file copy -force $bit_src $bit_dst
}

# --------------------------------------------------------------------------
# Final summary
# --------------------------------------------------------------------------
puts "\n======================================================================"
puts "UFIS_NA AWG — Optimized Build COMPLETE"
puts "======================================================================"
puts "  Phase : $phase_id"
puts "  Seeds : $n_seeds"
foreach r $results {
    set mark [expr {[lindex $r 0] eq $best_run ? " ← BEST" : ""}]
    puts "  [lindex $r 0]  WNS=[lindex $r 1]$mark"
}
if {$best_wns >= 0} {
    puts "  STATUS: TIMING CLOSED (WNS=$best_wns ns)"
} else {
    puts "  STATUS: TIMING VIOLATION (WNS=$best_wns ns) — see /tmp/ufis_timing_budget.csv"
}
puts "======================================================================"

close_project
