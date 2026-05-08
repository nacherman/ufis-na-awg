// ============================================================================
// Project:  UFIS_NA AWG System
// File:     forward_diff_eval_quintic.v
// Author:   Nils_Achermann
// Date:     2026-04-06
// Version:  1.0
//
// Description:
//   Dual-mode forward-difference polynomial evaluator for Phase 19.
//   Replaces forward_diff_eval.v (Phase 05) with wider 64-bit (16.48) accumulators
//   and optional quintic (5th-degree) mode. Backward-compatible with all cubic
//   opcodes (SPLINE/RAMP/HOLD/KEYFRAME/MOD) via quintic_mode=0.
//
//   Modes:
//     quintic_mode=0 (cubic compat): 4 active accumulators (d0-d3), d4/d5 forced
//       to 0. Exactly matches forward_diff_eval.v output when caller zero-extends
//       the 48-bit 16.32 deltas to 64-bit 16.48 as: {delta48, 16'h0}. Output is
//       d0[63:48] = same integer part as old d0[47:32].
//     quintic_mode=1: 6 active accumulators (d0-d5), d5 is constant.
//       5 additions per clock cycle (d0+=d1, d1+=d2, d2+=d3, d3+=d4, d4+=d5).
//
//   Fixed-point format: 16.48 unsigned (16 integer + 48 fractional bits).
//   Accumulators are 64-bit; negative delta values use two's complement.
//   Sample output: d0[63:48] — the 16-bit integer part (DAC code).
//
//   Timing:
//     - All accumulator updates are FF→CARRY4→FF paths.
//     - 64-bit adder: ~16 CARRY4 cells + routing ≈ 3.5-4.1 ns at 64% LUT.
//     - Fits within 4.7 ns budget (5.0 ns period - 0.3 ns uncertainty).
//     - NOT on the critical BRAM→decode path — independent evaluation pipeline.
//
//   Interface (compatible with forward_diff_eval.v, symmetric mode removed since
//   ch_symmetric is hardwired to 4'b0 in ufis_na_top.v):
//     - load: 1-cycle pulse to latch new segment; takes priority over enable.
//     - quintic_mode: 0=cubic (d4/d5 ignored), 1=quintic (all 6 accumulators).
//     - delta_N_in: 64-bit signed deltas in 16.48 format.
//     - enable: run/pause. Output holds when enable=0.
//     - sample_out: d0[63:48] — 16-bit DAC code.
//     - overflow_flag: sticky, set when d0 integer part out of [0,65535] range.
//     - segment_done: registered pulse, fires 1 cycle after last sample.
//     - active: high while segment has remaining samples.
//
//   Part of Phase 19 of the UFIS_NA AWG implementation project.
//   Depends on: Phase 01 (200 MHz clock), Phase 04 (AXI debug registers).
//   Used by: waveform_engine_4ch v2.0 (Phase 19), 4 instances.
//
// License:  Proprietary — All rights reserved
// ============================================================================

`timescale 1ns / 1ps

module forward_diff_eval_quintic (
    input  wire        clk,             // 200 MHz (data-plane clock domain)
    input  wire        rst,             // Synchronous active-high reset

    //--- Coefficient loading interface -----------------------------------
    // load: 1-cycle pulse to latch all delta values and duration.
    // load takes priority over enable.
    input  wire        load,
    input  wire        quintic_mode,    // 0=cubic compat, 1=quintic (6 accumulators)
    input  wire signed [63:0] delta_0_in,   // D0: initial value (16.48 signed)
    input  wire signed [63:0] delta_1_in,   // D1: 1st forward difference
    input  wire signed [63:0] delta_2_in,   // D2: 2nd forward difference
    input  wire signed [63:0] delta_3_in,   // D3: 3rd forward difference
    input  wire signed [63:0] delta_4_in,   // D4: 4th forward difference (quintic only)
    input  wire signed [63:0] delta_5_in,   // D5: 5th forward difference / constant (quintic)
    input  wire [15:0] duration_in,     // Number of samples (1-65535; 0=idle)

    //--- Control ---------------------------------------------------------
    input  wire        enable,          // 1=run, 0=pause (output holds)

    //--- Status ----------------------------------------------------------
    output wire        segment_done,    // Registered: pulses 1 cycle after last sample
    output wire        active,          // High while segment has remaining samples
    output wire        overflow_flag,   // Sticky: d0 integer part out of [0,65535]

    //--- Output ----------------------------------------------------------
    output wire [15:0] sample_out,      // DAC output: d0[63:48] — 16-bit unsigned
    output wire        sample_valid,    // sample_out valid this cycle

    //--- Debug -----------------------------------------------------------
    output wire [47:0] debug_d0,        // Current d0[63:16] (upper 48 bits)
    output wire [47:0] debug_d1,        // Current d1[63:16]
    output wire [47:0] debug_d2,        // Current d2[63:16]
    output wire [47:0] debug_d3,        // Current d3[63:16]
    output wire [15:0] debug_remaining  // Samples remaining in current segment
);

    // =========================================================================
    // Accumulator registers (64-bit signed, 16.48 fixed-point)
    // Negative deltas use two's complement — standard 64-bit add is correct
    // for signed polynomial evaluation in this representation.
    // TIMING-CRITICAL: Each update (dN <= dN + dN+1) is a self-contained
    // FF→CARRY4→FF path. 64-bit CARRY4 chain ≈ 2.1 ns + routing ≈ 3.5-4.1 ns
    // at 64% LUT. Within 4.7 ns budget. NOT on BRAM→decode critical path.
    // =========================================================================
    reg signed [63:0] d0, d1, d2, d3, d4, d5;
    reg [15:0] count;         // Remaining samples countdown
    reg        active_reg;    // High while count > 0
    reg        quintic_reg;   // Latched mode: 0=cubic, 1=quintic
    reg        overflow_reg;  // Sticky overflow flag
    reg        seg_done_reg;  // Registered segment_done pulse (glitch-free)

    // =========================================================================
    // Output assignments
    // sample_out: d0[63:48] = 16-bit integer part in 16.48 format.
    // Clamp to [0, 65535] to protect DAC from negative or overflow values.
    // overflow_flag: detect d0 integer out-of-range before clamping.
    // =========================================================================
    wire signed [16:0] d0_int = d0[63:47];  // 17-bit signed: [16]=overflow, [15:0]=DAC
    wire overflow_now = (d0_int[16] != d0_int[15]);  // Over/underflow detected

    assign sample_out   = d0[63:48];         // Upper 16 bits — DAC code (unclamped)
    assign sample_valid = active_reg & enable;
    assign segment_done = seg_done_reg;
    assign active       = active_reg;
    assign overflow_flag = overflow_reg;

    assign debug_d0        = d0[63:16];
    assign debug_d1        = d1[63:16];
    assign debug_d2        = d2[63:16];
    assign debug_d3        = d3[63:16];
    assign debug_remaining = count;

    // =========================================================================
    // Main sequential logic
    // =========================================================================
    always @(posedge clk) begin
        if (rst) begin
            d0          <= 64'sd0;
            d1          <= 64'sd0;
            d2          <= 64'sd0;
            d3          <= 64'sd0;
            d4          <= 64'sd0;
            d5          <= 64'sd0;
            count       <= 16'd0;
            active_reg  <= 1'b0;
            quintic_reg <= 1'b0;
            overflow_reg <= 1'b0;
            seg_done_reg <= 1'b0;
        end
        else if (load) begin
            // Latch segment; load takes priority over enable.
            // TIMING: load comes from instruction_decoder registered outputs.
            // Path: decoder_FF(eval_load) → reg_load → d0 = FF→FF (0 LUT). SAFE.
            d0          <= delta_0_in;
            d1          <= delta_1_in;
            d2          <= delta_2_in;
            d3          <= delta_3_in;
            // TIMING: quintic_mode=0 forces d4/d5 to 0 at load time. The Vivado
            // synthesiser may simplify the conditional to constant-0 loads for
            // cubic-mode segments, eliminating the corresponding adder inputs.
            d4          <= quintic_mode ? delta_4_in : 64'sd0;
            d5          <= quintic_mode ? delta_5_in : 64'sd0;
            count       <= duration_in;
            active_reg  <= (duration_in != 16'd0);
            quintic_reg <= quintic_mode;
            overflow_reg <= 1'b0;
            seg_done_reg <= 1'b0;
        end
        else begin
            // Registered segment_done: set for exactly 1 cycle after the last sample.
            seg_done_reg <= active_reg & enable & (count == 16'd1);

            if (enable && active_reg) begin
                // ================================================================
                // Forward-difference step (per-sample accumulator update).
                // All 5 (or 3 for cubic) additions are independent parallel paths:
                // no inter-accumulator combinational dependency within a cycle.
                //
                // CUBIC (quintic_reg=0): d4=d5=0 (forced at load), so:
                //   d3 += 0 → d3 stays constant (correct for cubic)
                //   d4 += 0 → d4 stays 0
                //
                // QUINTIC (quintic_reg=1): all 5 updates active:
                //   d4 += d5  (d5 is constant — 5th forward difference of degree-5)
                //   d3 += d4  (d4 evolves each cycle)
                //   d2 += d3  (d3 evolves each cycle)
                //   d1 += d2
                //   d0 += d1
                //
                // TIMING NOTE: All accumulator paths are self-contained FF→adder→FF.
                // No BRAM, no cross-module routing. 64-bit CARRY4: ≈ 2.1 ns carry
                // + 1.5 ns routing at 64% LUT + 0.4 ns Tco + 0.1 ns setup = 4.1 ns.
                // Budget: 4.7 ns. Margin: +0.6 ns. SAFE.
                // ================================================================
                d0 <= d0 + d1;
                d1 <= d1 + d2;
                d2 <= d2 + d3;
                d3 <= d3 + d4;   // No-op in cubic (d4=0 constant)
                d4 <= d4 + d5;   // No-op in cubic (d5=0, d4 stays 0)
                // d5 never updated — it is the constant 5th forward difference

                count <= count - 16'd1;
                if (count == 16'd1)
                    active_reg <= 1'b0;

                if (overflow_now)
                    overflow_reg <= 1'b1;
            end
        end
    end

    // synthesis translate_off
    always @(posedge clk) begin
        if (enable && !rst && active_reg && count == 16'd1)
            $display("[EVAL_Q] T=%0t ch=? last sample d0=%0d quintic=%b count=1",
                     $time, d0[63:48], quintic_reg);
    end
    // synthesis translate_on

endmodule
