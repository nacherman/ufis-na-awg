//============================================================================
// Project:  UFIS_NA AWG System
// File:     coeff_fifo.v
// Author:   Nils_Achermann
// Date:     2026-03-20
// Version:  1.0
//
// Description:
//   Phase 07: Single-channel asynchronous coefficient FIFO.
//   Uses Xilinx XPM_FIFO_ASYNC (BRAM-based, 512 x 64-bit, FWFT mode).
//   Write port: 100 MHz AXI domain (fed from AXI DMA MM2S engine).
//   Read port:  200 MHz evaluator domain (consumed by instruction decoder,
//               Phase 08).
//
//   Features:
//     - FWFT (First-Word Fall-Through): zero read latency once data arrives.
//     - prog_empty threshold: 64 entries — triggers DMA refill request.
//     - Saturating 16-bit underrun counter in the 200 MHz domain.
//       Increments when rd_en is asserted on an empty FIFO.
//       Cleared by clear_errors (must be asserted in the rd_clk domain).
//     - Write-side and read-side fill level debug outputs (10-bit each).
//
//   Clock domain crossing: XPM_FIFO_ASYNC handles full CDC internally via
//   gray-code counters with CDC_SYNC_STAGES=3 registers (conservative for
//   the 2:1 frequency ratio 100->200 MHz).
//
//   Reset: asynchronous active-high rst. XPM_FIFO_ASYNC handles internal
//   reset sequencing across both clock domains; wr_rst_busy/rd_rst_busy
//   go high briefly during reset (not exposed -- caller must wait >=
//   RST_HOLD_TIME before asserting wr_en/rd_en after deassertion).
//
//   BRAM usage: 1 x 36Kb BRAM per instance (512 x 64-bit = 32 Kbit).
//
// Dependencies:
//   Xilinx XPM library (available via xelab -L xpm for simulation,
//   and via synthesis with FIFO_MEMORY_TYPE="block").
//
// License:  Proprietary -- All rights reserved
//============================================================================
`timescale 1ns / 1ps

module coeff_fifo (
    // -------------------------------------------------------------------------
    // Asynchronous reset (active high, common to both domains)
    // -------------------------------------------------------------------------
    input  wire        rst,

    // -------------------------------------------------------------------------
    // Write port -- 100 MHz AXI domain (from DMA MM2S AXI-Stream)
    // -------------------------------------------------------------------------
    input  wire        wr_clk,
    input  wire        wr_en,
    input  wire [63:0] wr_data,
    output wire        full,
    output wire [9:0]  wr_level,       // Write-side entry count (0..512)

    // -------------------------------------------------------------------------
    // Read port -- 200 MHz evaluator domain (to instruction decoder)
    // -------------------------------------------------------------------------
    input  wire        rd_clk,
    input  wire        rd_en,
    output wire [63:0] rd_data,
    output wire        empty,
    output wire        prog_empty,     // Asserts when <= 64 entries remain
    output wire [9:0]  rd_level,       // Read-side entry count (0..512)

    // -------------------------------------------------------------------------
    // Error control -- 200 MHz domain
    // -------------------------------------------------------------------------
    input  wire        clear_errors,   // Clear underrun counter (rd_clk domain)
    output wire [15:0] underrun_count  // Saturating underrun event counter
);

    // =========================================================================
    // XPM Async FIFO
    // USE_ADV_FEATURES = "0707":
    //   Bits [15:8] (write side): bit 0=overflow, bit 1=prog_full,
    //                              bit 2=wr_data_count, bit 3=almost_full
    //   Bits [7:0]  (read side):  bit 0=underflow, bit 1=prog_empty,
    //                              bit 2=rd_data_count, bit 3=almost_empty
    // "0707" = 0b0000_0111_0000_0111: enable prog_empty, rd_data_count,
    //           prog_full, wr_data_count on both sides.
    // =========================================================================
    xpm_fifo_async #(
        .FIFO_MEMORY_TYPE    ("block"),  // Use BRAM (not distributed RAM)
        .FIFO_WRITE_DEPTH    (512),      // 512 entries (1 x 36Kb BRAM)
        .WRITE_DATA_WIDTH    (64),       // 64-bit write data
        .READ_DATA_WIDTH     (64),       // 64-bit read data (same width)
        .READ_MODE           ("fwft"),   // First-Word Fall-Through
        .FIFO_READ_LATENCY   (0),        // FWFT: 0 additional read latency
        .PROG_EMPTY_THRESH   (64),       // prog_empty when <= 64 entries
        .PROG_FULL_THRESH    (480),      // prog_full when >= 480 entries
        .CDC_SYNC_STAGES     (3),        // 3-FF CDC (conservative for 2:1 ratio)
        .DOUT_RESET_VALUE    ("0"),      // Reset dout to 0
        .ECC_MODE            ("no_ecc"), // No ECC needed
        .RELATED_CLOCKS      (0),        // wr_clk and rd_clk are independent
        .USE_ADV_FEATURES    ("0707"),   // Enable prog_empty, data_count
        .WR_DATA_COUNT_WIDTH (10),       // Covers 0..512
        .RD_DATA_COUNT_WIDTH (10),
        .WAKEUP_TIME         (0)
    ) u_xpm_fifo (
        .rst             (rst),

        // Write side
        .wr_clk          (wr_clk),
        .wr_en           (wr_en),
        .din             (wr_data),
        .full            (full),
        .wr_data_count   (wr_level),
        .prog_full       (),
        .overflow        (),
        .wr_ack          (),
        .almost_full     (),
        .wr_rst_busy     (),

        // Read side
        .rd_clk          (rd_clk),
        .rd_en           (rd_en),
        .dout            (rd_data),
        .empty           (empty),
        .prog_empty      (prog_empty),
        .rd_data_count   (rd_level),
        .underflow       (),
        .data_valid      (),
        .almost_empty    (),
        .rd_rst_busy     ()
    );

    // =========================================================================
    // Underrun counter (200 MHz / rd_clk domain)
    // Saturates at 0xFFFF. Cleared by clear_errors (caller must ensure this
    // signal is in the rd_clk domain; 2-FF CDC if needed at upper level).
    // =========================================================================
    reg [15:0] underrun_cnt;

    always @(posedge rd_clk or posedge rst) begin
        if (rst) begin
            underrun_cnt <= 16'h0;
        end else if (clear_errors) begin
            underrun_cnt <= 16'h0;
        end else if (rd_en && empty && underrun_cnt != 16'hFFFF) begin
            underrun_cnt <= underrun_cnt + 16'h1;
        end
    end

    assign underrun_count = underrun_cnt;

endmodule
