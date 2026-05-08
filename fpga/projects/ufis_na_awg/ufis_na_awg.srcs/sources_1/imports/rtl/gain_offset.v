//============================================================================
// Project:  UFIS_NA AWG System
// File:     gain_offset.v
// Author:   Nils_Achermann
// Date:     2026-04-26
// Version:  1.1
//
// Description:
//   Phase 11: Per-channel linear gain and offset transform — SIGNED.
//   Applies: output = sat_signed( (sample_in_s * gain_s) >>> 16 + offset_s )
//
//   Where every operand is interpreted as two's-complement signed:
//     sample_in : signed 16-bit  (-32768..+32767)
//     gain[17:0]: signed s2.16   (-2.0..+1.99998)  default 0x00010000 = +1.0
//     offset    : signed 16-bit  (-32768..+32767)
//   Output:
//     sample_out: signed 16-bit, saturated to [-32768, +32767].
//                 Sent on a straight-binary wire to dac_lvds_output, which
//                 already expects two's-complement (DAC convention: 0x8000 =
//                 -FS, 0x0000 = mid, 0x7FFF = +FS).
//
//   Pipeline (4 register stages = 20 ns at 200 MHz):
//     Stage 0:  register sample_in / offset locally (FF break to DSP48 inputs)
//     Stage 1:  product_raw <= sample_in_s * gain_s        (DSP48E1 inferred)
//     Stage 2a: with_offset_reg <= scaled + offset_s_ext   (signed adder)
//     Stage 2b: clamp_pos / clamp_neg / offset_trunc registered (also feeds
//               sat_pos_o / sat_neg_o saturation flags — NLM Round 4(c))
//     Stage 3:  sample_out mux (clamp_pos→0x7FFF, clamp_neg→0x8000, else pass)
//
//   Saturation flags (sat_pos_o / sat_neg_o):
//     Tapped from registered comparators on with_offset_reg. They pulse high
//     for one clk_200 cycle whenever the corresponding clamp branch fires.
//     awg_registers (0x88) latches them as sticky W1C bits per channel.
//     Adds +1 fanout to the existing register; does NOT introduce any new
//     combinational depth on the data path (NLM Round 4(c) — SLIGHT RISK,
//     ~-0.030 ns expected WNS hit).
//
//   Bug-history (FIX_LOG references):
//     2026-04-26 — Pipeline Bug #1 (a.k.a. Bug C): the previous v1.0 RTL
//                  treated `with_offset_reg` as an unsigned 19-bit value and
//                  clamped to [0, 65535]. Every signed-negative result was
//                  silently zeroed. The DAC pipeline downstream is two's-
//                  complement (0x8000 = -FS), so the unsigned clamp threw
//                  away the entire negative half-cycle of every waveform.
//                  Fix: full signed datapath + signed clamp to [-FS, +FS-1].
//
// Resource estimate (post-fix):
//   1 DSP48E1 per channel (16x18 signed multiply), ~25 LUT, ~70 FF
//
// Dependencies: None
// License:  Proprietary -- All rights reserved
//============================================================================
`timescale 1ns / 1ps

module gain_offset (
    input  wire        clk,              // 200 MHz
    input  wire        rst,              // Synchronous active-high reset

    // -------------------------------------------------------------------------
    // Sample input (from CIC interpolator output in ufis_na_top)
    // -------------------------------------------------------------------------
    input  wire [15:0] sample_in,        // SIGNED 16-bit two's-complement
    input  wire        sample_valid_in,  // Input valid strobe

    // -------------------------------------------------------------------------
    // Configuration (from AXI registers or decoder OP_GAIN shadow)
    // -------------------------------------------------------------------------
    input  wire [31:0] gain,             // s2.16 fixed-point in gain[17:0].
                                         // 0x00010000 = +1.0 (unity, default).
                                         // 0x000FFFFF = -1/65536 (just below 0)
    input  wire [15:0] offset,           // Signed 16-bit DC offset

    // -------------------------------------------------------------------------
    // Output (to dac_lvds_output via dither_gen)
    // -------------------------------------------------------------------------
    output reg  [15:0] sample_out,       // Signed 16-bit, saturated [-32768, +32767]
    output reg         sample_valid_out, // Output valid (4-cycle pipeline delay)

    // -------------------------------------------------------------------------
    // Debug / status
    // -------------------------------------------------------------------------
    output wire        overflow_flag,    // OR(sat_pos_o, sat_neg_o), level
    output reg         sat_pos_o,        // 1-cycle pulse on +clamp event
    output reg         sat_neg_o,        // 1-cycle pulse on -clamp event
    output wire [31:0] debug_product     // Raw 32-bit multiply result (ILA)
);

    // =========================================================================
    // Stage 0: Register sample_in and offset locally
    // FFs adjacent to the DSP48E1 / signed adder inputs to break long routes
    // from the upstream CIC / decoder paths.  Without these the placer routes
    // across the chip and 200 MHz timing collapses (precedent: WNS = -0.725 ns
    // before the local FF was added in v1.0).
    // =========================================================================
    reg signed [15:0] sample_in_reg;
    reg signed [15:0] offset_in_reg;
    reg               valid_p0;

    always @(posedge clk) begin
        if (rst) begin
            sample_in_reg <= 16'sh0;
            offset_in_reg <= 16'sh0;
            valid_p0      <= 1'b0;
        end else begin
            sample_in_reg <= $signed(sample_in);
            offset_in_reg <= $signed(offset);
            valid_p0      <= sample_valid_in;
        end
    end

    // =========================================================================
    // Stage 1: DSP48E1-inferred 16x18 SIGNED multiply
    // product_raw[33:0] = sample_in_reg (s16) * gain[17:0] (s18)
    // Result range: -2^33..+2^33-1 → fits in 34-bit signed.
    // The MREG=1 inferred register lives inside the DSP48 block.
    // =========================================================================
    reg signed [33:0] product_raw;
    reg signed [15:0] offset_reg;
    reg               valid_p1;

    always @(posedge clk) begin
        if (rst) begin
            product_raw <= 34'sh0;
            offset_reg  <= 16'sh0;
            valid_p1    <= 1'b0;
        end else begin
            // Signed × signed → signed.  Cast both operands explicitly so
            // Vivado/synth treats them as s16 and s18 respectively.
            product_raw <= $signed(sample_in_reg) * $signed(gain[17:0]);
            offset_reg  <= offset_in_reg;
            valid_p1    <= valid_p0;
        end
    end

    assign debug_product = product_raw[31:0];

    // =========================================================================
    // Stage 2a: Arithmetic right-shift by 16, add registered signed offset
    //
    // scaled_s          : signed 18-bit  = product_raw[33:16]   (signed slice)
    // off_ext           : signed 19-bit  = sign-extended offset_reg
    // with_offset_reg   : signed 19-bit  = scaled_s + off_ext, registered
    //
    // Registering with_offset_reg breaks the CARRY4 chain from the adder
    // output into the saturation comparators (precedent: -0.231 ns slack
    // before the FF was added in v1.0).
    // =========================================================================
    wire signed [17:0] scaled_s = product_raw[33:16];
    wire signed [18:0] off_ext  = {{3{offset_reg[15]}}, offset_reg};

    (* keep = "yes" *) reg signed [18:0] with_offset_reg;
    reg                                  valid_p2;

    always @(posedge clk) begin
        if (rst) begin
            with_offset_reg <= 19'sh0;
            valid_p2        <= 1'b0;
        end else begin
            with_offset_reg <= {{1{scaled_s[17]}}, scaled_s} + off_ext;
            valid_p2        <= valid_p1;
        end
    end

    // =========================================================================
    // Stage 2b: SIGNED Saturation Decision Pipeline
    // Bug C (2026-04-26): the v1.0 unsigned clamp `(with_offset_reg < 19'sh0)`
    // treated `with_offset_reg` as unsigned and zeroed every negative result.
    // The fix is a true signed clamp against the s16 range:
    //   clamp_pos  = with_offset_reg > +32767   (= 19'sh07FFF)
    //   clamp_neg  = with_offset_reg < -32768   (= -19'sh08000)
    //
    // sat_pos_o / sat_neg_o are tapped from these registered comparators —
    // they pulse for one clk_200 cycle on the same edge that drives the
    // saturated output mux.  +1 fanout on with_offset_reg, no new combinational
    // depth on the data path (NLM Round 4(c)).
    // =========================================================================
    (* keep = "yes" *) reg        clamp_pos;
    (* keep = "yes" *) reg        clamp_neg;
    (* keep = "yes" *) reg [15:0] offset_trunc;
    reg                           valid_p3;

    always @(posedge clk) begin
        if (rst) begin
            clamp_pos    <= 1'b0;
            clamp_neg    <= 1'b0;
            offset_trunc <= 16'h0000;
            valid_p3     <= 1'b0;
            sat_pos_o    <= 1'b0;
            sat_neg_o    <= 1'b0;
        end else begin
            // SAT_HI = +32767  in 19-bit two's-complement
            // SAT_LO = -32768  in 19-bit two's-complement (= 19'b111_1111_1000_0000_0000)
            clamp_pos    <= ($signed(with_offset_reg) >  19'sd32767);
            clamp_neg    <= ($signed(with_offset_reg) < -19'sd32768);
            offset_trunc <= with_offset_reg[15:0];
            valid_p3     <= valid_p2;
            // Saturation flags — pulse for one cycle on each clamp event.
            // Gated by valid_p2 so flush cycles after reset don't false-fire.
            sat_pos_o    <= valid_p2 && ($signed(with_offset_reg) >  19'sd32767);
            sat_neg_o    <= valid_p2 && ($signed(with_offset_reg) < -19'sd32768);
        end
    end

    // =========================================================================
    // Stage 3: Output Multiplexer (signed saturation)
    //   clamp_pos → +0x7FFF   (= +32767, just below +FS in two's-complement)
    //   clamp_neg →  0x8000   (= -32768 = -FS in two's-complement)
    //   else      → with_offset_reg[15:0]  (pass-through, already in range)
    // =========================================================================
    reg clipping;

    always @(posedge clk) begin
        if (rst) begin
            sample_out       <= 16'h0000;
            sample_valid_out <= 1'b0;
            clipping         <= 1'b0;
        end else begin
            sample_valid_out <= valid_p3;

            if (clamp_pos) begin
                sample_out <= 16'h7FFF;   // +full-scale-1 in two's-complement
                clipping   <= 1'b1;
            end else if (clamp_neg) begin
                sample_out <= 16'h8000;   // -full-scale in two's-complement
                clipping   <= 1'b1;
            end else begin
                sample_out <= offset_trunc;
                clipping   <= 1'b0;
            end
        end
    end

    assign overflow_flag = clipping;

endmodule
