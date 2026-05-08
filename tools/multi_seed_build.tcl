#============================================================================
# Project:  UFIS_NA AWG System
# File:     tools/multi_seed_build.tcl
# Author:   Nils_Achermann
# Date:     2026-03-25
# Version:  1.0
#
# Description:
#   Multi-seed placement exploration.  Runs N parallel implementation runs
#   with different place_design seeds, collects WNS from each, and promotes
#   the run with the best (most positive) WNS as the golden impl.
#
#   The winning run's bitstream is copied to:
#       fpga/projects/ufis_na_awg/ufis_na_awg.runs/impl_best/ufis_na_top.bit
#
# Usage:
#   vivado -mode batch -source tools/multi_seed_build.tcl \
#          -tclargs <xpr_path> <n_seeds> <phase_id>
#   e.g.:
#   vivado -mode batch -source tools/multi_seed_build.tcl \
#          -tclargs fpga/projects/ufis_na_awg/ufis_na_awg.xpr 4 16
#
# Arguments (via argv):
#   argv[0] = path to .xpr project file
#   argv[1] = number of parallel seeds   (default: 4)
#   argv[2] = phase ID string            (default: "XX")
#
# License:  Proprietary -- All rights reserved
#============================================================================

# --------------------------------------------------------------------------
# 0. Parse arguments
# --------------------------------------------------------------------------
set xpr_path  [lindex $argv 0]
set n_seeds   [expr {[llength $argv] > 1 ? [lindex $argv 1] : 4}]
set phase_id  [expr {[llength $argv] > 2 ? [lindex $argv 2] : "XX"}]

if {$xpr_path eq ""} {
    set xpr_path "fpga/projects/ufis_na_awg/ufis_na_awg.xpr"
}

puts "INFO \[multi_seed\] xpr=$xpr_path  seeds=$n_seeds  phase=$phase_id"

# --------------------------------------------------------------------------
# 1. Open project and run synthesis first (shared for all seeds)
# --------------------------------------------------------------------------
open_project $xpr_path

reset_run synth_1
launch_runs synth_1 -jobs 8
wait_on_run synth_1

if {[get_property PROGRESS [get_runs synth_1]] != "100%"} {
    puts "ERROR \[multi_seed\] Synthesis failed — aborting"
    exit 1
}
puts "INFO \[multi_seed\] Synthesis complete."

# --------------------------------------------------------------------------
# 2. Create N implementation runs with different seeds
# --------------------------------------------------------------------------
set run_names {}
for {set s 0} {$s < $n_seeds} {incr s} {
    set run_name "impl_seed${s}"

    # Clone the base impl_1 settings
    if {[llength [get_runs $run_name -quiet]] == 0} {
        create_run $run_name -parent_run synth_1 -flow {Vivado Implementation 2024}
    }

    # Copy strategy settings from impl_1
    set_property strategy    "Performance_ExplorePostRoutePhysOpt" [get_runs $run_name]
    set_property STEPS.OPT_DESIGN.ARGS.DIRECTIVE     Explore            [get_runs $run_name]
    set_property STEPS.PLACE_DESIGN.ARGS.DIRECTIVE   Explore            [get_runs $run_name]
    set_property STEPS.PHYS_OPT_DESIGN.ARGS.DIRECTIVE AggressiveExplore [get_runs $run_name]
    set_property STEPS.ROUTE_DESIGN.ARGS.DIRECTIVE   AggressiveExplore  [get_runs $run_name]
    set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.IS_ENABLED true       [get_runs $run_name]
    set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.ARGS.DIRECTIVE AggressiveExplore [get_runs $run_name]

    # Unique seed for each run — biases placement to different initial positions
    set seed_val [expr {42 + $s * 17}]
    set_property STEPS.PLACE_DESIGN.ARGS.MORE_OPTIONS "-seed $seed_val" [get_runs $run_name]

    lappend run_names $run_name
    puts "INFO \[multi_seed\] Configured $run_name  seed=$seed_val"
}

# --------------------------------------------------------------------------
# 3. Launch all runs in parallel
# --------------------------------------------------------------------------
puts "INFO \[multi_seed\] Launching $n_seeds parallel impl runs..."
foreach run_name $run_names {
    reset_run $run_name
    launch_runs $run_name -to_step write_bitstream -jobs 8
}

# Wait for all
foreach run_name $run_names {
    wait_on_run $run_name
    puts "INFO \[multi_seed\] $run_name finished: [get_property PROGRESS [get_runs $run_name]]"
}

# --------------------------------------------------------------------------
# 4. Collect WNS from each run's timing report
# --------------------------------------------------------------------------
set best_run  ""
set best_wns  -999.0
set results   {}

foreach run_name $run_names {
    if {[get_property PROGRESS [get_runs $run_name]] != "100%"} {
        puts "WARNING \[multi_seed\] $run_name did not complete — skipping"
        continue
    }

    # Generate timing summary for this run
    open_run $run_name
    set rpt_path "/tmp/ufis_phase${phase_id}_${run_name}_timing.rpt"
    report_timing_summary -file $rpt_path -warn_on_violation
    close_design

    # Parse WNS
    set wns -999.0
    if {[file exists $rpt_path]} {
        set fh [open $rpt_path r]
        while {[gets $fh line] >= 0} {
            if {[regexp {WNS\(ns\)\s+([-\d.]+)} $line -> wns_val]} {
                set wns $wns_val
                break
            }
        }
        close $fh
    }

    lappend results [list $run_name $wns]
    puts "INFO \[multi_seed\] $run_name WNS = $wns ns"

    if {$wns > $best_wns} {
        set best_wns  $wns
        set best_run  $run_name
    }
}

# --------------------------------------------------------------------------
# 5. Promote best run
# --------------------------------------------------------------------------
puts "\nINFO \[multi_seed\] === RESULTS ==="
foreach r $results {
    set mark ""
    if {[lindex $r 0] eq $best_run} { set mark " ← BEST" }
    puts "  [lindex $r 0]  WNS=[lindex $r 1] ns$mark"
}

if {$best_run eq ""} {
    puts "ERROR \[multi_seed\] No successful runs found"
    exit 1
}

puts "\nINFO \[multi_seed\] Best run: $best_run  WNS=$best_wns ns"

if {$best_wns < 0} {
    puts "WARNING \[multi_seed\] Best WNS = $best_wns ns — TIMING NOT CLOSED"
    puts "WARNING \[multi_seed\] See timing_budget_analysis.tcl for fix recommendations"
} else {
    puts "INFO \[multi_seed\] Timing CLOSED: WNS = $best_wns ns >= 0"
}

# Copy winning bitstream to canonical location
set bit_src  "fpga/projects/ufis_na_awg/ufis_na_awg.runs/${best_run}/ufis_na_top.bit"
set bit_dst  "fpga/projects/ufis_na_awg/ufis_na_awg.runs/impl_1/ufis_na_top.bit"
if {[file exists $bit_src]} {
    file copy -force $bit_src $bit_dst
    puts "INFO \[multi_seed\] Winning bitstream copied to impl_1/"
}

# Copy winning timing report
set rpt_src "/tmp/ufis_phase${phase_id}_${best_run}_timing.rpt"
set rpt_dst "/tmp/ufis_phase${phase_id}_best_timing.rpt"
if {[file exists $rpt_src]} {
    file copy -force $rpt_src $rpt_dst
}

# Write summary CSV
set csv_path "/tmp/ufis_phase${phase_id}_multiseed_results.csv"
set fh [open $csv_path w]
puts $fh "run,wns_ns,best"
foreach r $results {
    set is_best [expr {[lindex $r 0] eq $best_run ? "YES" : "NO"}]
    puts $fh "[lindex $r 0],[lindex $r 1],$is_best"
}
close $fh
puts "INFO \[multi_seed\] Results CSV: $csv_path"

close_project
puts "INFO \[multi_seed\] Done."
