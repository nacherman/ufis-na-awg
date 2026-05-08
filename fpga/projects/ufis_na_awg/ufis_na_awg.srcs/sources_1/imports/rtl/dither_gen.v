// ============================================================================
// Project:  UFIS_NA AWG System
// File:     dither_gen.v
// Author:   Nils_Achermann
// Date:     2026-04-08 (v1.2: srl_style=register on LFSR to free SLICEM for decoder timing)
// Version:  1.2
//
// Description:
//   TPDF (Triangular Probability Density Function) dither generator for DAC
//   output signal quality improvement. Adds controlled pseudo-random noise to
//   eliminate quantisation harmonics and improve SFDR. Uses a 32-bit maximal-
//   length LFSR (polynomial x^32 + x^22 + x^2 + x + 1). TPDF noise is the sum
//   of two uniform samples taken from non-overlapping LFSR bit fields.
//
//   Data path: gain_offset sample_out -> dither_gen sample_in -> DAC LVDS.
//   Must be the last processing stage before the DAC.
//
//   TIMING (Phase 21 MEDIUM risk):
//     All outputs are registered. Two-stage pipeline breaks the LFSR->output
//     combinational path:
//       Stage 1: LFSR -> TPDF -> scale -> scaled_noise_r  (registered)
//                sample_in -> sample_in_r                  (registered)
//                sample_valid_in -> sample_valid_r         (registered)
//       Stage 2: scaled_noise_r + sample_in_r -> saturate -> sample_out (reg.)
//     Critical path per stage: ~3 LUT levels + carry chain. Fits 5 ns at 73% LUT.
//     Latency: 2 clock cycles (sample_valid_out is sample_valid_in delayed by 2).
//
//   v1.0 had 1-cycle latency but violated timing at 73% LUT (-0.85 ns WNS).
//   v1.1 adds one pipeline register to break the long combinational chain.
//
//   Configuration (AXI CTRL register bits [11:8] = dither_bits):
//     0 = bypass (exact passthrough, registered ×2, no dither added)
//     1-8 = dither amplitude in LSBs (2^(dither_bits-1) peak-to-peak)
//
//   LFSR seeds (per-channel, ensures uncorrelated noise between channels):
//     Ch 0: 0xDEADBEEF, Ch 1: 0xCAFEBABE, Ch 2: 0x13377331, Ch 3: 0xBAADF00D
//
//   Part of Phase 21 of the UFIS_NA AWG implementation project.
//   Depends on: Phase 04 (AXI CTRL register), Phase 11 (gain_offset).
//   Used by: ufis_na_top.v, 4 instances (one per channel).
//
// License:  Proprietary -- All rights reserved
// ============================================================================

`timescale 1ns / 1ps

module dither_gen #(
    parameter [31:0] LFSR_SEED = 32'hDEAD_BEEF  // Per-channel seed; must not be 0
) (
    input  wire        clk,              // 200 MHz data-plane clock
    input  wire        rst,              // Synchronous active-high reset

    // Configuration (from AXI CTRL register bits [11:8])
    input  wire [3:0]  dither_bits,      // 0=bypass, 1-8=dither amplitude in LSBs

    // Input from gain_offset module
    input  wire [15:0] sample_in,
    input  wire        sample_valid_in,

    // Output to DAC LVDS
    output reg  [15:0] sample_out,
    output reg         sample_valid_out,

    // Debug
    output wire [31:0] debug_lfsr        // Current LFSR state
);

    // =========================================================================
    // 32-bit maximal-length LFSR
    // Polynomial: x^32 + x^22 + x^2 + x + 1 (taps: bits 31, 21, 1, 0)
    // Period: 2^32 - 1 = 4,294,967,295 (~21.5 s at 200 MHz)
    // Reset value: LFSR_SEED parameter (non-zero, unique per channel)
    // =========================================================================
    (* srl_style = "register" *) reg  [31:0] lfsr;  // Force FDRE (not SRL) to free SLICEM for decoder logic
    wire        feedback = lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0];

    assign debug_lfsr = lfsr;

    always @(posedge clk) begin
        if (rst)
            lfsr <= LFSR_SEED;
        else
            lfsr <= {lfsr[30:0], feedback};
    end

    // =========================================================================
    // TPDF noise generation (combinational, feeds stage-1 register)
    // U_a = lfsr[7:0]   (bits 7:0,   range 0..255, quasi-independent)
    // U_b = lfsr[23:16] (bits 23:16, range 0..255, non-overlapping with U_a)
    // TPDF = U_a + U_b - 255 -> triangular distribution, range [-255, +255]
    // True zero-mean: E[U_a] = E[U_b] = 127.5, sum = 255; subtract 255 -> E = 0.
    //
    // Scaling: shift right by (8 - dither_bits) to set amplitude.
    //   dither_bits=1 -> peak ~= +-1 LSB   (>>> 7)
    //   dither_bits=4 -> peak ~= +-16 LSBs (>>> 4)
    //   dither_bits=8 -> peak ~= +-256 LSBs (no shift)
    // =========================================================================
    wire signed  [8:0] uniform_a    = {1'b0, lfsr[7:0]};    // 0..255 unsigned
    wire signed  [8:0] uniform_b    = {1'b0, lfsr[23:16]};  // 0..255 unsigned
    wire signed  [9:0] tpdf_noise   = uniform_a + uniform_b - 10'sd255;
    wire signed  [9:0] scaled_noise = (dither_bits == 4'd0) ? 10'sd0       :
                                      (dither_bits == 4'd1) ? (tpdf_noise >>> 7) :
                                      (dither_bits == 4'd2) ? (tpdf_noise >>> 6) :
                                      (dither_bits == 4'd3) ? (tpdf_noise >>> 5) :
                                      (dither_bits == 4'd4) ? (tpdf_noise >>> 4) :
                                      (dither_bits == 4'd5) ? (tpdf_noise >>> 3) :
                                      (dither_bits == 4'd6) ? (tpdf_noise >>> 2) :
                                      (dither_bits == 4'd7) ? (tpdf_noise >>> 1) :
                                                               tpdf_noise;   // 8 or higher

    // =========================================================================
    // Stage 1 register: capture noise + input sample alignment
    // Breaks the LFSR->output combinational path into two halves.
    // Sample alignment: sample_in_r is aligned with scaled_noise_r (same cycle).
    // dither_bits_r: registered bypass flag prevents long dither_bits decode
    // path from reaching the stage-2 MUX critical path.
    // =========================================================================
    reg signed  [9:0] scaled_noise_r;
    reg        [15:0] sample_in_r;
    reg               sample_valid_r;
    reg               bypass_r;          // Registered dither_bits==0 flag

    always @(posedge clk) begin
        if (rst) begin
            scaled_noise_r  <= 10'sd0;
            sample_in_r     <= 16'h0;
            sample_valid_r  <= 1'b0;
            bypass_r        <= 1'b1;     // Reset to bypass mode
        end else begin
            scaled_noise_r  <= scaled_noise;
            sample_in_r     <= sample_in;
            sample_valid_r  <= sample_valid_in;
            bypass_r        <= (dither_bits == 4'd0);
        end
    end

    // =========================================================================
    // Stage 2: saturating add, clamped to [0, 65535]
    // 18-bit signed intermediate: {2'b00, sample_in_r} covers [0, 65535];
    // sign-extended scaled_noise_r covers [-256, +254] max.
    // =========================================================================
    wire signed [17:0] dithered = $signed({2'b00, sample_in_r}) +
                                   $signed({{8{scaled_noise_r[9]}}, scaled_noise_r});

    // =========================================================================
    // Stage 2 register: saturating output (registered output stage)
    // =========================================================================
    always @(posedge clk) begin
        if (rst) begin
            sample_out       <= 16'h8000;
            sample_valid_out <= 1'b0;
        end else begin
            sample_valid_out <= sample_valid_r;
            if (bypass_r) begin
                // Bypass: registered exact passthrough
                sample_out <= sample_in_r;
            end else if (dithered < 18'sd0) begin
                sample_out <= 16'h0000;  // Saturate at minimum
            end else if (dithered > 18'sd65535) begin
                sample_out <= 16'hFFFF;  // Saturate at maximum
            end else begin
                sample_out <= dithered[15:0];
            end
        end
    end

    // synthesis translate_off
    always @(posedge clk) begin
        if (!rst && lfsr == 32'h0)
            $display("[DITHER] ERROR: LFSR reached all-zeros state at T=%0t", $time);
    end
    // synthesis translate_on

endmodule
