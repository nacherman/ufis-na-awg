//============================================================================
// Project:  UFIS_NA AWG System
// File:     cordic_sincos.v
// Author:   Nils_Achermann
// Date:     2026-03-28
// Version:  2.2
//
// Description:
//   BRAM-based sin/cos lookup table replacing 16-stage CORDIC pipeline.
//   Uses a 4096-entry quarter-wave sine table in dual-port BRAM.
//   Quadrant symmetry provides full 360-degree coverage.
//
//   Input:  32-bit unsigned phase (0 = 0 deg, 2^32 = 360 deg)
//   Output: 16-bit signed sin and cos
//   Throughput: 1 result/cycle at 200 MHz after 4-cycle latency.
//
//   v2.1 (2026-04-22): Added address pre-register (sin_addr_r/cos_addr_r)
//   before BRAM Stage 1. This breaks the CARRY4 chain (from 4096-idx mirror
//   computation) off the BRAM address critical path, restoring WNS >= 0.
//   Latency increased from 3 to 4 cycles. sine_engine.v updated accordingly.
//
//   v2.2 (2026-04-22): Two fixes for BRAM timing and sharing issues.
//   (1) (* keep_hierarchy = "soft" *) on module: prevents Vivado synthesis
//   from merging the identical sin_table ROM contents of ch0+ch1 onto one
//   shared RAMB36 pair (and ch2+ch3 onto another). Without this, ch1 routes
//   its CARRY4 address chain 24+ columns to ch0's BRAM — the worst critical
//   path at WNS=-0.337 ns. With independent BRAMs per channel, each address
//   chain routes locally (< 2 columns), eliminating cross-chip routing.
//   Note: "soft" (not "yes") allows implementation to freely place cells
//   across hierarchy boundaries. "yes" caused Place 46-13 placer failure at
//   91% SLICE utilization because cells could not be legally relocated.
//   "soft" prevents synthesis ROM deduplication while removing the
//   implementation-level hierarchy placement constraint.
//   (2) (* dont_touch = "true" *) on sin_addr_r/cos_addr_r: prevents Vivado
//   from absorbing these registers into BRAM ADDRREG. ADDRREG setup time is
//   -0.566 ns (vs FDRE -0.200 ns); keeping them as FDRE saves 0.366 ns on
//   the CARRY4->register path. DOB_REG pattern on output (sin_bram_r, sin_raw)
//   is unaffected (dont_touch is on the INPUT register, not the output).
//   Guardian approval: 2026-04-22. See TIMING_CLOSURE_LEARNINGS.md.
//
//   v2.0 rationale: CORDIC pipeline used 1,037 LUT per instance (4,148
//   total for 4 channels = 27% of XC7Z010). At 86% LUT utilization,
//   routing congestion caused WNS = -1.748 ns. This BRAM LUT uses ~20
//   LUT per instance, saving ~4,000 LUT total and reducing utilization
//   from 86% to ~63%, which should relieve routing and close timing.
//
//   Resources: 1 BRAM36 (dual-port 4Kx16 ROM), ~20 LUT, ~40 FF
//   Precision: 12-bit phase resolution (0.022 deg), 16-bit amplitude
//   SFDR: ~72 dB (adequate for general-purpose AWG)
//
// License:  Proprietary -- All rights reserved
//============================================================================
`timescale 1ns / 1ps

// TIMING-CRITICAL: keep_hierarchy="soft" prevents synthesis from merging this
// module's sin_table BRAM ROM with other cordic_sincos instances. Without this,
// Vivado deduplicates identical ROMs across ch0+ch1 and ch2+ch3, forcing ch1/ch3
// address paths to route 24+ columns cross-chip (WNS=-0.337 ns root cause).
// "soft" (not "yes"): synthesis keeps hierarchy (prevents ROM dedup), but
// implementation may freely place cells — fixes Place 46-13 at 91% SLICE util.
// Guardian approval: 2026-04-22. See TIMING_CLOSURE_LEARNINGS.md.
(* keep_hierarchy = "soft" *) module cordic_sincos #(
    parameter STAGES = 16,  // Kept for interface compatibility (unused)
    parameter WIDTH  = 18   // Kept for interface compatibility (unused)
) (
    input  wire        clk,
    input  wire        rst_n,     // Synchronous active-low reset

    // === Input ===
    input  wire [31:0] phase_in,      // Unsigned phase (0 = 0 deg, 2^32 = 360 deg)
    input  wire        valid_in,

    // === Output ===
    output wire signed [15:0] sin_out, // Signed 16-bit sine
    output wire signed [15:0] cos_out, // Signed 16-bit cosine
    output wire        valid_out
);

    // =========================================================================
    // Quarter-wave sine table: 4096 x 16-bit unsigned (0..32767)
    // sin_table[i] = round(32767 * sin(pi/2 * i/4096)) for i = 0..4095
    // Dual-port BRAM: port A reads sin value, port B reads cos value.
    // =========================================================================
    (* rom_style = "block" *) reg [15:0] sin_table [0:4095];
    initial $readmemh("quarter_sine_4k.mem", sin_table);

    // =========================================================================
    // Address computation (combinational from phase_in)
    //
    // Quadrant mapping:
    //   phase_in[31:30] = quadrant (00=Q1, 01=Q2, 10=Q3, 11=Q4)
    //   phase_in[29:18] = 12-bit index within quarter (0..4095)
    //
    // For sin:
    //   Q1(0-90):   +table[idx]
    //   Q2(90-180): +table[4096-idx]   (mirror; idx==0 -> table[4095])
    //   Q3(180-270):-table[idx]
    //   Q4(270-360):-table[4096-idx]   (mirror; idx==0 -> table[4095])
    //
    // For cos = sin(phase + 90):
    //   Q1: +table[4096-idx]   (idx==0 -> table[4095])
    //   Q2: -table[idx]
    //   Q3: -table[4096-idx]   (idx==0 -> table[4095])
    //   Q4: +table[idx]
    //
    // Mirror condition: quadrant[0] (bit 30)
    // Sin negate: quadrant[1] (bit 31)
    // Cos negate: quadrant[1] ^ quadrant[0]
    //
    // Why 4096-idx (not 4095-idx): A quarter-wave table of 4096 entries
    // maps angles theta_k = (pi/2) * k/4096 for k=0..4095. The mirror in
    // Q2/Q4 is about theta = pi/2, which corresponds to k=4096 (one past
    // the last stored entry). So the correct mirror index is 4096-idx.
    // A bug using 4095-idx introduces a 1-LSB phase offset that shows up
    // in cos as up to ~11-LSB amplitude error near theta=pi/4 where the
    // local slope is largest (~12.57 LSB/index).
    //
    // Boundary (idx==0): 4096-0 = 4096, which lies outside the 0..4095
    // table range. sin(pi/2) = 1 = table[4095] (max ~32767), so clamp
    // idx_mir to 4095 when idx==0. This preserves correct behavior at
    // the exact quadrant boundaries (phase = pi/2, pi, 3*pi/2).
    // =========================================================================
    wire        mirror  = phase_in[30];
    wire [11:0] idx     = phase_in[29:18];
    // Conditional handles the boundary: at idx==0, 4096-0=4096 would wrap
    // to 0 in 12 bits, giving table[0]=0 instead of the correct table[4095].
    // The 13-bit subtract prevents truncation warnings; the [11:0] slice
    // takes the low bits (safe because idx>0 guarantees result fits in 12 bits).
    wire [12:0] idx_mir_raw = 13'd4096 - {1'b0, idx};
    wire [11:0] idx_mir     = (idx == 12'd0) ? 12'd4095 : idx_mir_raw[11:0];

    wire sin_neg = phase_in[31];
    wire cos_neg = phase_in[31] ^ phase_in[30];

    // =========================================================================
    // TIMING-CRITICAL: Pre-register BRAM addresses (Stage 0).
    //
    // The 13-bit subtraction (idx_mir_raw) + boundary MUX (idx_mir) forms a
    // CARRY4 chain that, when fed directly into the BRAM address port, pushes
    // the phase_in→BRAM path 260 ps past the 200 MHz budget (WNS = -0.260 ns).
    //
    // Registering sin_addr_r/cos_addr_r makes the computation register-to-
    // register, freeing the placer to position the CARRY4 chain near phase_in
    // registers rather than near the BRAM columns. The BRAM Stage 1 now sees
    // a stable registered address with no combinational overhead.
    //
    // DOB_REG pattern is PRESERVED: Stage 1 (sin_bram_r) and Stage 2 (sin_raw)
    // remain as the two output register stages — neither has reset or dont_touch.
    // Total latency: 4 cycles (Stage 0 addr_r + Stage 1 BRAM + Stage 2 DOB_REG
    // + Stage 3 quadrant correct). Valid/sign pipelines extended to 3 stages.
    //
    // See TIMING_CLOSURE_LEARNINGS.md Rule 1. Guardian approval: 2026-04-22.
    // =========================================================================
    // TIMING-CRITICAL: dont_touch prevents Vivado from absorbing sin_addr_r/cos_addr_r
    // into BRAM ADDRREG (internal address register). ADDRREG setup time = -0.566 ns vs
    // FDRE setup = -0.200 ns — keeping as standalone FDRE saves 0.366 ns on the
    // CARRY4->register path. DOB_REG on output (sin_bram_r, sin_raw) is unaffected.
    // Rule 2 + v2.2: dont_touch valid at 64-67% LUT (no fanout concern on addr register).
    (* dont_touch = "true" *) reg [11:0] sin_addr_r;
    (* dont_touch = "true" *) reg [11:0] cos_addr_r;

    always @(posedge clk) begin
        // No reset on address registers (consistent with DOB_REG pattern philosophy)
        sin_addr_r <= mirror ? idx_mir : idx;
        cos_addr_r <= mirror ? idx     : idx_mir;
    end

    // =========================================================================
    // BRAM dual-port read (DOB_REG 2-stage pattern — unchanged from v2.0)
    //
    // Stage 1: BRAM array read from PRE-REGISTERED address (no combinational
    //          logic on BRAM address input — CARRY4 path now terminates at addr_r)
    // Stage 2: Output register (DOB_REG merge target, no reset, no dont_touch)
    // =========================================================================
    reg [15:0] sin_bram_r, sin_raw;
    reg [15:0] cos_bram_r, cos_raw;

    always @(posedge clk) begin
        sin_bram_r <= sin_table[sin_addr_r];  // Stage 1 (registered address)
        sin_raw    <= sin_bram_r;              // Stage 2 (DOB_REG merge target)
    end

    always @(posedge clk) begin
        cos_bram_r <= sin_table[cos_addr_r];  // Stage 1 (registered address)
        cos_raw    <= cos_bram_r;              // Stage 2 (DOB_REG merge target)
    end

    // =========================================================================
    // Pipeline: track quadrant and valid through BRAM latency
    // 3 delay stages: Stage 0 (addr_r) + Stage 1 (BRAM) + Stage 2 (DOB_REG)
    // sign/valid must arrive aligned with sin_raw/cos_raw at Stage 3 output.
    // =========================================================================
    reg       sin_neg_d1, sin_neg_d2, sin_neg_d3;
    reg       cos_neg_d1, cos_neg_d2, cos_neg_d3;
    reg       valid_d1,   valid_d2,   valid_d3;

    always @(posedge clk) begin
        if (!rst_n) begin
            sin_neg_d1 <= 1'b0;  sin_neg_d2 <= 1'b0;  sin_neg_d3 <= 1'b0;
            cos_neg_d1 <= 1'b0;  cos_neg_d2 <= 1'b0;  cos_neg_d3 <= 1'b0;
            valid_d1   <= 1'b0;  valid_d2   <= 1'b0;  valid_d3   <= 1'b0;
        end else begin
            sin_neg_d1 <= sin_neg;   sin_neg_d2 <= sin_neg_d1;  sin_neg_d3 <= sin_neg_d2;
            cos_neg_d1 <= cos_neg;   cos_neg_d2 <= cos_neg_d1;  cos_neg_d3 <= cos_neg_d2;
            valid_d1   <= valid_in;  valid_d2   <= valid_d1;     valid_d3   <= valid_d2;
        end
    end

    // =========================================================================
    // Quadrant correction + output register (Stage 3)
    //
    // At this point:
    //   sin_raw/cos_raw = unsigned table values (0..32767)
    //   sin_neg_d3/cos_neg_d3 = negate flags aligned with BRAM output
    //   (3 delay stages: addr_r Stage 0 + BRAM Stage 1 + DOB_REG Stage 2)
    //
    // Correction: negate if in negative quadrant, else pass through.
    // Output is signed 16-bit: -32767 to +32767 (not full -32768).
    // =========================================================================
    reg signed [15:0] sin_out_r, cos_out_r;
    reg valid_out_r;

    always @(posedge clk) begin
        if (!rst_n) begin
            sin_out_r  <= 16'sh0;
            cos_out_r  <= 16'sh0;
            valid_out_r <= 1'b0;
        end else begin
            sin_out_r  <= sin_neg_d3 ? -$signed({1'b0, sin_raw[14:0]})
                                     :  $signed({1'b0, sin_raw[14:0]});
            cos_out_r  <= cos_neg_d3 ? -$signed({1'b0, cos_raw[14:0]})
                                     :  $signed({1'b0, cos_raw[14:0]});
            valid_out_r <= valid_d3;
        end
    end

    assign sin_out  = sin_out_r;
    assign cos_out  = cos_out_r;
    assign valid_out = valid_out_r;

endmodule
