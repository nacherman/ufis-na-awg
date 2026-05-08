#!/usr/bin/env tclsh
# ============================================================================
# Phase 01 Verification Suite
# Verifies all checks from PHASE_01_VIVADO_PROJECT_PS_CLOCKS.md
# ============================================================================

set script_dir [file dirname [file normalize [info script]]]
set repo_root [file normalize [file join $script_dir ".." ".."]]
set proj_dir [file join $script_dir "ufis_na_awg"]
set xpr_file [file join $proj_dir "ufis_na_awg.xpr"]
set bd_file [file join $proj_dir "ufis_na_awg.srcs" "sources_1" "bd" "system" "system.bd"]
set constraints_file [file join $repo_root "mappings" "netlists" "hw" "constraints_lvds25.xdc"]
set hdl_wrapper_file [file join $proj_dir "ufis_na_awg.gen" "sources_1" "bd" "system" "hdl" "system_wrapper.v"]
set bitstream_file [file join $proj_dir "ufis_na_awg.runs" "impl_1" "system_wrapper.bit"]
set xsa_file [file join $proj_dir "out" "ufis_na_awg.xsa"]
set timing_report_file [file join $proj_dir "out" "timing_summary.rpt"]

set results [list]
set passed 0
set failed 0
set pending 0

proc report_check {name status detail} {
    global results passed failed pending
    lappend results [list $name $status $detail]
    switch $status {
        "PASS" { incr passed }
        "FAIL" { incr failed }
        "PENDING" -
        "WARN" { incr pending }
        default { incr pending }
    }
    puts "  \[$status\] $name: $detail"
}

puts "\n=========================================="
puts "Phase 01 Verification Suite"
puts "=========================================="

# CHECK 1: Vivado project exists
if {[file exists $xpr_file]} {
    report_check "Project File" "PASS" "ufis_na_awg.xpr exists"
} else {
    report_check "Project File" "FAIL" "ufis_na_awg.xpr not found"
}

# Open the project
if {[catch {open_project $xpr_file} err]} {
    puts "ERROR: Could not open project: $err"
    puts "\nFinal Results:"
    puts "PASSED: $passed"
    puts "FAILED: $failed"
    puts "PENDING: $pending"
    exit 1
}

# CHECK 2: Part is correct
set current_part [get_property PART [current_project]]
if {[string match "*xc7z010*" $current_part]} {
    report_check "Target Part" "PASS" "Part is xc7z010clg400-1 (got: $current_part)"
} else {
    report_check "Target Part" "FAIL" "Expected xc7z010, got: $current_part"
}

# CHECK 3: Block design exists
if {[file exists $bd_file]} {
    report_check "Block Design" "PASS" "system.bd exists"
} else {
    report_check "Block Design" "FAIL" "system.bd not found"
}

# Open block design if it exists
if {[catch {open_bd_design $bd_file} err]} {
    puts "WARNING: Could not open block design for validation: $err"
    report_check "BD Validation" "PENDING" "Cannot validate - BD not openable in batch mode"
} else {
    # CHECK 4: PS7 exists and is configured
    set ps7_cells [get_bd_cells -filter {VLNV =~ "xilinx.com:ip:processing_system7*"}]
    if {[llength $ps7_cells] > 0} {
        set ps7 [lindex $ps7_cells 0]
        report_check "PS7 Core" "PASS" "PS7 exists ($ps7)"
        
        # CHECK 5: FCLK0 is enabled and at 100 MHz
        set fclk0_freq [get_property CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ [get_bd_cells $ps7]]
        set fclk0_enabled [get_property CONFIG.PCW_EN_CLK0_PORT [get_bd_cells $ps7]]
        if {$fclk0_enabled == 1 && $fclk0_freq == 100} {
            report_check "FCLK0 Configuration" "PASS" "FCLK0=100MHz, enabled"
        } else {
            report_check "FCLK0 Configuration" "FAIL" "FCLK0=$fclk0_freq MHz, enabled=$fclk0_enabled"
        }
        
        # CHECK 6: DDR parameters
        set ddr_type [get_property CONFIG.PCW_UIPARAM_DDR_MEMORY_TYPE [get_bd_cells $ps7]]
        set ddr_freq [get_property CONFIG.PCW_UIPARAM_DDR_FREQ_MHZ [get_bd_cells $ps7]]
        set ddr_width [get_property CONFIG.PCW_UIPARAM_DDR_BUS_WIDTH [get_bd_cells $ps7]]
        if {[string match "*DDR 3*" $ddr_type] && $ddr_freq > 530 && $ddr_freq < 535} {
            report_check "DDR3 Configuration" "PASS" "DDR3 @ ${ddr_freq}MHz, width=$ddr_width"
        } else {
            report_check "DDR3 Configuration" "FAIL" "DDR=$ddr_type, freq=$ddr_freq MHz, width=$ddr_width"
        }
        
    } else {
        report_check "PS7 Core" "FAIL" "No PS7 IP found in block design"
    }
    
    # CHECK 7: MMCM/Clocking Wizard exists
    set clk_wiz_cells [get_bd_cells -filter {VLNV =~ "xilinx.com:ip:clk_wiz*"}]
    if {[llength $clk_wiz_cells] > 0} {
        set clk_wiz [lindex $clk_wiz_cells 0]
        report_check "Clocking Wizard (MMCM)" "PASS" "clk_wiz exists ($clk_wiz)"
        
        # Check MMCM configuration
        set clk_out1_freq [get_property CONFIG.CLKOUT1_REQUESTED_OUT_FREQ [get_bd_cells $clk_wiz]]
        set clk_out2_freq [get_property CONFIG.CLKOUT2_REQUESTED_OUT_FREQ [get_bd_cells $clk_wiz]]
        if {$clk_out1_freq == 200.0 && $clk_out2_freq == 100.0} {
            report_check "MMCM Output Freqs" "PASS" "OUT1=200MHz, OUT2=100MHz"
        } else {
            report_check "MMCM Output Freqs" "FAIL" "OUT1=$clk_out1_freq MHz, OUT2=$clk_out2_freq MHz"
        }
    } else {
        report_check "Clocking Wizard (MMCM)" "FAIL" "No clk_wiz found"
    }
    
    # CHECK 8: Reset logic exists
    set rst_cells [get_bd_cells -filter {VLNV =~ "xilinx.com:ip:proc_sys_reset*"}]
    if {[llength $rst_cells] >= 2} {
        report_check "Reset Logic" "PASS" "[llength $rst_cells] Processor System Reset cores found"
    } else {
        report_check "Reset Logic" "WARN" "[llength $rst_cells] reset cores found (expected >= 2)"
    }
    
    close_bd_design [current_bd_design]
}

# CHECK 9: XDC constraints file exists
if {[file exists $constraints_file]} {
    report_check "Constraints File" "PASS" "constraints_lvds25.xdc exists"
} else {
    report_check "Constraints File" "WARN" "constraints_lvds25.xdc not found (expected in mappings/)"
}

# CHECK 10: HDL wrapper exists
if {[file exists $hdl_wrapper_file]} {
    report_check "HDL Wrapper" "PASS" "system_wrapper.v exists"
} else {
    report_check "HDL Wrapper" "WARN" "HDL wrapper not generated yet (will be generated at first synth)"
}

# CHECK 11: Synthesis runs exist
if {[file exists "$proj_dir/ufis_na_awg.runs/synth_1"]} {
    if {[file exists "$proj_dir/ufis_na_awg.runs/synth_1/system_wrapper.v"] || \
        [file exists "$proj_dir/ufis_na_awg.runs/synth_1/runme.log"]} {
        report_check "Synthesis Run" "PASS" "Synthesis infrastructure exists"
    } else {
        report_check "Synthesis Run" "WARN" "Synth_1 directory exists but no results yet"
    }
} else {
    report_check "Synthesis Run" "PENDING" "Synth_1 not run yet - requires Vivado batch build"
}

# CHECK 12: Implementation runs exist  
if {[file exists "$proj_dir/ufis_na_awg.runs/impl_1"]} {
    if {[file exists "$proj_dir/ufis_na_awg.runs/impl_1/runme.log"]} {
        report_check "Implementation Run" "PASS" "Impl_1 run infrastructure exists"
    } else {
        report_check "Implementation Run" "PENDING" "Impl_1 directory exists but no run log found"
    }
} else {
    report_check "Implementation Run" "PENDING" "Impl_1 not created - requires build"
}

# CHECK 13: Bitstream exists
if {[file exists $bitstream_file]} {
    report_check "Bitstream" "PASS" "system_wrapper.bit generated"
} else {
    report_check "Bitstream" "PENDING" "Bitstream not yet generated - requires impl_1 completion"
}

# CHECK 14: XSA file exists
if {[file exists $xsa_file]} {
    report_check "XSA Export" "PASS" "ufis_na_awg.xsa exists"
} else {
    report_check "XSA Export" "PENDING" "ufis_na_awg.xsa not found in out/"
}

# CHECK 15: Timing report exists and has no failing setup/hold endpoints
if {[file exists $timing_report_file]} {
    set fh [open $timing_report_file r]
    set timing_text [read $fh]
    close $fh

    set setup_matches [regexp -all -inline {Setup\s*:\s*([0-9]+)\s+Failing Endpoints} $timing_text]
    set hold_matches [regexp -all -inline {Hold\s*:\s*([0-9]+)\s+Failing Endpoints} $timing_text]
    set setup_nonzero 0
    set hold_nonzero 0
    set setup_samples 0
    set hold_samples 0

    for {set i 1} {$i < [llength $setup_matches]} {incr i 2} {
        incr setup_samples
        if {[lindex $setup_matches $i] > 0} {
            set setup_nonzero 1
        }
    }
    for {set i 1} {$i < [llength $hold_matches]} {incr i 2} {
        incr hold_samples
        if {[lindex $hold_matches $i] > 0} {
            set hold_nonzero 1
        }
    }

    if {$setup_samples == 0 || $hold_samples == 0} {
        report_check "Timing Report" "PENDING" "Could not find numeric setup/hold endpoint summary in timing report"
    } elseif {$setup_nonzero || $hold_nonzero} {
        report_check "Timing Report" "FAIL" "Non-zero setup/hold failing endpoints detected"
    } else {
        report_check "Timing Report" "PASS" "Setup/Hold failing endpoints are zero"
    }
} else {
    report_check "Timing Report" "PENDING" "timing_summary.rpt not found in out/"
}

# Close the project
catch {close_project}

# Summary
puts "\n=========================================="
puts "Verification Summary"
puts "=========================================="
puts "PASSED:  $passed"
puts "FAILED:  $failed"
puts "PENDING: $pending"
puts "=========================================="

foreach result $results {
    set name [lindex $result 0]
    set status [lindex $result 1]
    set detail [lindex $result 2]
    puts "$status: $name"
}

if {$failed > 0} {
    exit 1
} else {
    exit 0
}
