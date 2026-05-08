#============================================================================
# Project:  UFIS_NA AWG System
# File:     impl_phase02.tcl
# Author:   Nils_Achermann
# Date:     2026-03-17
# Version:  1.0
#
# Description:
#   Phase 02 integration, implementation and bitstream script.
#   Adds dac_lvds_output to the ufis_na_awg Vivado project, exposes clk_200
#   and reset from the block design, creates a top-level wrapper connecting
#   PS clocks to the LVDS output module, then runs full implementation and
#   bitstream generation.
#
#   Steps:
#     1. Open existing ufis_na_awg project
#     2. Add output ports to block design for clk_200 and rst_n
#     3. Regenerate BD wrapper
#     4. Create ufis_na_top.v wrapping system_wrapper + dac_lvds_output
#     5. Add LVDS XDC constraints for DAC pins
#     6. Run synthesis, implementation, write_bitstream
#     7. Verify: no timing violations, 36 ODDR in IOBs, 0 LUTs on data path
#
# License:  Proprietary — All rights reserved
#============================================================================

set proj_dir   [file normalize [file dirname [info script]]]
set rtl_dir    "$proj_dir/reference_hdl/rtl"
set top_file   "$proj_dir/reference_hdl/rtl/ufis_na_top.v"
set xdc_lvds   "/home/user/awg_project/mappings/netlists/constraints/constraints_lvds25.xdc"
set report_dir "$proj_dir/reference_hdl/reports"
set proj_file  "$proj_dir/ufis_na_awg/ufis_na_awg.xpr"

file mkdir $report_dir

puts "=== Phase 02: Opening ufis_na_awg project ==="
open_project $proj_file

# ============================================================================
# Step 1: Add clk_200 and rst_n output ports to the block design
# ============================================================================
puts "=== Phase 02: Adding clk_200 and rst ports to block design ==="
open_bd_design [get_files system.bd]

# Add clk_200 output port if not already present
if {[llength [get_bd_ports -quiet clk_200_out]] == 0} {
    create_bd_port -dir O -type clk clk_200_out
    connect_bd_net [get_bd_pins clk_wiz_0/clk_out1] [get_bd_ports clk_200_out]
    puts "  Added clk_200_out port"
} else {
    puts "  clk_200_out port already exists"
}

# Add rst_200_n output port (active-low reset for 200 MHz domain)
if {[llength [get_bd_ports -quiet rst_200_n]] == 0} {
    create_bd_port -dir O -type rst rst_200_n
    connect_bd_net [get_bd_pins rst_200/peripheral_aresetn] [get_bd_ports rst_200_n]
    puts "  Added rst_200_n port"
} else {
    puts "  rst_200_n port already exists"
}

# Validate and save
validate_bd_design
save_bd_design
puts "  Block design saved"

# ============================================================================
# Step 2: Regenerate system_wrapper to include new ports
# ============================================================================
puts "=== Phase 02: Regenerating BD wrapper ==="
set wrapper_file [make_wrapper -files [get_files system.bd] -top -force]
add_files -norecurse $wrapper_file
set_property top system_wrapper [get_filesets sources_1]
puts "  Wrapper regenerated: $wrapper_file"

# ============================================================================
# Step 3: Create top-level ufis_na_top.v
# Connects system_wrapper clk_200 + rst_n to dac_lvds_output
# Sets dac_lvds_output LVDS pins as top-level outputs
# Ties data inputs to zero (Phase 02 goal: prove LVDS interface is functional)
# Full data path connected in later phases
# ============================================================================
puts "=== Phase 02: Creating ufis_na_top.v top-level wrapper ==="

set top_code {//============================================================================
// Project:  UFIS_NA AWG System
// File:     ufis_na_top.v
// Author:   Nils_Achermann
// Date:     2026-03-17
// Version:  1.0
//
// Description:
//   Top-level wrapper for Phase 02. Instantiates the Zynq PS block design
//   (system_wrapper) and connects its 200 MHz clock and reset to the
//   dac_lvds_output LVDS driver module.
//   DAC data inputs tied to 0x0000 for Phase 02 (proves LVDS interface
//   functional; data path wired in Phase 05+).
//
//   Port names match constraints_lvds25.xdc pin assignments exactly.
//
// License:  Proprietary — All rights reserved
//============================================================================

`timescale 1ns / 1ps

module ufis_na_top (
    // -----------------------------------------------------------------------
    // PS DDR and FIXED_IO  (must be top-level ports for PS7 MIO)
    // -----------------------------------------------------------------------
    inout  wire [14:0] DDR_addr,
    inout  wire [2:0]  DDR_ba,
    inout  wire        DDR_cas_n,
    inout  wire        DDR_ck_n,
    inout  wire        DDR_ck_p,
    inout  wire        DDR_cke,
    inout  wire        DDR_cs_n,
    inout  wire [3:0]  DDR_dm,
    inout  wire [31:0] DDR_dq,
    inout  wire [3:0]  DDR_dqs_n,
    inout  wire [3:0]  DDR_dqs_p,
    inout  wire        DDR_odt,
    inout  wire        DDR_ras_n,
    inout  wire        DDR_reset_n,
    inout  wire        DDR_we_n,
    inout  wire        FIXED_IO_ddr_vrn,
    inout  wire        FIXED_IO_ddr_vrp,
    inout  wire [53:0] FIXED_IO_mio,
    inout  wire        FIXED_IO_ps_clk,
    inout  wire        FIXED_IO_ps_porb,
    inout  wire        FIXED_IO_ps_srstb,

    // -----------------------------------------------------------------------
    // DAC 1 LVDS outputs — Bank 34 (XDC: dac1_*)
    // -----------------------------------------------------------------------
    output wire        dac1_dataclk_p,
    output wire        dac1_dataclk_n,
    output wire [15:0] dac1_d_p,
    output wire [15:0] dac1_d_n,
    output wire        dac1_seliq_p,
    output wire        dac1_seliq_n,

    // -----------------------------------------------------------------------
    // DAC 2 LVDS outputs — Bank 35 (XDC: dac2_*)
    // -----------------------------------------------------------------------
    output wire        dac2_dataclk_p,
    output wire        dac2_dataclk_n,
    output wire [15:0] dac2_d_p,
    output wire [15:0] dac2_d_n,
    output wire        dac2_seliq_p,
    output wire        dac2_seliq_n
);

    // =========================================================================
    // Internal wires from block design
    // =========================================================================
    wire        clk_200;    // 200 MHz from clk_wiz_0/clk_out1
    wire        rst_200_n;  // Active-low reset for 200 MHz domain

    // =========================================================================
    // Block design wrapper instantiation (system_wrapper)
    // PS7 + MMCM + proc_sys_reset
    // =========================================================================
    system_wrapper i_system (
        .DDR_addr           (DDR_addr),
        .DDR_ba             (DDR_ba),
        .DDR_cas_n          (DDR_cas_n),
        .DDR_ck_n           (DDR_ck_n),
        .DDR_ck_p           (DDR_ck_p),
        .DDR_cke            (DDR_cke),
        .DDR_cs_n           (DDR_cs_n),
        .DDR_dm             (DDR_dm),
        .DDR_dq             (DDR_dq),
        .DDR_dqs_n          (DDR_dqs_n),
        .DDR_dqs_p          (DDR_dqs_p),
        .DDR_odt            (DDR_odt),
        .DDR_ras_n          (DDR_ras_n),
        .DDR_reset_n        (DDR_reset_n),
        .DDR_we_n           (DDR_we_n),
        .FIXED_IO_ddr_vrn   (FIXED_IO_ddr_vrn),
        .FIXED_IO_ddr_vrp   (FIXED_IO_ddr_vrp),
        .FIXED_IO_mio       (FIXED_IO_mio),
        .FIXED_IO_ps_clk    (FIXED_IO_ps_clk),
        .FIXED_IO_ps_porb   (FIXED_IO_ps_porb),
        .FIXED_IO_ps_srstb  (FIXED_IO_ps_srstb),
        .clk_200_out        (clk_200),
        .rst_200_n          (rst_200_n)
    );

    // =========================================================================
    // DAC LVDS output driver — Phase 02
    // Data inputs tied to 0 for Phase 02 bring-up.
    // Full data path wired in Phase 05 (Forward Difference Evaluator).
    // =========================================================================
    dac_lvds_output i_dac_lvds (
        .clk_200        (clk_200),
        .rst            (~rst_200_n),       // Convert active-low → active-high

        // Data inputs: tied to zero for Phase 02 bring-up
        .dac_a_i_data   (16'h0000),
        .dac_a_q_data   (16'h0000),
        .dac_b_i_data   (16'h0000),
        .dac_b_q_data   (16'h0000),

        // LVDS outputs — connected to top-level ports → XDC pins
        .dac1_dataclk_p (dac1_dataclk_p),
        .dac1_dataclk_n (dac1_dataclk_n),
        .dac1_d_p       (dac1_d_p),
        .dac1_d_n       (dac1_d_n),
        .dac1_seliq_p   (dac1_seliq_p),
        .dac1_seliq_n   (dac1_seliq_n),

        .dac2_dataclk_p (dac2_dataclk_p),
        .dac2_dataclk_n (dac2_dataclk_n),
        .dac2_d_p       (dac2_d_p),
        .dac2_d_n       (dac2_d_n),
        .dac2_seliq_p   (dac2_seliq_p),
        .dac2_seliq_n   (dac2_seliq_n),

        // Debug — unconnected at top level for Phase 02
        .debug_last_i_a (),
        .debug_last_q_a ()
    );

endmodule
}

set fp [open $top_file w]
puts $fp $top_code
close $fp
puts "  Created: $top_file"

# ============================================================================
# Step 4: Add top file to project, set as top
# ============================================================================
add_files -norecurse $top_file
set_property top ufis_na_top [get_filesets sources_1]

# Add LVDS XDC constraints
if {[llength [get_files -quiet $xdc_lvds]] == 0} {
    add_files -fileset constrs_1 -norecurse $xdc_lvds
    puts "  Added LVDS XDC: $xdc_lvds"
} else {
    puts "  LVDS XDC already in project"
}

# ============================================================================
# Step 5: Reset and run synthesis + implementation + bitstream
# ============================================================================
puts "=== Phase 02: Running synthesis ==="
reset_run synth_1
launch_runs synth_1 -jobs 4
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] != "100%"} {
    error "Synthesis FAILED — check synth_1/runme.log"
}
puts "=== Synthesis COMPLETE ==="

puts "=== Phase 02: Running implementation ==="
reset_run impl_1
launch_runs impl_1 -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] != "100%"} {
    error "Implementation FAILED — check impl_1/runme.log"
}
puts "=== Implementation COMPLETE ==="

# ============================================================================
# Step 6: Write bitstream
# ============================================================================
puts "=== Phase 02: Writing bitstream ==="
open_run impl_1 -name impl_1
write_bitstream -force "$proj_dir/ufis_na_awg/ufis_na_awg.runs/impl_1/ufis_na_top.bit"
puts "=== Bitstream written ==="

# ============================================================================
# Step 7: Post-implementation checks
# ============================================================================
report_utilization  -file "$report_dir/phase02_impl_utilization.rpt"
report_timing_summary -file "$report_dir/phase02_impl_timing.rpt" \
    -delay_type min_max -max_paths 20 -warn_on_violation

# Check for timing violations
set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
puts "=== Worst Negative Slack (WNS): $wns ns ==="
if {$wns < 0} {
    puts "WARNING: Timing violation detected! WNS = $wns ns"
} else {
    puts "PASS: No timing violations. WNS = $wns ns"
}

# Verify ODDR IOB packing
set oddr_cells [get_cells -hierarchical -filter {REF_NAME == ODDR}]
puts "=== ODDR instances: [llength $oddr_cells] (expected 36) ==="
if {[llength $oddr_cells] == 36} {
    puts "PASS: 36 ODDR instances found"
} else {
    puts "WARNING: Expected 36 ODDR, found [llength $oddr_cells]"
}

# Verify zero LUTs on data path
set lut_cells [get_cells -hierarchical -filter {REF_NAME =~ LUT* && NAME =~ *i_dac_lvds*}]
puts "=== LUT cells in dac_lvds_output: [llength $lut_cells] (expected 0) ==="
if {[llength $lut_cells] == 0} {
    puts "PASS: Zero LUT usage in DAC LVDS data path"
} else {
    puts "WARNING: [llength $lut_cells] LUTs found in DAC LVDS data path"
}

close_project
puts ""
puts "=== Phase 02 Integration COMPLETE ==="
puts "=== Bitstream: $proj_dir/ufis_na_awg/ufis_na_awg.runs/impl_1/ufis_na_top.bit ==="
