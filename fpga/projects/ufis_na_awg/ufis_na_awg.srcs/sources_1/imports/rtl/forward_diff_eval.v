//============================================================================
// Project:  UFIS_NA AWG System
// File:     forward_diff_eval.v
// Author:   Nils_Achermann
// Date:     2026-03-20
// Version:  1.2
//
// Description:
//   Forward-difference cubic polynomial evaluator for the waveform engine.
//   Evaluates p(t) = a3*t^3 + a2*t^2 + a1*t + a0 using exactly 3 additions
//   per sample cycle. Zero DSP48 slices used — pure carry-chain LUT/FF
//   implementation at 200 MHz.
//
//   Fixed-point format: 16.32 unsigned (16 integer + 32 fractional bits).
//   Accumulators are 48-bit unsigned; negative delta values are represented
//   as two's complement (wrapping arithmetic is algebraically correct for
//   signed polynomial evaluation in this format).
//
//   Interface:
//     - load: 1-cycle pulse to latch new segment delta values and duration.
//     - enable: run/pause control. Output holds when enable=0.
//     - sample_out: unsigned 16-bit DAC value (d0[47:32] of accumulator).
//     - overflow_flag: sticky, set when d0+d1 produces carry (out of range).
//     - segment_done: pulses on last sample of the segment.
//     - active: high while segment has remaining samples.
//     - symmetric: Enhancement C. When 1, evaluator runs forward for
//         duration/2 samples then switches to backward recursion (all three
//         accumulator updates negate: d0-=d1, d1-=d2, d2-=d3), producing the
//         mirror image of the first half. Halves segment count for symmetric
//         pulses (Gaussian, Hanning, raised-cosine). Algorithm from
//         Ernst et al. (2025).
//
//   First sample appears (sample_valid=1) on the cycle after load completes,
//   once enable is asserted. Each subsequent enable cycle advances all three
//   accumulators by one forward-difference step.
//
//   Part of Phase 05/06 of the UFIS_NA AWG implementation project.
//   Depends on: Phase 01 (200 MHz clock), Phase 04 (AXI debug registers).
//   Used by: waveform_engine_4ch (Phase 06).
//
// License:  Proprietary — All rights reserved
//============================================================================

`timescale 1ns / 1ps

module forward_diff_eval (
    input  wire        clk,             // 200 MHz (data-plane clock domain)
    input  wire        rst,             // Synchronous active-high reset

    //--- Coefficient loading interface -----------------------------------
    // Load pulse: latch delta_*_in and duration_in simultaneously.
    // load takes priority over enable. Hold for exactly 1 cycle.
    input  wire        load,
    input  wire [47:0] delta_0_in,      // D0: initial polynomial value (16.32)
    input  wire [47:0] delta_1_in,      // D1: 1st forward difference (16.32, signed 2's comp)
    input  wire [47:0] delta_2_in,      // D2: 2nd forward difference (16.32, signed 2's comp)
    input  wire [47:0] delta_3_in,      // D3: 3rd forward difference / 6*a3 (constant, 16.32)
    input  wire [15:0] duration_in,     // Number of samples to output (1-65535; 0 = idle)

    //--- Control ---------------------------------------------------------
    input  wire        enable,          // 1 = run, 0 = pause (output holds)

    //--- Enhancement C: Pulse Symmetry ------------------------------------
    // When symmetric=1, the evaluator runs forward for duration/2 samples,
    // then automatically reverses by negating all three accumulator updates.
    // Produces sample[t] == sample[N-1-t] for symmetric waveforms.
    // The symmetric bit is latched on load along with coefficients.
    // Algorithm: Ernst et al. (2025), "Memory-Optimized Cubic Splines".
    input  wire        symmetric,       // 0 = standard, 1 = half-segment mirror

    //--- Status ----------------------------------------------------------
    output wire        segment_done,    // Pulses high on the last sample of the segment
    output wire        active,          // High while segment has remaining samples
    output wire        overflow_flag,   // Sticky: set when accumulator wraps (out of range)

    //--- Output ----------------------------------------------------------
    output wire [15:0] sample_out,      // DAC output: d0[47:32] -- unsigned 16-bit
    output wire        sample_valid,    // sample_out is valid this cycle

    //--- Debug -----------------------------------------------------------
    output wire [47:0] debug_d0,        // Current D0 (full 48-bit, pre-update)
    output wire [47:0] debug_d1,        // Current D1 (full 48-bit)
    output wire [47:0] debug_d2,        // Current D2 (full 48-bit)
    output wire [47:0] debug_d3,        // Current D3 (constant, full 48-bit)
    output wire [15:0] debug_remaining, // Samples remaining in current segment
    output wire        debug_backward   // 1 when in backward (mirror) phase
);

    //--- Accumulator registers -------------------------------------------
    // d0..d3 are 48-bit unsigned containers for 16.32 fixed-point values.
    // Negative delta values (d1/d2/d3 can be negative) use two's complement
    // representation; standard 48-bit add produces the correct result.
    reg [47:0] d0, d1, d2, d3;
    reg [15:0] count;           // Remaining samples counter (decremented each enable cycle)
    reg [15:0] duration_saved;  // Captures duration_in on load (for midpoint calculation)
    reg        symmetric_saved; // Latched symmetric flag (captured on load)
    reg        active_reg;
    reg        overflow_reg;
    reg        segment_done_reg; // Registered segment_done -- glitch-free (fires 1 cycle after last sample)
    reg        backward_phase;  // Enhancement C: 0=forward, 1=backward (mirror) phase

    //--- 49-bit adder for d0 update and overflow detection ---------------
    // Forward phase:  d0 + d1 (may carry out → overflow)
    // Backward phase: d0 - d1 (borrow → out-of-range in backward direction)
    // Both overflow-up and underflow-down produce carry/borrow in bit 48.
    // A single carry bit suffices for range checking in both directions.
    wire [48:0] d0_next_fwd;
    wire [48:0] d0_next_bwd;
    wire [48:0] d0_next;

    wire signed [47:0] d2_bwd = d2 - d3;
    wire signed [47:0] d1_bwd = d1 - d2_bwd;

    wire hold_phase = symmetric_saved && !backward_phase && (count == ((duration_saved >> 1) + 16'd1));

    assign d0_next_fwd = {1'b0, d0} + {1'b0, d1};
    assign d0_next_bwd = {1'b0, d0} - {1'b0, d1_bwd};
    assign d0_next     = hold_phase ? {1'b0, d0} : (backward_phase ? d0_next_bwd : d0_next_fwd);

    wire overflow_now;
    assign overflow_now = d0_next[48];  // Carry-out (fwd) or borrow (bwd) from 48-bit op

    //--- Output assignments (combinatorial, reflect pre-update d0) -------
    assign sample_out    = d0[47:32];           // Upper 16 bits = DAC code
    assign sample_valid  = active_reg & enable;
    // segment_done is a registered flip-flop output (glitch-free for Phase 22 scheduler).
    // Fires for exactly 1 cycle, one cycle after the last enabled sample
    // (i.e., the first cycle after active_reg goes low).
    assign segment_done  = segment_done_reg;
    assign active        = active_reg;
    assign overflow_flag = overflow_reg;

    //--- Debug -----------------------------------------------------------
    assign debug_d0        = d0;
    assign debug_d1        = d1;
    assign debug_d2        = d2;
    assign debug_d3        = d3;
    assign debug_remaining = count;
    assign debug_backward  = backward_phase;

    //--- Main sequential logic -------------------------------------------
    always @(posedge clk) begin
        if (rst) begin
            d0               <= 48'h0;
            d1               <= 48'h0;
            d2               <= 48'h0;
            d3               <= 48'h0;
            count            <= 16'd0;
            duration_saved   <= 16'd0;
            symmetric_saved  <= 1'b0;
            active_reg       <= 1'b0;
            overflow_reg     <= 1'b0;
            segment_done_reg <= 1'b0;
            backward_phase   <= 1'b0;
        end
        else if (load) begin
            // Latch new segment -- load takes priority over enable.
            // Overflow flag, segment_done, and backward_phase cleared on each new load.
            // symmetric_saved and duration_saved captured for midpoint detection.
            d0               <= delta_0_in;
            d1               <= delta_1_in;
            d2               <= delta_2_in;
            d3               <= delta_3_in;
            count            <= duration_in;
            duration_saved   <= duration_in;
            symmetric_saved  <= symmetric;
            active_reg       <= (duration_in != 16'd0);
            overflow_reg     <= 1'b0;
            segment_done_reg <= 1'b0;
            backward_phase   <= 1'b0;
        end
        else begin
            // segment_done: registered -- set for 1 cycle after the last enabled sample.
            // Detects active_reg going from 1 to 0 after the last count==1 cycle.
            // This is glitch-free: count is a registered (stable) value; no combinatorial
            // ripple can occur between clock edges in a synchronous FPGA design.
            segment_done_reg <= active_reg & enable & (count == 16'd1);

            if (enable && active_reg) begin
                // Enhancement C: Midpoint detection for symmetric mode.
                // When count reaches duration_saved/2, switch to backward phase.
                // The update direction changes on the NEXT cycle (backward_phase is
                // registered), so the midpoint sample itself uses forward arithmetic.
                // For duration=N: forward samples are at count N..N/2+1 (N/2 samples),
                // backward samples are at count N/2..1 (N/2 samples). Equal halves.
                if (symmetric_saved && !backward_phase &&
                        (count == ((duration_saved >> 1) + 16'd1)))
                    backward_phase <= 1'b1;

                // Forward-difference step (or backward mirror step).
                // d3 is the constant 3rd difference -- it is NEVER updated.
                // d0 uses the pre-computed 49-bit d0_next (muxed fwd/bwd).
                // Forward:  d0+=d1, d1+=d2, d2+=d3
                // Backward: d0-=d1, d1-=d2, d2-=d3  (Enhancement C)
                d0 <= hold_phase ? d0 : d0_next[47:0];
                d1 <= hold_phase ? d1 : (backward_phase ? d1_bwd : (d1 + d2));
                d2 <= hold_phase ? d2 : (backward_phase ? d2_bwd : (d2 + d3));

                // Sample counter: deactivate when last sample is being output.
                // count == 1 on the last sample; after update count becomes 0.
                count <= count - 16'd1;
                if (count == 16'd1)
                    active_reg <= 1'b0;

                // Overflow detection: sticky flag (holds until next load).
                if (overflow_now)
                    overflow_reg <= 1'b1;
            end
        end
    end

    // synthesis translate_off
    always @(posedge clk) begin
        if (enable && !rst && active_reg) begin
            // $display("[EVAL] T=%0t count=%0d d0=%0d d1=%0d d2=%0d backward=%b d0_next=%0d d1_bwd=%0d", 
            //     $time, count, $signed(d0), $signed(d1), $signed(d2), backward_phase, $signed(d0_next), $signed(d1_bwd));
        end
    end
    // synthesis translate_on

endmodule
