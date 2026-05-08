//============================================================================
// Project:  UFIS_NA AWG System
// File:     dac_lvds_output.v
// Author:   Nils_Achermann
// Date:     2026-04-25
// Version:  1.2
// Change history:
//   1.2 (2026-04-25) — SELIQ I/Q mux polarity swap: seliq_tog=1 now selects I
//                       (matches MAX5898 SELIQP=high → IDAC core). Verified by
//                       offset-injection on bitstream sdr_seliq_100mhz_2026-04-25
//                       (CH0/CH2 changed when AXI offset injected into I-side,
//                        CH1/CH3 unchanged → previous polarity sent I-side data
//                        to Q DAC pin and vice-versa). See rtl/old_code/
//                        dac_lvds_output_v1.1_pre_seliq_swap_2026-04-25.v.
//
// Description:
//   DAC LVDS Output Interface for Phase 02.
//   Drives two MAX5898 DACs via LVDS_25 differential pairs using ODDR
//   primitives for DDR data output.
//
//   Architecture:
//     - 200 MHz DATACLK forwarded via ODDR (D1=1, D2=0) on clk_dataclk → OBUFDS
//     - SELIQ alternates I/Q per DATACLK half-cycle:
//         D1=0 (rising edge → SELIQ=0 → I channel selected)
//         D2=1 (falling edge → SELIQ=1 → Q channel selected)
//     - 16 data bits per DAC use ODDR (D1=I_data, D2=Q_data) → OBUFDS
//     - IOB=TRUE attribute packs all ODDRs into I/O blocks
//
//   Pin mapping matches constraints_lvds25.xdc (authoritative source).
//   Port names use dac1_*/dac2_* naming to align with XDC.
//
// Verification:
//   See sim/tb_phase02_dac_lvds.v
//============================================================================

`timescale 1ns / 1ps

module dac_lvds_output (
    input  wire        clk_200,          // 200 MHz data/SELIQ domain
    input  wire        clk_dataclk,      // 200 MHz DATACLK forwarding clock (90° shifted)
    input  wire        rst,              // Active-high synchronous reset

    // -----------------------------------------------------------------------
    // Sample inputs from waveform engine (200 MHz domain)
    // -----------------------------------------------------------------------
    input  wire [15:0] dac_a_i_data,    // DAC A — I channel sample
    input  wire [15:0] dac_a_q_data,    // DAC A — Q channel sample
    input  wire [15:0] dac_b_i_data,    // DAC B — I channel sample
    input  wire [15:0] dac_b_q_data,    // DAC B — Q channel sample

    // -----------------------------------------------------------------------
    // LVDS outputs — DAC 1 (Bank 34)  [XDC naming: dac1_*]
    // -----------------------------------------------------------------------
    output wire        dac1_dataclk_p,  // T11
    output wire        dac1_dataclk_n,  // T10
    output wire [15:0] dac1_d_p,        // D[15:0] positive
    output wire [15:0] dac1_d_n,        // D[15:0] negative
    output wire        dac1_seliq_p,    // V13
    output wire        dac1_seliq_n,    // U13

    // -----------------------------------------------------------------------
    // LVDS outputs — DAC 2 (Bank 35)  [XDC naming: dac2_*]
    // -----------------------------------------------------------------------
    output wire        dac2_dataclk_p,  // C20
    output wire        dac2_dataclk_n,  // B20
    output wire [15:0] dac2_d_p,        // D[15:0] positive
    output wire [15:0] dac2_d_n,        // D[15:0] negative
    output wire        dac2_seliq_p,    // D18
    output wire        dac2_seliq_n,    // E17

    // -----------------------------------------------------------------------
    // Debug outputs (read via AXI in Phase 04)
    // -----------------------------------------------------------------------
    output wire [15:0] debug_last_i_a,  // Last I sample sent to DAC A
    output wire [15:0] debug_last_q_a   // Last Q sample sent to DAC A
);

    // =========================================================================
    // Debug registers (capture last I/Q sent)
    // =========================================================================
    reg [15:0] dbg_i_a;
    reg [15:0] dbg_q_a;

    always @(posedge clk_200) begin
        if (rst) begin
            dbg_i_a <= 16'h0000;
            dbg_q_a <= 16'h0000;
        end else begin
            dbg_i_a <= dac_a_i_data;
            dbg_q_a <= dac_a_q_data;
        end
    end

    assign debug_last_i_a = dbg_i_a;
    assign debug_last_q_a = dbg_q_a;

    // =========================================================================
    // VIVADO 12-1411 P/N SWAP COMPENSATION — added 2026-04-24
    //
    // The carrier board routes LVDS pairs with P/N swapped vs the Xilinx silicon
    // orientation for 58 of 68 DAC pins. Our XDC assigns e.g. `dac1_d_p[15]` to
    // ball T15 (which the carrier wires to DAC's D15_P input) but T15 is LVDS_5_N
    // silicon — Vivado cannot honor the constraint (issues critical warning
    // 12-1411) and places the port on the sibling ball T14 (LVDS_5_P silicon).
    // T14 is wired to DAC's D15_N input, so our logical bit ends up inverted
    // at the DAC pin pair.
    //
    // We compensate by XORing each DAC-data bus with a per-chip invert mask
    // derived from post-placement io_placed.rpt analysis:
    //   DAC1: bits [2, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15] are placement-
    //         inverted.  Mask = 16'hFFE4.
    //   DAC2: bits [1..15] are placement-inverted.  Mask = 16'hFFFE.
    //
    // SELIQ P/N is also swapped by Vivado, but the ODDR pattern used in this
    // module (D1=0 rising edge for "I channel") already maps correctly to the
    // datasheet convention (SELIQP logic-high → I channel) after the Vivado
    // swap, so no extra inversion is needed on SELIQ.
    //
    // DATACLK pairs are not swapped by Vivado (our XDC put P on LVDS_P), so
    // no compensation needed there.
    //
    // If a future XDC revision places the constraints to match Xilinx silicon
    // orientation (and we stop fighting 12-1411), these masks should be
    // re-derived from the new io_placed.rpt.
    // =========================================================================
    localparam [15:0] DAC1_INVERT_MASK = 16'hFFE4;
    localparam [15:0] DAC2_INVERT_MASK = 16'hFFFE;

    // Register the XOR outputs in their OWN pipeline stage, clocked from
    // clk_200. This makes each `*_fixed_r` a plain register whose value
    // Vivado can pack into the IOB-input flop (D1/D2 of the ODDR). Without
    // this registration, the XOR lived in fabric upstream of the ODDR's
    // D input, and the IOB=TRUE attribute could not pack the ODDR cleanly
    // → placement spread → critical paths collapsed (post-physopt WNS
    // went to −0.99 ns). With this change, the XOR is one cycle of
    // additional pipeline latency on the DAC data path, which is invisible
    // to the analog output (every channel is delayed by the same 5 ns).
    (* keep = "true" *) reg [15:0] dac_a_i_fixed_r;
    (* keep = "true" *) reg [15:0] dac_a_q_fixed_r;
    (* keep = "true" *) reg [15:0] dac_b_i_fixed_r;
    (* keep = "true" *) reg [15:0] dac_b_q_fixed_r;
    always @(posedge clk_200) begin
        if (rst) begin
            dac_a_i_fixed_r <= 16'h0000;
            dac_a_q_fixed_r <= 16'h0000;
            dac_b_i_fixed_r <= 16'h0000;
            dac_b_q_fixed_r <= 16'h0000;
        end else begin
            dac_a_i_fixed_r <= dac_a_i_data ^ DAC1_INVERT_MASK;
            dac_a_q_fixed_r <= dac_a_q_data ^ DAC1_INVERT_MASK;
            dac_b_i_fixed_r <= dac_b_i_data ^ DAC2_INVERT_MASK;
            dac_b_q_fixed_r <= dac_b_q_data ^ DAC2_INVERT_MASK;
        end
    end

    // =========================================================================
    // SELIQ TOGGLE — 100 MHz square wave, datasheet-compliant for MAX5898
    // ADDED 2026-04-25 per multi-agent debug consensus.
    //
    // The MAX5898 datasheet (manuals_and_theses/MAX5898.pdf, reg 02h Bit 4
    // lines 1457-1460, plus "Data Input Port" lines 1500-1507) specifies
    // SINGLE-EDGE latching: each DATACLK rising-edge (or falling per bit[4])
    // latches ONE sample, with SELIQP state at that edge selecting whether
    // the sample goes to IDAC (SELIQP=1) or QDAC (SELIQP=0).
    //
    // For per-channel rate fDATA = ½ × fDATACLK with both channels updated,
    // SELIQ MUST toggle every clk_200 cycle (i.e. 100 MHz, period = 10 ns)
    // so that consecutive rising DATACLK edges see opposite SELIQ states
    // and alternate channels get latched.
    //
    // Previous bug (until 2026-04-25): SELIQ ODDR was driven with constant
    // D1=0, D2=1 producing a 200 MHz square wave. Both DATACLK edges and
    // both SELIQ edges had the SAME phase relationship every clk_200
    // cycle → SELIQ was in the SAME state at every rising DATACLK edge →
    // only ONE of {I, Q} ever latched. The other channel froze at whatever
    // bus state existed at boot, producing the observed `0V / -10V / 0V /
    // +5V` stuck pattern that didn't respond to AXI offset writes.
    //
    // Fix: use a toggle FF clocked by clk_200, output the SAME value on
    // both halves of the clk_200 cycle via ODDR D1=D2=seliq_tog. SELIQ now
    // toggles ONCE per clk_200 cycle = 100 MHz square wave.
    // =========================================================================
    reg seliq_tog;
    always @(posedge clk_200) begin
        if (rst) seliq_tog <= 1'b0;
        else     seliq_tog <= ~seliq_tog;
    end

    // =========================================================================
    // DATA 2:1 MUX — alternate I and Q each clk_200 cycle (SDR, not DDR)
    // The data ODDR will be driven D1=D2=mux_out so the same sample is held
    // for the entire 5 ns clk_200 cycle. On consecutive rising DATACLK edges,
    // mux_out alternates between I and Q (because seliq_tog toggles), so
    // each DATACLK rising edge presents fresh data for whichever channel
    // SELIQ is currently selecting.
    //
    // POLARITY (corrected 2026-04-25 from on-board offset-injection scope test):
    //   An earlier assumption was that the carrier P/N swap on the SELIQ pair flipped
    //   the polarity at the chip. On this hardware it does NOT. With the
    //   previous polarity (`seliq_tog ? Q : I`), every offset written to the
    //   logical I channel appeared on the Q core's BNC and vice versa — both
    //   I cores read 0V on the scope. Correct mapping:
    //
    //     seliq_tog=1 → SELIQ at the FPGA pin is HIGH → SELIQP at the chip is
    //                   HIGH → datasheet says chip latches into IDAC → we put
    //                   I sample on the data bus.
    //     seliq_tog=0 → SELIQ at the FPGA pin is LOW  → SELIQP at the chip is
    //                   LOW  → chip latches into QDAC → we put Q on the bus.
    //
    //   This polarity was verified by an offset-injection test on bitstream
    //   sdr_seliq_100mhz_2026-04-25 (engine off; gain_offset adder injected
    //   AXI offset directly onto the bus when sample_in=0). With the previous
    //   ternary, ch0/ch2 (logical I, +FS / +half offsets) read 0V at their
    //   BNCs while ch1/ch3 (logical Q, negative offsets that should clamp to
    //   0 in gain_offset) read +9V / +4.5V — exactly the inverse of the
    //   predicted unsigned-clamp pattern, proving I and Q were silently
    //   swapped at the SELIQ mux.
    // =========================================================================
    wire [15:0] dac_a_mux = seliq_tog ? dac_a_i_fixed_r : dac_a_q_fixed_r;
    wire [15:0] dac_b_mux = seliq_tog ? dac_b_i_fixed_r : dac_b_q_fixed_r;

    // =========================================================================
    // Internal wires for ODDR outputs before OBUFDS
    // =========================================================================
    wire        dac1_dclk_int;
    wire        dac1_seliq_int;
    wire [15:0] dac1_data_int;

    wire        dac2_dclk_int;
    wire        dac2_seliq_int;
    wire [15:0] dac2_data_int;

    // =========================================================================
    // DAC 1 — DATACLK  (T11 / T10)
    // ODDR D1=1, D2=0 → clock copy phase-aligned with data
    // =========================================================================
    (* IOB = "TRUE" *)
    ODDR #(
        .DDR_CLK_EDGE ("SAME_EDGE"),
        .INIT         (1'b0),
        .SRTYPE       ("SYNC")
    ) oddr_dclk_1 (
        .Q  (dac1_dclk_int),
        .C  (clk_dataclk),
        .CE (1'b1),
        .D1 (1'b1),      // High on rising edge
        .D2 (1'b0),      // Low  on falling edge  →  clock waveform
        .R  (rst),
        .S  (1'b0)
    );

    OBUFDS #(.IOSTANDARD("LVDS_25")) obuf_dclk_1 (
        .I  (dac1_dclk_int),
        .O  (dac1_dataclk_p),
        .OB (dac1_dataclk_n)
    );

    // =========================================================================
    // DAC 1 — SELIQ  (V13 / U13) — 100 MHz toggle (datasheet-compliant)
    // D1 = D2 = seliq_tog → constant per clk_200 cycle, toggles each cycle
    // SELIQ goes 0,1,0,1,... per clk_200 → 100 MHz square wave at the pin
    // =========================================================================
    (* IOB = "TRUE" *)
    ODDR #(
        .DDR_CLK_EDGE ("SAME_EDGE"),
        .INIT         (1'b0),
        .SRTYPE       ("SYNC")
    ) oddr_seliq_1 (
        .Q  (dac1_seliq_int),
        .C  (clk_200),
        .CE (1'b1),
        .D1 (seliq_tog),    // 100 MHz toggle: high for whole clk_200 cycle
        .D2 (seliq_tog),    //                  alternates between cycles
        .R  (rst),
        .S  (1'b0)
    );

    OBUFDS #(.IOSTANDARD("LVDS_25")) obuf_seliq_1 (
        .I  (dac1_seliq_int),
        .O  (dac1_seliq_p),
        .OB (dac1_seliq_n)
    );

    // =========================================================================
    // DAC 1 — Data Bus D[15:0] — SDR via 2:1 mux (datasheet-compliant)
    // D1 = D2 = dac_a_mux[i] → bus holds same value for whole clk_200 cycle
    // dac_a_mux alternates I/Q each clk_200 cycle, in lockstep with SELIQ.
    // Net effect: each DATACLK rising edge presents the correct sample for
    // the channel SELIQ is selecting that cycle.
    // =========================================================================
    genvar i;
    generate
        for (i = 0; i < 16; i = i + 1) begin : gen_dac1_data
            (* IOB = "TRUE" *)
            ODDR #(
                .DDR_CLK_EDGE ("SAME_EDGE"),
                .INIT         (1'b0),
                .SRTYPE       ("SYNC")
            ) oddr_data_1 (
                .Q  (dac1_data_int[i]),
                .C  (clk_200),
                .CE (1'b1),
                .D1 (dac_a_mux[i]),  // SDR: same value both halves of clk_200
                .D2 (dac_a_mux[i]),
                .R  (rst),
                .S  (1'b0)
            );

            OBUFDS #(.IOSTANDARD("LVDS_25")) obuf_data_1 (
                .I  (dac1_data_int[i]),
                .O  (dac1_d_p[i]),
                .OB (dac1_d_n[i])
            );
        end
    endgenerate

    // =========================================================================
    // DAC 2 — DATACLK  (C20 / B20)
    // =========================================================================
    (* IOB = "TRUE" *)
    ODDR #(
        .DDR_CLK_EDGE ("SAME_EDGE"),
        .INIT         (1'b0),
        .SRTYPE       ("SYNC")
    ) oddr_dclk_2 (
        .Q  (dac2_dclk_int),
        .C  (clk_dataclk),
        .CE (1'b1),
        .D1 (1'b1),
        .D2 (1'b0),
        .R  (rst),
        .S  (1'b0)
    );

    OBUFDS #(.IOSTANDARD("LVDS_25")) obuf_dclk_2 (
        .I  (dac2_dclk_int),
        .O  (dac2_dataclk_p),
        .OB (dac2_dataclk_n)
    );

    // =========================================================================
    // DAC 2 — SELIQ  (D18 / E17) — 100 MHz toggle (matches DAC1 scheme)
    // =========================================================================
    (* IOB = "TRUE" *)
    ODDR #(
        .DDR_CLK_EDGE ("SAME_EDGE"),
        .INIT         (1'b0),
        .SRTYPE       ("SYNC")
    ) oddr_seliq_2 (
        .Q  (dac2_seliq_int),
        .C  (clk_200),
        .CE (1'b1),
        .D1 (seliq_tog),
        .D2 (seliq_tog),
        .R  (rst),
        .S  (1'b0)
    );

    OBUFDS #(.IOSTANDARD("LVDS_25")) obuf_seliq_2 (
        .I  (dac2_seliq_int),
        .O  (dac2_seliq_p),
        .OB (dac2_seliq_n)
    );

    // =========================================================================
    // DAC 2 — Data Bus D[15:0]
    // =========================================================================
    generate
        for (i = 0; i < 16; i = i + 1) begin : gen_dac2_data
            (* IOB = "TRUE" *)
            ODDR #(
                .DDR_CLK_EDGE ("SAME_EDGE"),
                .INIT         (1'b0),
                .SRTYPE       ("SYNC")
            ) oddr_data_2 (
                .Q  (dac2_data_int[i]),
                .C  (clk_200),
                .CE (1'b1),
                .D1 (dac_b_mux[i]),  // SDR: same value on both halves; mux alternates I/Q each cycle
                .D2 (dac_b_mux[i]),
                .R  (rst),
                .S  (1'b0)
            );

            OBUFDS #(.IOSTANDARD("LVDS_25")) obuf_data_2 (
                .I  (dac2_data_int[i]),
                .O  (dac2_d_p[i]),
                .OB (dac2_d_n[i])
            );
        end
    endgenerate

endmodule
