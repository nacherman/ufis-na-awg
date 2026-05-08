//============================================================================
// Project:  UFIS_NA AWG System
// File:     loop_controller.v
// Author:   Nils_Achermann
// Date:     2026-03-27
// Version:  1.2
//
// Description:
//   LOOP instruction shadow buffer and replay controller.
//   Extracted from instruction_decoder v4.1 to fix critical timing path.
//
//   Contains:
//     - 128x64-bit BRAM shadow buffer (circular recording)
//     - Replay state machine (iteration management)
//     - Pre-registered comparison flags (break CARRY4 chains)
//     - BRAM output pipeline register (Tco 2.454 ns absorbed)
//
//   Interface to decoder:
//     The controller provides 'idata' (instruction word) to the decoder.
//     In normal mode, idata = fifo_rd_data (FIFO passthrough).
//     In replay mode, idata = loop_rd_data_reg (from BRAM pipeline).
//     The controller also provides 'fetch_ok' which gates FIFO empty
//     during replay (buffer always has data).
//
//   Recording:
//     During normal operation, the controller records consumed words into
//     the shadow buffer. The decoder signals which states consume words
//     via 'in_decode' and 'in_fetch_wx'. OP_LOOP instructions are filtered
//     out (never stored in buffer).
//
//   Replay:
//     When the decoder encounters OP_LOOP (detected externally), it pulses
//     'loop_start' with count/body_len. The controller enters replay mode,
//     feeding recorded words back to the decoder. FIFO reads are suppressed.
//
//   Max loop body: 128 FIFO words (~32 SPLINE segments).
//
// Resources: 1 BRAM36 (128x64), ~200 LUT, ~150 FF per instance
// Dependencies: None
// License:  Proprietary -- All rights reserved
//============================================================================
`timescale 1ns / 1ps

module loop_controller (
    input  wire        clk,            // 200 MHz
    input  wire        rst,            // Synchronous active-high reset

    // -------------------------------------------------------------------------
    // FIFO interface (pass-through in normal mode)
    // -------------------------------------------------------------------------
    input  wire [63:0] fifo_rd_data,   // FWFT FIFO data output
    input  wire        fifo_empty,     // FIFO empty flag
    output reg         fifo_rd_en_suppress, // 1 = suppress FIFO reads (during replay)

    // -------------------------------------------------------------------------
    // Decoder interface (provides instruction words)
    // -------------------------------------------------------------------------
    output wire [63:0] idata,          // Instruction data to decoder (FIFO or buffer)
    output wire        fetch_ok,       // 1 = data available (bypass fifo_empty in replay)

    // -------------------------------------------------------------------------
    // Decoder state feedback (for recording and pointer advance)
    // The decoder tells us which states consume instruction words.
    // -------------------------------------------------------------------------
    input  wire        in_decode,      // Decoder is in S_DECODE
    input  wire        in_fetch_wx,    // Decoder is in any S_FETCH_W* state
    input  wire [3:0]  decode_opcode,  // idata[63:60] — for OP_LOOP filter

    // -------------------------------------------------------------------------
    // Loop setup (from decoder when OP_LOOP is detected in S_DECODE)
    // -------------------------------------------------------------------------
    input  wire        loop_start,     // Pulse: begin loop replay
    input  wire [15:0] loop_count,     // Iteration count (0 = infinite)
    input  wire [15:0] loop_body_len,  // Body length in FIFO words

    // -------------------------------------------------------------------------
    // Pre-load interface (Rule T2 v3.1 timing fix)
    // Decoder unconditionally pre-loads loop_iter_left from idata[47:32]-1
    // in S_DECODE when not replaying. This removes BRAM Tco from the
    // loop_iter_left CARRY4 path. The controller accepts these pre-loads.
    // -------------------------------------------------------------------------
    input  wire        preload_valid,   // 1 = preload iter_left from preload_data
    input  wire [15:0] preload_iter,    // idata[47:32] - 1 (pre-computed by decoder)
    input  wire        preload_gt1,     // idata[47:32] > 2 (pre-computed by decoder)

    // -------------------------------------------------------------------------
    // Status
    // -------------------------------------------------------------------------
    output wire        replaying,      // 1 = currently replaying from shadow buffer
    input  wire        global_enable   // Abort replay on deassert
);

    // =========================================================================
    // Opcode for filtering (don't record LOOP instructions in shadow buffer)
    // =========================================================================
    localparam [3:0] OP_LOOP = 4'h7;

    // =========================================================================
    // Shadow buffer: 128 x 64-bit, inferred BRAM
    // =========================================================================
    (* ram_style = "block" *) reg [63:0] loop_buffer [0:127];

    // =========================================================================
    // Pointer and control registers
    // =========================================================================
    reg [6:0]  wr_ptr;              // Circular write pointer (always recording)
    reg [6:0]  rd_ptr;              // Read pointer during replay
    reg is_replaying;          // Currently in replay mode
    // v1.2: dont_touch REMOVED. At 64% LUT, Vivado won't absorb this into
    // LUTs but CAN now replicate it for fanout optimization (fo=198).
    // The dont_touch prevented replication, causing 0.503 ns routing delay.
    reg [15:0] iter_left;           // Remaining replay iterations
    reg        infinite;            // 1 = loop forever (count=0)
    reg [6:0]  body_start;          // Buffer address of first body word
    reg [15:0] body_len;            // Body length in FIFO words
    reg [15:0] words_remaining;     // Countdown: words left in current iteration

    assign replaying = is_replaying;

    // =========================================================================
    // Pre-registered comparison flags (break CARRY4 chains)
    //
    // v1.2 CRITICAL: body_done_flag uses equality test (words_remaining == 1)
    // instead of magnitude compare (words_consumed + 1 >= body_len).
    // Equality is 2-3 LUT6s; magnitude compare is a 5-CARRY4 chain.
    // This eliminates the 7-level CARRY4 path that caused WNS = -0.082.
    // =========================================================================
    reg body_done_flag;             // words_remaining == 1 (last word being consumed)
    reg iter_gt1_flag;              // iter_left > 1

    // v1.1: preload registers removed — iter_left computed directly from
    // registered loop_count at loop_start time (see loop_start handler).

    // =========================================================================
    // BRAM 2-stage read pipeline (enables DOB_REG merge)
    //
    // v1.2 CRITICAL FIX: Vivado needs TWO output registers to recognize the
    // DOB_REG pattern and merge stage 2 into the BRAM primitive.
    //
    //   Stage 1: loop_bram_raw  = raw BRAM output (address register + read)
    //   Stage 2: loop_rd_data_reg = DOB_REG merge target
    //
    // With DOB_REG=1: Tco ~0.3 ns (vs 2.454 ns with DOB_REG=0).
    // This is the same pattern used in cordic_sincos.v (sin_bram_r → sin_raw).
    //
    // NEITHER register may have reset or dont_touch — both prevent DOB_REG merge.
    //
    // Total read latency: 2 cycles (was 1). The pre-incremented next_rd_ptr
    // and 2-cycle lookahead compensate for this extra cycle.
    //
    // Previous attempts (1-stage only):
    //   - Single reg, no reset → Vivado retimed forward past MUX (WNS = -2.47)
    //   - Single reg + dont_touch → prevented BRAM inference (LUTRAM fallback)
    //   - Single reg + reset → Synth 8-7052, DOB_REG=0
    // =========================================================================
    reg [63:0] loop_bram_raw;     // Stage 1: NO reset, NO dont_touch
    reg [63:0] loop_rd_data_reg;  // Stage 2: DOB_REG merge target

    // Pre-incremented read address for synchronous buffer read.
    // advance_loop_ptr: decoder is in a word-consuming state.
    wire advance_loop_ptr = in_decode || in_fetch_wx;
    wire [6:0] next_rd_ptr = (is_replaying && advance_loop_ptr) ?
                              (rd_ptr + 7'd1) : rd_ptr;

    // =========================================================================
    // Data source mux
    // In normal mode: idata = fifo_rd_data (FIFO passthrough, 0 latency)
    // In replay mode: idata = loop_rd_data_reg (BRAM pipeline, 1-cycle latency)
    // =========================================================================
    assign idata    = is_replaying ? loop_rd_data_reg : fifo_rd_data;
    assign fetch_ok = is_replaying || !fifo_empty;

    // =========================================================================
    // Main State Machine
    // =========================================================================
    always @(posedge clk) begin
        if (rst) begin
            wr_ptr             <= 7'h0;
            rd_ptr             <= 7'h0;
            is_replaying       <= 1'b0;
            iter_left          <= 16'h0;
            infinite           <= 1'b0;
            body_start         <= 7'h0;
            body_len           <= 16'h0;
            words_remaining    <= 16'h0;
            body_done_flag     <= 1'b0;
            iter_gt1_flag      <= 1'b0;
            // loop_rd_data_reg: intentionally NOT reset — enables DOB_REG merge.
            // Stale data is harmless: is_replaying=0 after reset, so MUX selects
            // fifo_rd_data, never loop_rd_data_reg.
            fifo_rd_en_suppress <= 1'b0;
        end else begin
            // Default
            fifo_rd_en_suppress <= 1'b0;

            // Update pre-registered flags every cycle (Rule T2).
            // Breaks 16-bit CARRY4 chain from iter_left off the CE path.
            iter_gt1_flag <= (iter_left > 16'h1);

            // BRAM 2-stage read pipeline (DOB_REG merge pattern).
            // Stage 1: BRAM address register → array read
            loop_bram_raw    <= loop_buffer[next_rd_ptr];
            // Stage 2: Output register → Vivado merges into BRAM DOB_REG
            loop_rd_data_reg <= loop_bram_raw;

            // v1.1: preload mechanism REMOVED. iter_left is now computed
            // directly from registered loop_count at loop_start time.
            // (Old preload created CARRY4 chains from BRAM idata output.)

            if (is_replaying) begin
                // ── Replay Mode ─────────────────────────────────
                // Advance read pointer when decoder consumes a word
                if (advance_loop_ptr) begin
                    rd_ptr          <= rd_ptr + 7'd1;
                    words_remaining <= words_remaining - 16'd1;
                    // v1.2: Equality test replaces magnitude compare.
                    // words_remaining==1 means this decrement is the last.
                    // == 1 is 2-3 LUT6s; >= body_len was 5 CARRY4s.
                    body_done_flag  <= (words_remaining == 16'd1);
                end

                // Check if current iteration is complete (at S_FETCH boundary)
                if (body_done_flag && !advance_loop_ptr) begin
                    // Use pre-registered flag to avoid CARRY4 on CE path
                    if (infinite || iter_gt1_flag) begin
                        // Start next iteration
                        if (!infinite) begin
                            iter_left     <= iter_left - 16'h1;
                            iter_gt1_flag <= (iter_left > 16'h2);
                        end
                        rd_ptr          <= body_start;
                        words_remaining <= body_len;
                        body_done_flag  <= 1'b0;
                        // Stay in replay; next cycle reads first body word
                    end else begin
                        // All iterations done — resume FIFO
                        is_replaying   <= 1'b0;
                        body_done_flag <= 1'b0;
                    end
                end

                // Suppress FIFO reads during replay
                fifo_rd_en_suppress <= 1'b1;

                // Abort on global_enable deassert
                if (!global_enable) begin
                    is_replaying   <= 1'b0;
                    body_done_flag <= 1'b0;
                end

            end else begin
                // ── Normal Mode ─────────────────────────────────
                // Record consumed instruction words into shadow buffer
                if (in_decode) begin
                    // Don't record the LOOP instruction itself
                    if (decode_opcode != OP_LOOP) begin
                        loop_buffer[wr_ptr] <= fifo_rd_data;
                        wr_ptr <= wr_ptr + 7'd1;
                    end
                end else if (in_fetch_wx) begin
                    loop_buffer[wr_ptr] <= fifo_rd_data;
                    wr_ptr <= wr_ptr + 7'd1;
                end

                // Handle loop_start from decoder (OP_LOOP detected)
                if (loop_start) begin
                    body_len        <= loop_body_len;
                    body_start      <= wr_ptr - loop_body_len[6:0];
                    rd_ptr          <= wr_ptr - loop_body_len[6:0];
                    words_remaining <= loop_body_len;
                    body_done_flag  <= 1'b0;

                    if (loop_count == 16'h0) begin
                        // Infinite loop
                        infinite     <= 1'b1;
                        iter_left    <= 16'h0;
                        is_replaying <= 1'b1;
                    end else if (loop_count >= 16'h2) begin
                        // Multiple iterations (first already played from FIFO)
                        infinite      <= 1'b0;
                        // v1.1: compute iter_left directly from registered
                        // loop_count (decoder NBA). Clean FF→CARRY4→FF path,
                        // no BRAM Tco. Replaces preload mechanism.
                        iter_left     <= loop_count - 16'h1;
                        iter_gt1_flag <= (loop_count > 16'h2);
                        is_replaying  <= 1'b1;
                    end
                    // count == 1: already played, nothing to replay
                end
            end
        end
    end

endmodule
