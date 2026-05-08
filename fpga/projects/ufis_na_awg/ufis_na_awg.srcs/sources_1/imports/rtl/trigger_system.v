//============================================================================
// Project:  UFIS_NA AWG System
// File:     trigger_system.v
// Author:   Nils_Achermann
// Date:     2026-03-21
// Version:  1.0
//
// Description:
//   Phase 10: External trigger input conditioning, per-channel delay
//   counters, and software trigger support.
//
//   Input pipeline:
//     1. 3-FF synchronizer (anti-metastability, 2-cycle latency to sync_ff2)
//     2. Edge detection: rising = sync_ff2 & ~sync_ff3, falling = inverse
//     3. Debounce filter: configurable 0–255 cycles (0 = bypass)
//     4. Trigger event: (trig_enable & edge_filtered) | sw_trigger
//     5. Global delay counter: 32-bit, 0 = no delay
//     6. Per-channel delay counters: 32-bit each, independent
//
//   TRIGGER_CFG bit fields (input):
//     [0]    edge_sel:    0=rising, 1=falling
//     [1]    level_mode:  0=edge, 1=level (reserved for future)
//     [5:2]  ch_mask:     which channels respond to trigger (4-bit)
//     [6]    sw_trigger:  software trigger pulse (write 1 to fire)
//     [7]    trig_enable: 0=disabled, 1=armed
//     [15:8] debounce_cnt: debounce filter cycles (0=bypass)
//
// Dependencies: awg_registers.v (trigger_cfg, trigger_delay, chN_delay)
// License:  Proprietary -- All rights reserved
//============================================================================
`timescale 1ns / 1ps

module trigger_system (
    input  wire        clk,             // 200 MHz
    input  wire        rst,             // Synchronous active-high reset

    // -------------------------------------------------------------------------
    // Physical trigger input
    // -------------------------------------------------------------------------
    input  wire        trigger_in_pin,  // Raw external trigger signal (async)

    // -------------------------------------------------------------------------
    // AXI configuration registers (from awg_registers, 100 MHz domain —
    // multi-cycle path acceptable: registers change at most once per ms)
    // -------------------------------------------------------------------------
    input  wire [31:0] trigger_cfg,     // Edge select, enable, ch_mask, sw_trig
    input  wire [31:0] trigger_delay,   // Global delay in 200 MHz clock cycles
    input  wire [31:0] ch0_delay,       // Per-channel fine delay (cycles)
    input  wire [31:0] ch1_delay,
    input  wire [31:0] ch2_delay,
    input  wire [31:0] ch3_delay,

    // -------------------------------------------------------------------------
    // Per-channel trigger outputs
    // -------------------------------------------------------------------------
    output reg  [3:0]  ch_trigger_fire, // Single-cycle pulse per channel

    // -------------------------------------------------------------------------
    // Status
    // -------------------------------------------------------------------------
    output reg  [31:0] trigger_count,   // Cumulative trigger event count
    output reg         trigger_detected, // Latching flag (set on any trigger event)
    output wire        trigger_armed,   // 1 = ready to accept trigger

    // -------------------------------------------------------------------------
    // Debug probes (connect to ILA)
    // -------------------------------------------------------------------------
    output wire        debug_sync_level, // Synchronized trigger level
    output wire        debug_edge_det    // Edge detection pulse (pre-debounce)
);

    // =========================================================================
    // TRIGGER_CFG bit-field decode
    // =========================================================================
    wire       edge_sel     = trigger_cfg[0];   // 0=rising, 1=falling
    // trigger_cfg[1] level_mode reserved for future
    wire [3:0] ch_mask      = trigger_cfg[5:2]; // Per-channel enable mask
    wire       sw_trigger   = trigger_cfg[6];   // Software trigger (single-cycle)
    wire       trig_enable  = trigger_cfg[7];   // Global arm/disarm
    wire [7:0] debounce_cnt = trigger_cfg[15:8];// Debounce filter depth

    // =========================================================================
    // Stage 1: 3-FF input synchronizer (anti-metastability)
    // =========================================================================
    reg sync_ff1, sync_ff2, sync_ff3;

    always @(posedge clk) begin
        if (rst) begin
            sync_ff1 <= 1'b0;
            sync_ff2 <= 1'b0;
            sync_ff3 <= 1'b0;
        end else begin
            sync_ff1 <= trigger_in_pin; // First sync stage
            sync_ff2 <= sync_ff1;       // Second sync stage (safe to use)
            sync_ff3 <= sync_ff2;       // Previous cycle (for edge detect)
        end
    end

    wire trigger_sync = sync_ff2;  // Metastability-safe synchronized signal
    wire trigger_prev = sync_ff3;  // Previous cycle (for edge detection)

    assign debug_sync_level = trigger_sync;

    // =========================================================================
    // Stage 2: Edge detection
    // =========================================================================
    wire rising_edge   = trigger_sync & ~trigger_prev;
    wire falling_edge  = ~trigger_sync & trigger_prev;
    wire edge_detected = edge_sel ? falling_edge : rising_edge;

    assign debug_edge_det = edge_detected;

    // =========================================================================
    // Stage 3: Debounce filter
    //   debounce_cnt = 0: bypass (immediate pass-through)
    //   debounce_cnt > 0: wait debounce_cnt cycles, then re-check edge state
    // =========================================================================
    reg [7:0] debounce_counter;
    reg       edge_filtered;

    always @(posedge clk) begin
        if (rst) begin
            debounce_counter <= 8'h0;
            edge_filtered    <= 1'b0;
        end else begin
            edge_filtered <= 1'b0; // Default: no event

            if (edge_detected) begin
                if (debounce_cnt == 8'h0) begin
                    // No debounce — immediate pass-through
                    edge_filtered <= 1'b1;
                end else begin
                    // Start debounce timer (only if not already counting)
                    if (debounce_counter == 8'h0)
                        debounce_counter <= debounce_cnt;
                end
            end

            if (debounce_counter > 8'h0) begin
                debounce_counter <= debounce_counter - 8'h1;
                if (debounce_counter == 8'h1) begin
                    // Re-check signal level after debounce period
                    if (edge_sel ? (~trigger_sync) : trigger_sync)
                        edge_filtered <= 1'b1; // Still in expected state
                end
            end
        end
    end

    // =========================================================================
    // Stage 4: Trigger event generation
    //   edge_filtered: conditioned external edge
    //   sw_trigger:    direct software trigger (no debounce)
    // =========================================================================
    wire trigger_event = (trig_enable & edge_filtered) | sw_trigger;

    // Event counter + latching detected flag
    always @(posedge clk) begin
        if (rst) begin
            trigger_count    <= 32'h0;
            trigger_detected <= 1'b0;
        end else begin
            if (trigger_event) begin
                trigger_count    <= trigger_count + 32'h1;
                trigger_detected <= 1'b1;
            end
        end
    end

    // =========================================================================
    // Stage 5: Global delay counter
    //   trigger_delay = 0: no global delay (fire channels immediately)
    //   trigger_delay > 0: wait trigger_delay cycles after event, then fire
    // =========================================================================
    reg [31:0] global_delay_cnt;
    reg        global_delay_active;
    reg        global_delay_done;

    always @(posedge clk) begin
        if (rst) begin
            global_delay_cnt    <= 32'h0;
            global_delay_active <= 1'b0;
            global_delay_done   <= 1'b0;
        end else begin
            global_delay_done <= 1'b0; // Single-cycle pulse

            if (trigger_event && !global_delay_active) begin
                if (trigger_delay == 32'h0) begin
                    global_delay_done <= 1'b1; // No global delay
                end else begin
                    global_delay_cnt    <= trigger_delay;
                    global_delay_active <= 1'b1;
                end
            end

            if (global_delay_active) begin
                global_delay_cnt <= global_delay_cnt - 32'h1;
                if (global_delay_cnt == 32'h1) begin
                    global_delay_done   <= 1'b1;
                    global_delay_active <= 1'b0;
                end
            end
        end
    end

    assign trigger_armed = trig_enable & ~global_delay_active;

    // =========================================================================
    // Stage 6: Per-channel delay counters (4 channels, independent)
    // =========================================================================
    reg [31:0] ch_delay_cnt  [0:3];
    reg [3:0]  ch_delay_active;

    wire [31:0] ch_delays [0:3];
    assign ch_delays[0] = ch0_delay;
    assign ch_delays[1] = ch1_delay;
    assign ch_delays[2] = ch2_delay;
    assign ch_delays[3] = ch3_delay;

    genvar c;
    generate
        for (c = 0; c < 4; c = c + 1) begin : gen_ch_delay
            always @(posedge clk) begin
                if (rst) begin
                    ch_delay_cnt[c]    <= 32'h0;
                    ch_delay_active[c] <= 1'b0;
                    ch_trigger_fire[c] <= 1'b0;
                end else begin
                    ch_trigger_fire[c] <= 1'b0; // Default: no fire

                    if (global_delay_done && ch_mask[c]) begin
                        if (ch_delays[c] == 32'h0) begin
                            ch_trigger_fire[c] <= 1'b1; // No per-channel delay
                        end else begin
                            ch_delay_cnt[c]    <= ch_delays[c];
                            ch_delay_active[c] <= 1'b1;
                        end
                    end

                    if (ch_delay_active[c]) begin
                        ch_delay_cnt[c] <= ch_delay_cnt[c] - 32'h1;
                        if (ch_delay_cnt[c] == 32'h1) begin
                            ch_trigger_fire[c] <= 1'b1;
                            ch_delay_active[c] <= 1'b0;
                        end
                    end
                end
            end
        end
    endgenerate

endmodule
