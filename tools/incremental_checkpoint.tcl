#============================================================================
# Project:  UFIS_NA AWG System
# File:     tools/incremental_checkpoint.tcl
# Author:   Nils_Achermann
# Date:     2026-03-25
# Version:  1.0
#
# Description:
#   Incremental implementation using a saved DCP checkpoint.
#   When only RTL was changed in a small sub-module (e.g. one decoder fix),
#   saves full re-placement by reusing the previous implementation's
#   placed/routed result as a reference.
#
#   Vivado incremental mode automatically:
#     - Keeps unchanged cells at their previous placement
#     - Only re-places changed cells
#     - Re-routes only affected nets
#     - Typically saves 40-70% of implementation time for small changes
#
# Usage:
#   # Save checkpoint after a GOOD implementation:
#   source tools/incremental_checkpoint.tcl
#   save_checkpoint
#
#   # Use checkpoint for next build:
#   source tools/incremental_checkpoint.tcl
#   apply_checkpoint
#
# License:  Proprietary -- All rights reserved
#============================================================================

set CKPT_DIR "fpga/projects/ufis_na_awg/checkpoints"
set CKPT_GOOD "${CKPT_DIR}/impl_golden.dcp"

# --------------------------------------------------------------------------
proc save_checkpoint {} {
    global CKPT_DIR CKPT_GOOD
    file mkdir $CKPT_DIR

    # Save the current open run as the golden checkpoint
    set ts [clock format [clock seconds] -format "%Y%m%d_%H%M%S"]
    set ckpt_ts "${CKPT_DIR}/impl_${ts}.dcp"

    write_checkpoint -force $CKPT_GOOD
    write_checkpoint -force $ckpt_ts
    puts "INFO \[incr_ckpt\] Saved golden checkpoint: $CKPT_GOOD"
    puts "INFO \[incr_ckpt\] Timestamped copy: $ckpt_ts"
}

# --------------------------------------------------------------------------
proc apply_checkpoint {} {
    global CKPT_GOOD
    if {![file exists $CKPT_GOOD]} {
        puts "INFO \[incr_ckpt\] No golden checkpoint found — standard build"
        return
    }
    puts "INFO \[incr_ckpt\] Applying incremental checkpoint: $CKPT_GOOD"
    set_property INCREMENTAL_CHECKPOINT $CKPT_GOOD [get_runs impl_1]
    puts "INFO \[incr_ckpt\] Incremental mode enabled for impl_1"
}

# --------------------------------------------------------------------------
proc list_checkpoints {} {
    global CKPT_DIR
    if {![file exists $CKPT_DIR]} {
        puts "No checkpoint directory found"
        return
    }
    foreach f [glob -nocomplain "${CKPT_DIR}/*.dcp"] {
        set ts [file mtime $f]
        puts "  $f  ([clock format $ts -format {%Y-%m-%d %H:%M}])"
    }
}

# Default action when sourced: report status
if {[file exists $CKPT_GOOD]} {
    puts "INFO \[incr_ckpt\] Golden checkpoint available: $CKPT_GOOD"
} else {
    puts "INFO \[incr_ckpt\] No golden checkpoint (run save_checkpoint after first good build)"
}
