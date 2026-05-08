// ============================================================================
// Project:  UFIS_NA AWG System
// File:     waveform_engine_4ch.v
// Author:   Nils_Achermann
// Date:     2026-04-06
// Version:  2.0
//
// Description:
//   4-channel waveform engine wrapper. Phase 19: upgraded from
//   forward_diff_eval (48-bit cubic) to forward_diff_eval_quintic (64-bit
//   dual-mode cubic/quintic). Backward-compatible with all cubic opcodes.
//
//   v1.0 (Phase 06): instantiated 4× forward_diff_eval (48-bit, cubic only).
//   v2.0 (Phase 19): instantiates 4× forward_diff_eval_quintic (64-bit, cubic+quintic).
//     - ch*_delta_{0..5}: widened to 64-bit (16.48 format).
//     - ch*_quintic_mode: new 1-bit mode flag per channel.
//     - ch_symmetric removed (was hardwired 4'b0 in ufis_na_top.v).
//
//   Channel mapping (unchanged):
//     Channel 0 --> DAC A I (dac_a_i_data)
//     Channel 1 --> DAC A Q (dac_a_q_data)
//     Channel 2 --> DAC B I (dac_b_i_data)
//     Channel 3 --> DAC B Q (dac_b_q_data)
//
//   Part of Phase 19 of the UFIS_NA AWG implementation project.
//   Depends on: Phase 01 (200 MHz clock), forward_diff_eval_quintic.v (Phase 19).
//   Outputs feed: Phase 18 cic_interpolator (via ufis_na_top pre_go mux).
//
// License:  Proprietary — All rights reserved
// ============================================================================

`timescale 1ns / 1ps

module waveform_engine_4ch (
    input  wire        clk_200,          // 200 MHz data-plane clock
    input  wire        rst,              // Synchronous active-high reset

    //--- Per-channel control (200 MHz domain) --------------------------------
    input  wire [3:0]  ch_load,          // 1-cycle load pulse per channel
    input  wire [3:0]  ch_enable,        // run/pause per channel

    //--- Per-channel polynomial coefficients (64-bit, 16.48 fixed-point) -----
    // Cubic callers: provide {delta48, 16'h0} — integer part in [63:48].
    // Quintic callers: provide full 64-bit delta in 16.48 format.
    // Channel 0
    input  wire signed [63:0] ch0_delta_0,
    input  wire signed [63:0] ch0_delta_1,
    input  wire signed [63:0] ch0_delta_2,
    input  wire signed [63:0] ch0_delta_3,
    input  wire signed [63:0] ch0_delta_4,
    input  wire signed [63:0] ch0_delta_5,
    input  wire        ch0_quintic_mode,  // 0=cubic compat, 1=quintic
    input  wire [15:0] ch0_duration,
    // Channel 1
    input  wire signed [63:0] ch1_delta_0,
    input  wire signed [63:0] ch1_delta_1,
    input  wire signed [63:0] ch1_delta_2,
    input  wire signed [63:0] ch1_delta_3,
    input  wire signed [63:0] ch1_delta_4,
    input  wire signed [63:0] ch1_delta_5,
    input  wire        ch1_quintic_mode,
    input  wire [15:0] ch1_duration,
    // Channel 2
    input  wire signed [63:0] ch2_delta_0,
    input  wire signed [63:0] ch2_delta_1,
    input  wire signed [63:0] ch2_delta_2,
    input  wire signed [63:0] ch2_delta_3,
    input  wire signed [63:0] ch2_delta_4,
    input  wire signed [63:0] ch2_delta_5,
    input  wire        ch2_quintic_mode,
    input  wire [15:0] ch2_duration,
    // Channel 3
    input  wire signed [63:0] ch3_delta_0,
    input  wire signed [63:0] ch3_delta_1,
    input  wire signed [63:0] ch3_delta_2,
    input  wire signed [63:0] ch3_delta_3,
    input  wire signed [63:0] ch3_delta_4,
    input  wire signed [63:0] ch3_delta_5,
    input  wire        ch3_quintic_mode,
    input  wire [15:0] ch3_duration,

    //--- Per-channel status outputs ------------------------------------------
    output wire [3:0]  ch_segment_done,
    output wire [3:0]  ch_active,
    output wire [3:0]  ch_overflow,

    //--- DAC sample outputs (to dac_lvds_output) -----------------------------
    output wire [15:0] ch0_sample,
    output wire [15:0] ch1_sample,
    output wire [15:0] ch2_sample,
    output wire [15:0] ch3_sample,
    output wire [3:0]  ch_sample_valid,

    //--- Debug outputs (to AXI register block, Phase 04) ---------------------
    // FL-029 (2026-04-28): dbg_chN_output rewired in ufis_na_top.v to source
    // from pre_go_chN (post-mux: sine/raw/prim/eval) instead of chN_sample
    // (eval-only).  Without this, cli.capture() reads only forward_diff_eval
    // output and never sees SINE/CHIRP/RAW/PRIM/KEYFRAME results — they go
    // through the pre_go mux (ufis_na_top.v line ~678).  ch_dbg_inN is the
    // new input port for the post-mux signal; assignment below uses it.
    input  wire [15:0] ch0_dbg_in,
    input  wire [15:0] ch1_dbg_in,
    input  wire [15:0] ch2_dbg_in,
    input  wire [15:0] ch3_dbg_in,
    output wire [15:0] dbg_ch0_output,
    output wire [15:0] dbg_ch0_remaining,
    output wire [15:0] dbg_ch1_output,
    output wire [15:0] dbg_ch1_remaining,
    output wire [15:0] dbg_ch2_output,
    output wire [15:0] dbg_ch2_remaining,
    output wire [15:0] dbg_ch3_output,
    output wire [15:0] dbg_ch3_remaining
);

    //--- Channel 0: DAC A I --------------------------------------------------
    forward_diff_eval_quintic u_eval0 (
        .clk            (clk_200),
        .rst            (rst),
        .load           (ch_load[0]),
        .quintic_mode   (ch0_quintic_mode),
        .delta_0_in     (ch0_delta_0),
        .delta_1_in     (ch0_delta_1),
        .delta_2_in     (ch0_delta_2),
        .delta_3_in     (ch0_delta_3),
        .delta_4_in     (ch0_delta_4),
        .delta_5_in     (ch0_delta_5),
        .duration_in    (ch0_duration),
        .enable         (ch_enable[0]),
        .segment_done   (ch_segment_done[0]),
        .active         (ch_active[0]),
        .overflow_flag  (ch_overflow[0]),
        .sample_out     (ch0_sample),
        .sample_valid   (ch_sample_valid[0]),
        .debug_d0       (),
        .debug_d1       (),
        .debug_d2       (),
        .debug_d3       (),
        .debug_remaining(dbg_ch0_remaining)
    );
    // FL-029: was `ch0_sample` (eval-only); now `ch0_dbg_in` = pre_go_ch0 (post-mux)
    assign dbg_ch0_output = ch0_dbg_in;

    //--- Channel 1: DAC A Q --------------------------------------------------
    forward_diff_eval_quintic u_eval1 (
        .clk            (clk_200),
        .rst            (rst),
        .load           (ch_load[1]),
        .quintic_mode   (ch1_quintic_mode),
        .delta_0_in     (ch1_delta_0),
        .delta_1_in     (ch1_delta_1),
        .delta_2_in     (ch1_delta_2),
        .delta_3_in     (ch1_delta_3),
        .delta_4_in     (ch1_delta_4),
        .delta_5_in     (ch1_delta_5),
        .duration_in    (ch1_duration),
        .enable         (ch_enable[1]),
        .segment_done   (ch_segment_done[1]),
        .active         (ch_active[1]),
        .overflow_flag  (ch_overflow[1]),
        .sample_out     (ch1_sample),
        .sample_valid   (ch_sample_valid[1]),
        .debug_d0       (),
        .debug_d1       (),
        .debug_d2       (),
        .debug_d3       (),
        .debug_remaining(dbg_ch1_remaining)
    );
    // FL-029: was `ch1_sample` (eval-only); now `ch1_dbg_in` = pre_go_ch1 (post-mux)
    assign dbg_ch1_output = ch1_dbg_in;

    //--- Channel 2: DAC B I --------------------------------------------------
    forward_diff_eval_quintic u_eval2 (
        .clk            (clk_200),
        .rst            (rst),
        .load           (ch_load[2]),
        .quintic_mode   (ch2_quintic_mode),
        .delta_0_in     (ch2_delta_0),
        .delta_1_in     (ch2_delta_1),
        .delta_2_in     (ch2_delta_2),
        .delta_3_in     (ch2_delta_3),
        .delta_4_in     (ch2_delta_4),
        .delta_5_in     (ch2_delta_5),
        .duration_in    (ch2_duration),
        .enable         (ch_enable[2]),
        .segment_done   (ch_segment_done[2]),
        .active         (ch_active[2]),
        .overflow_flag  (ch_overflow[2]),
        .sample_out     (ch2_sample),
        .sample_valid   (ch_sample_valid[2]),
        .debug_d0       (),
        .debug_d1       (),
        .debug_d2       (),
        .debug_d3       (),
        .debug_remaining(dbg_ch2_remaining)
    );
    // FL-029: was `ch2_sample` (eval-only); now `ch2_dbg_in` = pre_go_ch2 (post-mux)
    assign dbg_ch2_output = ch2_dbg_in;

    //--- Channel 3: DAC B Q --------------------------------------------------
    forward_diff_eval_quintic u_eval3 (
        .clk            (clk_200),
        .rst            (rst),
        .load           (ch_load[3]),
        .quintic_mode   (ch3_quintic_mode),
        .delta_0_in     (ch3_delta_0),
        .delta_1_in     (ch3_delta_1),
        .delta_2_in     (ch3_delta_2),
        .delta_3_in     (ch3_delta_3),
        .delta_4_in     (ch3_delta_4),
        .delta_5_in     (ch3_delta_5),
        .duration_in    (ch3_duration),
        .enable         (ch_enable[3]),
        .segment_done   (ch_segment_done[3]),
        .active         (ch_active[3]),
        .overflow_flag  (ch_overflow[3]),
        .sample_out     (ch3_sample),
        .sample_valid   (ch_sample_valid[3]),
        .debug_d0       (),
        .debug_d1       (),
        .debug_d2       (),
        .debug_d3       (),
        .debug_remaining(dbg_ch3_remaining)
    );
    // FL-029: was `ch3_sample` (eval-only); now `ch3_dbg_in` = pre_go_ch3 (post-mux)
    assign dbg_ch3_output = ch3_dbg_in;

endmodule
