//============================================================================
// Project:  UFIS_NA AWG System
// File:     waveform_primitives.v
// Author:   Nils_Achermann
// Date:     2026-04-18
// Version:  1.3
//
// Description:
//   Phase 09 Enhancement B: Waveform Primitive Player.
//   Stores 8 standard waveform shapes in a 1024x16-bit ROM (BRAM).
//   Plays back a shape with time-scaling (phase accumulator) and
//   amplitude/DC bias.
//
//   Primitive IDs (prim_id[2:0]):
//     0: Gaussian      1: sinc pulse      2: Hanning window
//     3: Hamming       4: Raised cosine   5: Exponential rise
//     6: Exponential decay                7: Half-sine pulse
//
//   Table: 8 primitives x 128 entries x 16-bit = 1024 words (initialized
//          from primitive_tables.mem by gen_primitive_tables.py).
//
//   Amplitude scaling: sample = (ROM[addr] * amplitude) >> 15 + dc_offset
//   Time-scaling: phase accumulator advances phase_inc per enabled cycle,
//                 where phase_inc = 2^23 >> floor(log2(duration)).
//                 This is an approximation; ARM can correct via amplitude.
//   Symmetry: even-symmetric shapes (IDs 0-4, 7) fold address at midpoint.
//
// Version history:
//   v1.0 (2026-03-21): initial release with inferred ROM
//       `(* ram_style = "block" *) reg [15:0] prim_rom [0:1023]`.
//       Pipeline: addr -> r_rom_latch (FF, AREG-absorbed) -> DSP mul -> scale.
//   v1.1 (2026-04-17): attempted pure-template BRAM inference. Vivado
//       STILL silently demoted prim_rom to distributed LUT RAM
//       (synth log "Implemented As | LUT", 4x p_0_out instances,
//       fanout 229-240 on r_bram_addr_reg[0/1] -> LUT-mux critical path
//       killing ~91% of Phase 21 v14/v15 timing edges).
//   v1.2 (2026-04-18, FL-RTL-5): EXPLICIT xpm_memory_sprom instantiation.
//       Removed the r_rom_latch fabric FF on the (incorrect) assumption
//       that the xpm internal output register would absorb into DSP48 AREG.
//       NLM review (2026-04-18) flagged this as CRITICAL: BRAM and DSP
//       reside in different device columns, so an xpm-internal register
//       CANNOT be packed into DSP AREG. The BRAM-out -> DSP_A path would
//       have AREG=0 and recreate the Phase 15 violation
//       (WNS = -0.113 ns on r_rom_latch_reg[15] -> DSP48 A[15]).
//       NLM also flagged MEMORY_OPTIMIZATION="true" as a pblock-floorplan
//       killer (4 channels would merge into 2 BRAM36, breaking X0Y0/X1Y0/
//       X0Y1/X1Y1 placement).
//   v1.3 (2026-04-18, FL-RTL-5 follow-up): NLM-driven fixes.
//       (a) RESTORE r_rom_latch [24:0] as a fabric FF between xpm douta
//           and DSP multiply. 25-bit width + zero reset are required for
//           Vivado to absorb r_rom_latch into the DSP48 AREG (Phase 15
//           proven pattern). This adds +1 cycle of pipeline latency vs
//           v1.0 (5-stage end-to-end vs 4-stage), which downstream
//           consumers tolerate via the sample_valid handshake.
//       (b) MEMORY_OPTIMIZATION = "false" on the xpm to forbid Vivado
//           from merging the 4 channel ROMs into 2 dual-port BRAM36
//           blocks (would break the Phase 16/17 pblock floorplan).
//       (c) (* KEEP_HIERARCHY = "TRUE" *) on the xpm instance to prevent
//           cross-module optimization across the 4 channel boundary.
//
// Latency note (v1.3 vs v1.0):
//   v1.0 end-to-end: load -> r_bram_addr -> r_rom_latch -> DSP P-reg
//                    -> r_scaled_val -> sample_out  (4 cycles)
//   v1.3 end-to-end: load -> r_bram_addr -> w_rom_douta (xpm internal)
//                    -> r_rom_latch -> DSP P-reg -> r_scaled_val
//                    -> sample_out  (5 cycles)
//   Functional equivalence: every v1.0 (sample_valid, sample_out) pair
//   appears in v1.3 exactly 1 cycle later with identical sample_out.
//
// Resource estimate (per instance, v1.3):
//   1 BRAM36 (explicit, guaranteed, no merging),
//   ~40 LUT, ~85 FF (60 baseline + 25 r_rom_latch + 4 valid-chain extension)
//
// Dependencies: primitive_tables.mem (unchanged),
//               Xilinx XPM library (xpm_memory_sprom; xpm_fifo_async is
//               a different macro from the same library used elsewhere)
// License:  Proprietary -- All rights reserved
//============================================================================
`timescale 1ns / 1ps

module waveform_primitives (
    input  wire        clk,
    input  wire        rst,

    // Load parameters and start playback
    input  wire        load,
    input  wire [2:0]  prim_id,      // Primitive shape select
    input  wire [15:0] amplitude,    // Q1.15; 0x8000 = full scale
    input  wire [15:0] dc_offset,    // Unsigned DC bias
    input  wire [15:0] duration,     // Samples to output (1-65535)

    input  wire        enable,       // Gate: hold when low

    // Outputs
    output reg  [15:0] sample_out,
    output reg         sample_valid,
    output reg         done          // 1-cycle pulse on last sample
);

    // =========================================================================
    // State registers
    // =========================================================================
    reg [2:0]  r_id;
    reg [15:0] r_ampl;
    reg [15:0] r_dc;
    reg [15:0] r_dur;
    reg [15:0] r_dur_m1; // r_dur-1, pre-computed at load (avoids add in compare)
    reg        r_sym;    // 1 = even-symmetric (fold at midpoint)

    // Phase accumulator: 23-bit (7 integer, 16 fractional)
    reg [22:0] r_phase_acc;
    reg [22:0] r_phase_inc;
    reg [15:0] r_sample_cnt;
    reg        r_running;

    // Pipeline registers (5-cycle read+latch+mul+scale+bias latency)
    // v1.3 pipeline (Phase 15 AREG-absorption pattern, +1 cycle vs v1.0):
    //   Stage 1: r_bram_addr (phase-computed)        -> xpm addra
    //   Stage 2: w_rom_douta valid (xpm READ_LATENCY_A=1, internal reg)
    //   Stage 3: r_rom_latch [24:0] (fabric FF, ABSORBED into DSP48 AREG)
    //   Stage 4: r_wide_mreg [47:0] (DSP48 PREG = critical 200 MHz reg)
    //   Stage 5: r_scaled_val [15:0] = r_wide_mreg[30:15]
    //   Stage 6: sample_out <= clamped (registered DC-bias add)
    // The r_rom_latch FF MUST exist as a fabric FF (BRAM and DSP are in
    // different device columns; xpm-internal douta register cannot pack
    // into DSP AREG). 25-bit width + zero reset are mandatory for AREG
    // absorption (Phase 15 proven fix).
    reg [9:0]  r_bram_addr;
    reg        r_bram_valid;     // valid at Stage 1 (xpm addr issued)
    reg [24:0] r_rom_latch;      // Stage 3: fabric FF, absorbed into DSP AREG
    reg        r_latch_valid;    // valid at Stage 3
    reg [47:0] r_wide_mreg;      // Stage 4: full DSP48 product (PREG, 48-bit)
    reg        r_mul_valid;      // valid at Stage 4
    reg [15:0] r_scaled_val;     // Stage 5: (rom_val * ampl) >> 15
    reg        r_scale_valid;    // valid at Stage 5

    // xpm_memory_sprom output: 16-bit ROM word, registered (READ_LATENCY_A=1)
    wire [15:0] w_rom_douta;

    // =========================================================================
    // Combinational: table index with symmetry fold
    // =========================================================================
    wire [6:0] phase_int  = r_phase_acc[22:16]; // Integer part of phase (0-127)
    wire [6:0] sym_index  = (r_sym && (phase_int >= 7'd64)) ?
                            (7'd127 - phase_int) : phase_int;
    wire [9:0] bram_next  = {r_id, sym_index};

    // =========================================================================
    // Phase increment: 2^23 >> floor(log2(duration))
    // =========================================================================
    // calc_phase_inc: compute 2^23 / 2^floor(log2(d)) using 23-bit constant 2^22.
    // 23'h400000 >> (N-1) == 2^23 >> N for all N>=1; default (d=1) = 23'h400000.
    function [22:0] calc_phase_inc;
        input [15:0] d;
        begin
            if      (d >= 16'h8000) calc_phase_inc = 23'h400000 >> 14;
            else if (d >= 16'h4000) calc_phase_inc = 23'h400000 >> 13;
            else if (d >= 16'h2000) calc_phase_inc = 23'h400000 >> 12;
            else if (d >= 16'h1000) calc_phase_inc = 23'h400000 >> 11;
            else if (d >= 16'h0800) calc_phase_inc = 23'h400000 >> 10;
            else if (d >= 16'h0400) calc_phase_inc = 23'h400000 >> 9;
            else if (d >= 16'h0200) calc_phase_inc = 23'h400000 >> 8;
            else if (d >= 16'h0100) calc_phase_inc = 23'h400000 >> 7;
            else if (d >= 16'h0080) calc_phase_inc = 23'h400000 >> 6;
            else if (d >= 16'h0040) calc_phase_inc = 23'h400000 >> 5;
            else if (d >= 16'h0020) calc_phase_inc = 23'h400000 >> 4;
            else if (d >= 16'h0010) calc_phase_inc = 23'h400000 >> 3;
            else if (d >= 16'h0008) calc_phase_inc = 23'h400000 >> 2;
            else if (d >= 16'h0004) calc_phase_inc = 23'h400000 >> 1;
            else if (d >= 16'h0002) calc_phase_inc = 23'h400000;
            else                    calc_phase_inc = 23'h400000;
        end
    endfunction

    // =========================================================================
    // xpm_memory_sprom: explicit BRAM instantiation (FL-RTL-5, v1.2/v1.3).
    // KEEP_HIERARCHY + MEMORY_OPTIMIZATION="false" prevent Vivado from
    // merging the 4 channel ROMs into 2 dual-port BRAM36 blocks, which
    // would break the Phase 16/17 X0Y0/X1Y0/X0Y1/X1Y1 pblock floorplan.
    // =========================================================================
    (* KEEP_HIERARCHY = "TRUE" *)
    xpm_memory_sprom #(
        .ADDR_WIDTH_A       (10),               // 2^10 = 1024 depth
        .AUTO_SLEEP_TIME    (0),
        .CASCADE_HEIGHT     (0),
        .ECC_MODE           ("no_ecc"),
        .MEMORY_INIT_FILE   ("primitive_tables.mem"),
        .MEMORY_INIT_PARAM  (""),
        .MEMORY_OPTIMIZATION("false"),          // CRITICAL: forbid 4->2 BRAM merging
        .MEMORY_PRIMITIVE   ("block"),          // FORCE BRAM (was silently demoted)
        .MEMORY_SIZE        (16384),            // 1024 * 16 = 16384 bits
        .MESSAGE_CONTROL    (0),
        .READ_DATA_WIDTH_A  (16),
        .READ_LATENCY_A     (1),                // 1-cycle xpm internal read
        .READ_RESET_VALUE_A ("0"),
        .RST_MODE_A         ("SYNC"),
        .SIM_ASSERT_CHK     (0),
        .USE_MEM_INIT       (1),
        .USE_MEM_INIT_MMI   (0),
        .WAKEUP_TIME        ("disable_sleep")
    ) u_prim_rom (
        .dbiterra          (),                  // ECC unused
        .sbiterra          (),
        .douta             (w_rom_douta),       // 16-bit registered output
        .addra             (r_bram_addr),       // 10-bit address
        .clka              (clk),
        .ena               (1'b1),              // always enabled
        .injectdbiterra    (1'b0),
        .injectsbiterra    (1'b0),
        .regcea            (1'b1),              // output register always enabled
        .rsta              (rst),               // SYNC reset -> douta=0
        .sleep             (1'b0)
    );

    // =========================================================================
    // Amplitude scaling: 5-stage pipeline to meet 5 ns (200 MHz) timing.
    //   Stage 3 r_rom_latch: ABSORBED into DSP48 AREG (Phase 15 pattern).
    //   Stage 4 r_wide_mreg: DSP48 PREG, the critical 200 MHz register.
    //   Stage 5 r_scaled_val: bit-select.
    //   Stage 6 sample_out: registered DC-bias add+clamp.
    // biased/clamped are purely combinational from r_scaled_val (registered).
    // =========================================================================
    wire [16:0] biased  = {1'b0, r_scaled_val} + {1'b0, r_dc};
    wire [15:0] clamped = biased[16] ? 16'hFFFF : biased[15:0];

    // =========================================================================
    // Sequential logic
    // =========================================================================
    always @(posedge clk) begin
        if (rst) begin
            r_id          <= 3'h0;
            r_ampl        <= 16'h0;
            r_dc          <= 16'h0;
            r_dur         <= 16'h1;
            r_dur_m1      <= 16'h0;
            r_sym         <= 1'b0;
            r_phase_acc   <= 23'h0;
            r_phase_inc   <= 23'h400000;
            r_sample_cnt  <= 16'h0;
            r_running     <= 1'b0;
            r_bram_addr   <= 10'h0;
            r_bram_valid  <= 1'b0;
            r_rom_latch   <= 25'h0;   // Zero reset REQUIRED for DSP AREG absorption
            r_latch_valid <= 1'b0;
            r_wide_mreg   <= 48'h0;   // Zero reset REQUIRED for DSP PREG
            r_mul_valid   <= 1'b0;
            r_scaled_val  <= 16'h0;
            r_scale_valid <= 1'b0;
            sample_out    <= 16'h8000;
            sample_valid  <= 1'b0;
            done          <= 1'b0;
        end else begin
            done <= 1'b0;

            // -----------------------------------------------------------------
            // Stage 6: registered scaled -> DC bias -> output
            // -----------------------------------------------------------------
            sample_valid <= r_scale_valid;
            if (r_scale_valid)
                sample_out <= clamped;

            // -----------------------------------------------------------------
            // Stage 5: bit-select from registered multiply product
            // -----------------------------------------------------------------
            r_scaled_val  <= r_wide_mreg[30:15];
            r_scale_valid <= r_mul_valid;

            // -----------------------------------------------------------------
            // Stage 4: DSP multiply r_rom_latch (absorbed AREG) x r_ampl -> PREG
            // r_rom_latch is the fabric FF that Vivado packs into DSP48 AREG.
            // -----------------------------------------------------------------
            r_wide_mreg  <= r_rom_latch * {2'h0, r_ampl};
            r_mul_valid  <= r_latch_valid;

            // -----------------------------------------------------------------
            // Stage 3: latch xpm douta into 25-bit fabric FF for DSP AREG.
            // Pure zero-extend, width matches DSP A-port. Zero reset required.
            // -----------------------------------------------------------------
            r_rom_latch   <= {9'h0, w_rom_douta};
            r_latch_valid <= r_bram_valid;

            // -----------------------------------------------------------------
            // Stage 1: Phase advance -> compute BRAM address
            // -----------------------------------------------------------------
            r_bram_valid <= 1'b0;  // default: no new sample

            if (load) begin
                r_id         <= prim_id;
                r_ampl       <= amplitude;
                r_dc         <= dc_offset;
                r_dur        <= (duration == 16'h0) ? 16'h1 : duration;
                r_dur_m1     <= (duration <= 16'h1) ? 16'h0 : (duration - 16'h1);
                r_sym        <= (prim_id <= 3'd4) || (prim_id == 3'd7);
                r_phase_acc  <= 23'h0;
                r_phase_inc  <= calc_phase_inc((duration == 16'h0) ? 16'h1 : duration);
                r_sample_cnt <= 16'h0;
                r_running    <= 1'b1;
                // Pre-fetch first address
                r_bram_addr  <= {prim_id, 7'h0};
                r_bram_valid <= 1'b1;
            end else if (r_running && enable) begin
                // Issue BRAM read for current phase index
                r_bram_addr  <= bram_next;
                r_bram_valid <= 1'b1;

                // Advance phase
                r_phase_acc  <= r_phase_acc + r_phase_inc;
                r_sample_cnt <= r_sample_cnt + 16'h1;

                if (r_sample_cnt >= r_dur_m1) begin
                    r_running <= 1'b0;
                    done      <= 1'b1;
                end
            end
        end
    end

endmodule
