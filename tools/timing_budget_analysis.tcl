#============================================================================
# Project:  UFIS_NA AWG System
# File:     tools/timing_budget_analysis.tcl
# Author:   Nils_Achermann
# Date:     2026-03-25
# Version:  1.0
#
# Description:
#   Automated critical-path budget analyser.
#   After post-route phys_opt, reads all failing timing paths, categorises
#   each as DATA / CONTROL / ROUTING dominated, and emits a per-path fix
#   recommendation without requiring full re-synthesis.
#
# Usage:
#   open_run impl_1
#   source tools/timing_budget_analysis.tcl
#   (results written to /tmp/ufis_timing_budget.csv  and printed to console)
#
# License:  Proprietary -- All rights reserved
#============================================================================

set REPORT_CSV /tmp/ufis_timing_budget.csv
set ROUTING_FRAC_THRESHOLD 0.60   ;# >60% routing delay → routing-dominated
set MAX_PATHS_PER_GROUP    10

# --------------------------------------------------------------------------
# 1. Collect failing paths
# --------------------------------------------------------------------------
set failing_paths [get_timing_paths -max_paths 200 -slack_lesser_than 0 \
                   -sort_by slack]
set nfail [llength $failing_paths]
puts "INFO \[timing_budget\] Found $nfail failing timing paths"

if {$nfail == 0} {
    puts "INFO \[timing_budget\] No timing violations — nothing to analyse."
    return
}

# --------------------------------------------------------------------------
# 2. Open CSV
# --------------------------------------------------------------------------
set fd [open $REPORT_CSV w]
puts $fd "WNS_ns,path_type,src_cell,dst_cell,logic_ns,route_ns,route_frac,fix"

# --------------------------------------------------------------------------
# 3. Analyse each path
# --------------------------------------------------------------------------
set data_dominated   0
set ctrl_dominated   0
set route_dominated  0

foreach path $failing_paths {
    set slack      [get_property SLACK     $path]
    set logic_del  [get_property LOGIC_DELAY  $path]
    set route_del  [get_property ROUTE_DELAY  $path]
    set total_del  [expr {$logic_del + $route_del}]

    if {$total_del <= 0} { continue }
    set route_frac [expr {double($route_del) / double($total_del)}]

    # Source and destination
    set src_pin  [get_property STARTPOINT_PIN  $path]
    set dst_pin  [get_property ENDPOINT_PIN    $path]
    set src_cell [lindex [split $src_pin /] end-1]
    set dst_cell [lindex [split $dst_pin /] end-1]

    # Classify path type from cell names
    set path_type "GENERIC"
    if {[regexp {loop_buffer|loop_rd|loop_wr} $src_cell] ||
        [regexp {loop_buffer|loop_rd|loop_wr} $dst_cell]} {
        set path_type "LOOP_BUF"
    } elseif {[regexp {hold_remaining|hold_durat} $src_cell] ||
              [regexp {hold_remaining|hold_durat} $dst_cell]} {
        set path_type "HOLD_COUNTER"
    } elseif {[regexp {state_reg|state\[} $src_cell] ||
              [regexp {state_reg|state\[} $dst_cell]} {
        set path_type "FSM_STATE"
    } elseif {[regexp {eval_delta|forward_diff|coeff} $src_cell] ||
              [regexp {eval_delta|forward_diff|coeff} $dst_cell]} {
        set path_type "EVALUATOR"
    }

    # Fix recommendation
    set fix "UNKNOWN"
    if {$route_frac >= $ROUTING_FRAC_THRESHOLD} {
        set fix "TIGHTEN_PBLOCK: route-dominated (${route_frac:.2f}); add pblock or LOC constraint near source"
        incr route_dominated
    } elseif {[regexp {BRAM|ram} $src_cell -nocase] || [regexp {BRAM|ram} $dst_cell -nocase]} {
        set fix "PIPELINE_BRAM: add BRAM output register stage or reduce address logic depth"
        incr data_dominated
    } elseif {[regexp {CE|S\[|R\[} $dst_pin]} {
        set fix "PRE_REGISTER_CTRL: pre-register the comparison/mux feeding this CE/reset"
        incr ctrl_dominated
    } else {
        set fix "RESTRUCTURE_LOGIC: reduce LUT depth or insert pipeline register"
        incr data_dominated
    }

    puts $fd "$slack,$path_type,$src_cell,$dst_cell,${logic_del:.3f},${route_del:.3f},${route_frac:.2f},$fix"
}

close $fd

# --------------------------------------------------------------------------
# 4. Summary
# --------------------------------------------------------------------------
puts "INFO \[timing_budget\] Path classification:"
puts "  Route-dominated  (fix: pblock/LOC) : $route_dominated"
puts "  Data-dominated   (fix: pipeline)   : $data_dominated"
puts "  Control-dominated (fix: pre-reg)   : $ctrl_dominated"
puts "INFO \[timing_budget\] CSV written to $REPORT_CSV"

# --------------------------------------------------------------------------
# 5. Highlight worst 5 paths in detail
# --------------------------------------------------------------------------
puts "\nINFO \[timing_budget\] TOP 5 FAILING PATHS:"
set rank 0
foreach path [lrange $failing_paths 0 4] {
    incr rank
    set slack     [get_property SLACK        $path]
    set logic_del [get_property LOGIC_DELAY  $path]
    set route_del [get_property ROUTE_DELAY  $path]
    set src_pin   [get_property STARTPOINT_PIN $path]
    set dst_pin   [get_property ENDPOINT_PIN   $path]
    puts "  #$rank  WNS=${slack} ns  logic=${logic_del} route=${route_del}"
    puts "       src: $src_pin"
    puts "       dst: $dst_pin"
}
