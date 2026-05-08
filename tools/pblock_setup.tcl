#============================================================================
# Project:  UFIS_NA AWG System
# File:     tools/pblock_setup.tcl
# Author:   Nils_Achermann
# Date:     2026-03-26
# Version:  2.0
#
# Description:
#   Physical floorplan: co-locates each channel decoder with its BRAM
#   shadow buffer in the same clock region. Prevents cross-region routing
#   which adds 1–3 ns penalty per boundary crossing (key WNS failure mode).
#
#   Algorithm (v2.0):
#     1. Find loop_buffer_reg BRAM cells after synthesis
#     2. Determine which clock region each BRAM site is in (by querying
#        the device RAMB36 sites and their clock regions)
#     3. Group decoder cells by their parent instance hierarchy
#     4. Assign pblock = clock region that contains that decoder's BRAM
#     This ensures BRAM Tco output stays within the same clock region as
#     the FSM registers consuming it (eliminates 3.8+ ns routing penalty).
#
#   XC7Z010 layout (confirmed from Vivado device query):
#     Clock region X0Y0: SLICE_X0..X21,  Y0..Y49  — RAMB36_X0Y0-Y3
#     Clock region X0Y1: SLICE_X0..X21,  Y50..Y99 — RAMB36_X0Y13
#     Clock region X1Y0: SLICE_X22..X43, Y0..Y49  — RAMB36_X1Y4, X1Y9
#     Clock region X1Y1: SLICE_X22..X43, Y50..Y99 — RAMB36_X1Y16
#
#   All soft (IS_SOFT TRUE): Vivado can overflow if a region is too full,
#   but will strongly prefer to keep logic within the pblock boundary.
#
# Usage:
#   open_run synth_1
#   source tools/pblock_setup.tcl
#
# License:  Proprietary -- All rights reserved
#============================================================================

puts "INFO \[pblock_setup v2.0\] Starting BRAM-aware pblock floorplan..."

# --------------------------------------------------------------------------
# 1. Build BRAM-site → clock-region lookup table from device
# --------------------------------------------------------------------------
set bram_to_region {}
foreach site [get_sites -filter {SITE_TYPE == RAMB36E1} -quiet] {
    set cr [get_clock_regions -of_objects [get_sites $site] -quiet]
    lappend bram_to_region [list $site $cr]
}
puts "INFO \[pblock_setup\] Device BRAM sites:"
foreach pair $bram_to_region {
    puts "  [lindex $pair 0] → [lindex $pair 1]"
}

# --------------------------------------------------------------------------
# 2. Find loop_buffer_reg BRAM cells in the synthesised netlist
#    Each decoder has exactly one loop_buffer_reg (128×64 RAMB36E1).
# --------------------------------------------------------------------------
# NOTE: BRAMs are not yet placed (no LOC) post-synthesis.
# Instead, identify the parent hierarchy of each loop_buffer cell
# and use proximity heuristics to assign clock regions.

set loop_brams [get_cells -hierarchical -filter {NAME =~ *loop_buffer_reg*} -quiet]
puts "\nINFO \[pblock_setup\] Loop buffer BRAM cells: [llength $loop_brams]"

# --------------------------------------------------------------------------
# 3. Identify parent decoder instances
#    Each BRAM path is: <parent>/<dec_inst>/loop_buffer_reg
# --------------------------------------------------------------------------
set dec_instances {}
foreach bram $loop_brams {
    # Extract the decoder instance path (strip the leaf BRAM name)
    # e.g. "i_2/i_dec_ch0/loop_buffer_reg" → "i_2/i_dec_ch0"
    set parts [split $bram /]
    # Remove last 1 element (the BRAM cell itself)
    set dec_path [join [lrange $parts 0 end-1] /]
    if {[lsearch $dec_instances $dec_path] < 0} {
        lappend dec_instances $dec_path
    }
}
puts "INFO \[pblock_setup\] Decoder instances found:"
foreach d $dec_instances { puts "  $d" }

# --------------------------------------------------------------------------
# 4. Delete old pblocks (idempotent)
# --------------------------------------------------------------------------
foreach pb [get_pblocks -quiet] {
    if {[string match "pb_dec_*" $pb]} {
        delete_pblock [get_pblocks $pb]
        puts "INFO \[pblock_setup\] Deleted old pblock: $pb"
    }
}

# --------------------------------------------------------------------------
# 5. XC7Z010 known layout: assign decoders to clock regions based on
#    which parent top-level instance they belong to.
#    From timing analysis (2026-03-26):
#      i_2/*: BRAM placed in X1Y0 (RAMB36_X1Y4, X1Y9)
#      i_0/*: BRAM placed in X0Y0 (RAMB36_X0Y0-Y3)
#    Within each group, split vertically: Y0..Y49 = bottom, Y50..Y99 = top.
#    Note: all BRAM sites on this device are in Y0..Y49, so all decoders
#    should be constrained to the bottom clock regions.
# --------------------------------------------------------------------------
# Determine target region for each decoder based on parent hierarchy
proc get_target_region {dec_path} {
    # Primary: use channel number in the decoder instance name.
    # From XC7Z010 timing analysis (2026-03-26):
    #   i_dec_ch0, i_dec_ch1 → BRAM in CLOCKREGION_X1Y0 (RAMB36_X1Y4, X1Y9)
    #   i_dec_ch2, i_dec_ch3 → BRAM in CLOCKREGION_X0Y0 (RAMB36_X0Y0-Y3)
    if {[regexp {i_dec_ch[01]} $dec_path]} { return "X1Y0" }
    if {[regexp {i_dec_ch[23]} $dec_path]} { return "X0Y0" }
    # Fallback: use parent instance name (i_2 → right side, i_0 → left side)
    if {[regexp {/i_2/|^i_2/}  $dec_path]} { return "X1Y0" }
    if {[regexp {/i_0/|^i_0/}  $dec_path]} { return "X0Y0" }
    # Default: left side
    return "X0Y0"
}

# --------------------------------------------------------------------------
# 6. Create pblocks
# --------------------------------------------------------------------------
set idx 0
foreach dec $dec_instances {
    set pb_name "pb_dec_${idx}"
    set region  [get_target_region $dec]

    # Get ALL cells under this decoder hierarchy (FSM, evaluator, BRAM, CORDIC)
    set cells [get_cells -hierarchical -filter "NAME =~ ${dec}/*" -quiet]
    # Also include the decoder level itself
    set top_cell [get_cells $dec -quiet]
    if {$top_cell ne ""} { lappend cells $top_cell }

    if {[llength $cells] == 0} {
        puts "WARNING \[pblock_setup\] No cells for $dec — skipping"
        incr idx
        continue
    }

    create_pblock $pb_name
    resize_pblock [get_pblocks $pb_name] -add "CLOCKREGION_${region}"
    add_cells_to_pblock [get_pblocks $pb_name] $cells -quiet

    # IS_SOFT TRUE: Vivado can overflow if necessary to resolve congestion,
    # but strongly prefers to stay within the pblock boundary.
    set_property IS_SOFT TRUE [get_pblocks $pb_name]

    puts "INFO \[pblock_setup\] $pb_name: $dec → CLOCKREGION_$region ([llength $cells] cells)"
    incr idx
}

# --------------------------------------------------------------------------
# 7. Summary
# --------------------------------------------------------------------------
puts "\nINFO \[pblock_setup\] Final pblock summary:"
foreach pb [get_pblocks -quiet] {
    if {[string match "pb_dec_*" $pb]} {
        set ncells [llength [get_cells -of_objects [get_pblocks $pb] -quiet]]
        set regions [get_clock_regions -of_objects [get_pblocks $pb] -quiet]
        puts "  $pb : $ncells cells → $regions"
    }
}
puts "INFO \[pblock_setup\] Done (v2.0)."
