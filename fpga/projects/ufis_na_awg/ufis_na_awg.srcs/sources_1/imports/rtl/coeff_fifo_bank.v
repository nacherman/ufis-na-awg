//============================================================================
// Project:  UFIS_NA AWG System
// File:     coeff_fifo_bank.v
// Author:   Nils_Achermann
// Date:     2026-03-20
// Version:  1.0
//
// Description:
//   Phase 07: 4-channel coefficient FIFO bank with AXI-Stream demuxer.
//   Instantiates 4 x coeff_fifo (one per waveform channel).
//
//   AXI-Stream input (from AXI DMA MM2S output) is demultiplexed to the
//   target channel FIFO based on the ch_sel[1:0] sideband control signal.
//   ch_sel is driven from the DMA_CTRL AXI register (dma_ctrl_out[1:0]),
//   and must be stable for the duration of each DMA transfer (the ARM
//   firmware sets ch_sel before starting the DMA, then waits for
//   completion before changing it).
//
//   AXI-Stream handshake:
//     Transfer occurs when BOTH s_axis_tvalid AND s_axis_tready.
//     s_axis_tready deasserts if the selected FIFO is full (back-pressure).
//     DMA MM2S pauses automatically when tready is low.
//
//   Write domain: 100 MHz (from DMA engine, same as AXI clock).
//   Read domain:  200 MHz (evaluator/instruction-decoder clock).
//   Each FIFO: 512 x 64-bit = 4 KB, 1 x 36Kb BRAM.
//   Total BRAM: 4 x 36Kb = 4 BRAM blocks.
//
//   Almost-empty (prog_empty) threshold: 64 entries.
//   Underrun counters: per-channel, 16-bit saturating, in 200 MHz domain.
//   Debug: per-channel write-side fill level (100 MHz) for AXI readback.
//
// Dependencies:  coeff_fifo.v (Phase 07)
// License:  Proprietary -- All rights reserved
//============================================================================
`timescale 1ns / 1ps

module coeff_fifo_bank (
    // -------------------------------------------------------------------------
    // Clocks and reset
    // -------------------------------------------------------------------------
    input  wire        wr_clk,         // 100 MHz AXI clock (write side)
    input  wire        rd_clk,         // 200 MHz evaluator clock (read side)
    input  wire        rst,            // Active-high asynchronous reset

    // -------------------------------------------------------------------------
    // AXI-Stream slave -- from DMA MM2S output (100 MHz / wr_clk domain)
    // -------------------------------------------------------------------------
    input  wire [63:0] s_axis_tdata,
    input  wire        s_axis_tvalid,
    output wire        s_axis_tready,
    // tkeep and tlast are accepted but not used (64-bit aligned transfers)

    // -------------------------------------------------------------------------
    // Channel select sideband (100 MHz domain, from DMA_CTRL register)
    // Must be stable throughout each DMA transfer.
    // -------------------------------------------------------------------------
    input  wire [1:0]  ch_sel,

    // -------------------------------------------------------------------------
    // Per-channel read interface -- 200 MHz evaluator domain
    // -------------------------------------------------------------------------
    output wire [63:0] ch0_rd_data,
    input  wire        ch0_rd_en,
    output wire        ch0_empty,
    output wire        ch0_prog_empty,

    output wire [63:0] ch1_rd_data,
    input  wire        ch1_rd_en,
    output wire        ch1_empty,
    output wire        ch1_prog_empty,

    output wire [63:0] ch2_rd_data,
    input  wire        ch2_rd_en,
    output wire        ch2_empty,
    output wire        ch2_prog_empty,

    output wire [63:0] ch3_rd_data,
    input  wire        ch3_rd_en,
    output wire        ch3_empty,
    output wire        ch3_prog_empty,

    // -------------------------------------------------------------------------
    // Full flags -- 100 MHz write domain (for AXI status register)
    // -------------------------------------------------------------------------
    output wire [3:0]  ch_full,

    // -------------------------------------------------------------------------
    // Write-side fill levels -- 100 MHz domain (AXI debug readback)
    // 10 bits: 0..512 entries
    // -------------------------------------------------------------------------
    output wire [9:0]  ch0_wr_level,
    output wire [9:0]  ch1_wr_level,
    output wire [9:0]  ch2_wr_level,
    output wire [9:0]  ch3_wr_level,

    // -------------------------------------------------------------------------
    // Underrun error counters -- 200 MHz domain
    // -------------------------------------------------------------------------
    input  wire [3:0]  clear_errors,   // Per-channel clear (200 MHz domain)
    output wire [15:0] ch0_underrun,
    output wire [15:0] ch1_underrun,
    output wire [15:0] ch2_underrun,
    output wire [15:0] ch3_underrun
);

    // =========================================================================
    // AXI-Stream demuxer
    //
    // tready: back-pressure based on selected FIFO full flag.
    // A transfer (xfer) occurs when tvalid & tready simultaneously.
    // Write enables are one-hot decoded from ch_sel.
    //
    // Note: ch_full is in the write (100 MHz) clock domain -- same domain as
    // s_axis_* signals, so no CDC is needed here.
    // =========================================================================
    wire selected_full;
    assign selected_full = (ch_sel == 2'd0) ? ch_full[0] :
                           (ch_sel == 2'd1) ? ch_full[1] :
                           (ch_sel == 2'd2) ? ch_full[2] : ch_full[3];

    assign s_axis_tready = ~selected_full;

    wire xfer;
    assign xfer = s_axis_tvalid & ~selected_full;

    wire [3:0] fifo_wr_en;
    assign fifo_wr_en[0] = xfer & (ch_sel == 2'd0);
    assign fifo_wr_en[1] = xfer & (ch_sel == 2'd1);
    assign fifo_wr_en[2] = xfer & (ch_sel == 2'd2);
    assign fifo_wr_en[3] = xfer & (ch_sel == 2'd3);

    // =========================================================================
    // 4 x coeff_fifo instances (1 BRAM each, 4 BRAM total)
    // =========================================================================
    coeff_fifo u_fifo0 (
        .rst            (rst),
        .wr_clk         (wr_clk),
        .wr_en          (fifo_wr_en[0]),
        .wr_data        (s_axis_tdata),
        .full           (ch_full[0]),
        .wr_level       (ch0_wr_level),
        .rd_clk         (rd_clk),
        .rd_en          (ch0_rd_en),
        .rd_data        (ch0_rd_data),
        .empty          (ch0_empty),
        .prog_empty     (ch0_prog_empty),
        .rd_level       (),
        .clear_errors   (clear_errors[0]),
        .underrun_count (ch0_underrun)
    );

    coeff_fifo u_fifo1 (
        .rst            (rst),
        .wr_clk         (wr_clk),
        .wr_en          (fifo_wr_en[1]),
        .wr_data        (s_axis_tdata),
        .full           (ch_full[1]),
        .wr_level       (ch1_wr_level),
        .rd_clk         (rd_clk),
        .rd_en          (ch1_rd_en),
        .rd_data        (ch1_rd_data),
        .empty          (ch1_empty),
        .prog_empty     (ch1_prog_empty),
        .rd_level       (),
        .clear_errors   (clear_errors[1]),
        .underrun_count (ch1_underrun)
    );

    coeff_fifo u_fifo2 (
        .rst            (rst),
        .wr_clk         (wr_clk),
        .wr_en          (fifo_wr_en[2]),
        .wr_data        (s_axis_tdata),
        .full           (ch_full[2]),
        .wr_level       (ch2_wr_level),
        .rd_clk         (rd_clk),
        .rd_en          (ch2_rd_en),
        .rd_data        (ch2_rd_data),
        .empty          (ch2_empty),
        .prog_empty     (ch2_prog_empty),
        .rd_level       (),
        .clear_errors   (clear_errors[2]),
        .underrun_count (ch2_underrun)
    );

    coeff_fifo u_fifo3 (
        .rst            (rst),
        .wr_clk         (wr_clk),
        .wr_en          (fifo_wr_en[3]),
        .wr_data        (s_axis_tdata),
        .full           (ch_full[3]),
        .wr_level       (ch3_wr_level),
        .rd_clk         (rd_clk),
        .rd_en          (ch3_rd_en),
        .rd_data        (ch3_rd_data),
        .empty          (ch3_empty),
        .prog_empty     (ch3_prog_empty),
        .rd_level       (),
        .clear_errors   (clear_errors[3]),
        .underrun_count (ch3_underrun)
    );

endmodule
