//============================================================================
// Project:  UFIS_NA AWG System
// File:     sine_engine.v
// Author:   Nils_Achermann
// Date:     2026-04-17
// Version:  2.2
//
// Description:
//   Standalone SINE/CHIRP/MOD DDS engine.
//   Extracted from instruction_decoder v4.0 to fix timing and reduce LUT.
//
//   Modes:
//     SINE:  Fixed-frequency DDS via sin/cos LUT (Phase 13)
//     CHIRP: Linear frequency sweep via sin/cos LUT (Phase 15)
//     MOD:   Envelope (from evaluator) x carrier (DDS) superposition (Phase 14)
//
//   Pipeline (v2.0):
//     Phase accumulator -> sincos LUT (4 cycles) -> amplitude scaling (DSP48)
//     -> DC offset addition -> sample_out
//
//   v2.0: Updated pipeline for 3-cycle BRAM LUT latency (was 18 for CORDIC).
//         Fixes pipeline alignment bug from v1.0 (multiply was 3 cycles early).
//         Total pipeline: 7 stages (vs 20 before).
//
//   v2.1 (FL-RTL-2, 2026-04-17): amp/phase pipeline skew fix in MOD mode.
//         v2.0 read `amplitude_pipe[LUT_DONE=4]` at the edge where
//         cordic_sin_reg latches cordic_sin_in. Due to NBA sampling ordering,
//         amp_pipe[4] at pre-edge N+4 holds amp_{N-1} (one cycle late), so the
//         multiply computed sin(phase_N) * env_{N-1} — invisible in SINE
//         (constant amp) but a 1-sample carrier/envelope misalignment in MOD.
//         Fix: read amplitude_pipe[LUT_DONE-1=3], which holds amp_N at that
//         edge — bit-exact lockstep with sin(phase_N). Timing neutral.
//
//   v2.2 (2026-04-22): cordic_sincos.v latency increased 3→4 cycles (v2.1)
//         by adding address pre-register to fix CARRY4→BRAM timing violation.
//         Updated PIPE_DEPTH=8, LUT_DONE=5, DSP_MULT=6, DSP_OUT=7.
//         amplitude_pipe[LUT_DONE-1] now reads [4] (was [3]) — same alignment.
//
//   Latency: 8 cycles (1 DDS + 4 LUT + 1 register + 1 DSP + 1 adder)
//   Resources: 1 DSP48E1, ~200 LUT, ~200 FF per instance
//
// Dependencies: cordic_sincos.v (external, instantiated in ufis_na_top.v)
// License:  Proprietary -- All rights reserved
//============================================================================
`timescale 1ns / 1ps

module sine_engine (
    input  wire        clk,            // 200 MHz
    input  wire        rst,            // Synchronous active-high reset

    // -------------------------------------------------------------------------
    // Control interface (from instruction_decoder)
    // -------------------------------------------------------------------------
    input  wire        start_sine,     // Pulse: begin SINE mode
    input  wire        start_chirp,    // Pulse: begin CHIRP mode
    input  wire        start_mod,      // Pulse: begin MOD mode
    input  wire        abort,          // Kill current operation (global_enable deassert)

    // -------------------------------------------------------------------------
    // Configuration (latched on start_* pulse)
    // -------------------------------------------------------------------------
    input  wire [31:0] cfg_phase_inc,       // Phase increment per cycle
    input  wire [15:0] cfg_amplitude,       // 16-bit unsigned amplitude
    input  wire [15:0] cfg_phase_offset,    // Phase offset (upper 16 bits of 32-bit phase)
    input  wire [15:0] cfg_dc_offset,       // DC bias added after scaling
    input  wire [15:0] cfg_duration,        // Number of output samples
    input  wire signed [47:0] cfg_chirp_step, // Per-cycle change in phase_inc (CHIRP only)

    // -------------------------------------------------------------------------
    // MOD envelope input (from evaluator output, Phase 14)
    // -------------------------------------------------------------------------
    input  wire [15:0] eval_sample_in,      // Evaluator output for MOD envelope

    // -------------------------------------------------------------------------
    // MOD segment_done input (from evaluator, Phase 14)
    // -------------------------------------------------------------------------
    input  wire        eval_segment_done,

    // -------------------------------------------------------------------------
    // CORDIC/LUT interface (external sin/cos module)
    // -------------------------------------------------------------------------
    output reg  [31:0] cordic_phase_out,    // Phase word to sin/cos LUT
    output reg         cordic_valid_out,    // Valid strobe to sin/cos LUT
    input  wire signed [15:0] cordic_sin_in,// Sin result (3-cycle latency for BRAM LUT)

    // -------------------------------------------------------------------------
    // Output
    // -------------------------------------------------------------------------
    output reg  [15:0] sample_out,          // Scaled + offset sample
    output reg         sample_valid,        // Sample output valid
    output wire        busy,                // Engine is active
    output wire        done                 // Pulse: operation complete, ready for next
);

    // =========================================================================
    // State
    // =========================================================================
    reg        active;
    reg [1:0]  mode;
    localparam MODE_SINE  = 2'd0;
    localparam MODE_CHIRP = 2'd1;
    localparam MODE_MOD   = 2'd2;

    // DDS registers
    reg [31:0] phase_acc;
    reg [31:0] phase_inc;
    reg [15:0] amplitude;
    reg [15:0] phase_offset;
    reg [15:0] dc_offset;
    reg [15:0] duration_cnt;

    // CHIRP
    reg signed [47:0] chirp_inc_step;
    reg        [47:0] chirp_phase_inc_ext;

    // MOD
    reg        mod_startup;

    // =========================================================================
    // Pipeline: 8 stages for BRAM LUT + DSP
    //   valid_pipe[0]        = phase issued to LUT this cycle
    //   valid_pipe[1..4]     = waiting for BRAM LUT (4-cycle latency, v2.2)
    //   valid_pipe[5]        = LUT result registered into cordic_sin_reg
    //   valid_pipe[6]        = DSP multiply (uses registered sin + amplitude)
    //   valid_pipe[7]        = DC offset add + output
    // =========================================================================
    localparam PIPE_DEPTH = 8;
    localparam LUT_DONE   = 5;  // Stage where LUT result is registered
    localparam DSP_MULT   = 6;  // Stage where multiply happens
    localparam DSP_OUT    = 7;  // Stage where DC add + output

    (* srl_style = "register" *) reg [PIPE_DEPTH-1:0] valid_pipe;
    (* srl_style = "register" *) reg [15:0] dc_offset_pipe [0:PIPE_DEPTH-1];
    (* srl_style = "register" *) reg signed [16:0] amplitude_pipe [0:LUT_DONE];

    // DSP48 registers
    reg signed [15:0] cordic_sin_reg;
    reg signed [16:0] amp_reg;
    reg signed [31:0] scaled_reg;
    reg [15:0]        dc_reg;
    reg               valid_reg;

    // =========================================================================
    // Status
    // =========================================================================
    reg done_pulse;
    assign busy = active;
    assign done = done_pulse;

    // =========================================================================
    // DSP48 Scaling Pipeline (3 stages: register inputs -> multiply -> add)
    //
    // Pipeline alignment (v2.2, 4-cycle LUT latency):
    //   LUT output (sin_out) changes at edge N+4 (for phase at cycle N).
    //   cordic_sin_in = sin_out (wire), stable during cycle N+4.
    //   At edge N+5 (valid_pipe[5]=1): cordic_sin_reg captures correct value.
    //   At edge N+6 (valid_pipe[6]=1): multiply reads cordic_sin_reg from N+5.
    //   At edge N+7 (valid_pipe[7]=1): DC add reads scaled_reg from N+6.
    // =========================================================================
    always @(posedge clk) begin
        if (rst) begin
            cordic_sin_reg <= 16'sh0;
            amp_reg        <= 17'sh0;
            scaled_reg     <= 32'sh0;
            dc_reg         <= 16'h0;
            valid_reg      <= 1'b0;
            sample_out     <= 16'h0;
            sample_valid   <= 1'b0;
        end else begin
            // Stage 1 (at LUT_DONE): Register sin result + amplitude
            // FL-RTL-2 (2026-04-17): read amp_pipe[LUT_DONE-1], not [LUT_DONE].
            // Rationale: NBA sampling. The pipeline shift runs before stage-0
            // load, so at pre-edge N+LUT_DONE, amp_pipe[LUT_DONE-1]=amp_N
            // while amp_pipe[LUT_DONE]=amp_{N-1}. Reading [LUT_DONE-1] aligns
            // the multiply with sin(phase_N). (v2.2: index is now 4, was 3;
            // same invariant — NBA alignment is pipeline-depth independent.)
            // Invisible in SINE/CHIRP (constant amp); critical for MOD dynamic
            // envelopes. TIMING-NEUTRAL (array index change only, no new logic).
            if (valid_pipe[LUT_DONE]) begin
                cordic_sin_reg <= cordic_sin_in;
                amp_reg        <= amplitude_pipe[LUT_DONE-1];
            end

            // Stage 2 (at DSP_MULT): Multiply (DSP48 inference)
            if (valid_pipe[DSP_MULT])
                scaled_reg <= cordic_sin_reg * amp_reg;
            dc_reg    <= dc_offset_pipe[DSP_OUT];
            valid_reg <= valid_pipe[DSP_OUT];

            // Stage 3: Add DC offset and output
            if (valid_reg) begin
                sample_out   <= scaled_reg[30:15] + dc_reg;
                sample_valid <= 1'b1;
            end else begin
                sample_valid <= 1'b0;
            end
        end
    end

    // =========================================================================
    // Main Engine Logic
    // =========================================================================
    integer k;

    always @(posedge clk) begin
        if (rst) begin
            active           <= 1'b0;
            mode             <= MODE_SINE;
            phase_acc        <= 32'h0;
            duration_cnt     <= 16'h0;
            mod_startup      <= 1'b0;
            valid_pipe       <= {PIPE_DEPTH{1'b0}};
            cordic_phase_out <= 32'h0;
            cordic_valid_out <= 1'b0;
            done_pulse       <= 1'b0;
        end else begin
            // Default: clear single-cycle pulses
            cordic_valid_out <= 1'b0;
            done_pulse       <= 1'b0;

            // Pipeline shift
            valid_pipe <= {valid_pipe[PIPE_DEPTH-2:0], 1'b0};
            for (k = PIPE_DEPTH-1; k > 0; k = k - 1)
                dc_offset_pipe[k] <= dc_offset_pipe[k-1];
            for (k = LUT_DONE; k > 0; k = k - 1)
                amplitude_pipe[k] <= amplitude_pipe[k-1];

            // -- Start Commands --
            if (start_sine && !active) begin
                active            <= 1'b1;
                mode              <= MODE_SINE;
                phase_acc         <= 32'h0;
                phase_inc         <= cfg_phase_inc;
                amplitude         <= cfg_amplitude;
                phase_offset      <= cfg_phase_offset;
                dc_offset         <= cfg_dc_offset;
                duration_cnt      <= cfg_duration;
            end else if (start_chirp && !active) begin
                active            <= 1'b1;
                mode              <= MODE_CHIRP;
                phase_acc         <= 32'h0;
                phase_inc         <= cfg_phase_inc;
                amplitude         <= cfg_amplitude;
                phase_offset      <= cfg_phase_offset;
                dc_offset         <= cfg_dc_offset;
                duration_cnt      <= cfg_duration;
                chirp_inc_step    <= cfg_chirp_step;
                chirp_phase_inc_ext <= {cfg_phase_inc, 16'h0};
            end else if (start_mod && !active) begin
                active            <= 1'b1;
                mode              <= MODE_MOD;
                phase_acc         <= 32'h0;
                phase_inc         <= cfg_phase_inc;
                phase_offset      <= cfg_phase_offset;
                dc_offset         <= 16'h8000;
                mod_startup       <= 1'b1;
            end

            // -- Active Operation --
            if (active) begin
                if (abort) begin
                    active <= 1'b0;
                end else if (mode == MODE_MOD) begin
                    if (mod_startup) begin
                        mod_startup <= 1'b0;
                    end else begin
                        phase_acc        <= phase_acc + phase_inc;
                        cordic_phase_out <= phase_acc + {phase_offset, 16'b0};
                        cordic_valid_out <= 1'b1;
                        valid_pipe[0]    <= 1'b1;
                        amplitude_pipe[0] <= $signed({1'b0, eval_sample_in}) - 17'sd32768;
                        dc_offset_pipe[0] <= 16'h8000;
                    end
                    if (eval_segment_done) begin
                        active     <= 1'b0;
                        done_pulse <= 1'b1;
                    end
                end else begin
                    // SINE or CHIRP
                    if (mode == MODE_CHIRP) begin
                        phase_acc           <= phase_acc + chirp_phase_inc_ext[47:16];
                        chirp_phase_inc_ext <= chirp_phase_inc_ext + chirp_inc_step;
                    end else begin
                        phase_acc <= phase_acc + phase_inc;
                    end

                    cordic_phase_out <= phase_acc + {phase_offset, 16'b0};
                    cordic_valid_out <= 1'b1;
                    valid_pipe[0]    <= 1'b1;
                    dc_offset_pipe[0]  <= dc_offset;
                    amplitude_pipe[0]  <= {1'b0, amplitude};

                    if (duration_cnt > 16'h0) begin
                        duration_cnt <= duration_cnt - 16'h1;
                        if (duration_cnt == 16'h1) begin
                            active     <= 1'b0;
                            done_pulse <= 1'b1;
                        end
                    end
                end
            end
        end
    end

endmodule
