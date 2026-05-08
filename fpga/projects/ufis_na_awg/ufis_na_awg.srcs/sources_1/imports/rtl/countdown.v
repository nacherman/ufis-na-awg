//============================================================================
// Project:  UFIS_NA AWG System
// File:     countdown.v
// Author:   Nils_Achermann
// Date:     2026-04-18
// Version:  1.0
//
// Description:
//   Parameterized down-counter with combinational non-zero flag.
//   Used by instruction_decoder v7.0 for hold_remaining (32b),
//   timeout_remaining (26b), and raw_remaining (16b).
//
//   Rationale (Rule 14, countdown + equality): counting DOWN and testing
//   equality-to-zero produces one 6-input OR-reduction (2 LUT levels on
//   a 32-bit value), whereas count-up + magnitude compare produces a
//   CARRY4 chain.
//
//   The `nz` output MUST be combinational — any FSM that transitions the
//   cycle the countdown hits 0 would see a stale registered nz. NLM
//   review 2026-04-18 flagged this as a blocker if registered.
//
// Timing:
//   Fanin of nz = |value[W-1:0]. For W=32, 2 LUT levels; for W=16, 1 LUT level.
//   No replication concerns — nz is consumed by at most 4 sinks per instance.
//============================================================================
`default_nettype none
`timescale 1ns / 1ps

module countdown #(
    parameter W = 32
) (
    input  wire          clk,
    input  wire          rst,      // synchronous active-high
    input  wire          load,     // load init_val
    input  wire          en,       // decrement when en & |value
    input  wire [W-1:0]  init_val,
    output reg  [W-1:0]  value,
    output wire          nz        // COMBINATIONAL: |value
);

    always @(posedge clk) begin
        if (rst) begin
            value <= {W{1'b0}};
        end else if (load) begin
            value <= init_val;
        end else if (en && |value) begin
            value <= value - 1'b1;
        end
    end

    assign nz = |value;

endmodule

`default_nettype wire
