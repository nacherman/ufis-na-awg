#!/usr/bin/env tclsh
# ============================================================================
# Phase 01 Simulation Testbench Runner
# Runs the tb_phase01_clocks testbench and validates PASS/FAIL transcript
# ============================================================================

set script_dir [file dirname [file normalize [info script]]]
set proj_dir [file join $script_dir "ufis_na_awg"]
set xpr_file [file join $proj_dir "ufis_na_awg.xpr"]
set tb_file [file join $script_dir "tb_phase01_clocks.v"]
set clk_wiz_sim_netlist [file join $proj_dir "ufis_na_awg.gen" "sources_1" "bd" "system" "ip" "system_clk_wiz_0_0" "system_clk_wiz_0_0_sim_netlist.v"]
set simulate_log [file join $proj_dir "ufis_na_awg.sim" "sim_1" "behav" "xsim" "simulate.log"]

puts "\n=========================================="
puts "Phase 01 Clock Simulation Testbench"
puts "=========================================="

if {![file exists $xpr_file]} {
    puts "ERROR: Project file not found: $xpr_file"
    exit 1
}
if {![file exists $tb_file]} {
    puts "ERROR: Testbench file not found: $tb_file"
    exit 1
}
if {![file exists $clk_wiz_sim_netlist]} {
    puts "ERROR: Clock wizard simulation netlist not found: $clk_wiz_sim_netlist"
    puts "Run IP generation for system_clk_wiz_0_0 before simulation."
    exit 1
}

if {[catch {open_project $xpr_file} err]} {
    puts "ERROR: Could not open project: $err"
    exit 1
}

set tb_file [file normalize $tb_file]
set clk_wiz_sim_netlist [file normalize $clk_wiz_sim_netlist]
set sim_1 [get_filesets sim_1]

if {[llength [get_files -of_objects $sim_1 $tb_file]] == 0} {
    add_files -fileset sim_1 -norecurse $tb_file
}
if {[llength [get_files -of_objects $sim_1 $clk_wiz_sim_netlist]] == 0} {
    add_files -fileset sim_1 -norecurse $clk_wiz_sim_netlist
}

set_property top tb_phase01_clocks $sim_1

puts "\nLaunching XSim behavioral simulation..."
if {[catch {launch_simulation} err]} {
    puts "ERROR during simulation launch: $err"
    catch {close_project}
    exit 1
}

# Ensure the testbench runs to completion ($finish).
run all

set sim_ok 1
if {![file exists $simulate_log]} {
    puts "ERROR: Simulation log not found: $simulate_log"
    set sim_ok 0
} else {
    set fh [open $simulate_log r]
    set sim_text [read $fh]
    close $fh

    foreach required_line {
        "PASS: clk_200 is ~200 MHz"
        "PASS: clk_100 is ~100 MHz"
        "PASS: MMCM lock is stable"
    } {
        if {[string first $required_line $sim_text] < 0} {
            puts "ERROR: Missing expected testbench result: $required_line"
            set sim_ok 0
        }
    }

    if {[regexp {FAIL:} $sim_text]} {
        puts "ERROR: Testbench reported one or more FAIL conditions."
        set sim_ok 0
    }
}

catch {close_sim}
catch {close_project}

puts "\n=========================================="
if {$sim_ok} {
    puts "Simulation completed and PASS criteria verified"
    puts "=========================================="
    exit 0
} else {
    puts "Simulation completed with errors"
    puts "=========================================="
    exit 1
}
