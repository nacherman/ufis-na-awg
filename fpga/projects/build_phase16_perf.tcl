# Phase 16 build — Performance directives with post-route phys opt
# Required because distributed RAM loop buffer adds routing pressure
proc build_and_report {} {
    open_project /home/user/awg_project/fpga/projects/ufis_na_awg/ufis_na_awg.xpr

    # Use Vivado Default strategy (always valid) then override directives
    set_property strategy "Vivado Synthesis Defaults" [get_runs synth_1]
    set_property STEPS.SYNTH_DESIGN.ARGS.DIRECTIVE "Default" [get_runs synth_1]

    set_property strategy "Vivado Implementation Defaults" [get_runs impl_1]
    set_property STEPS.OPT_DESIGN.ARGS.DIRECTIVE "Explore" [get_runs impl_1]
    set_property STEPS.PLACE_DESIGN.ARGS.DIRECTIVE "Explore" [get_runs impl_1]
    set_property STEPS.ROUTE_DESIGN.ARGS.DIRECTIVE "Explore" [get_runs impl_1]
    set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.IS_ENABLED true [get_runs impl_1]
    set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.ARGS.DIRECTIVE "AggressiveExplore" [get_runs impl_1]

    reset_run synth_1
    reset_run impl_1

    launch_runs synth_1 -jobs 4
    wait_on_run synth_1
    launch_runs impl_1 -to_step write_bitstream -jobs 4
    wait_on_run impl_1

    # Write summary
    set f [open "/tmp/ufis_build_summary.txt" w]
    open_run impl_1
    set util [report_utilization -return_string]
    set timing [report_timing_summary -return_string]

    foreach line [split $util "\n"] {
        if {[regexp {Slice LUT|Slice Reg|Block RAM|DSP|BRAM} $line]} {
            puts $f "UTIL: $line"
        }
    }
    foreach line [split $timing "\n"] {
        if {[regexp {^\s+[-0-9]} $line] && [regexp {[0-9]+\.[0-9]+} $line]} {
            puts $f "TIMING: $line"
        }
    }

    close $f
    puts "Build complete. Summary: /tmp/ufis_build_summary.txt"
    puts "Bitstream: [get_property DIRECTORY [get_runs impl_1]]/ufis_na_top.bit"
}

build_and_report
