# Quick build script for UFIS_NA AWG phases
# Optimized for speed (not final quality) — reinstating vivasdo defaults for release builds
# Usage: vivado -mode batch -source build_phase.tcl
# Output goes to /tmp/ufis_build_summary.txt (read this, not the full log)

proc build_and_report {} {
    open_project /home/user/awg_project/fpga/projects/ufis_na_awg/ufis_na_awg.xpr
    
    # Speed-optimized strategy (phase builds — swap to default for release)
    set_property strategy "Flow_RuntimeOptimized" [get_runs synth_1]
    set_property STEPS.SYNTH_DESIGN.ARGS.DIRECTIVE "RuntimeOptimized" [get_runs synth_1]
    set_property strategy "Flow_RuntimeOptimized" [get_runs impl_1]
    set_property STEPS.OPT_DESIGN.ARGS.DIRECTIVE "RuntimeOptimized" [get_runs impl_1]
    set_property STEPS.PLACE_DESIGN.ARGS.DIRECTIVE "Quick" [get_runs impl_1]
    set_property STEPS.ROUTE_DESIGN.ARGS.DIRECTIVE "RuntimeOptimized" [get_runs impl_1]
    
    # Reset runs if needed (stale from previous builds)
    reset_run synth_1
    reset_run impl_1

    # Run synth + impl + bitstream
    launch_runs synth_1 -jobs 4
    wait_on_run synth_1
    launch_runs impl_1 -to_step write_bitstream -jobs 4
    wait_on_run impl_1
    
    # Write summary to file
    set f [open "/tmp/ufis_build_summary.txt" w]
    
    # Utilization
    open_run impl_1
    set util [report_utilization -return_string]
    set timing [report_timing_summary -return_string]
    
    # Extract key lines
    foreach line [split $util "\n"] {
        if {[regexp {Slice LUT|Slice Reg|Block RAM|DSP|BRAM} $line]} {
            puts $f "UTIL: $line"
        }
    }
    foreach line [split $timing "\n"] {
        if {[regexp {WNS|Design Timing} $line]} {
            puts $f "TIMING: $line"
        }
    }
    
    close $f
    puts "Build complete. Summary: /tmp/ufis_build_summary.txt"
    puts "Bitstream: [get_property DIRECTORY [get_runs impl_1]]/ufis_na_top.bit"
}

build_and_report
