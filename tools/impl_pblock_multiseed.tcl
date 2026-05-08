#============================================================================
# Project:  UFIS_NA AWG System
# File:     tools/impl_pblock_multiseed.tcl
# Author:   Nils_Achermann
# Date:     2026-03-25
# Version:  1.0
#
# Description:
#   Implementation-only optimized build.  Assumes synthesis is already done.
#   Steps:
#     1. Open project, verify synth_1 is at 100%
#     2. Open synthesised netlist
#     3. Apply pblock floorplan constraints (BRAM + FSM co-location)
#     4. Create 4 impl runs with different placement seeds
#     5. Launch all 4 runs in parallel with AggressiveExplore strategy
#     6. Collect WNS from each run, promote best
#
# Usage:
#   cd /home/user/awg_project
#   /home/user/2025.2/Vivado/bin/vivado -mode batch \
#     -source tools/impl_pblock_multiseed.tcl \
#     -tclargs 16
#   argv[0] = phase number (for report naming)
#
# License:  Proprietary -- All rights reserved
#============================================================================

set phase_id [expr {[llength $argv] > 0 ? [lindex $argv 0] : "XX"}]
set xpr_path "fpga/projects/ufis_na_awg/ufis_na_awg.xpr"
set n_seeds  4
# Different place_design directives give distinct placement solutions (no seed API needed)
set place_directives {Explore ExtraTimingOpt AltSpreadLogic_high AltSpreadLogic_low}

puts "======================================================================"
puts " UFIS_NA Impl-Only Optimized Build — Phase $phase_id"
puts " Seeds: $n_seeds  |  Pblock + AggressiveExplore"
puts "======================================================================"

open_project $xpr_path

# --------------------------------------------------------------------------
# Step 1: Verify synthesis is complete
# --------------------------------------------------------------------------
puts "\n--- Step 1: Check synthesis ---"
set synth_prog [get_property PROGRESS [get_runs synth_1]]
if {$synth_prog ne "100%"} {
    puts "INFO: synth_1 not complete ($synth_prog) — running synthesis first"
    set_property -name {STEPS.SYNTH_DESIGN.ARGS.MORE OPTIONS} \
        -value {-global_retiming on} -objects [get_runs synth_1]
    launch_runs synth_1 -jobs 8
    wait_on_run synth_1
    if {[get_property PROGRESS [get_runs synth_1]] != "100%"} {
        error "Synthesis failed — aborting"
    }
} else {
    puts "INFO: synth_1 already at 100% — skipping synthesis"
}

# --------------------------------------------------------------------------
# Step 2: Apply pblock constraints on synthesised netlist
# --------------------------------------------------------------------------
puts "\n--- Step 2: Apply pblock floorplan ---"
open_run synth_1 -name synth_netlist
source tools/pblock_setup.tcl
close_design
puts "Step 2 DONE: Pblocks applied"

# --------------------------------------------------------------------------
# Step 3: Create 4 impl runs with different seeds
# --------------------------------------------------------------------------
puts "\n--- Step 3: Creating $n_seeds impl runs ---"
set run_names {}
for {set s 0} {$s < $n_seeds} {incr s} {
    set rname "impl_opt${s}"

    # Remove existing run cleanly
    if {[llength [get_runs $rname -quiet]] > 0} {
        reset_run $rname
    } else {
        create_run $rname -parent_run synth_1 -flow {Vivado Implementation 2024}
    }

    set place_dir [lindex $place_directives $s]
    set_property strategy   "Performance_ExplorePostRoutePhysOpt" [get_runs $rname]
    set_property STEPS.OPT_DESIGN.ARGS.DIRECTIVE      Explore            [get_runs $rname]
    set_property STEPS.PLACE_DESIGN.ARGS.DIRECTIVE    $place_dir         [get_runs $rname]
    set_property STEPS.PHYS_OPT_DESIGN.ARGS.DIRECTIVE AggressiveExplore  [get_runs $rname]
    set_property STEPS.ROUTE_DESIGN.ARGS.DIRECTIVE    AggressiveExplore  [get_runs $rname]
    set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.IS_ENABLED      true  [get_runs $rname]
    set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.ARGS.DIRECTIVE  \
        AggressiveExplore [get_runs $rname]

    lappend run_names $rname
    puts "  Configured $rname  place_directive=$place_dir"
}

# --------------------------------------------------------------------------
# Step 4: Launch all seeds in parallel
# --------------------------------------------------------------------------
puts "\n--- Step 4: Launching $n_seeds parallel impl runs ---"
foreach rn $run_names {
    launch_runs $rn -to_step write_bitstream -jobs 8
}
foreach rn $run_names {
    wait_on_run $rn
    puts "  $rn: [get_property PROGRESS [get_runs $rn]]"
}
puts "Step 4 DONE: All impl runs finished"

# --------------------------------------------------------------------------
# Step 5: Collect WNS, select best run
# --------------------------------------------------------------------------
puts "\n--- Step 5: WNS comparison ---"
set best_run  ""
set best_wns  -9999.0
set results   {}

foreach rn $run_names {
    if {[get_property PROGRESS [get_runs $rn]] != "100%"} {
        puts "  WARNING: $rn incomplete — skipping"
        continue
    }
    open_run $rn
    set rpt_file "/tmp/ufis_p${phase_id}_${rn}_timing.rpt"
    report_timing_summary -file $rpt_file -warn_on_violation
    close_design

    set wns -9999.0
    if {[file exists $rpt_file]} {
        set fh [open $rpt_file r]
        while {[gets $fh line] >= 0} {
            if {[regexp {^\s+WNS\(ns\)\s+([-\d.]+)} $line -> w]} {
                set wns [expr {double($w)}]; break
            }
        }
        close $fh
    }
    lappend results [list $rn $wns]
    puts "  $rn  WNS=$wns ns"
    if {$wns > $best_wns} { set best_wns $wns; set best_run $rn }
}

# --------------------------------------------------------------------------
# Step 6: Promote winning bitstream + reports
# --------------------------------------------------------------------------
puts "\n--- Step 6: Promoting best run ($best_run, WNS=$best_wns) ---"
set bit_src "fpga/projects/ufis_na_awg/ufis_na_awg.runs/${best_run}/ufis_na_top.bit"
set bit_dst "fpga/projects/ufis_na_awg/ufis_na_awg.runs/impl_1/ufis_na_top.bit"
if {[file exists $bit_src]} {
    file copy -force $bit_src $bit_dst
    puts "  Bitstream: $bit_src -> $bit_dst"
} else {
    puts "  WARNING: bitstream $bit_src not found"
}

file copy -force "/tmp/ufis_p${phase_id}_${best_run}_timing.rpt" \
                 "/tmp/ufis_phase${phase_id}_v210_timing.rpt"

# Full reports from winner
open_run $best_run
report_utilization    -file "/tmp/ufis_phase${phase_id}_v210_util.rpt"
report_timing_summary -file "/tmp/ufis_phase${phase_id}_v210_timing.rpt" -warn_on_violation

# Run timing budget analysis if violations remain
if {$best_wns < 0} {
    puts "\n--- Timing budget analysis (violations remain) ---"
    source tools/timing_budget_analysis.tcl
}
close_design

# --------------------------------------------------------------------------
# Final summary
# --------------------------------------------------------------------------
puts "\n======================================================================"
puts " UFIS_NA Phase $phase_id — Impl Build Summary"
puts "======================================================================"
foreach r $results {
    set mark [expr {[lindex $r 0] eq $best_run ? " <- WINNER" : ""}]
    puts "  [format %-20s [lindex $r 0]]  WNS=[lindex $r 1] ns$mark"
}
if {$best_wns >= 0} {
    puts "\n  STATUS: TIMING CLOSED  WNS=$best_wns ns"
} else {
    puts "\n  STATUS: TIMING VIOLATION  WNS=$best_wns ns"
    puts "  -> See /tmp/ufis_timing_budget.csv for fix analysis"
}
puts "======================================================================"

# Save results CSV
set csv [open "/tmp/ufis_p${phase_id}_seed_results.csv" w]
puts $csv "run,wns_ns,winner"
foreach r $results {
    puts $csv "[lindex $r 0],[lindex $r 1],[expr {[lindex $r 0] eq $best_run ? 1 : 0}]"
}
close $csv

close_project
puts "INFO: Done."
