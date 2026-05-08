//============================================================================
// Project:  UFIS_NA AWG System
// File:     cic_interpolator.v
// Author:   Nils_Achermann
// Date:     2026-03-28
// Version:  1.0
//
// Description:
//   Phase 18: 2nd-order CIC interpolation filter with bypass mode.
//   Sits between the DAC output mux (pre_go_chN) and gain_offset stage.
//
//   Rate=1 (bypass): output = input with 1-cycle pipeline delay; zero logic
//                    overhead on the data path (no combinational pass-through).
//   Rate=2: 2× CIC interpolation — two integrate-comb stages.
//           Input rate:  f_in  = 200 / 2 = 100 MHz effective
//           Output rate: f_out = 200 MHz (every clock, alternating original +
//                        interpolated sample)
//
//   Internal precision: 18 bits (16 + 2 bits for 2nd-order, rate-2 bit growth:
//   N × log₂(R×M) = 2 × 1 = 2 bits). Output is right-shifted by 2 for gain
//   compensation before truncation back to 16 bits.
//
//   TIMING NOTE:
//   - sample_out is output reg: clean FF→gain_offset path, no combinational.
//   - cic_rate comparison is inside always @(posedge clk): synthesizes as a
//     MUX select gated by a registered signal — FF→LUT(eq)→MUX→FF ≈ 0.8 ns.
//   - NOT on the BRAM→decode FSM critical path.  Path budget: 4.7 ns.
//   - See TIMING_CLOSURE_LEARNINGS.md; guardian approval: 2026-03-28.
//
// Dependencies: None
// License:  Proprietary -- All rights reserved
//============================================================================
`timescale 1ns / 1ps

module cic_interpolator (
    input  wire        clk,          // 200 MHz
    input  wire        rst,          // Synchronous active-high reset

    // === Configuration ===
    // Sourced from instruction_decoder ch_cic_rate (registered output).
    // 1 = bypass passthrough; 2 = 2× CIC interpolation.
    input  wire [15:0] cic_rate,

    // === Input from DAC output mux (pre_go_chN, registered FF) ===
    input  wire [15:0] sample_in,
    input  wire        sample_valid,

    // === Output to gain_offset stage ===
    output reg  [15:0] sample_out,
    output reg         sample_valid_out,

    // === Debug ===
    output wire [1:0]  debug_phase   // phase toggle for CIC 2× mode
);

    // Internal 18-bit precision registers (16 + 2 bit growth for 2nd order R=2)
    reg signed [17:0] comb1_prev;
    reg signed [17:0] comb2_prev;
    reg signed [17:0] comb1_out;
    reg signed [17:0] comb2_out;
    reg signed [17:0] integ1;
    reg signed [17:0] integ2;

    // Phase toggle: 0 = process input sample, 1 = output interpolated sample
    reg phase;

    assign debug_phase = {1'b0, phase};

    always @(posedge clk) begin
        if (rst) begin
            comb1_prev      <= 18'sd0;
            comb2_prev      <= 18'sd0;
            comb1_out       <= 18'sd0;
            comb2_out       <= 18'sd0;
            integ1          <= 18'sd0;
            integ2          <= 18'sd0;
            phase           <= 1'b0;
            sample_out      <= 16'h0;
            sample_valid_out <= 1'b0;
        end
        else if (cic_rate == 16'd1) begin
            // ================================================================
            // BYPASS mode (rate = 1)
            // TIMING: cic_rate is a registered FF output from instruction_decoder.
            // Path: FF(cic_rate) → LUT4(==16'd1) → MUX → FF(sample_out) ≈ 0.8 ns.
            // ================================================================
            sample_out       <= sample_in;
            sample_valid_out <= sample_valid;
        end
        else begin
            // ================================================================
            // CIC 2× interpolation mode (rate = 2)
            // 2nd-order: 2 comb stages → zero-insert upsample → 2 integrators.
            // phase=0: process new input sample (from evaluator)
            // phase=1: output interpolated (zero-inserted) sample
            // ================================================================
            sample_valid_out <= 1'b0;

            if (sample_valid && phase == 1'b0) begin
                // --- Phase 0: Comb stages + integrate original sample ---

                // Comb stage 1: c1[n] = x[n] - x[n-1]
                comb1_out  <= $signed({2'b0, sample_in}) - comb1_prev;
                comb1_prev <= $signed({2'b0, sample_in});

                // Comb stage 2: c2[n] = c1[n] - c1[n-1]
                comb2_out  <= comb1_out - comb2_prev;
                comb2_prev <= comb1_out;

                // Integrate stage 1: running sum of comb2
                integ1 <= integ1 + comb2_out;

                // Integrate stage 2: running sum of integ1
                integ2 <= integ2 + integ1;

                // Output: right-shift by 1 for gain compensation (÷2).
                // This pipelined implementation has effective DC gain = 2 (not 4)
                // because non-blocking assignments create a 1-cycle delay between
                // comb stages (comb2 uses comb1_old, not comb1_new).
                // Verified by simulation: constant input X → i2 steady-state = 2X.
                // Dividing by 2 restores unity gain at DC.
                sample_out       <= integ2[16:1];
                sample_valid_out <= 1'b1;

                phase <= 1'b1;
            end
            else if (phase == 1'b1) begin
                // --- Phase 1: Zero-insert → integrate only ---
                // Comb stages output 0 (zero-insert for upsample); integrators
                // continue running on previously accumulated values.

                // integ1 holds previous value (no new comb input)
                integ2 <= integ2 + integ1;

                // Output interpolated sample (same ÷2 gain compensation as phase 0)
                sample_out       <= integ2[16:1];
                sample_valid_out <= 1'b1;

                phase <= 1'b0;
            end
        end
    end

endmodule
