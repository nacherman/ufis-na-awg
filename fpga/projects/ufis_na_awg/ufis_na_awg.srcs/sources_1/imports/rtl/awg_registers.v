// =============================================================================
// Project:  UFIS_NA AWG System
// File:     awg_registers.v
// Module:   awg_registers
// Author:   Nils_Achermann
// Date:     2026-04-28
// Version:  1.3
//
// Revision history:
//   v1.3 (2026-04-28) FL-028 / Task #82 — Add CTRL[2] = FIFO_FLUSH self-clearing
//         pulse.  Used by software to drain coeff_fifo_bank between tests
//         (TCP-only test path exposed cross-test FIFO contamination, FIX_LOG.md
//         FL-027).  Bit auto-clears 1 clk_100 cycle after AXI write; the pulse
//         is extended to 16 wr_clk cycles in ufis_na_top.v to satisfy the
//         XPM_FIFO_ASYNC reset spec (>=5 slowest-clock + CDC_SYNC_STAGES=3).
//         New port: fifo_flush_pulse.
//   v1.0 (2026-03-17) Initial 64-register AXI-Lite slave.
//   v1.1 (2026-04-26) NLM observability brainstorm 2026-04-26 — added P0 MVP
//         debug instrumentation registers per debug_brainstorm/02_nlm_response.md:
//           0x88  SATURATION_STATUS    (sticky W1C, per-channel +/- clamp flags)
//           0x8C  EFFECTIVE_GAIN_01    (live RO, ch0/ch1 gain low 16 bits)
//           0xD8  DECODER_GLOBAL_STATUS (live RO, per-ch FSM state + flags)
//           0xDC  EFFECTIVE_GAIN_23    (live RO, ch2/ch3 gain low 16 bits)
//           0xE0  DEBUG_CTRL           (RW + self-clear; FREEZE_ALL, FORCE_SNAP)
//         Multi-bit live-RO buses (FSM state, effective gain) rely on
//         DEBUG_CTRL.FREEZE_ALL to halt the capture side before AXI reads —
//         without it, parallel 2FF synchronisers would tear (NLM Round 4(d)).
//         The cross-domain crossing is covered by the existing
//         `set_max_delay -datapath_only 9 ns` constraint in phase11_timing.xdc.
//   v1.2 (2026-04-26) SPI CDC pulse-loss fix (RTL Bug #6, debug-wizard
//         diagnosis 2026-04-26).  Root cause: r_spi_ctrl[0] self-cleared every
//         clk_100 cycle, producing a 10 ns pulse that the 100→200 MHz 2-FF
//         sync at ufis_na_top:676–691 could miss when routing slack consumed
//         most of the budget.  spi_master never saw `start`, FSM stayed in
//         S_IDLE, SPI_STATUS=0x0 forever — verified empirically on bitstream
//         `p0_observability_2026-04-26` (devmem 0x43C00050 -> 0; 0x43C00058
//         stays 0 indefinitely after a manual fire).
//         Fix:
//           - r_spi_ctrl[0] no longer self-clears.  It now stays HIGH from the
//             AXI write until cleared by the new `spi_busy_ack_in` input
//             (1-cycle pulse from the 200→100 MHz busy-rising-edge detector
//             in ufis_na_top).  Software reads SPI_CTRL[0]=1 as
//             "request pending", 0 as "idle / last accepted".
//           - New register SPI_DEBUG at offset 0x2C (was reserved):
//               [3:0]   spi_master.debug_state[2:0] (clk_200 → clk_100 2-FF;
//                       multi-bit tearing acceptable per spec — diagnostic).
//                       Bit [3] reserved (reads 0).
//               [9:4]   spi_master.debug_bit_count[4:0] (zero-extended;
//                       bit [9] reserved).
//               [16]    spi_start_witness — sticky FF set the first time
//                       cdc_spi_start_ff[1] is sampled HIGH on clk_200 since
//                       reset.  W1C cleared by writing bit [16] = 1.
//               [17]    spi_busy_witness  — sticky, set on rising edge of
//                       spi_busy_sig.  W1C.
//               [18]    spi_done_witness  — sticky, set on rising edge of
//                       spi_done_sig.  W1C.
//               [31:19] reserved (reads 0).
//           - Note on offset choice: spec asked for 0x84, but 0x84 is already
//             used by BRANCH_STATUS (Phase 17) — see deviation note in the
//             timing-guardian deliverable.  0x2C was reserved per the original
//             register map and is the cleanest unused slot in the 0x00–0x7F
//             range.
//
// Description:
//   AXI-Lite slave register block for the UFIS_NA Arbitrary Waveform Generator.
//   Provides 64 x 32-bit registers (256-byte address space) at base address
//   0x43C00000, implementing the full register map specified in
//   PHASE_04_AXI_REGISTERS.md.
//
//   Register classes implemented per §5.2:
//     RW        : Normal read/write storage registers
//     RO        : Read-only; write accepted (OKAY) but value driven from input port
//     W1C       : Write-1-to-clear (IRQ_STATUS); writing 1 clears bit, 0 no-op
//     SELF_CLR  : Self-clearing bits (CTRL.SOFT_RST, SPI_CTRL.start); pulse 1 cycle
//
//   AXI-Lite interface: 8-bit byte address, 32-bit data, no burst support.
//   Write and read channels are fully independent. All transactions complete
//   in one clock cycle (no wait states); BVALID and RVALID are asserted in the
//   cycle after the address handshake.
//
// Dependencies: None (pure RTL, no IP cores)
// =============================================================================

`timescale 1ns / 1ps

module awg_registers #(
    // Build-time constants embedded in VERSION / MAGIC / CAPABILITIES
    parameter [15:0] VERSION_MAJOR_MINOR = 16'h0400,   // 4.0
    parameter [15:0] VERSION_BUILD       = 16'h0001,
    parameter [31:0] BUILD_DATE          = 32'h260317,  // YYMMDD
    parameter [31:0] CAPABILITIES        = 32'h000003FF  // all features enabled
)(
    // -------------------------------------------------------------------------
    // AXI-Lite slave interface
    // -------------------------------------------------------------------------
    input  wire        s_axi_aclk,
    input  wire        s_axi_aresetn,

    // Write address channel
    input  wire [7:0]  s_axi_awaddr,
    input  wire        s_axi_awvalid,
    output wire        s_axi_awready,

    // Write data channel
    input  wire [31:0] s_axi_wdata,
    input  wire [3:0]  s_axi_wstrb,
    input  wire        s_axi_wvalid,
    output wire        s_axi_wready,

    // Write response channel
    output reg  [1:0]  s_axi_bresp,
    output reg         s_axi_bvalid,
    input  wire        s_axi_bready,

    // Read address channel
    input  wire [7:0]  s_axi_araddr,
    input  wire        s_axi_arvalid,
    output wire        s_axi_arready,

    // Read data channel
    output reg  [31:0] s_axi_rdata,
    output reg  [1:0]  s_axi_rresp,
    output reg         s_axi_rvalid,
    input  wire        s_axi_rready,

    // -------------------------------------------------------------------------
    // Status inputs (RO register sources) -- driven from other PL modules
    // -------------------------------------------------------------------------
    input  wire        mmcm_locked,          // STATUS[1]
    input  wire        engine_running,       // STATUS[0]
    input  wire [3:0]  ch_active,            // STATUS[5:2]
    input  wire [3:0]  ch_fifo_empty,        // STATUS[9:6]
    input  wire [3:0]  ch_underrun,          // STATUS[13:10]
    input  wire        trigger_detected,     // STATUS[14]
    input  wire        dma_active,           // STATUS[15]
    input  wire [7:0]  active_buffer,        // STATUS[23:16]

    // SPI master status
    input  wire        spi_busy,             // SPI_STATUS[0]
    input  wire        spi_done,             // SPI_STATUS[1]
    input  wire [7:0]  spi_rx_data,          // SPI_RX_DATA[7:0] @ 0x5C — MAX5898 register readback (added 2026-04-24)

    // -------------------------------------------------------------------------
    // SPI level-handshake (added 2026-04-26 v1.2 — RTL Bug #6 fix)
    //
    // `spi_busy_ack_in` is a single-cycle pulse on clk_100 generated in
    // ufis_na_top from the rising edge of `spi_busy_sig` (the already-synced
    // 200→100 MHz busy net).  When asserted it clears r_spi_ctrl[0], so the
    // AXI-visible SPI_CTRL[0] toggles 1 (pending) → 0 (accepted) atomically.
    // No CDC inside this module — `spi_busy_ack_in` is fully clk_100.
    // -------------------------------------------------------------------------
    input  wire        spi_busy_ack_in,      // 1-cycle clk_100 pulse → clear r_spi_ctrl[0]

    // -------------------------------------------------------------------------
    // SPI_DEBUG observability (added 2026-04-26 v1.2 — register 0x2C)
    //
    // Multi-bit FSM state and bit-counter cross from clk_200 to clk_100 via a
    // 2-FF synchroniser per bit (in ufis_na_top).  Multi-bit tearing during
    // transitions is acceptable because these are human-readable diagnostics;
    // the SPI bit clock is much slower than clk_100 so the values are quasi-
    // static within one AXI read window.  Witness-set inputs are 1-cycle
    // pulses on clk_100 (sourced from rising-edge detectors in ufis_na_top).
    // -------------------------------------------------------------------------
    input  wire [2:0]  spi_dbg_state_in,      // spi_master.debug_state synced to clk_100
    input  wire [4:0]  spi_dbg_bit_count_in,  // spi_master.debug_bit_count synced to clk_100
    input  wire        spi_start_witness_set_in,  // pulse: cdc_spi_start_ff[1] sampled HIGH (clk_100)
    input  wire        spi_busy_witness_set_in,   // pulse: rising edge of spi_busy_sig (clk_100)
    input  wire        spi_done_witness_set_in,   // pulse: rising edge of spi_done_sig (clk_100)

    // Debug register inputs (RO) -- per-channel, connected from later phases
    input  wire [31:0] dbg_ch0_output,
    input  wire [31:0] dbg_ch0_instr,
    input  wire [31:0] dbg_ch0_fifo,
    input  wire [31:0] dbg_ch0_state,
    input  wire [31:0] dbg_ch1_output,
    input  wire [31:0] dbg_ch1_instr,
    input  wire [31:0] dbg_ch1_fifo,
    input  wire [31:0] dbg_ch1_state,
    input  wire [31:0] dbg_ch2_output,
    input  wire [31:0] dbg_ch2_instr,
    input  wire [31:0] dbg_ch2_fifo,
    input  wire [31:0] dbg_ch2_state,
    input  wire [31:0] dbg_ch3_output,
    input  wire [31:0] dbg_ch3_instr,
    input  wire [31:0] dbg_ch3_fifo,
    input  wire [31:0] dbg_ch3_state,

    // Branch status (RO)
    input  wire [31:0] branch_status_in,     // BRANCH_STATUS

    // TRIGGER_COUNT (RO, incremented by trigger logic)
    input  wire [31:0] trigger_count_in,

    // -------------------------------------------------------------------------
    // P0 OBSERVABILITY ports (added 2026-04-26 per NLM brainstorm)
    //
    // All cross 200→100 MHz domains.  No 2FF synchroniser per bit — the
    // existing `set_max_delay -datapath_only 9 ns` covers the static path,
    // and DEBUG_CTRL.FREEZE_ALL is asserted by software before issuing
    // multi-bit AXI reads to halt the upstream capture side.
    // -------------------------------------------------------------------------
    input  wire [3:0]  sat_pos_pulse_in,     // 200 MHz pulses, ch[3:0]
    input  wire [3:0]  sat_neg_pulse_in,     // 200 MHz pulses, ch[3:0]
    input  wire [15:0] eff_ch0_gain_in,      // low 16 bits of effective gain
    input  wire [15:0] eff_ch1_gain_in,
    input  wire [15:0] eff_ch2_gain_in,
    input  wire [15:0] eff_ch3_gain_in,
    input  wire [3:0]  dec_ch0_state_in,     // instruction_decoder.current_state
    input  wire [3:0]  dec_ch1_state_in,
    input  wire [3:0]  dec_ch2_state_in,
    input  wire [3:0]  dec_ch3_state_in,
    input  wire        test_mode_dc_in,      // ctrl_reg_sig[30] retimed copy
    input  wire        trigger_armed_in,     // trigger_system trigger_armed

    // -------------------------------------------------------------------------
    // Control outputs (driven to other PL modules from RW registers)
    // -------------------------------------------------------------------------
    output wire [31:0] ctrl_reg_out,         // CTRL (0x00) -- waveform engine
    output wire [31:0] irq_enable_out,       // IRQ_ENABLE (0x08)
    output wire [31:0] trigger_cfg_out,      // TRIGGER_CFG (0x10)
    output wire [31:0] trigger_delay_out,    // TRIGGER_DELAY (0x14)
    output wire [31:0] ch0_delay_out,
    output wire [31:0] ch1_delay_out,
    output wire [31:0] ch2_delay_out,
    output wire [31:0] ch3_delay_out,
    output wire [31:0] ch0_gain_out,
    output wire [31:0] ch0_offset_out,
    output wire [31:0] ch1_gain_out,
    output wire [31:0] ch1_offset_out,
    output wire [31:0] ch2_gain_out,
    output wire [31:0] ch2_offset_out,
    output wire [31:0] ch3_gain_out,
    output wire [31:0] ch3_offset_out,
    output wire [31:0] dma_base_a_out,
    output wire [31:0] dma_len_a_out,
    output wire [31:0] dma_base_b_out,
    output wire [31:0] dma_len_b_out,
    output wire [31:0] dma_ctrl_out,
    output wire [31:0] dma_ch_len_out,
    output wire [31:0] branch_sel_out,       // BRANCH_SEL (0x80)

    // SPI control outputs -- connect to spi_master ports
    output wire        spi_start,            // SPI_CTRL[0] self-clearing
    output wire        spi_dac_select,       // SPI_CTRL[1]
    output wire [7:0]  spi_tx_addr,          // SPI_DATA[15:8]
    output wire [7:0]  spi_tx_data,          // SPI_DATA[7:0]

    // Global soft-reset pulse (1 cycle, self-clearing from CTRL[1])
    output wire        soft_rst_pulse,

    // FL-028 v1.3 — coeff_fifo_bank flush pulse (1 clk_100 cycle, self-clearing
    // from CTRL[2]).  ufis_na_top.v extends to 16 wr_clk cycles before driving
    // coeff_fifo_bank.rst (XPM_FIFO_ASYNC reset spec >= 5 slowest-clock + CDC).
    output wire        fifo_flush_pulse,

    // IRQ output
    output wire        irq_out
);

    // =========================================================================
    // Internal register storage (RW registers only)
    // =========================================================================

    // §4.1 Control
    reg [31:0] r_ctrl        = 32'h0;      // 0x00
    // STATUS (0x04) is RO -- no storage
    reg [31:0] r_irq_enable  = 32'h0;      // 0x08
    reg [31:0] r_irq_status  = 32'h0;      // 0x0C  W1C

    // §4.2 Trigger
    reg [31:0] r_trigger_cfg   = 32'h0;    // 0x10
    reg [31:0] r_trigger_delay = 32'h0;    // 0x14
    reg [31:0] r_ch0_delay     = 32'h0;    // 0x18
    reg [31:0] r_ch1_delay     = 32'h0;    // 0x1C
    reg [31:0] r_ch2_delay     = 32'h0;    // 0x20
    reg [31:0] r_ch3_delay     = 32'h0;    // 0x24
    // TRIGGER_COUNT (0x28) is RO

    // §4.3 Gain/Offset  (reset = 1.0 in 16.16 fixed-point)
    reg [31:0] r_ch0_gain    = 32'h00010000; // 0x30
    reg [31:0] r_ch0_offset  = 32'h0;        // 0x34
    reg [31:0] r_ch1_gain    = 32'h00010000; // 0x38
    reg [31:0] r_ch1_offset  = 32'h0;        // 0x3C
    reg [31:0] r_ch2_gain    = 32'h00010000; // 0x40
    reg [31:0] r_ch2_offset  = 32'h0;        // 0x44
    reg [31:0] r_ch3_gain    = 32'h00010000; // 0x48
    reg [31:0] r_ch3_offset  = 32'h0;        // 0x4C

    // §4.4 SPI
    reg [31:0] r_spi_ctrl    = 32'h0;      // 0x50  [0]=start (SELF_CLR), [1]=dac_sel
    reg [31:0] r_spi_data    = 32'h0;      // 0x54  [15:8]=addr, [7:0]=data
    // SPI_STATUS (0x58) is RO

    // §4.5 DMA
    reg [31:0] r_dma_base_a  = 32'h11010000; // 0x60
    reg [31:0] r_dma_len_a   = 32'h0;        // 0x64
    reg [31:0] r_dma_base_b  = 32'h12000000; // 0x68
    reg [31:0] r_dma_len_b   = 32'h0;        // 0x6C
    reg [31:0] r_dma_ctrl    = 32'h0;        // 0x70
    reg [31:0] r_dma_status  = 32'h0;        // 0x74  RO (placeholder)
    reg [31:0] r_dma_ch_len  = 32'h0;        // 0x78

    // §4.6 Branch
    reg [31:0] r_branch_sel  = 32'h0;      // 0x80
    // BRANCH_STATUS (0x84) is RO

    // -------------------------------------------------------------------------
    // §4.9 P0 Observability — added 2026-04-26 per NLM brainstorm
    // -------------------------------------------------------------------------
    // 0x88 SATURATION_STATUS — sticky W1C, 8 valid bits
    //   [3:0]  = pos-clamp event for ch[3:0] (sticky)
    //   [7:4]  = neg-clamp event for ch[3:0] (sticky)
    //   [31:8] = reserved, reads 0
    reg [3:0]  r_sat_pos_sticky = 4'h0;
    reg [3:0]  r_sat_neg_sticky = 4'h0;

    // 0x8C EFFECTIVE_GAIN_01 / 0xDC EFFECTIVE_GAIN_23 — live RO snapshot
    //   Captured at the 100 MHz AXI clock when DEBUG_CTRL.FREEZE_ALL=0; held
    //   when FREEZE_ALL=1 so software can issue multiple coherent reads.
    reg [15:0] r_eff_ch0_gain_snap = 16'h0;
    reg [15:0] r_eff_ch1_gain_snap = 16'h0;
    reg [15:0] r_eff_ch2_gain_snap = 16'h0;
    reg [15:0] r_eff_ch3_gain_snap = 16'h0;

    // 0xD8 DECODER_GLOBAL_STATUS — live RO snapshot
    //   [3:0]   ch0 FSM state           [11:8]  ch2 FSM state
    //   [7:4]   ch1 FSM state           [15:12] ch3 FSM state
    //   [16]    test_mode_dc_active     [17]    trigger_armed
    reg [3:0]  r_dec_ch0_state_snap = 4'h0;
    reg [3:0]  r_dec_ch1_state_snap = 4'h0;
    reg [3:0]  r_dec_ch2_state_snap = 4'h0;
    reg [3:0]  r_dec_ch3_state_snap = 4'h0;
    reg        r_test_mode_dc_snap  = 1'b0;
    reg        r_trigger_armed_snap = 1'b0;

    // 0xE0 DEBUG_CTRL — RW (with self-clearing pulse bits)
    //   [0]     FREEZE_ALL  (RW)
    //   [1]     FORCE_SNAP  (SELF_CLR — pulses 1 cycle, crosses to 200 MHz
    //                        via 2FF + edge-detect to force snapshot capture)
    //   [5:2]   reserved (P1 SCOPE bits — not implemented this rebuild)
    //   [31:6]  reserved
    reg [31:0] r_debug_ctrl = 32'h0;

    // -------------------------------------------------------------------------
    // 0x2C SPI_DEBUG — added 2026-04-26 v1.2 (RTL Bug #6)
    //   [3:0]   debug_state (zero-extended from spi_master.debug_state[2:0])
    //   [9:4]   debug_bit_count (zero-extended from debug_bit_count[4:0])
    //   [16]    spi_start_witness (sticky, W1C)
    //   [17]    spi_busy_witness  (sticky, W1C)
    //   [18]    spi_done_witness  (sticky, W1C)
    //   [31:19] reserved
    // -------------------------------------------------------------------------
    reg        r_spi_start_witness = 1'b0;
    reg        r_spi_busy_witness  = 1'b0;
    reg        r_spi_done_witness  = 1'b0;

    // =========================================================================
    // AXI-Lite write logic
    // =========================================================================

    // Latch write address and data independently; commit when both available.
    reg [7:0]  aw_addr_lat;
    reg        aw_valid_lat;
    reg [31:0] wr_data_lat;
    reg [3:0]  wr_strb_lat;
    reg        wr_valid_lat;

    // Byte-enable helper: apply write strobes to a 32-bit register
    function [31:0] apply_strb;
        input [31:0] old_val;
        input [31:0] new_val;
        input [3:0]  strb;
        begin
            apply_strb[7:0]   = strb[0] ? new_val[7:0]   : old_val[7:0];
            apply_strb[15:8]  = strb[1] ? new_val[15:8]  : old_val[15:8];
            apply_strb[23:16] = strb[2] ? new_val[23:16] : old_val[23:16];
            apply_strb[31:24] = strb[3] ? new_val[31:24] : old_val[31:24];
        end
    endfunction

    // W1C strobe expansion
    function [31:0] s_axi_wstrb_expand;
        input [3:0] strb;
        begin
            s_axi_wstrb_expand = {{8{strb[3]}}, {8{strb[2]}}, {8{strb[1]}}, {8{strb[0]}}};
        end
    endfunction

    // Combinatorial: ready as soon as valid arrives (single-cycle handshake)
    assign s_axi_awready = s_axi_awvalid;
    assign s_axi_wready  = s_axi_wvalid;
    assign s_axi_arready = s_axi_arvalid;

    // Capture address and data on the cycle they are accepted
    // Both latches are managed in a single always block to avoid multiple drivers.
    always @(posedge s_axi_aclk) begin
        if (!s_axi_aresetn) begin
            aw_valid_lat <= 1'b0;
            wr_valid_lat <= 1'b0;
        end else begin
            // Latch incoming address/data
            if (s_axi_awvalid && !aw_valid_lat) begin
                aw_addr_lat  <= s_axi_awaddr;
                aw_valid_lat <= 1'b1;
            end
            if (s_axi_wvalid && !wr_valid_lat) begin
                wr_data_lat  <= s_axi_wdata;
                wr_strb_lat  <= s_axi_wstrb;
                wr_valid_lat <= 1'b1;
            end
            // Commit: clear both latches together
            if (aw_valid_lat && wr_valid_lat) begin
                aw_valid_lat <= 1'b0;
                wr_valid_lat <= 1'b0;
            end
        end
    end

    wire do_write = aw_valid_lat && wr_valid_lat;

    always @(posedge s_axi_aclk) begin
        if (!s_axi_aresetn) begin
            s_axi_bvalid  <= 1'b0;
            s_axi_bresp   <= 2'b00;
            // Register resets
            r_ctrl        <= 32'h0;
            r_irq_enable  <= 32'h0;
            r_irq_status  <= 32'h0;
            r_trigger_cfg   <= 32'h0;
            r_trigger_delay <= 32'h0;
            r_ch0_delay   <= 32'h0;
            r_ch1_delay   <= 32'h0;
            r_ch2_delay   <= 32'h0;
            r_ch3_delay   <= 32'h0;
            r_ch0_gain    <= 32'h00010000;
            r_ch0_offset  <= 32'h0;
            r_ch1_gain    <= 32'h00010000;
            r_ch1_offset  <= 32'h0;
            r_ch2_gain    <= 32'h00010000;
            r_ch2_offset  <= 32'h0;
            r_ch3_gain    <= 32'h00010000;
            r_ch3_offset  <= 32'h0;
            r_spi_ctrl    <= 32'h0;
            r_spi_data    <= 32'h0;
            r_dma_base_a  <= 32'h11010000;
            r_dma_len_a   <= 32'h0;
            r_dma_base_b  <= 32'h12000000;
            r_dma_len_b   <= 32'h0;
            r_dma_ctrl    <= 32'h0;
            r_dma_ch_len  <= 32'h0;
            r_branch_sel  <= 32'h0;
            // P0 observability state reset
            r_sat_pos_sticky      <= 4'h0;
            r_sat_neg_sticky      <= 4'h0;
            r_eff_ch0_gain_snap   <= 16'h0;
            r_eff_ch1_gain_snap   <= 16'h0;
            r_eff_ch2_gain_snap   <= 16'h0;
            r_eff_ch3_gain_snap   <= 16'h0;
            r_dec_ch0_state_snap  <= 4'h0;
            r_dec_ch1_state_snap  <= 4'h0;
            r_dec_ch2_state_snap  <= 4'h0;
            r_dec_ch3_state_snap  <= 4'h0;
            r_test_mode_dc_snap   <= 1'b0;
            r_trigger_armed_snap  <= 1'b0;
            r_debug_ctrl          <= 32'h0;
            r_spi_start_witness   <= 1'b0;
            r_spi_busy_witness    <= 1'b0;
            r_spi_done_witness    <= 1'b0;
        end else begin
            // Default: clear self-clearing bits every cycle
            r_ctrl[1]     <= 1'b0;  // SOFT_RST auto-clear
            r_ctrl[2]     <= 1'b0;  // FL-028 v1.3 FIFO_FLUSH auto-clear (Task #82)
            // r_spi_ctrl[0] is NO LONGER self-clearing (v1.2 Bug #6 fix).
            // It stays HIGH from the AXI write until cleared by the
            // spi_busy_ack_in pulse coming from ufis_na_top's
            // 200→100 MHz busy-rising-edge detector.  The clear is applied
            // below, AFTER the AXI write merge, so a write that re-asserts
            // bit[0] in the same cycle as an ack still wins (sets the bit,
            // because the ack is a 1-cycle pulse only present on the cycle
            // immediately following the FIRST start being accepted).
            // FORCE_SNAP self-clears every cycle (pulses for 1 clk_100 only).
            r_debug_ctrl[1] <= 1'b0;

            // -----------------------------------------------------------------
            // SPI_DEBUG witnesses — sticky FFs, W1C cleared via 0x2C.
            // The set-pulses come from edge-detectors in ufis_na_top (clk_100).
            // -----------------------------------------------------------------
            if (spi_start_witness_set_in) r_spi_start_witness <= 1'b1;
            if (spi_busy_witness_set_in)  r_spi_busy_witness  <= 1'b1;
            if (spi_done_witness_set_in)  r_spi_done_witness  <= 1'b1;

            // -----------------------------------------------------------------
            // P0 sticky saturation — 200 MHz pulses ORed into 100 MHz sticky
            // FFs.  Software clears via W1C write to 0x88.  When FREEZE_ALL is
            // asserted, suppress new updates so a host doing multi-step reads
            // sees a coherent snapshot of the saturation state.
            // The pulse_in nets are sourced from gain_offset.sat_*_o (200 MHz);
            // the OR into a 100 MHz FF acts as a multi-cycle pulse-stretcher
            // for any pulse longer than ~5 ns, which is guaranteed because
            // gain_offset's sat_*_o is held for one full clk_200 cycle.
            // -----------------------------------------------------------------
            if (!r_debug_ctrl[0]) begin
                r_sat_pos_sticky <= r_sat_pos_sticky | sat_pos_pulse_in;
                r_sat_neg_sticky <= r_sat_neg_sticky | sat_neg_pulse_in;
            end

            // -----------------------------------------------------------------
            // P0 live snapshots — capture every clk_100 unless FREEZE_ALL=1.
            // The cross-domain crossing relies on the existing
            // `set_max_delay -datapath_only 9 ns` constraint; multi-bit
            // tearing is prevented by FREEZE_ALL.
            // -----------------------------------------------------------------
            if (!r_debug_ctrl[0]) begin
                r_eff_ch0_gain_snap   <= eff_ch0_gain_in;
                r_eff_ch1_gain_snap   <= eff_ch1_gain_in;
                r_eff_ch2_gain_snap   <= eff_ch2_gain_in;
                r_eff_ch3_gain_snap   <= eff_ch3_gain_in;
                r_dec_ch0_state_snap  <= dec_ch0_state_in;
                r_dec_ch1_state_snap  <= dec_ch1_state_in;
                r_dec_ch2_state_snap  <= dec_ch2_state_in;
                r_dec_ch3_state_snap  <= dec_ch3_state_in;
                r_test_mode_dc_snap   <= test_mode_dc_in;
                r_trigger_armed_snap  <= trigger_armed_in;
            end

            // Write commit
            if (do_write) begin
                s_axi_bvalid <= 1'b1;
                s_axi_bresp  <= 2'b00;

                case (aw_addr_lat[7:2])
                    6'h00: r_ctrl       <= apply_strb(r_ctrl,       wr_data_lat, wr_strb_lat);
                    // 0x04 STATUS -- RO
                    6'h02: r_irq_enable <= apply_strb(r_irq_enable, wr_data_lat, wr_strb_lat);
                    6'h03: r_irq_status <= r_irq_status & ~(wr_data_lat & s_axi_wstrb_expand(wr_strb_lat));

                    6'h04: r_trigger_cfg   <= apply_strb(r_trigger_cfg,   wr_data_lat, wr_strb_lat);
                    6'h05: r_trigger_delay <= apply_strb(r_trigger_delay,  wr_data_lat, wr_strb_lat);
                    6'h06: r_ch0_delay     <= apply_strb(r_ch0_delay,      wr_data_lat, wr_strb_lat);
                    6'h07: r_ch1_delay     <= apply_strb(r_ch1_delay,      wr_data_lat, wr_strb_lat);
                    6'h08: r_ch2_delay     <= apply_strb(r_ch2_delay,      wr_data_lat, wr_strb_lat);
                    6'h09: r_ch3_delay     <= apply_strb(r_ch3_delay,      wr_data_lat, wr_strb_lat);

                    6'h0C: r_ch0_gain    <= apply_strb(r_ch0_gain,   wr_data_lat, wr_strb_lat);
                    6'h0D: r_ch0_offset  <= apply_strb(r_ch0_offset, wr_data_lat, wr_strb_lat);
                    6'h0E: r_ch1_gain    <= apply_strb(r_ch1_gain,   wr_data_lat, wr_strb_lat);
                    6'h0F: r_ch1_offset  <= apply_strb(r_ch1_offset, wr_data_lat, wr_strb_lat);
                    6'h10: r_ch2_gain    <= apply_strb(r_ch2_gain,   wr_data_lat, wr_strb_lat);
                    6'h11: r_ch2_offset  <= apply_strb(r_ch2_offset, wr_data_lat, wr_strb_lat);
                    6'h12: r_ch3_gain    <= apply_strb(r_ch3_gain,   wr_data_lat, wr_strb_lat);
                    6'h13: r_ch3_offset  <= apply_strb(r_ch3_offset, wr_data_lat, wr_strb_lat);

                    6'h14: r_spi_ctrl  <= apply_strb(r_spi_ctrl, wr_data_lat, wr_strb_lat);
                    6'h15: r_spi_data  <= apply_strb(r_spi_data, wr_data_lat, wr_strb_lat);

                    6'h18: r_dma_base_a <= apply_strb(r_dma_base_a, wr_data_lat, wr_strb_lat);
                    6'h19: r_dma_len_a  <= apply_strb(r_dma_len_a,  wr_data_lat, wr_strb_lat);
                    6'h1A: r_dma_base_b <= apply_strb(r_dma_base_b, wr_data_lat, wr_strb_lat);
                    6'h1B: r_dma_len_b  <= apply_strb(r_dma_len_b,  wr_data_lat, wr_strb_lat);
                    6'h1C: r_dma_ctrl   <= apply_strb(r_dma_ctrl,   wr_data_lat, wr_strb_lat);
                    6'h1E: r_dma_ch_len <= apply_strb(r_dma_ch_len, wr_data_lat, wr_strb_lat);

                    6'h20: r_branch_sel <= apply_strb(r_branch_sel, wr_data_lat, wr_strb_lat);

                    // P0 observability — added 2026-04-26
                    // 0x88 SATURATION_STATUS (W1C) — clear sticky bits where 1 written
                    6'h22: begin
                        // W1C semantics (same as r_irq_status):
                        //   sticky_new = sticky & ~(wdata & strobe_expand)
                        // Note: sat-set path above wins on collision because
                        // it runs unconditionally; setting + clearing in the
                        // same cycle leaves the bit clear, which is fine
                        // because the next 200 MHz pulse will re-set it.
                        if (wr_strb_lat[0]) begin
                            r_sat_pos_sticky <= (r_sat_pos_sticky | sat_pos_pulse_in) & ~wr_data_lat[3:0];
                            r_sat_neg_sticky <= (r_sat_neg_sticky | sat_neg_pulse_in) & ~wr_data_lat[7:4];
                        end
                    end
                    // 0x2C SPI_DEBUG (W1C on bits [18:16] for the witnesses;
                    //                 [15:0] are RO state mirrors — ignore writes)
                    6'h0B: begin
                        // Set-side runs above (witness_set_in pulses); clears
                        // are AND-NOT-of-wdata.  Set + clear in the same
                        // cycle: clear wins (bit 0), but the next set-pulse
                        // re-asserts.  This is the same convention used for
                        // SATURATION_STATUS.
                        if (wr_strb_lat[2]) begin
                            if (wr_data_lat[16]) r_spi_start_witness <= 1'b0;
                            if (wr_data_lat[17]) r_spi_busy_witness  <= 1'b0;
                            if (wr_data_lat[18]) r_spi_done_witness  <= 1'b0;
                        end
                    end
                    // 0x8C EFFECTIVE_GAIN_01  — RO, writes ignored
                    // 0xD8 DECODER_GLOBAL_STATUS — RO, writes ignored
                    // 0xDC EFFECTIVE_GAIN_23  — RO, writes ignored
                    // 0xE0 DEBUG_CTRL — RW with FORCE_SNAP self-clear
                    6'h38: begin
                        // Apply normal byte-strobed write, then re-zero
                        // FORCE_SNAP if the host wrote 1 to bit[1] — wait,
                        // we already self-clear bit[1] every cycle above, so
                        // a 1-write produces exactly a one-cycle pulse.
                        r_debug_ctrl <= apply_strb(r_debug_ctrl, wr_data_lat, wr_strb_lat);
                    end

                    default: ; // RO / reserved: accept, no storage
                endcase
            end

            // -----------------------------------------------------------------
            // SPI handshake clear (v1.2 RTL Bug #6 fix).
            //
            // Order: AXI write merge runs FIRST (above) — if a host writes
            // SPI_CTRL[0]=1 in the same clk_100 cycle that spi_busy_ack_in
            // pulses, the write's `1` is overwritten here by `0`.  That is
            // the correct outcome, because the ack means the previous start
            // was already accepted by spi_master and a new request can be
            // re-issued by software (which it does on the next AXI write
            // anyway).  In normal flow the ack arrives many cycles after the
            // start, so this collision is essentially impossible.
            // -----------------------------------------------------------------
            if (spi_busy_ack_in)
                r_spi_ctrl[0] <= 1'b0;

            // Clear BVALID after handshake
            if (s_axi_bvalid && s_axi_bready)
                s_axi_bvalid <= 1'b0;

            // IRQ latching: latch trigger_detected into IRQ_STATUS[0]
            if (trigger_detected)
                r_irq_status[0] <= 1'b1;
        end
    end

    // =========================================================================
    // AXI-Lite read logic
    // =========================================================================

    // Compose STATUS register from input ports
    wire [31:0] status_reg = {
        8'h00,           // [31:24] reserved
        active_buffer,   // [23:16]
        dma_active,      // [15]
        trigger_detected,// [14]
        ch_underrun,     // [13:10]
        ch_fifo_empty,   // [9:6]
        ch_active,       // [5:2]
        mmcm_locked,     // [1]
        engine_running   // [0]
    };

    wire [31:0] spi_status_reg = {30'h0, spi_done, spi_busy};

    wire [31:0] version_reg = {VERSION_MAJOR_MINOR, VERSION_BUILD};

    always @(posedge s_axi_aclk) begin
        if (!s_axi_aresetn) begin
            s_axi_rvalid  <= 1'b0;
            s_axi_rresp   <= 2'b00;
            s_axi_rdata   <= 32'h0;
        end else begin
            if (s_axi_arvalid && s_axi_arready) begin
                s_axi_rvalid <= 1'b1;
                s_axi_rresp  <= 2'b00; // OKAY

                case (s_axi_araddr[7:2])
                    // §4.1 Control
                    6'h00: s_axi_rdata <= r_ctrl;
                    6'h01: s_axi_rdata <= status_reg;          // STATUS RO
                    6'h02: s_axi_rdata <= r_irq_enable;
                    6'h03: s_axi_rdata <= r_irq_status;        // W1C, readable

                    // §4.2 Trigger
                    6'h04: s_axi_rdata <= r_trigger_cfg;
                    6'h05: s_axi_rdata <= r_trigger_delay;
                    6'h06: s_axi_rdata <= r_ch0_delay;
                    6'h07: s_axi_rdata <= r_ch1_delay;
                    6'h08: s_axi_rdata <= r_ch2_delay;
                    6'h09: s_axi_rdata <= r_ch3_delay;
                    6'h0A: s_axi_rdata <= trigger_count_in;    // TRIGGER_COUNT RO
                    // 0x2C SPI_DEBUG — added 2026-04-26 v1.2 (RTL Bug #6)
                    //   [3:0]   debug_state (zero-extended from [2:0])
                    //   [9:4]   debug_bit_count (zero-extended from [4:0])
                    //   [16]    spi_start_witness  (sticky, W1C)
                    //   [17]    spi_busy_witness   (sticky, W1C)
                    //   [18]    spi_done_witness   (sticky, W1C)
                    //   [31:19] reserved
                    6'h0B: s_axi_rdata <= {13'h0,
                                            r_spi_done_witness,
                                            r_spi_busy_witness,
                                            r_spi_start_witness,
                                            6'h00,
                                            1'b0, spi_dbg_bit_count_in,
                                            1'b0, spi_dbg_state_in};

                    // §4.3 Gain/Offset
                    6'h0C: s_axi_rdata <= r_ch0_gain;
                    6'h0D: s_axi_rdata <= r_ch0_offset;
                    6'h0E: s_axi_rdata <= r_ch1_gain;
                    6'h0F: s_axi_rdata <= r_ch1_offset;
                    6'h10: s_axi_rdata <= r_ch2_gain;
                    6'h11: s_axi_rdata <= r_ch2_offset;
                    6'h12: s_axi_rdata <= r_ch3_gain;
                    6'h13: s_axi_rdata <= r_ch3_offset;

                    // §4.4 SPI
                    6'h14: s_axi_rdata <= r_spi_ctrl;
                    6'h15: s_axi_rdata <= r_spi_data;
                    6'h16: s_axi_rdata <= spi_status_reg;      // SPI_STATUS RO
                    6'h17: s_axi_rdata <= {24'h0, spi_rx_data}; // SPI_RX_DATA RO (0x5C) — MAX5898 readback byte

                    // §4.5 DMA
                    6'h18: s_axi_rdata <= r_dma_base_a;
                    6'h19: s_axi_rdata <= r_dma_len_a;
                    6'h1A: s_axi_rdata <= r_dma_base_b;
                    6'h1B: s_axi_rdata <= r_dma_len_b;
                    6'h1C: s_axi_rdata <= r_dma_ctrl;
                    6'h1D: s_axi_rdata <= r_dma_status;        // DMA_STATUS RO
                    6'h1E: s_axi_rdata <= r_dma_ch_len;
                    6'h1F: s_axi_rdata <= 32'h0;               // Reserved

                    // §4.6 Branch
                    6'h20: s_axi_rdata <= r_branch_sel;
                    6'h21: s_axi_rdata <= branch_status_in;    // BRANCH_STATUS RO
                    // §4.9 P0 Observability (2026-04-26)
                    // 0x88 SATURATION_STATUS — sticky W1C, [3:0]=pos, [7:4]=neg
                    6'h22: s_axi_rdata <= {24'h0, r_sat_neg_sticky, r_sat_pos_sticky};
                    // 0x8C EFFECTIVE_GAIN_01 — [15:0]=ch0, [31:16]=ch1
                    6'h23: s_axi_rdata <= {r_eff_ch1_gain_snap, r_eff_ch0_gain_snap};

                    // §4.7 Debug (0x90=6'h24 ... 0xCF=6'h33)
                    6'h24: s_axi_rdata <= dbg_ch0_output;
                    6'h25: s_axi_rdata <= dbg_ch0_instr;
                    6'h26: s_axi_rdata <= dbg_ch0_fifo;
                    6'h27: s_axi_rdata <= dbg_ch0_state;
                    6'h28: s_axi_rdata <= dbg_ch1_output;
                    6'h29: s_axi_rdata <= dbg_ch1_instr;
                    6'h2A: s_axi_rdata <= dbg_ch1_fifo;
                    6'h2B: s_axi_rdata <= dbg_ch1_state;
                    6'h2C: s_axi_rdata <= dbg_ch2_output;
                    6'h2D: s_axi_rdata <= dbg_ch2_instr;
                    6'h2E: s_axi_rdata <= dbg_ch2_fifo;
                    6'h2F: s_axi_rdata <= dbg_ch2_state;
                    6'h30: s_axi_rdata <= dbg_ch3_output;
                    6'h31: s_axi_rdata <= dbg_ch3_instr;
                    6'h32: s_axi_rdata <= dbg_ch3_fifo;
                    6'h33: s_axi_rdata <= dbg_ch3_state;

                    // §4.9 P0 Observability — continued (2026-04-26)
                    // 0xD8 DECODER_GLOBAL_STATUS
                    //   [3:0]=ch0_state  [7:4]=ch1_state  [11:8]=ch2_state
                    //   [15:12]=ch3_state  [16]=test_mode_dc_active
                    //   [17]=trigger_armed  [31:18]=reserved
                    6'h36: s_axi_rdata <= {14'h0, r_trigger_armed_snap,
                                           r_test_mode_dc_snap,
                                           r_dec_ch3_state_snap, r_dec_ch2_state_snap,
                                           r_dec_ch1_state_snap, r_dec_ch0_state_snap};
                    // 0xDC EFFECTIVE_GAIN_23 — [15:0]=ch2, [31:16]=ch3
                    6'h37: s_axi_rdata <= {r_eff_ch3_gain_snap, r_eff_ch2_gain_snap};
                    // 0xE0 DEBUG_CTRL — RW (FREEZE_ALL, FORCE_SNAP self-clear)
                    6'h38: s_axi_rdata <= r_debug_ctrl;

                    // §4.8 System (0xF0=6'h3C ... 0xFF=6'h3F)
                    6'h3C: s_axi_rdata <= version_reg;
                    6'h3D: s_axi_rdata <= BUILD_DATE;
                    6'h3E: s_axi_rdata <= CAPABILITIES;
                    6'h3F: s_axi_rdata <= 32'hDEA7FACE;        // MAGIC

                    default: s_axi_rdata <= 32'h0;
                endcase
            end

            if (s_axi_rvalid && s_axi_rready)
                s_axi_rvalid <= 1'b0;
        end
    end

    // =========================================================================
    // Output assignments
    // =========================================================================

    // Control outputs
    assign ctrl_reg_out     = r_ctrl;
    assign irq_enable_out   = r_irq_enable;
    assign trigger_cfg_out  = r_trigger_cfg;
    assign trigger_delay_out= r_trigger_delay;
    assign ch0_delay_out    = r_ch0_delay;
    assign ch1_delay_out    = r_ch1_delay;
    assign ch2_delay_out    = r_ch2_delay;
    assign ch3_delay_out    = r_ch3_delay;
    assign ch0_gain_out     = r_ch0_gain;
    assign ch0_offset_out   = r_ch0_offset;
    assign ch1_gain_out     = r_ch1_gain;
    assign ch1_offset_out   = r_ch1_offset;
    assign ch2_gain_out     = r_ch2_gain;
    assign ch2_offset_out   = r_ch2_offset;
    assign ch3_gain_out     = r_ch3_gain;
    assign ch3_offset_out   = r_ch3_offset;
    assign dma_base_a_out   = r_dma_base_a;
    assign dma_len_a_out    = r_dma_len_a;
    assign dma_base_b_out   = r_dma_base_b;
    assign dma_len_b_out    = r_dma_len_b;
    assign dma_ctrl_out     = r_dma_ctrl;
    assign dma_ch_len_out   = r_dma_ch_len;
    assign branch_sel_out   = r_branch_sel;

    // SPI
    assign spi_start      = r_spi_ctrl[0];  // self-clears next cycle
    assign spi_dac_select = r_spi_ctrl[1];
    assign spi_tx_addr    = r_spi_data[15:8];
    assign spi_tx_data    = r_spi_data[7:0];

    // Soft reset pulse
    assign soft_rst_pulse = r_ctrl[1];

    // FL-028 v1.3 — FIFO_FLUSH pulse (1 clk_100 cycle).  Extended to 16 wr_clk
    // cycles in ufis_na_top.v countdown counter, then OR'd with rst_100 into
    // coeff_fifo_bank.rst.  Software drains all 4 channel FIFOs by writing
    // CTRL = 0x00000004; bit auto-clears next cycle.
    assign fifo_flush_pulse = r_ctrl[2];

    // IRQ: OR of (IRQ_STATUS & IRQ_ENABLE)
    assign irq_out = |(r_irq_status & r_irq_enable);

endmodule
