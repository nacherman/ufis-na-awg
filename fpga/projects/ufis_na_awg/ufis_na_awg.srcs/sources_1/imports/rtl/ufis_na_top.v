//============================================================================
// Project:  UFIS_NA AWG System
// File:     ufis_na_top.v
// Author:   Nils_Achermann
// Date:     2026-04-26
// Version:  14.5
//
// Description:
//   Top-level wrapper for Phase 02-21.
//   Instantiates:
//     - system_wrapper      : Zynq PS block design (PS7 + MMCM + resets
//                             + AXI Interconnect + AXI DMA for HP0)
//     - dac_lvds_output     : Phase 02 LVDS driver for both MAX5898 DACs
//     - spi_master          : Phase 03 SPI master for DAC configuration
//     - awg_registers       : Phase 04 AXI-Lite slave (64 regs, 0x43C00000)
//     - waveform_engine_4ch : Phase 06 4-channel polynomial evaluator
//     - coeff_fifo_bank     : Phase 07 4-channel async FIFO bank (4 x BRAM)
//     - instruction_decoder : Phase 08-15 per-channel FSM v4.1 (x4)
//     - sine_engine        : Phase 13-15 standalone SINE/CHIRP/MOD DDS (x4)
//     - waveform_primitives : Phase 09 Enhancement B BRAM primitive player (x4)
//     - trigger_system      : Phase 10 external trigger input conditioning (x1)
//     - gain_offset         : Phase 11 per-channel DSP48 gain/offset (x4)
//     - dither_gen          : Phase 21 TPDF dither generator, last stage before DAC (x4)
//
//   Phase 11 additions over Phase 10:
//     - 4 x gain_offset instances inserted between DAC mux and LVDS output.
//     - Each gain_offset driven by its channel's decoder ch_gain/ch_offset
//       shadow registers (initialized to unity/zero; updated by SET_GAIN 0xB).
//     - instruction_decoder v2.2: adds SET_GAIN opcode (0xB) — single-cycle
//       instruction that updates ch_gain[31:0] and ch_offset[15:0].
//     - Adds 4 DSP48E1 (one per channel) and ~60 LUT / ~140 FF.
//     - DAC mux outputs renamed pre_go_chN; LVDS now driven by go_chN_out.
//     - VERSION_MAJOR_MINOR bumped to 16'h0B00.
//
//   Phase 10 additions over Phase 09:
//     - trigger_system: 3-FF synchronizer, edge detect, debounce, global delay,
//       4x per-channel delay counters. TRIGGER_IN pin on W14 (Bank 34, LVCMOS25).
//     - instruction_decoder v2.1: adds TRIGGER opcode (0x8) — decoder suspends
//       at S_IDLE until next ch_trigger_fire pulse on trigger_start input.
//     - trigger_start for each decoder now driven by ch_trigger_fire[N] (single-
//       cycle pulse from trigger_system) instead of eval_enable_200 level signal.
//     - trigger_detected and trigger_count wired from trigger_system to awg_registers.
//     - TRIGGER_CFG, TRIGGER_DELAY, CHx_DELAY registers from awg_registers connected
//       to trigger_system configuration inputs.
//
//   CDC summary (all domains explicit):
//     100 MHz --> 200 MHz: engine_start, SOFT_RST (2-FF + rising-edge detect)
//     100 MHz --> 200 MHz: spi_start (2-FF + rising-edge detect, v14.1)
//     100 MHz --> 200 MHz: spi_dac_select (2-FF, v14.1)
//     100 MHz --> 200 MHz: spi_tx_addr, spi_tx_data (direct wire -- stable before start)
//     200 MHz --> 100 MHz: per-channel overflow (4 x 2-FF), underrun (4 x 2-FF)
//     200 MHz --> 100 MHz: spi_busy, spi_done (2-FF each, v14.1)
//     100 MHz (wr_clk) --> 200 MHz (rd_clk): handled inside coeff_fifo (XPM)
//     Decoder outputs (200 MHz) to awg_registers (100 MHz): 2-FF synchronisers
//     on instruction_count (slowly-changing debug counter).
//     trigger_system inputs (trigger_cfg etc.) are 100 MHz registers; multi-cycle
//     path acceptable — registers change at most once per ms.
//     gain/offset shadow regs (200 MHz decoder): updated by OP_GAIN instruction
//     during active playback sequence; multi-cycle path acceptable.
//     CTRL[11:8] dither_bits (100 MHz) -> 200 MHz: 2-FF synchroniser; changes
//     only on AXI write, safe for multi-bit CDC on slowly-changing field.
//
//   v9.0 changes from v8.0:
//     - Added 4 x gain_offset instances in 200 MHz data path.
//     - Decoder v2.2: added ch_gain[31:0] and ch_offset[15:0] output ports.
//     - Connected ch_gain/ch_offset from each decoder to its gain_offset.
//     - Renamed pre-gain-offset DAC mux wires from dac_chN_in to pre_go_chN.
//     - LVDS dac_chN_in now driven by gain_offset go_chN_out wires.
//     - VERSION_MAJOR_MINOR bumped to 16'h0B00.
//
//   v14.2 changes from v14.1 (timing fix -- remove over-synchronised multi-bit buses):
//     - Removed 2-FF synchronisers for spi_tx_addr/spi_tx_data (32 FFs freed).
//       CPU writes {addr,data} as one AXI register ~300 ns before asserting spi_start.
//       spi_start 2-FF sync guarantees >=10 ns hold time; 300 ns >> 10 ns.
//       Multi-bit 2-FF sync on static buses causes bus-skew metastability anyway.
//       Freed 32 FFs restore decoder cell placement; recovers WNS from -0.526 ns.
//
//   v14.5 changes from v14.4 (timing fix -- gain/offset → DSP48 A-port pipeline):
//     - Failing path after v14.4 SPI-CDC fix:
//         axi_ch0_gain_200_reg[15]/C  →  i_go_ch0/product_raw_reg/A[15]
//         0 LUT levels, 0.518 ns logic + 0.768 ns route = 1.286 ns
//         WNS = -0.017 ns (pure FDRE → DSP48 A-port, 60 % routing dominated)
//     - Six rebuilds attempted to constrain placement with an XDC pblock around
//       axi_chN_gain_200 / axi_chN_offset_200 / axi_chN_*_ff1; all six failed
//       because `get_cells` on the same hierarchy returned 0 cells in the build
//       context even though `open_checkpoint` returned 136 cells with the same
//       query — confirmed structural Vivado evaluation-context quirk (see
//       TIMING_CLOSURE_LEARNINGS.md, 2026-04-26 entry).
//     - Fix: insert one clk_200 pipeline FF between eff_chN_gain / eff_chN_offset
//       and the gain_offset i_go_chN gain/offset ports, breaking the 0-LUT path
//       into two registered hops. Expected WNS recovery ≈ +0.20 ns (deterministic;
//       removes the entire failing route by introducing a placement-free
//       intermediate FF). Net WNS estimate: -0.017 ns → +0.18 ns.
//     - 192 FF cost (32-bit gain × 4 + 16-bit offset × 4 = 192). 0 LUT cost.
//     - EFFECTIVE_GAIN readback (0x8C / 0xDC) intentionally taps the PRE-pipeline
//       eff_chN_gain wires so software sees the requested gain immediately,
//       not the DSP-delayed sample. Confirmed in awg_registers.eff_chN_gain_in
//       wiring at lines 1211-1214 — unchanged.
//     - Pipeline FFs carry (* shreg_extract = "no", keep = "true" *) to prevent
//       SRL absorption / merge with downstream DSP-internal A-port registers.
//     - Adds 1 cycle of gain-settling latency at the gain_offset DSP A-port,
//       invisible to all existing testbenches because gain is set once before
//       each waveform and held throughout playback (>>1 cycle).
//
//   v14.4 changes from v14.3 (RTL Bug #6 — SPI level handshake CDC):
//     - Diagnosis: r_spi_ctrl[0] in awg_registers self-cleared every clk_100
//       cycle, producing a 10-ns start pulse that the 100→200 MHz 2-FF sync
//       at lines 676–691 (v14.3 source-side edge-detect) could miss when
//       routing slack ate the budget.  spi_master never saw `start`, FSM
//       parked in S_IDLE, SPI_STATUS=0x0 forever.  Empirically confirmed on
//       bitstream `p0_observability_2026-04-26` (devmem 0x43C00050 → 0,
//       0x43C00058 stays 0 indefinitely after manual fire).
//     - Fix Part 1 (awg_registers.v v1.2): r_spi_ctrl[0] is now a level —
//       stays HIGH from the AXI write until cleared by `spi_busy_ack_in`,
//       a 1-cycle clk_100 pulse derived from the rising edge of the already-
//       synchronised `spi_busy_sig` (200→100 MHz busy net).
//     - Fix Part 2 (this file): the source-side edge-detect (cdc_spi_start_delay,
//       spi_start_200 = ff[1] & ~delay) is REMOVED.  Pure level CDC stays.
//       Edge-detect is moved to the SINK side on clk_200:
//          reg cdc_spi_start_ff_d_200;
//          always @(posedge clk_200) cdc_spi_start_ff_d_200 <= cdc_spi_start_ff[1];
//          wire spi_start_200 = cdc_spi_start_ff[1] & ~cdc_spi_start_ff_d_200;
//       This guarantees spi_master sees a clean 1-cycle pulse whenever the
//       level rises in the 200 MHz domain, no matter how long the source
//       holds it HIGH.
//     - New ack path (200→100 MHz): rising-edge of spi_busy_sig (already
//       2-FF synchronised) on clk_100 generates spi_busy_ack_pulse_100,
//       wired to awg_registers.spi_busy_ack_in.
//     - Free observability witnesses (3 × sticky FF) are added on clk_100:
//       spi_start_witness / spi_busy_witness / spi_done_witness — the first
//       set when cdc_spi_start_ff[1] is sampled HIGH (re-synced into 100 MHz),
//       the others on rising edges of spi_busy_sig / spi_done_sig.  These
//       cross to awg_registers.spi_*_witness_set_in (1-cycle pulses), held
//       sticky there.  W1C clears via SPI_DEBUG @ 0x2C bits [18:16].
//     - spi_master.debug_state[2:0] and debug_bit_count[4:0] are now wired
//       (previously tied off at lines 1273–1274) and 2-FF synced to clk_100,
//       feeding awg_registers.spi_dbg_state_in / spi_dbg_bit_count_in.  Multi-
//       bit tearing during a state transition is acceptable — these are
//       diagnostic-only and the SPI bit clock is far slower than clk_100.
//
//   v14.3 changes from v14.2 (DATACLK phase shift + SPI done pulse capture):
//     - Added local PLLE2_BASE + BUFG to generate clk_200_p90 from clk_200.
//     - i_dac_lvds DATACLK ODDRs now use clk_200_p90 via new clk_dataclk port.
//       Data and SELIQ remain on clk_200.
//     - Added spi_done pulse stretcher in 200 MHz domain before 200->100 CDC.
//       Extends 1-cycle done pulse to ensure reliable 100 MHz status capture.
//
//   v14.1 changes from v14.0 (CDC fix -- SPI clock-domain crossing):
//     - Added 2-FF synchronisers for spi_start, spi_dac_select, spi_busy, spi_done.
//     - spi_start: 2-FF + rising-edge detect (1-cycle pulse in 200 MHz domain).
//     - spi_dac_select: 2-FF synchroniser to 200 MHz.
//     - spi_tx_addr, spi_tx_data: 2-FF synchronisers to 200 MHz (removed in v14.2).
//     - spi_busy, spi_done: 2-FF synchronisers from 200 MHz back to 100 MHz.
//     - spi_busy_sig_raw / spi_done_sig_raw: intermediate wires from spi_master.
//     - spi_busy_sig / spi_done_sig now driven by CDC assigns (not direct wires).
//     - All CDC flip-flops annotated (ASYNC_REG = "TRUE") per Xilinx UG901.
//     - Bug effect: spi_master could miss start pulse, DAC never initialises (0V).
//
//   v14.0 changes from v13.0 (Phase 21 -- TPDF Output Dithering):
//     - Added 4 x dither_gen instances in 200 MHz data path, after gain_offset.
//     - Renamed gain_offset sample_out wires dac_chN_in -> go_chN_out.
//     - New dac_chN_in wires driven by dither_gen sample_out (per channel).
//     - dither_bits [3:0] sourced from CTRL[11:8] (2-FF CDC to 200 MHz domain).
//     - CTRL[11:8] were previously unused; now assigned as DITHER_BITS field.
//     - LVDS driver now receives TPDF-dithered samples (last stage in data path).
//     - VERSION_MAJOR_MINOR bumped to 16'h1100.
//
// License:  Proprietary -- All rights reserved
//============================================================================
`timescale 1ns / 1ps

module ufis_na_top (
    // -----------------------------------------------------------------------
    // PS DDR and FIXED_IO  (must be top-level ports for PS7 MIO)
    // -----------------------------------------------------------------------
    inout  wire [14:0] DDR_addr,
    inout  wire [2:0]  DDR_ba,
    inout  wire        DDR_cas_n,
    inout  wire        DDR_ck_n,
    inout  wire        DDR_ck_p,
    inout  wire        DDR_cke,
    inout  wire        DDR_cs_n,
    inout  wire [3:0]  DDR_dm,
    inout  wire [31:0] DDR_dq,
    inout  wire [3:0]  DDR_dqs_n,
    inout  wire [3:0]  DDR_dqs_p,
    inout  wire        DDR_odt,
    inout  wire        DDR_ras_n,
    inout  wire        DDR_reset_n,
    inout  wire        DDR_we_n,
    inout  wire        FIXED_IO_ddr_vrn,
    inout  wire        FIXED_IO_ddr_vrp,
    inout  wire [53:0] FIXED_IO_mio,
    inout  wire        FIXED_IO_ps_clk,
    inout  wire        FIXED_IO_ps_porb,
    inout  wire        FIXED_IO_ps_srstb,

    // -----------------------------------------------------------------------
    // DAC 1 LVDS outputs -- Bank 34 (XDC: dac1_*)
    // -----------------------------------------------------------------------
    output wire        dac1_dataclk_p,
    output wire        dac1_dataclk_n,
    output wire [15:0] dac1_d_p,
    output wire [15:0] dac1_d_n,
    output wire        dac1_seliq_p,
    output wire        dac1_seliq_n,

    // -----------------------------------------------------------------------
    // DAC 2 LVDS outputs -- Bank 35 (XDC: dac2_*)
    // -----------------------------------------------------------------------
    output wire        dac2_dataclk_p,
    output wire        dac2_dataclk_n,
    output wire [15:0] dac2_d_p,
    output wire [15:0] dac2_d_n,
    output wire        dac2_seliq_p,
    output wire        dac2_seliq_n,

    // -----------------------------------------------------------------------
    // DAC A SPI -- Bank 34
    // -----------------------------------------------------------------------
    output wire        spi_sclk_a,
    output wire        spi_mosi_a,
    input  wire        spi_miso_a,
    output wire        spi_dac1_cs_n,

    // -----------------------------------------------------------------------
    // DAC B SPI -- Bank 35
    // -----------------------------------------------------------------------
    output wire        spi_sclk_b,
    output wire        spi_mosi_b,
    input  wire        spi_miso_b,
    output wire        spi_dac2_cs_n,

    // -----------------------------------------------------------------------
    // DAC RESET lines — RESTORED 2026-04-25 per Avnet MicroZed Hardware
    // User Guide JX2 table + Netlist.txt + original carrier XDC.
    //   W14 = JX1 A30 = RESET_COMP1 (DAC1 reset, single-ended LVCMOS25)
    //   D20 = JX2 B26 = RESET_COMP2 (DAC2 reset, single-ended LVCMOS25)
    // Active-low. Driven HIGH (released) once PLL locks.
    //
    // Important: D20 is also the N-leg of MicroZed's JX2_LVDS_3 pair (D19/D20),
    // but the carrier board wires D20 specifically to DAC2 RESET#, so we use
    // it as a single-ended LVCMOS25 output. test_mode_bypass build proved
    // this works (DAC2 responds to SPI). Driving D19/D20 as a 200 MHz LVDS
    // DDR clock crashes the system because D19 is the TTL_trigger_shift
    // input net — that's the wrong direction.
    //
    // The previously-attempted "no dac2_reset_n" approach (no driver on D20)
    // was abandoned: leaving D20 unconstrained risks a weak board-level
    // pull on the trace holding DAC2 in reset on power-up.
    // -----------------------------------------------------------------------
    output wire        dac1_reset_n,
    output wire        dac2_reset_n,

    // -----------------------------------------------------------------------
    // DAC MASTER CLOCK FORWARD — ADDED 2026-04-24
    // CLK_A is a 200 MHz LVDS clock forward from the FPGA to U14 (DS25CP102
    // dual clock buffer). U14 forwards it as CLKout_DAC1_P/N into DAC1's CLK
    // master-clock input. The original carrier's bitstream drives T12/U12 for
    // the same purpose. Without this, DAC1 has no master clock at all (its
    // internal DAC-core timing is unsourced when interp != 1x); with interp=1x
    // the DAC derives timing from DATACLK, but the original carrier provides
    // CLK_A anyway, so we match that behavior.
    // CLK_B (for DAC2) is NOT driven (JX2_LVDS_1 pair has 0 / 2 bits
    // of configuration), so we omit it. DAC2's master clock comes from U11
    // via an onboard oscillator or U8 path that does not involve the FPGA.
    // -----------------------------------------------------------------------
    output wire        clk_a_p,            // CLK_A_P → carrier U14.IN1_P → DAC1 CLK_P
    output wire        clk_a_n             // CLK_A_N → carrier U14.IN1_N → DAC1 CLK_N
    // Phase 10 trigger_in_pin REMOVED — W14 conflict with DAC1 RESET.
    // If external-trigger input is needed, pick a pin NOT already assigned
    // by the carrier-board pinout.
);

    // =========================================================================
    // Internal wires -- clocks and resets from block design
    // =========================================================================
    wire        clk_200;        // 200 MHz from clk_wiz_0/clk_out1
    wire        rst_200_n;      // Active-low reset for 200 MHz domain
    wire        clk_100;        // 100 MHz from clk_wiz_0/clk_out2
    wire        rst_100_n;      // Active-low reset for 100 MHz domain
    wire        clk_200_p90;    // 200 MHz, +90 deg (DATACLK forwarding only)
    wire        clk_200_p90_unbuf;
    wire        pll_dataclk_fb;
    wire        pll_dataclk_locked;

    // Active-high resets (convenience aliases).
    // FL-031 (2026-04-29): max_fanout=64 RTL attribute prevents AggressiveExplore
    // phys_opt from collapsing replicated reset trees.  In FL-030, rst_200
    // replication collapsed 12 -> 3 copies (per-module fanout 403 -> ~2289 in
    // the merged net), causing spi_master FSM reset edges to skew across
    // replicas and masking the start pulse on hardware.  See FIX_LOG.md FL-031
    // and phase21_timing.xdc end-of-file block.  RTL attribute is the proven
    // pattern in this design (see Phase 21 current_opcode_r fix); XDC
    // set_property is belt-and-braces only and does not work alone here
    // because rst_200 is hierarchical, not a top-level net (every module
    // instance carries its own segment).
    (* max_fanout = 64 *) wire        rst_200;
    wire        rst_100;
    assign rst_200 = ~rst_200_n;
    assign rst_100 = ~rst_100_n;

    // =========================================================================
    // AXI-Lite interface wires (GP0 -> awg_registers)
    // =========================================================================
    wire [31:0] m_axi_awaddr;
    wire [2:0]  m_axi_awprot;
    wire        m_axi_awvalid;
    wire        m_axi_awready;
    wire [31:0] m_axi_wdata;
    wire [3:0]  m_axi_wstrb;
    wire        m_axi_wvalid;
    wire        m_axi_wready;
    wire [1:0]  m_axi_bresp;
    wire        m_axi_bvalid;
    wire        m_axi_bready;
    wire [31:0] m_axi_araddr;
    wire [2:0]  m_axi_arprot;
    wire        m_axi_arvalid;
    wire        m_axi_arready;
    wire [31:0] m_axi_rdata;
    wire [1:0]  m_axi_rresp;
    wire        m_axi_rvalid;
    wire        m_axi_rready;

    // =========================================================================
    // Phase 07 -- AXI DMA MM2S AXI-Stream (from system_wrapper)
    // DMA IP is in the block design; its MM2S output is exposed as external port.
    // Port names match what Vivado generates after BD modification in
    // impl_phase07.tcl: make_bd_intf_pins_external -> renamed to "dma_mm2s".
    // =========================================================================
    wire [63:0] dma_mm2s_tdata;
    wire        dma_mm2s_tvalid;
    wire        dma_mm2s_tready;  // output from this module back to system_wrapper
    wire [7:0]  dma_mm2s_tkeep;  // accepted, not used
    wire        dma_mm2s_tlast;   // accepted, not used

    // =========================================================================
    // SPI control wires
    // awg_registers (100 MHz) drives spi_start_reg / spi_dac_select_reg /
    // spi_tx_addr_reg / spi_tx_data_reg.  These cross to spi_master (200 MHz)
    // through CDC synchronisers declared below.  spi_busy_sig / spi_done_sig
    // are the 100 MHz synchronised versions presented to awg_registers.
    // =========================================================================
    wire        spi_start_reg;
    wire        spi_dac_select_reg;
    wire [7:0]  spi_tx_addr_reg;
    wire [7:0]  spi_tx_data_reg;
    // Raw 200 MHz outputs from spi_master (before 200→100 CDC)
    wire        spi_busy_sig_raw;
    wire        spi_done_sig_raw;
    // 100 MHz synchronised status signals presented to awg_registers
    wire        spi_busy_sig;
    wire        spi_done_sig;

    // =========================================================================
    // Phase 06 -- waveform_engine_4ch control wires
    // =========================================================================
    wire [31:0] ctrl_reg_sig;       // CTRL register (100 MHz)
    wire        soft_rst_sig;       // SOFT_RST self-clearing pulse (100 MHz)
    // FL-028 v1.3 / Task #82 — coeff_fifo_bank flush pulse (1 clk_100 cycle from
    // CTRL[2]).  Extended to 16 cycles in clk_100 domain via fifo_flush_cnt
    // countdown counter, then OR'd with rst_100 into coeff_fifo_bank.rst.
    // XPM_FIFO_ASYNC reset spec: hold rst >= 5 slowest-clock + CDC_SYNC_STAGES
    // cycles.  CDC_SYNC_STAGES=3 (per coeff_fifo.v) → minimum 8 wr_clk cycles.
    // 16 cycles is conservative.
    wire        fifo_flush_pulse_100;
    reg  [3:0]  fifo_flush_cnt = 4'h0;
    wire        fifo_flush_active;
    wire        fifo_bank_rst_100;
    wire [31:0] dma_ctrl_sig;       // DMA_CTRL register [1:0] = ch_sel (100 MHz)

    // -------------------------------------------------------------------------
    // Global CDC: 100 MHz --> 200 MHz for engine_start and SOFT_RST load
    // -------------------------------------------------------------------------
    reg  [1:0]  cdc_enable_ff;
    reg  [1:0]  cdc_load_ff;
    reg         cdc_load_ff_delay;

    wire        eval_enable_200;
    wire        eval_load_200;

    assign eval_enable_200 = cdc_enable_ff[1];
    assign eval_load_200   = cdc_load_ff[1] & ~cdc_load_ff_delay;

    always @(posedge clk_200 or negedge rst_200_n) begin
        if (!rst_200_n) begin
            cdc_enable_ff     <= 2'b00;
            cdc_load_ff       <= 2'b00;
            cdc_load_ff_delay <= 1'b0;
        end else begin
            cdc_enable_ff     <= {cdc_enable_ff[0], ctrl_reg_sig[0]};
            cdc_load_ff       <= {cdc_load_ff[0],   soft_rst_sig};
            cdc_load_ff_delay <= cdc_load_ff[1];
        end
    end

    // -------------------------------------------------------------------------
    // Per-channel overflow CDC: 200 MHz --> 100 MHz (sticky signal, 2-FF)
    //
    // ch_overflow[3:0] is the sourcing wire from gain_offset (declared at
    // line ~383 below near i_dec_chN instances). Forward-declared here so the
    // CDC always-block at line ~322 doesn't trigger Synth 8-6901 "identifier
    // 'ch_overflow' is used before its declaration" (was 8 warnings).
    // -------------------------------------------------------------------------
    wire [3:0]  ch_overflow;

    reg  [1:0]  cdc_overflow_ff0;
    reg  [1:0]  cdc_overflow_ff1;
    reg  [1:0]  cdc_overflow_ff2;
    reg  [1:0]  cdc_overflow_ff3;

    wire        ch0_overflow_100;
    wire        ch1_overflow_100;
    wire        ch2_overflow_100;
    wire        ch3_overflow_100;

    assign ch0_overflow_100 = cdc_overflow_ff0[1];
    assign ch1_overflow_100 = cdc_overflow_ff1[1];
    assign ch2_overflow_100 = cdc_overflow_ff2[1];
    assign ch3_overflow_100 = cdc_overflow_ff3[1];

    always @(posedge clk_100 or negedge rst_100_n) begin
        if (!rst_100_n) begin
            cdc_overflow_ff0 <= 2'b00;
            cdc_overflow_ff1 <= 2'b00;
            cdc_overflow_ff2 <= 2'b00;
            cdc_overflow_ff3 <= 2'b00;
        end else begin
            cdc_overflow_ff0 <= {cdc_overflow_ff0[0], ch_overflow[0]};
            cdc_overflow_ff1 <= {cdc_overflow_ff1[0], ch_overflow[1]};
            cdc_overflow_ff2 <= {cdc_overflow_ff2[0], ch_overflow[2]};
            cdc_overflow_ff3 <= {cdc_overflow_ff3[0], ch_overflow[3]};
        end
    end

    // =========================================================================
    // Phase 07 -- underrun CDC: 200 MHz (rd_clk) --> 100 MHz (AXI domain)
    // Underrun counters are in the 200 MHz domain. To expose via AXI we use
    // 2-FF synchronisers on each 16-bit count.
    // Note: this is a multi-bit CDC on a slowly-changing counter. The 2-FF
    // approach is safe here because the counter changes infrequently (only
    // on underrun events) relative to the 100 MHz read clock. A gray-code
    // synchroniser would be more rigorous; this is acceptable for debug.
    // =========================================================================
    reg  [15:0] cdc_underrun0_ff [0:1];
    reg  [15:0] cdc_underrun1_ff [0:1];
    reg  [15:0] cdc_underrun2_ff [0:1];
    reg  [15:0] cdc_underrun3_ff [0:1];

    // chN_underrun_200 are sourced from waveform_engine_4ch (declared at
    // line ~414 below near i_engine instance). Forward-declared here so the
    // CDC always-block doesn't trigger Synth 8-6901 "used before declaration"
    // (was 4 warnings).
    wire [15:0] ch0_underrun_200, ch1_underrun_200;
    wire [15:0] ch2_underrun_200, ch3_underrun_200;

    wire [15:0] ch0_underrun_100;
    wire [15:0] ch1_underrun_100;
    wire [15:0] ch2_underrun_100;
    wire [15:0] ch3_underrun_100;

    assign ch0_underrun_100 = cdc_underrun0_ff[1];
    assign ch1_underrun_100 = cdc_underrun1_ff[1];
    assign ch2_underrun_100 = cdc_underrun2_ff[1];
    assign ch3_underrun_100 = cdc_underrun3_ff[1];

    always @(posedge clk_100 or negedge rst_100_n) begin
        if (!rst_100_n) begin
            cdc_underrun0_ff[0] <= 16'h0; cdc_underrun0_ff[1] <= 16'h0;
            cdc_underrun1_ff[0] <= 16'h0; cdc_underrun1_ff[1] <= 16'h0;
            cdc_underrun2_ff[0] <= 16'h0; cdc_underrun2_ff[1] <= 16'h0;
            cdc_underrun3_ff[0] <= 16'h0; cdc_underrun3_ff[1] <= 16'h0;
        end else begin
            cdc_underrun0_ff[1] <= cdc_underrun0_ff[0];
            cdc_underrun0_ff[0] <= ch0_underrun_200;
            cdc_underrun1_ff[1] <= cdc_underrun1_ff[0];
            cdc_underrun1_ff[0] <= ch1_underrun_200;
            cdc_underrun2_ff[1] <= cdc_underrun2_ff[0];
            cdc_underrun2_ff[0] <= ch2_underrun_200;
            cdc_underrun3_ff[1] <= cdc_underrun3_ff[0];
            cdc_underrun3_ff[0] <= ch3_underrun_200;
        end
    end

    // =========================================================================
    // waveform_engine_4ch outputs
    // =========================================================================
    wire [3:0]  ch_segment_done;
    wire [3:0]  ch_active;
    // ch_overflow forward-declared earlier (line ~310) so CDC block can use it.
    wire [15:0] ch0_sample, ch1_sample, ch2_sample, ch3_sample;
    // spi_rx_data_sig forward-declared so awg_registers instance can use it
    // before the SPI CDC block at line ~1227 drives it (avoids Synth 8-8895
    // implicit-declaration warning).
    wire [7:0]  spi_rx_data_sig;
    wire [3:0]  ch_sample_valid;
    wire [15:0] dbg_ch0_output, dbg_ch1_output, dbg_ch2_output, dbg_ch3_output;
    wire [15:0] dbg_ch0_remaining, dbg_ch1_remaining, dbg_ch2_remaining, dbg_ch3_remaining;

    // =========================================================================
    // Phase 07 -- coeff_fifo_bank outputs (FIFO read side, 200 MHz domain)
    // These are wired but not yet consumed -- Phase 08 instruction decoder
    // will pop from these FIFOs and load the waveform_engine_4ch.
    // =========================================================================
    wire [63:0] fifo_ch0_rd_data, fifo_ch1_rd_data;
    wire [63:0] fifo_ch2_rd_data, fifo_ch3_rd_data;
    wire        fifo_ch0_empty,   fifo_ch1_empty;
    wire        fifo_ch2_empty,   fifo_ch3_empty;
    wire        fifo_ch0_prog_empty, fifo_ch1_prog_empty;
    wire        fifo_ch2_prog_empty, fifo_ch3_prog_empty;
    wire [3:0]  fifo_ch_full;
    wire [9:0]  fifo_ch0_wr_level, fifo_ch1_wr_level;
    wire [9:0]  fifo_ch2_wr_level, fifo_ch3_wr_level;
    // chN_underrun_200 forward-declared earlier (line ~361) for CDC block.

    // FIFO read-enable: not driven in Phase 07 (Phase 08 will connect)
    // fifo_chN_rd_en driven by instruction_decoder instances (Phase 08)
    wire        fifo_ch0_rd_en;
    wire        fifo_ch1_rd_en;
    wire        fifo_ch2_rd_en;
    wire        fifo_ch3_rd_en;

    // =========================================================================
    // Phase 08 -- instruction_decoder outputs (200 MHz domain)
    // =========================================================================
    // Per-channel evaluator load buses from decoder
    wire        dec_ch0_load,  dec_ch1_load,  dec_ch2_load,  dec_ch3_load;
    wire        dec_ch0_en,    dec_ch1_en,    dec_ch2_en,    dec_ch3_en;
    // Phase 19: widened from [47:0] (16.32) to signed [63:0] (16.48); d4/d5/qmode added
    wire signed [63:0] dec_ch0_d0,   dec_ch1_d0,   dec_ch2_d0,   dec_ch3_d0;
    wire signed [63:0] dec_ch0_d1,   dec_ch1_d1,   dec_ch2_d1,   dec_ch3_d1;
    wire signed [63:0] dec_ch0_d2,   dec_ch1_d2,   dec_ch2_d2,   dec_ch3_d2;
    wire signed [63:0] dec_ch0_d3,   dec_ch1_d3,   dec_ch2_d3,   dec_ch3_d3;
    wire signed [63:0] dec_ch0_d4,   dec_ch1_d4,   dec_ch2_d4,   dec_ch3_d4;
    wire signed [63:0] dec_ch0_d5,   dec_ch1_d5,   dec_ch2_d5,   dec_ch3_d5;
    wire        dec_ch0_qmode, dec_ch1_qmode, dec_ch2_qmode, dec_ch3_qmode;
    wire [15:0] dec_ch0_dur,  dec_ch1_dur,  dec_ch2_dur,  dec_ch3_dur;

    // Per-channel decoder debug (200 MHz)
    wire [31:0] dec_ch0_instr, dec_ch1_instr, dec_ch2_instr, dec_ch3_instr;
    wire [3:0]  dec_ch0_op,    dec_ch1_op,    dec_ch2_op,    dec_ch3_op;
    wire [3:0]  dec_ch0_state, dec_ch1_state, dec_ch2_state, dec_ch3_state;

    // Instruction count CDC: 200 MHz --> 100 MHz (2-FF, slowly-changing debug)
    reg  [31:0] cdc_instr0_ff [0:1];
    reg  [31:0] cdc_instr1_ff [0:1];
    reg  [31:0] cdc_instr2_ff [0:1];
    reg  [31:0] cdc_instr3_ff [0:1];

    wire [31:0] ch0_instr_100;
    wire [31:0] ch1_instr_100;
    wire [31:0] ch2_instr_100;
    wire [31:0] ch3_instr_100;

    assign ch0_instr_100 = cdc_instr0_ff[1];
    assign ch1_instr_100 = cdc_instr1_ff[1];
    assign ch2_instr_100 = cdc_instr2_ff[1];
    assign ch3_instr_100 = cdc_instr3_ff[1];

    always @(posedge clk_100 or negedge rst_100_n) begin
        if (!rst_100_n) begin
            cdc_instr0_ff[0] <= 32'h0; cdc_instr0_ff[1] <= 32'h0;
            cdc_instr1_ff[0] <= 32'h0; cdc_instr1_ff[1] <= 32'h0;
            cdc_instr2_ff[0] <= 32'h0; cdc_instr2_ff[1] <= 32'h0;
            cdc_instr3_ff[0] <= 32'h0; cdc_instr3_ff[1] <= 32'h0;
        end else begin
            cdc_instr0_ff[1] <= cdc_instr0_ff[0]; cdc_instr0_ff[0] <= dec_ch0_instr;
            cdc_instr1_ff[1] <= cdc_instr1_ff[0]; cdc_instr1_ff[0] <= dec_ch1_instr;
            cdc_instr2_ff[1] <= cdc_instr2_ff[0]; cdc_instr2_ff[0] <= dec_ch2_instr;
            cdc_instr3_ff[1] <= cdc_instr3_ff[0]; cdc_instr3_ff[0] <= dec_ch3_instr;
        end
    end

    // =========================================================================
    // Phase 09 -- RAW_PLAY per-channel outputs from instruction_decoder
    // =========================================================================
    wire [15:0] dec_ch0_raw_out,  dec_ch1_raw_out,  dec_ch2_raw_out,  dec_ch3_raw_out;
    wire        dec_ch0_raw_valid,dec_ch1_raw_valid,dec_ch2_raw_valid,dec_ch3_raw_valid;

    // =========================================================================
    // Phase 09 -- PRIMITIVE per-channel interface wires
    // decoder -> waveform_primitives (load parameters)
    // =========================================================================
    wire        prim0_load,   prim1_load,   prim2_load,   prim3_load;
    wire [2:0]  prim0_id,     prim1_id,     prim2_id,     prim3_id;
    wire [15:0] prim0_ampl,   prim1_ampl,   prim2_ampl,   prim3_ampl;
    wire [15:0] prim0_dc,     prim1_dc,     prim2_dc,     prim3_dc;
    wire [15:0] prim0_dur,    prim1_dur,    prim2_dur,    prim3_dur;
    // waveform_primitives -> decoder (sample feedback)
    wire [15:0] prim0_sample, prim1_sample, prim2_sample, prim3_sample;
    wire        prim0_valid,  prim1_valid,  prim2_valid,  prim3_valid;
    wire        prim0_done,   prim1_done,   prim2_done,   prim3_done;

    // =========================================================================
    // Phase 13 -- sine_engine outputs (CORDIC drive + DAC sample)
    // =========================================================================
    wire [31:0] se_ch0_cordic_phase, se_ch1_cordic_phase, se_ch2_cordic_phase, se_ch3_cordic_phase;
    wire        se_ch0_cordic_valid, se_ch1_cordic_valid, se_ch2_cordic_valid, se_ch3_cordic_valid;
    wire [15:0] dec_ch0_sine_out,     dec_ch1_sine_out,     dec_ch2_sine_out,     dec_ch3_sine_out;
    wire        dec_ch0_sine_valid,   dec_ch1_sine_valid,   dec_ch2_sine_valid,   dec_ch3_sine_valid;
    wire        se_ch0_busy, se_ch1_busy, se_ch2_busy, se_ch3_busy;
    wire        se_ch0_done, se_ch1_done, se_ch2_done, se_ch3_done;

    // decoder → sine_engine control/config
    wire        dec_ch0_sine_start,  dec_ch1_sine_start,  dec_ch2_sine_start,  dec_ch3_sine_start;
    wire        dec_ch0_chirp_start, dec_ch1_chirp_start, dec_ch2_chirp_start, dec_ch3_chirp_start;
    wire        dec_ch0_mod_start,   dec_ch1_mod_start,   dec_ch2_mod_start,   dec_ch3_mod_start;
    wire [31:0] dec_ch0_se_phase_inc, dec_ch1_se_phase_inc, dec_ch2_se_phase_inc, dec_ch3_se_phase_inc;
    wire [15:0] dec_ch0_se_amplitude, dec_ch1_se_amplitude, dec_ch2_se_amplitude, dec_ch3_se_amplitude;
    wire [15:0] dec_ch0_se_phase_off, dec_ch1_se_phase_off, dec_ch2_se_phase_off, dec_ch3_se_phase_off;
    wire [15:0] dec_ch0_se_dc_off,    dec_ch1_se_dc_off,    dec_ch2_se_dc_off,    dec_ch3_se_dc_off;
    wire [15:0] dec_ch0_se_duration,  dec_ch1_se_duration,  dec_ch2_se_duration,  dec_ch3_se_duration;
    wire signed [47:0] dec_ch0_se_chirp_step, dec_ch1_se_chirp_step, dec_ch2_se_chirp_step, dec_ch3_se_chirp_step;

    // =========================================================================
    // Phase 16 -- loop_controller interconnect wires
    // =========================================================================
    wire [63:0] lc_ch0_idata, lc_ch1_idata, lc_ch2_idata, lc_ch3_idata;
    wire        lc_ch0_fetch_ok, lc_ch1_fetch_ok, lc_ch2_fetch_ok, lc_ch3_fetch_ok;
    wire        lc_ch0_replaying, lc_ch1_replaying, lc_ch2_replaying, lc_ch3_replaying;
    wire        lc_ch0_fifo_suppress, lc_ch1_fifo_suppress, lc_ch2_fifo_suppress, lc_ch3_fifo_suppress;
    // decoder → loop_controller signals
    wire        dec_ch0_lc_start, dec_ch1_lc_start, dec_ch2_lc_start, dec_ch3_lc_start;
    wire [15:0] dec_ch0_lc_count, dec_ch1_lc_count, dec_ch2_lc_count, dec_ch3_lc_count;
    wire [15:0] dec_ch0_lc_body_len, dec_ch1_lc_body_len, dec_ch2_lc_body_len, dec_ch3_lc_body_len;
    wire        dec_ch0_lc_in_decode, dec_ch1_lc_in_decode, dec_ch2_lc_in_decode, dec_ch3_lc_in_decode;
    wire        dec_ch0_lc_in_fetch, dec_ch1_lc_in_fetch, dec_ch2_lc_in_fetch, dec_ch3_lc_in_fetch;
    wire [3:0]  dec_ch0_lc_opcode, dec_ch1_lc_opcode, dec_ch2_lc_opcode, dec_ch3_lc_opcode;
    wire        dec_ch0_lc_pl_valid, dec_ch1_lc_pl_valid, dec_ch2_lc_pl_valid, dec_ch3_lc_pl_valid;
    wire [15:0] dec_ch0_lc_pl_iter, dec_ch1_lc_pl_iter, dec_ch2_lc_pl_iter, dec_ch3_lc_pl_iter;
    wire        dec_ch0_lc_pl_gt1, dec_ch1_lc_pl_gt1, dec_ch2_lc_pl_gt1, dec_ch3_lc_pl_gt1;

    // =========================================================================
    // Phase 17 -- branch_controller interconnect wires
    // One shared branch_controller per system (branch select is global).
    // branch_idx_sw/ttl: registered outputs from branch_controller → all decoders.
    // History write: ch0 only (ch1-ch3 branch outputs wired to stubs).
    // =========================================================================
    // CDC: branch_sel AXI reg (100 MHz) → 200 MHz (2-FF, slowly-changing)
    // ASYNC_REG placed on first stage to constrain Vivado XDC path.
    wire [2:0] branch_sel_100;  // AXI BRANCH_SEL[2:0] register output (100 MHz)
    (* ASYNC_REG = "TRUE" *) reg [2:0] cdc_branch_sel_ff0;
    (* ASYNC_REG = "TRUE" *) reg [2:0] cdc_branch_sel_ff1;
    wire [2:0] branch_sel_200 = cdc_branch_sel_ff1;  // CDC'd for branch_controller

    always @(posedge clk_200 or negedge rst_200_n) begin
        if (!rst_200_n) begin
            cdc_branch_sel_ff0 <= 3'h0;
            cdc_branch_sel_ff1 <= 3'h0;
        end else begin
            cdc_branch_sel_ff0 <= branch_sel_100;
            cdc_branch_sel_ff1 <= cdc_branch_sel_ff0;
        end
    end

    // branch_controller outputs (registered, 200 MHz, shared)
    wire [2:0] bc_branch_idx_sw;
    wire [2:0] bc_branch_idx_ttl;
    wire [3:0] bc_hist_wr_ptr;

    // Per-channel decoder branch outputs (200 MHz)
    wire        dec_ch0_branch_req,  dec_ch1_branch_req,  dec_ch2_branch_req,  dec_ch3_branch_req;
    wire [2:0]  dec_ch0_branch_idx,  dec_ch1_branch_idx,  dec_ch2_branch_idx,  dec_ch3_branch_idx;
    wire        dec_ch0_branch_hit,  dec_ch1_branch_hit,  dec_ch2_branch_hit,  dec_ch3_branch_hit;
    // History write from ch0 only (ch1-ch3 hist_wr_en go to stubs below)
    wire        dec_ch0_hist_wr_en;
    wire        dec_ch0_hist_src;
    wire [2:0]  dec_ch0_hist_idx;
    wire        dec_ch0_hist_hit;
    wire [15:0] dec_ch0_hist_ts;

    // =========================================================================
    // Phase 09 -- Per-channel DAC output mux
    // Priority: raw_valid > prim_valid > eval output
    // Phase 11 TIMING FIX: mux outputs are REGISTERED on clk_200 (pre_go_chN).
    // This breaks the combinational LUT5 -> DSP48-B critical path that caused
    // WNS = -0.725 ns.  The Stage-0 FF inside gain_offset is now a second
    // register stage; total gain_offset pipeline latency becomes 4 clk_200
    // cycles instead of 3.  +5 ns output latency per channel; acceptable.
    // =========================================================================
    reg [15:0] pre_go_ch0;
    reg [15:0] pre_go_ch1;
    reg [15:0] pre_go_ch2;
    reg [15:0] pre_go_ch3;

    always @(posedge clk_200) begin
        pre_go_ch0 <= dec_ch0_sine_valid ? dec_ch0_sine_out :
                      dec_ch0_raw_valid  ? dec_ch0_raw_out  :
                      prim0_valid        ? prim0_sample     : ch0_sample;
        pre_go_ch1 <= dec_ch1_sine_valid ? dec_ch1_sine_out :
                      dec_ch1_raw_valid  ? dec_ch1_raw_out  :
                      prim1_valid        ? prim1_sample     : ch1_sample;
        pre_go_ch2 <= dec_ch2_sine_valid ? dec_ch2_sine_out :
                      dec_ch2_raw_valid  ? dec_ch2_raw_out  :
                      prim2_valid        ? prim2_sample     : ch2_sample;
        pre_go_ch3 <= dec_ch3_sine_valid ? dec_ch3_sine_out :
                      dec_ch3_raw_valid  ? dec_ch3_raw_out  :
                      prim3_valid        ? prim3_sample     : ch3_sample;
    end

    // Phase 11 -- gain_offset instance outputs (to Phase 21 dither_gen)
    wire [15:0] go_ch0_out;
    wire [15:0] go_ch1_out;
    wire [15:0] go_ch2_out;
    wire [15:0] go_ch3_out;

    // Phase 21 -- dither_gen instance outputs (to LVDS)
    wire [15:0] dac_ch0_in;
    wire [15:0] dac_ch1_in;
    wire [15:0] dac_ch2_in;
    wire [15:0] dac_ch3_in;

    // Phase 21 -- DITHER_BITS from CTRL[11:8], CDC'd to 200 MHz domain
    // CTRL register lives in 100 MHz AXI domain; dither_bits changes rarely
    // (at most once per configuration write). 2-FF synchroniser is sufficient
    // for this slowly-changing 4-bit field. Each bit is individually synced.
    reg [3:0] cdc_dither_ff1;
    reg [3:0] cdc_dither_ff2;
    wire [3:0] dither_bits_200;

    assign dither_bits_200 = cdc_dither_ff2;

    always @(posedge clk_200 or negedge rst_200_n) begin
        if (!rst_200_n) begin
            cdc_dither_ff1 <= 4'd0;
            cdc_dither_ff2 <= 4'd0;
        end else begin
            cdc_dither_ff1 <= ctrl_reg_sig[11:8];
            cdc_dither_ff2 <= cdc_dither_ff1;
        end
    end

    // =========================================================================
    // SPI CDC -- Phase 03 clock-domain crossing (added v14.1)
    //
    // awg_registers runs at 100 MHz; spi_master runs at 200 MHz.
    // All signals between the two modules must pass through 2-FF synchronisers.
    //
    // 100 MHz → 200 MHz (control/data path):
    //   spi_start_reg  : single-cycle strobe.  2-FF sync + rising-edge detect
    //                    (same pattern as eval_load_200 / cdc_load_ff above).
    //   spi_dac_select_reg : 1-bit control.  2-FF sync.
    //   spi_tx_addr_reg    : 8-bit data.     direct wire -- CPU writes {addr,data} as
    //   spi_tx_data_reg    : 8-bit data.     one AXI register ~300 ns before start.
    //                        The spi_start 2-FF sync guarantees >=10 ns hold time,
    //                        which far exceeds the AXI write ordering requirement.
    //                        Multi-bit 2-FF sync on these buses is structurally wrong
    //                        (bus skew metastability) and wastes 32 placement FFs that
    //                        displaced the critical decoder path. v14.2: removed.
    //
    // 200 MHz → 100 MHz (status path):
    //   spi_busy_sig_raw : spi_master.busy  → 2-FF sync → spi_busy_sig  (100 MHz)
    //   spi_done_sig_raw : spi_master.done  → 2-FF sync → spi_done_sig  (100 MHz)
    //
    // ASYNC_REG="TRUE" on all first-stage flip-flops per Xilinx UG901 guidance.
    // =========================================================================

    // --- 100 MHz → 200 MHz: spi_start LEVEL CDC + sink-side edge-detect ---
    //
    // v14.4 (RTL Bug #6): r_spi_ctrl[0] in awg_registers no longer self-clears.
    // It stays HIGH until cleared by spi_busy_ack_in (see ack path below).  The
    // 100→200 MHz crossing therefore carries a level, which a 2-FF synchroniser
    // can never miss.  The edge-detect that produces a clean 1-cycle pulse for
    // spi_master.start lives on the SINK side (clk_200), so it always fires on
    // the cycle the synced level transitions 0→1.
    //
    // The ASYNC_REG pragma applies to the 2-FF receiver chain.  No XDC change
    // is required: the existing `set_max_delay -datapath_only 9 ns` for
    // clk_100→clk_200 in phase11_timing.xdc already covers cdc_spi_start_ff[0].
    (* ASYNC_REG = "TRUE" *) reg [1:0] cdc_spi_start_ff;
    reg                                cdc_spi_start_ff_d_200;  // sink-side delay

    wire spi_start_200;  // Clean 1-cycle pulse in 200 MHz domain
    assign spi_start_200 = cdc_spi_start_ff[1] & ~cdc_spi_start_ff_d_200;

    always @(posedge clk_200 or negedge rst_200_n) begin
        if (!rst_200_n) begin
            cdc_spi_start_ff       <= 2'b00;
            cdc_spi_start_ff_d_200 <= 1'b0;
        end else begin
            cdc_spi_start_ff       <= {cdc_spi_start_ff[0], spi_start_reg};
            cdc_spi_start_ff_d_200 <= cdc_spi_start_ff[1];
        end
    end

    // --- 100 MHz → 200 MHz: spi_dac_select control (slowly-changing) ---
    (* ASYNC_REG = "TRUE" *) reg [1:0] cdc_spi_dac_sel_ff;
    wire spi_dac_select_200;
    assign spi_dac_select_200 = cdc_spi_dac_sel_ff[1];

    always @(posedge clk_200 or negedge rst_200_n) begin
        if (!rst_200_n) begin
            cdc_spi_dac_sel_ff <= 2'b00;
        end else begin
            cdc_spi_dac_sel_ff <= {cdc_spi_dac_sel_ff[0], spi_dac_select_reg};
        end
    end

    // --- 100 MHz → 200 MHz: spi_tx_addr / spi_tx_data (direct wire, v14.2) ---
    // CPU writes {tx_addr, tx_data} to a single AXI register, then writes spi_start_reg
    // in a separate AXI transaction.  The spi_start 2-FF synchroniser guarantees the
    // spi_master reads addr/data only after >=10 ns hold time; the actual CPU setup
    // time is ~300 ns.  No synchroniser needed; set_max_delay -datapath_only 9ns XDC
    // covers the cross-domain path.  Removing the 2x8=16 FF synchronisers per bus
    // (32 FFs total) frees critical placement space near instruction_decoder cells.
    wire [7:0] spi_tx_addr_200;
    wire [7:0] spi_tx_data_200;
    assign spi_tx_addr_200 = spi_tx_addr_reg;
    assign spi_tx_data_200 = spi_tx_data_reg;

    // --- 200 MHz → 100 MHz: spi_busy status ---
    (* ASYNC_REG = "TRUE" *) reg [1:0] cdc_spi_busy_ff;
    assign spi_busy_sig = cdc_spi_busy_ff[1];

    always @(posedge clk_100 or negedge rst_100_n) begin
        if (!rst_100_n) begin
            cdc_spi_busy_ff <= 2'b00;
        end else begin
            cdc_spi_busy_ff <= {cdc_spi_busy_ff[0], spi_busy_sig_raw};
        end
    end

    // --- 200 MHz → 100 MHz: spi_done status ---
    (* ASYNC_REG = "TRUE" *) reg [2:0] spi_done_stretch_ff;
    reg                        spi_done_sig_held_r;
    (* ASYNC_REG = "TRUE" *) reg [1:0] cdc_spi_done_ff;
    assign spi_done_sig = cdc_spi_done_ff[1];

    always @(posedge clk_200 or negedge rst_200_n) begin
        if (!rst_200_n) begin
            spi_done_stretch_ff <= 3'b000;
            spi_done_sig_held_r <= 1'b0;
        end else begin
            spi_done_stretch_ff <= {spi_done_stretch_ff[1:0], spi_done_sig_raw};
            spi_done_sig_held_r <= spi_done_sig_raw |
                                   spi_done_stretch_ff[0] |
                                   spi_done_stretch_ff[1] |
                                   spi_done_stretch_ff[2];
        end
    end

    always @(posedge clk_100 or negedge rst_100_n) begin
        if (!rst_100_n) begin
            cdc_spi_done_ff <= 2'b00;
        end else begin
            cdc_spi_done_ff <= {cdc_spi_done_ff[0], spi_done_sig_held_r};
        end
    end

    // =========================================================================
    // SPI level-handshake ACK + observability witnesses (v14.4 — RTL Bug #6)
    //
    // Three independent rising-edge detectors on clk_100 (all from already-
    // synced status bits, so no new CDC):
    //   1. spi_busy_sig         → spi_busy_ack_pulse_100 (clears r_spi_ctrl[0])
    //                              + spi_busy_witness pulse
    //   2. spi_done_sig         → spi_done_witness pulse
    //   3. start-witness: re-sync cdc_spi_start_ff[1] back into clk_100 with a
    //      dedicated 2-FF, then edge-detect to record that spi_master ever saw
    //      the request.  Crossing direction is 200→100 MHz; safe with 2-FF
    //      because we are detecting LEVEL TRANSITIONS, not bus values.
    // =========================================================================

    // --- 200→100 MHz: re-sync cdc_spi_start_ff[1] for the start-witness ---
    (* ASYNC_REG = "TRUE" *) reg [1:0] cdc_spi_start_back_ff;

    always @(posedge clk_100 or negedge rst_100_n) begin
        if (!rst_100_n) cdc_spi_start_back_ff <= 2'b00;
        else            cdc_spi_start_back_ff <= {cdc_spi_start_back_ff[0],
                                                    cdc_spi_start_ff[1]};
    end

    // --- clk_100 rising-edge detectors (all single-bit, no tearing) ---
    reg spi_busy_sig_d_100;
    reg spi_done_sig_d_100;
    reg spi_start_back_d_100;

    always @(posedge clk_100 or negedge rst_100_n) begin
        if (!rst_100_n) begin
            spi_busy_sig_d_100   <= 1'b0;
            spi_done_sig_d_100   <= 1'b0;
            spi_start_back_d_100 <= 1'b0;
        end else begin
            spi_busy_sig_d_100   <= spi_busy_sig;
            spi_done_sig_d_100   <= spi_done_sig;
            spi_start_back_d_100 <= cdc_spi_start_back_ff[1];
        end
    end

    // ACK to awg_registers: 1-cycle pulse on rising edge of spi_busy_sig.
    // This is the moment spi_master accepted the request and entered the
    // shift-out phase — software can now drop r_spi_ctrl[0].
    wire spi_busy_ack_pulse_100   = spi_busy_sig             & ~spi_busy_sig_d_100;
    wire spi_busy_witness_set_100 = spi_busy_sig             & ~spi_busy_sig_d_100;
    wire spi_done_witness_set_100 = spi_done_sig             & ~spi_done_sig_d_100;
    wire spi_start_witness_set_100 = cdc_spi_start_back_ff[1] & ~spi_start_back_d_100;

    // =========================================================================
    // SPI debug-state CDC (clk_200 → clk_100) — added v14.4
    //
    // spi_master.debug_state[2:0] and debug_bit_count[4:0] are both diagnostic-
    // only.  Multi-bit tearing during a transition is acceptable per the
    // timing-guardian spec (the SPI bit clock is divided by CLK_DIV=40, so the
    // values are static for many clk_100 cycles between transitions).
    // 2-FF synchroniser per bit is sufficient.
    // =========================================================================
    wire [2:0] spi_dbg_state_200;
    wire [4:0] spi_dbg_bit_count_200;
    (* ASYNC_REG = "TRUE" *) reg [2:0] cdc_spi_dbg_state_ff0,    cdc_spi_dbg_state_ff1;
    (* ASYNC_REG = "TRUE" *) reg [4:0] cdc_spi_dbg_bitcnt_ff0,   cdc_spi_dbg_bitcnt_ff1;

    always @(posedge clk_100 or negedge rst_100_n) begin
        if (!rst_100_n) begin
            cdc_spi_dbg_state_ff0  <= 3'b000;
            cdc_spi_dbg_state_ff1  <= 3'b000;
            cdc_spi_dbg_bitcnt_ff0 <= 5'b00000;
            cdc_spi_dbg_bitcnt_ff1 <= 5'b00000;
        end else begin
            cdc_spi_dbg_state_ff0  <= spi_dbg_state_200;
            cdc_spi_dbg_state_ff1  <= cdc_spi_dbg_state_ff0;
            cdc_spi_dbg_bitcnt_ff0 <= spi_dbg_bit_count_200;
            cdc_spi_dbg_bitcnt_ff1 <= cdc_spi_dbg_bitcnt_ff0;
        end
    end

    wire [2:0] spi_dbg_state_100      = cdc_spi_dbg_state_ff1;
    wire [4:0] spi_dbg_bit_count_100  = cdc_spi_dbg_bitcnt_ff1;

    // Phase 11 -- per-channel gain/offset shadow wires from decoders
    wire [31:0] dec_ch0_gain,  dec_ch1_gain,  dec_ch2_gain,  dec_ch3_gain;
    wire [15:0] dec_ch0_offset, dec_ch1_offset, dec_ch2_offset, dec_ch3_offset;

    // AXI per-channel gain/offset (100 MHz domain from awg_registers) — added
    // 2026-04-24 so the SPI-less / waveform-less bring-up test can directly
    // drive DAC outputs via software register writes (CTRL register 0x60 bit0 =
    // TEST_MODE: if set, gain_offset.gain/offset come from AXI regs instead of
    // the decoder).  Normal waveform playback is unaffected when TEST_MODE=0.
    wire [31:0] axi_ch0_gain_100,   axi_ch1_gain_100,   axi_ch2_gain_100,   axi_ch3_gain_100;
    wire [31:0] axi_ch0_offset_100, axi_ch1_offset_100, axi_ch2_offset_100, axi_ch3_offset_100;
    // Simple quasi-static CDC (software toggles these at <<200 MHz rate; 2-FF
    // is adequate for consecutive-value coherency at the DAC's latency scale).
    (* ASYNC_REG = "TRUE" *) reg [31:0] axi_ch0_gain_ff1,   axi_ch0_gain_200;
    (* ASYNC_REG = "TRUE" *) reg [31:0] axi_ch1_gain_ff1,   axi_ch1_gain_200;
    (* ASYNC_REG = "TRUE" *) reg [31:0] axi_ch2_gain_ff1,   axi_ch2_gain_200;
    (* ASYNC_REG = "TRUE" *) reg [31:0] axi_ch3_gain_ff1,   axi_ch3_gain_200;
    (* ASYNC_REG = "TRUE" *) reg [31:0] axi_ch0_offset_ff1, axi_ch0_offset_200;
    (* ASYNC_REG = "TRUE" *) reg [31:0] axi_ch1_offset_ff1, axi_ch1_offset_200;
    (* ASYNC_REG = "TRUE" *) reg [31:0] axi_ch2_offset_ff1, axi_ch2_offset_200;
    (* ASYNC_REG = "TRUE" *) reg [31:0] axi_ch3_offset_ff1, axi_ch3_offset_200;
    always @(posedge clk_200) begin
        axi_ch0_gain_ff1   <= axi_ch0_gain_100;   axi_ch0_gain_200   <= axi_ch0_gain_ff1;
        axi_ch1_gain_ff1   <= axi_ch1_gain_100;   axi_ch1_gain_200   <= axi_ch1_gain_ff1;
        axi_ch2_gain_ff1   <= axi_ch2_gain_100;   axi_ch2_gain_200   <= axi_ch2_gain_ff1;
        axi_ch3_gain_ff1   <= axi_ch3_gain_100;   axi_ch3_gain_200   <= axi_ch3_gain_ff1;
        axi_ch0_offset_ff1 <= axi_ch0_offset_100; axi_ch0_offset_200 <= axi_ch0_offset_ff1;
        axi_ch1_offset_ff1 <= axi_ch1_offset_100; axi_ch1_offset_200 <= axi_ch1_offset_ff1;
        axi_ch2_offset_ff1 <= axi_ch2_offset_100; axi_ch2_offset_200 <= axi_ch2_offset_ff1;
        axi_ch3_offset_ff1 <= axi_ch3_offset_100; axi_ch3_offset_200 <= axi_ch3_offset_ff1;
    end
    // CTRL[30] = TEST_MODE_DC: bypass entire data pipeline, drive dac_chN_in
    // directly from AXI offset registers (raw 16-bit two's-complement). Used
    // for ±FS DC sweep testing of the LVDS pin mapping with the engine off.
    // (Historical note: the original reason for this bypass was that v1.0
    // gain_offset clamped to UNSIGNED [0, 65535], silently zeroing the
    // negative half. As of 2026-04-26 gain_offset is fully signed, so the
    // bypass is no longer required for ±FS testing — kept for diagnostic
    // workflows that want to drive raw DAC codes without the gain pipeline.)
    // test_mode_dc: CTRL[30] in clk_100 domain → consumed by clk_200 mux below.
    // 2-FF synchroniser added 2026-04-25 (multi-agent debug, Agent 2 finding):
    // crossing this control bit raw into a clk_200 critical mux is metastability-
    // prone. ASYNC_REG attribute keeps both flops in the same SLICE and tells
    // Vivado not to retime them.
    (* ASYNC_REG = "TRUE" *) reg test_mode_dc_ff1 = 1'b0;
    (* ASYNC_REG = "TRUE" *) reg test_mode_dc_ff2 = 1'b0;
    always @(posedge clk_200) begin
        test_mode_dc_ff1 <= ctrl_reg_sig[30];
        test_mode_dc_ff2 <= test_mode_dc_ff1;
    end
    wire test_mode_dc = test_mode_dc_ff2;

    // BRING-UP: always use AXI gain/offset (connectivity audit 2026-04-24 found
    // that the previous TEST_MODE gate defaulted OFF and firmware never asserted
    // CTRL[31], so the mux always selected the decoder path and writes to
    // 0x30..0x4C died in the CDC). Hardwiring to AXI makes gain/offset registers
    // control the DAC output directly, which is what the bring-up test needs.
    // Once waveform playback is validated, re-introduce the mux + firmware-side
    // CTRL[31] gate in a follow-up build.
    //
    // 2026-04-26 Bug-D mitigation: this assignment is the documented "ignored
    // runtime override" path. We keep the AXI source until a Core1 IPC override
    // module is added.  The actually-used gain values are now exposed verbatim
    // through awg_registers (0x8C / 0xDC EFFECTIVE_GAIN_*) via the eff_chN_gain
    // wires below — software can read 0x8C / 0xDC and confirm the gain in
    // hardware matches what it last wrote.  This closes the "silent ignore"
    // failure mode even before the IPC override is implemented.
    wire [31:0] eff_ch0_gain   = axi_ch0_gain_200;
    wire [31:0] eff_ch1_gain   = axi_ch1_gain_200;
    wire [31:0] eff_ch2_gain   = axi_ch2_gain_200;
    wire [31:0] eff_ch3_gain   = axi_ch3_gain_200;
    wire [15:0] eff_ch0_offset = axi_ch0_offset_200[15:0];
    wire [15:0] eff_ch1_offset = axi_ch1_offset_200[15:0];
    wire [15:0] eff_ch2_offset = axi_ch2_offset_200[15:0];
    wire [15:0] eff_ch3_offset = axi_ch3_offset_200[15:0];

    // -------------------------------------------------------------------------
    // 2026-04-26 v14.5  --  gain/offset → DSP48 pipeline FF (timing-guardian fix)
    // -------------------------------------------------------------------------
    // Failing path after v14.4 SPI-CDC fix:
    //   axi_ch0_gain_200_reg[15] / C  →  i_go_ch0/product_raw_reg / A[15]
    //   0 LUT levels, 0.518 ns logic + 0.768 ns route = 1.286 ns
    //   WNS = -0.017 ns  (pure FDRE → DSP48 A-port, 60 % routing dominated)
    // Six attempts to fix this with an XDC pblock around the AXI gain/offset
    // CDC FFs all failed: in the build context, `get_cells` on the pblock
    // hierarchy returned 0 cells even though the same query in
    // `open_checkpoint` returned 136 cells. Confirmed structural Vivado quirk
    // (see TIMING_CLOSURE_LEARNINGS.md, 2026-04-26 entry).
    //
    // Therefore: insert one clk_200 pipeline stage between the existing
    // `_200` CDC FFs and the gain_offset DSP48 A-port. This breaks the
    // 0-LUT path into two registered hops, recovering ≈+0.20 ns of WNS.
    //
    // EFFECTIVE_GAIN debug readback (regs 0x8C / 0xDC) MUST keep tapping the
    // PRE-pipeline `eff_chN_gain` wires above so that software sees the
    // requested gain immediately, not one cycle later.  The `_q` registers
    // below are consumed ONLY by the gain_offset instances — the EFFECTIVE_GAIN
    // wiring at the awg_registers instance is unchanged and still points at
    // `eff_chN_gain[15:0]`.
    //
    // shreg_extract = "no"  : prevents Vivado from absorbing these flops into
    //                         an SRL16 — they must remain a real pipeline stage
    //                         on the DSP A-port to break the route.
    // keep = "true"          : prevents merge with downstream DSP-internal
    //                         registers and guarantees the FF survives opt_design.
    // -------------------------------------------------------------------------
    // 2026-04-26 — added `dont_touch` because `keep="true"` does NOT block
    // Vivado's `-global_retiming on` flag (set by vtopt synth_1). In the v14.5
    // build the pipe FFs were retimed BACK into the source axi_chN_*_200
    // FFs, so the path was unbroken and WNS regressed by 32 ps to -0.049 ns.
    // `dont_touch` blocks retiming as well as merge/absorption.
    (* shreg_extract = "no", keep = "true", dont_touch = "true" *) reg [31:0] eff_ch0_gain_q,   eff_ch1_gain_q,   eff_ch2_gain_q,   eff_ch3_gain_q;
    (* shreg_extract = "no", keep = "true", dont_touch = "true" *) reg [15:0] eff_ch0_offset_q, eff_ch1_offset_q, eff_ch2_offset_q, eff_ch3_offset_q;
    always @(posedge clk_200) begin
        if (rst_200) begin
            eff_ch0_gain_q   <= 32'd0;
            eff_ch1_gain_q   <= 32'd0;
            eff_ch2_gain_q   <= 32'd0;
            eff_ch3_gain_q   <= 32'd0;
            eff_ch0_offset_q <= 16'd0;
            eff_ch1_offset_q <= 16'd0;
            eff_ch2_offset_q <= 16'd0;
            eff_ch3_offset_q <= 16'd0;
        end else begin
            eff_ch0_gain_q   <= eff_ch0_gain;
            eff_ch1_gain_q   <= eff_ch1_gain;
            eff_ch2_gain_q   <= eff_ch2_gain;
            eff_ch3_gain_q   <= eff_ch3_gain;
            eff_ch0_offset_q <= eff_ch0_offset;
            eff_ch1_offset_q <= eff_ch1_offset;
            eff_ch2_offset_q <= eff_ch2_offset;
            eff_ch3_offset_q <= eff_ch3_offset;
        end
    end
    // Keep `dec_chN_gain/offset` signals alive for Vivado not to warn about
    // truncated nets. They are still produced by instruction_decoder.
    /* verilator lint_off UNUSED */
    wire [31:0] _unused_dec_gain   = dec_ch0_gain ^ dec_ch1_gain ^ dec_ch2_gain ^ dec_ch3_gain;
    wire [15:0] _unused_dec_offset = dec_ch0_offset ^ dec_ch1_offset ^ dec_ch2_offset ^ dec_ch3_offset;
    /* verilator lint_on UNUSED */

    // Phase 18 -- per-channel CIC rate wires from decoders (1=bypass, 2=2×)
    wire [15:0] dec_ch0_cic_rate, dec_ch1_cic_rate, dec_ch2_cic_rate, dec_ch3_cic_rate;

    // Phase 18 -- CIC interpolator output wires (to gain_offset sample_in)
    wire [15:0] cic_ch0_out, cic_ch1_out, cic_ch2_out, cic_ch3_out;

    // 2026-04-26 — gain_offset signed-clamp saturation pulses (200 MHz).
    // Declared before awg_registers instantiation so the connection is not
    // implicitly inferred as a 1-bit wire.
    wire [3:0] sat_pos_pulse;  // [ch] = 1-cycle pulse when ch saturates positive
    wire [3:0] sat_neg_pulse;  // [ch] = 1-cycle pulse when ch saturates negative

    // =========================================================================
    // Phase 10 -- trigger_system outputs / awg_registers trigger config
    // =========================================================================
    wire [31:0] trigger_cfg_sig;
    wire [31:0] trigger_delay_sig;
    wire [31:0] ch0_delay_sig, ch1_delay_sig, ch2_delay_sig, ch3_delay_sig;

    wire [3:0]  ch_trigger_fire;    // Single-cycle per-channel fire pulses
    wire [31:0] trigger_count_sig;  // Cumulative trigger event counter
    wire        trigger_detected_sig;
    wire        trigger_armed_sig;     // Wired 2026-04-26 → DECODER_GLOBAL_STATUS[17]

    // clear_errors from CTRL[31:28] or hardcoded 0 for Phase 07 bring-up
    wire [3:0]  fifo_clear_errors = 4'b0000;

    // =========================================================================
    // Block design wrapper -- system_wrapper
    // Phase 07: adds DMA MM2S stream ports after BD modification.
    // =========================================================================
    system_wrapper i_system (
        .DDR_addr           (DDR_addr),
        .DDR_ba             (DDR_ba),
        .DDR_cas_n          (DDR_cas_n),
        .DDR_ck_n           (DDR_ck_n),
        .DDR_ck_p           (DDR_ck_p),
        .DDR_cke            (DDR_cke),
        .DDR_cs_n           (DDR_cs_n),
        .DDR_dm             (DDR_dm),
        .DDR_dq             (DDR_dq),
        .DDR_dqs_n          (DDR_dqs_n),
        .DDR_dqs_p          (DDR_dqs_p),
        .DDR_odt            (DDR_odt),
        .DDR_ras_n          (DDR_ras_n),
        .DDR_reset_n        (DDR_reset_n),
        .DDR_we_n           (DDR_we_n),
        .FIXED_IO_ddr_vrn   (FIXED_IO_ddr_vrn),
        .FIXED_IO_ddr_vrp   (FIXED_IO_ddr_vrp),
        .FIXED_IO_mio       (FIXED_IO_mio),
        .FIXED_IO_ps_clk    (FIXED_IO_ps_clk),
        .FIXED_IO_ps_porb   (FIXED_IO_ps_porb),
        .FIXED_IO_ps_srstb  (FIXED_IO_ps_srstb),
        .clk_200_out        (clk_200),
        .rst_200_n          (rst_200_n),
        .clk_100_out        (clk_100),
        .rst_100_n          (rst_100_n),
        .M00_AXI_awaddr     (m_axi_awaddr),
        .M00_AXI_awprot     (m_axi_awprot),
        .M00_AXI_awvalid    (m_axi_awvalid),
        .M00_AXI_awready    (m_axi_awready),
        .M00_AXI_wdata      (m_axi_wdata),
        .M00_AXI_wstrb      (m_axi_wstrb),
        .M00_AXI_wvalid     (m_axi_wvalid),
        .M00_AXI_wready     (m_axi_wready),
        .M00_AXI_bresp      (m_axi_bresp),
        .M00_AXI_bvalid     (m_axi_bvalid),
        .M00_AXI_bready     (m_axi_bready),
        .M00_AXI_araddr     (m_axi_araddr),
        .M00_AXI_arprot     (m_axi_arprot),
        .M00_AXI_arvalid    (m_axi_arvalid),
        .M00_AXI_arready    (m_axi_arready),
        .M00_AXI_rdata      (m_axi_rdata),
        .M00_AXI_rresp      (m_axi_rresp),
        .M00_AXI_rvalid     (m_axi_rvalid),
        .M00_AXI_rready     (m_axi_rready),
        // Phase 07: DMA MM2S AXI-Stream output (port names from BD export)
        .dma_mm2s_tdata     (dma_mm2s_tdata),
        .dma_mm2s_tvalid    (dma_mm2s_tvalid),
        .dma_mm2s_tready    (dma_mm2s_tready),
        .dma_mm2s_tkeep     (dma_mm2s_tkeep),
        .dma_mm2s_tlast     (dma_mm2s_tlast)
    );

    // =========================================================================
    // DATACLK forwarding clock phase shift
    // Generates 200 MHz clock with +90 degree phase for DATACLK ODDRs only.
    // =========================================================================
    PLLE2_BASE #(
        .BANDWIDTH      ("OPTIMIZED"),
        .CLKFBOUT_MULT  (5),
        .CLKFBOUT_PHASE (0.0),
        .CLKIN1_PERIOD  (5.000),
        .CLKOUT0_DIVIDE (5),
        .CLKOUT0_DUTY_CYCLE(0.5),
        .CLKOUT0_PHASE  (90.0),
        .DIVCLK_DIVIDE  (1),
        .REF_JITTER1    (0.010),
        .STARTUP_WAIT   ("FALSE")
    ) i_dataclk_pll (
        // PLLE2_BASE primitive — single-input, no CLKIN2/CLKINSEL (those are PLLE2_ADV only).
        .CLKIN1   (clk_200),
        .CLKFBIN  (pll_dataclk_fb),
        .CLKFBOUT (pll_dataclk_fb),
        .CLKOUT0  (clk_200_p90_unbuf),
        .CLKOUT1  (),
        .CLKOUT2  (),
        .CLKOUT3  (),
        .CLKOUT4  (),
        .CLKOUT5  (),
        .LOCKED   (pll_dataclk_locked),
        .PWRDWN   (1'b0),
        .RST      (rst_200)
    );

    BUFG i_dataclk_bufg (
        .I(clk_200_p90_unbuf),
        .O(clk_200_p90)
    );

    // =========================================================================
    // AXI-Lite Register Block -- Phase 04
    // =========================================================================
    awg_registers #(
        .VERSION_MAJOR_MINOR (16'h1100),       // Phase 21: v17.0
        .VERSION_BUILD       (16'h0001),
        .BUILD_DATE          (32'h00260408),   // 2026-04-08
        .CAPABILITIES        (32'h000003FF)
    ) i_awg_regs (
        .s_axi_aclk     (clk_100),
        .s_axi_aresetn  (rst_100_n),
        .s_axi_awaddr   (m_axi_awaddr[7:0]),
        .s_axi_awvalid  (m_axi_awvalid),
        .s_axi_awready  (m_axi_awready),
        .s_axi_wdata    (m_axi_wdata),
        .s_axi_wstrb    (m_axi_wstrb),
        .s_axi_wvalid   (m_axi_wvalid),
        .s_axi_wready   (m_axi_wready),
        .s_axi_bresp    (m_axi_bresp),
        .s_axi_bvalid   (m_axi_bvalid),
        .s_axi_bready   (m_axi_bready),
        .s_axi_araddr   (m_axi_araddr[7:0]),
        .s_axi_arvalid  (m_axi_arvalid),
        .s_axi_arready  (m_axi_arready),
        .s_axi_rdata    (m_axi_rdata),
        .s_axi_rresp    (m_axi_rresp),
        .s_axi_rvalid   (m_axi_rvalid),
        .s_axi_rready   (m_axi_rready),

        // Status inputs
        .mmcm_locked     (rst_200_n),
        .engine_running  (|ch_active),
        .ch_active       (ch_active),
        .ch_fifo_empty   ({fifo_ch3_empty, fifo_ch2_empty,
                           fifo_ch1_empty, fifo_ch0_empty}),  // Phase 07: real empty flags
        .ch_underrun     ({ch3_overflow_100, ch2_overflow_100,
                           ch1_overflow_100, ch0_overflow_100}),
        .trigger_detected(trigger_detected_sig),  // Phase 10: from trigger_system
        .dma_active      (|fifo_ch_full),         // DMA busy proxy: any FIFO full
        .active_buffer   (8'h00),
        .spi_busy        (spi_busy_sig),
        .spi_done        (spi_done_sig),
        .spi_rx_data     (spi_rx_data_sig),

        // SPI level-handshake ACK + observability (v14.4 — Bug #6 fix)
        .spi_busy_ack_in           (spi_busy_ack_pulse_100),
        .spi_dbg_state_in          (spi_dbg_state_100),
        .spi_dbg_bit_count_in      (spi_dbg_bit_count_100),
        .spi_start_witness_set_in  (spi_start_witness_set_100),
        .spi_busy_witness_set_in   (spi_busy_witness_set_100),
        .spi_done_witness_set_in   (spi_done_witness_set_100),

        // Debug register inputs -- all 4 channels
        // DBG_CHx_OUTPUT: [31:16]=remaining, [15:0]=sample_out
        // DBG_CHx_FIFO:   [31:16]=underrun_count, [15:0]=wr_level
        // DBG_CHx_STATE:  [3]=overflow, [2]=done, [1]=active, [0]=valid
        .dbg_ch0_output  ({dbg_ch0_remaining, dbg_ch0_output}),
        .dbg_ch0_instr   (ch0_instr_100),
        .dbg_ch0_fifo    ({ch0_underrun_100, 6'h0, fifo_ch0_wr_level}),
        .dbg_ch0_state   ({20'h0, dec_ch0_op, dec_ch0_state,
                           ch0_overflow_100, ch_segment_done[0],
                           ch_active[0], ch_sample_valid[0]}),
        .dbg_ch1_output  ({dbg_ch1_remaining, dbg_ch1_output}),
        .dbg_ch1_instr   (ch1_instr_100),
        .dbg_ch1_fifo    ({ch1_underrun_100, 6'h0, fifo_ch1_wr_level}),
        .dbg_ch1_state   ({20'h0, dec_ch1_op, dec_ch1_state,
                           ch1_overflow_100, ch_segment_done[1],
                           ch_active[1], ch_sample_valid[1]}),
        .dbg_ch2_output  ({dbg_ch2_remaining, dbg_ch2_output}),
        .dbg_ch2_instr   (ch2_instr_100),
        .dbg_ch2_fifo    ({ch2_underrun_100, 6'h0, fifo_ch2_wr_level}),
        .dbg_ch2_state   ({20'h0, dec_ch2_op, dec_ch2_state,
                           ch2_overflow_100, ch_segment_done[2],
                           ch_active[2], ch_sample_valid[2]}),
        .dbg_ch3_output  ({dbg_ch3_remaining, dbg_ch3_output}),
        .dbg_ch3_instr   (ch3_instr_100),
        .dbg_ch3_fifo    ({ch3_underrun_100, 6'h0, fifo_ch3_wr_level}),
        .dbg_ch3_state   ({20'h0, dec_ch3_op, dec_ch3_state,
                           ch3_overflow_100, ch_segment_done[3],
                           ch_active[3], ch_sample_valid[3]}),
        // Phase 17: branch status (ch0, 200→100 MHz multi-cycle path, read-only debug)
        .branch_status_in({28'h0, dec_ch0_branch_hit, dec_ch0_branch_idx}),
        .trigger_count_in(trigger_count_sig),    // Phase 10: from trigger_system

        // Control outputs
        .ctrl_reg_out    (ctrl_reg_sig),
        .irq_enable_out  (),
        .trigger_cfg_out  (trigger_cfg_sig),      // Phase 10: to trigger_system
        .trigger_delay_out(trigger_delay_sig),
        .ch0_delay_out    (ch0_delay_sig),
        .ch1_delay_out    (ch1_delay_sig),
        .ch2_delay_out    (ch2_delay_sig),
        .ch3_delay_out    (ch3_delay_sig),
        .ch0_gain_out    (axi_ch0_gain_100),
        .ch0_offset_out  (axi_ch0_offset_100),
        .ch1_gain_out    (axi_ch1_gain_100),
        .ch1_offset_out  (axi_ch1_offset_100),
        .ch2_gain_out    (axi_ch2_gain_100),
        .ch2_offset_out  (axi_ch2_offset_100),
        .ch3_gain_out    (axi_ch3_gain_100),
        .ch3_offset_out  (axi_ch3_offset_100),
        .dma_base_a_out  (),
        .dma_len_a_out   (),
        .dma_base_b_out  (),
        .dma_len_b_out   (),
        .dma_ctrl_out    (dma_ctrl_sig),          // Phase 07: [1:0] = ch_sel
        .dma_ch_len_out  (),
        .branch_sel_out  (branch_sel_100),  // Phase 17: → CDC → branch_controller
        .spi_start       (spi_start_reg),
        .spi_dac_select  (spi_dac_select_reg),
        .spi_tx_addr     (spi_tx_addr_reg),
        .spi_tx_data     (spi_tx_data_reg),
        .soft_rst_pulse  (soft_rst_sig),
        .fifo_flush_pulse(fifo_flush_pulse_100),  // FL-028 v1.3 Task #82
        .irq_out         (),

        // ---------------------------------------------------------------------
        // P0 observability ports (added 2026-04-26 per NLM brainstorm).
        //
        // These are 200 MHz signals crossing into the 100 MHz AXI domain.
        // The crossing is covered by `set_max_delay -datapath_only 9 ns` in
        // phase11_timing.xdc.  Multi-bit tearing is prevented by software
        // asserting DEBUG_CTRL.FREEZE_ALL (0xE0[0]) before issuing reads to
        // 0xD8 / 0x8C / 0xDC.
        // ---------------------------------------------------------------------
        .sat_pos_pulse_in  (sat_pos_pulse),                // 200 MHz pulses
        .sat_neg_pulse_in  (sat_neg_pulse),                // 200 MHz pulses
        .eff_ch0_gain_in   (eff_ch0_gain[15:0]),           // low 16 bits of s2.16
        .eff_ch1_gain_in   (eff_ch1_gain[15:0]),
        .eff_ch2_gain_in   (eff_ch2_gain[15:0]),
        .eff_ch3_gain_in   (eff_ch3_gain[15:0]),
        .dec_ch0_state_in  (dec_ch0_state),                // FSM state (registered)
        .dec_ch1_state_in  (dec_ch1_state),
        .dec_ch2_state_in  (dec_ch2_state),
        .dec_ch3_state_in  (dec_ch3_state),
        .test_mode_dc_in   (test_mode_dc),                 // already 200 MHz 2FF
        .trigger_armed_in  (trigger_armed_sig)             // 200 MHz from trigger_system
    );

    // =========================================================================
    // FL-028 v1.3 / Task #82 — FIFO_FLUSH pulse extension (clk_100 domain)
    //
    // CTRL[2] = FIFO_FLUSH is a 1-cycle clk_100 pulse from awg_registers.
    // XPM_FIFO_ASYNC.rst spec (Xilinx PG311) requires the reset held for at
    // least 5 cycles of the slower clock plus CDC_SYNC_STAGES (=3).  With
    // wr_clk = 100 MHz being the slower clock and rd_clk = 200 MHz, minimum
    // is 8 wr_clk cycles.  We extend to 16 wr_clk cycles via a 4-bit
    // countdown counter — conservative-correct.
    //
    // Counter behaviour:
    //   - On rising fifo_flush_pulse_100, load cnt = 4'd15.
    //   - Each clk_100 edge while cnt != 0, decrement.
    //   - fifo_flush_active = (cnt != 4'd0)  → 15 cycles of asserted reset
    //     starting the cycle after the pulse, plus the pulse cycle itself
    //     via the OR with the pulse below = 16 cycles total.
    //   - Logic depth: 1 LUT (eq-zero compare).  No CARRY4 chain on CE.
    //
    // The OR with rst_100 runs in clk_100 domain.  coeff_fifo_bank's rst port
    // is the XPM async reset which handles its own internal CDC sequencing.
    //
    // Software contract (advisor finding 2026-04-28):
    //   No DMA must be in flight when FIFO_FLUSH is pulsed.  The AXI-stream
    //   demuxer holds tready = 0 during reset, stalling any active burst.
    //   Required call order: cli.stop() → cli.fifo_flush() → cli.upload_raw().
    // =========================================================================
    always @(posedge clk_100) begin
        if (rst_100) begin
            fifo_flush_cnt <= 4'h0;
        end else if (fifo_flush_pulse_100) begin
            fifo_flush_cnt <= 4'd15;
        end else if (fifo_flush_cnt != 4'd0) begin
            fifo_flush_cnt <= fifo_flush_cnt - 4'd1;
        end
    end

    assign fifo_flush_active = (fifo_flush_cnt != 4'd0);
    assign fifo_bank_rst_100 = rst_100 | fifo_flush_pulse_100 | fifo_flush_active;

    // =========================================================================
    // Phase 07 -- Coefficient FIFO Bank
    // Receives 64-bit words from AXI DMA MM2S stream (100 MHz write side).
    // Provides 64-bit words to instruction decoder (200 MHz read side).
    // Channel routing: dma_ctrl_sig[1:0] from DMA_CTRL AXI register.
    // =========================================================================
    coeff_fifo_bank i_coeff_fifo_bank (
        .wr_clk         (clk_100),
        .rd_clk         (clk_200),
        .rst            (fifo_bank_rst_100),  // FL-028 v1.3: rst_100 OR FIFO_FLUSH

        // AXI-Stream from DMA MM2S (100 MHz, write side)
        .s_axis_tdata   (dma_mm2s_tdata),
        .s_axis_tvalid  (dma_mm2s_tvalid),
        .s_axis_tready  (dma_mm2s_tready),
        .ch_sel         (dma_ctrl_sig[1:0]),

        // Read side (200 MHz, to future instruction decoder Phase 08)
        .ch0_rd_data    (fifo_ch0_rd_data),
        .ch0_rd_en      (fifo_ch0_rd_en),
        .ch0_empty      (fifo_ch0_empty),
        .ch0_prog_empty (fifo_ch0_prog_empty),

        .ch1_rd_data    (fifo_ch1_rd_data),
        .ch1_rd_en      (fifo_ch1_rd_en),
        .ch1_empty      (fifo_ch1_empty),
        .ch1_prog_empty (fifo_ch1_prog_empty),

        .ch2_rd_data    (fifo_ch2_rd_data),
        .ch2_rd_en      (fifo_ch2_rd_en),
        .ch2_empty      (fifo_ch2_empty),
        .ch2_prog_empty (fifo_ch2_prog_empty),

        .ch3_rd_data    (fifo_ch3_rd_data),
        .ch3_rd_en      (fifo_ch3_rd_en),
        .ch3_empty      (fifo_ch3_empty),
        .ch3_prog_empty (fifo_ch3_prog_empty),

        // Full flags and write-side levels (100 MHz, for AXI debug readback)
        .ch_full        (fifo_ch_full),
        .ch0_wr_level   (fifo_ch0_wr_level),
        .ch1_wr_level   (fifo_ch1_wr_level),
        .ch2_wr_level   (fifo_ch2_wr_level),
        .ch3_wr_level   (fifo_ch3_wr_level),

        // Underrun counters (200 MHz, CDCed above for AXI readback)
        .clear_errors   (fifo_clear_errors),
        .ch0_underrun   (ch0_underrun_200),
        .ch1_underrun   (ch1_underrun_200),
        .ch2_underrun   (ch2_underrun_200),
        .ch3_underrun   (ch3_underrun_200)
    );

    // =========================================================================
    // DAC LVDS output driver -- Phase 02
    //
    // 2026-04-24 DEBUG BYPASS: the entire pipeline (DMA/FIFO/decoder/evaluator/
    // gain_offset/dither) is bypassed.  The DAC data inputs are forced to hard
    // constants (I=0x7FFF max positive, Q=0x8000 max negative) so we can tell,
    // using ONLY a scope on the DAC analog outputs, whether our LVDS pin/clock/
    // OBUFDS path is physically reaching the chip at all.  If the scope shows
    // a constant ±full-scale voltage → the LVDS path works and the bug is
    // somewhere upstream in our data path.  If the scope still shows silence
    // → the LVDS pins themselves are unrouted (XDC LOC rejection wrecked the
    // placement), which is the 64 pairs of 12-1411 critical warnings.
    // This is a one-shot diagnostic rebuild; revert the bypass after testing.
    // =========================================================================
    // DAC bypass wiring removed 2026-04-24 — the diagnostic bypass confirmed the
    // LVDS path + RESET deassertion work. Real 4-channel data path restored.
    // (Previous constants were dac_bypass_i=16'h7FFF, dac_bypass_q=16'h8000.)

    // =========================================================================
    // DAC RESET release — drive HIGH once PLL locked. Active-low to MAX5898.
    // DAC1 → W14, DAC2 → D20 (per Avnet/Netlist mapping documented in port list).
    // =========================================================================
    assign dac1_reset_n = pll_dataclk_locked;   // LOW during PLL ramp, HIGH when locked
    assign dac2_reset_n = pll_dataclk_locked;

    // =========================================================================
    // CLK_A master-clock forward (200 MHz) — ADDED 2026-04-24
    //
    // Constant D1=1, D2=0 pattern on an ODDR → same 200 MHz clock waveform
    // as DATACLK. Phase relationship to DATACLK doesn't matter here because
    // U14 (DS25CP102) just buffers and forwards — the MAX5898's internal data
    // synchronizer (register 0x02 bit[2] = 0 = enabled) handles up to ±1
    // DATACLK of phase skew between CLK and DATACLK.
    //
    // Note on P/N polarity: the carrier routes CLK_A_P to JX1 pin 14 = U12 which
    // is Xilinx LVDS_1_N silicon (same board-swap pattern as SELIQ/data).
    // Vivado will emit 12-1411 on the XDC assignment and silently swap P/N.
    // For a clock forward this is functionally harmless (only a 180° phase
    // shift), no compensation needed.
    // =========================================================================
    wire clk_a_int;
    (* IOB = "TRUE" *)
    ODDR #(
        .DDR_CLK_EDGE ("SAME_EDGE"),
        .INIT         (1'b0),
        .SRTYPE       ("SYNC")
    ) oddr_clk_a (
        .Q  (clk_a_int),
        .C  (clk_200),
        .CE (1'b1),
        .D1 (1'b1),          // High on rising edge
        .D2 (1'b0),          // Low  on falling edge → 200 MHz square-wave clock
        .R  (rst_200),
        .S  (1'b0)
    );
    OBUFDS #(.IOSTANDARD("LVDS_25")) obuf_clk_a (
        .I  (clk_a_int),
        .O  (clk_a_p),
        .OB (clk_a_n)
    );

    // =========================================================================
    // SPI readback wire (200 MHz domain) — spi_master → CDC → awg_registers
    // =========================================================================
    wire [7:0] spi_rx_data_200;

    dac_lvds_output i_dac_lvds (
        .clk_200        (clk_200),
        .clk_dataclk    (clk_200_p90),
        .rst            (rst_200),

        // Real 4-channel data path (restored 2026-04-24 post-bypass confirmation).
        // TEST_MODE_DC bypass: when CTRL[30]=1, dac_chN_in is replaced by the
        // raw 16-bit lower half of the AXI offset register, bypassing the
        // entire pipeline (gain_offset, dither). Used to drive raw two's-
        // complement DAC codes for pin-mapping diagnostics with the waveform
        // engine off.
        //
        // (Historical note: this bypass was originally introduced because
        // gain_offset v1.0 clamped to UNSIGNED [0, 65535] and zeroed the
        // negative half. gain_offset v1.1 — 2026-04-26 — is fully signed
        // and clamps to [-32768, +32767], so ±FS swing now reaches the DAC
        // through the normal pipeline.  Bypass kept for diagnostic use.)
        //
        // Normal operation (CTRL[30]=0): the four-channel data path stays
        // intact (decoder→CIC→gain_offset→dither→DAC).
        .dac_a_i_data   (test_mode_dc ? axi_ch0_offset_200[15:0] : dac_ch0_in),
        .dac_a_q_data   (test_mode_dc ? axi_ch1_offset_200[15:0] : dac_ch1_in),
        .dac_b_i_data   (test_mode_dc ? axi_ch2_offset_200[15:0] : dac_ch2_in),
        .dac_b_q_data   (test_mode_dc ? axi_ch3_offset_200[15:0] : dac_ch3_in),

        .dac1_dataclk_p (dac1_dataclk_p),
        .dac1_dataclk_n (dac1_dataclk_n),
        .dac1_d_p       (dac1_d_p),
        .dac1_d_n       (dac1_d_n),
        .dac1_seliq_p   (dac1_seliq_p),
        .dac1_seliq_n   (dac1_seliq_n),
        .dac2_dataclk_p (dac2_dataclk_p),
        .dac2_dataclk_n (dac2_dataclk_n),
        .dac2_d_p       (dac2_d_p),
        .dac2_d_n       (dac2_d_n),
        .dac2_seliq_p   (dac2_seliq_p),
        .dac2_seliq_n   (dac2_seliq_n),
        .debug_last_i_a (),
        .debug_last_q_a ()
    );

    // =========================================================================
    // SPI Master -- Phase 03
    // =========================================================================
    spi_master #(
        .CLK_DIV(40)
    ) i_spi_master (
        .clk            (clk_200),
        .rst            (rst_200),
        // CDC-synchronised inputs (100 MHz → 200 MHz, see SPI CDC block above)
        .start          (spi_start_200),        // 1-cycle pulse, edge-detected
        .dac_select     (spi_dac_select_200),   // 2-FF synchronised control
        .tx_addr        (spi_tx_addr_200),      // 2-FF synchronised 8-bit data
        .tx_data        (spi_tx_data_200),      // 2-FF synchronised 8-bit data
        // Raw 200 MHz outputs (feed into 200→100 CDC synchronisers above)
        .busy           (spi_busy_sig_raw),
        .done           (spi_done_sig_raw),
        .spi_sclk_a     (spi_sclk_a),
        .spi_mosi_a     (spi_mosi_a),
        .spi_miso_a     (spi_miso_a),
        .spi_dac1_cs_n  (spi_dac1_cs_n),
        .spi_sclk_b     (spi_sclk_b),
        .spi_mosi_b     (spi_mosi_b),
        .spi_miso_b     (spi_miso_b),
        .spi_dac2_cs_n  (spi_dac2_cs_n),
        // v14.4: debug_state / debug_bit_count exposed for SPI_DEBUG @ 0x2C
        // CDC to clk_100 happens in the SPI debug-state synchroniser block above.
        .debug_bit_count(spi_dbg_bit_count_200),
        .debug_state    (spi_dbg_state_200),
        // SPI readback data — captured MISO byte, mirrored into AXI register
        // SPI_RX_DATA @ 0x5C for MAX5898 register-readback verification.
        // 200 MHz domain → re-synchronised into 100 MHz via the simple 2-FF
        // chain below (byte-wide MCP — safe because awg-server reads it only
        // after SPI_STATUS.DONE asserts, which is itself 100 MHz-synchronised).
        .rx_data        (spi_rx_data_200)
    );

    // =========================================================================
    // SPI readback CDC: 200 MHz → 100 MHz for SPI_RX_DATA register
    // =========================================================================
    (* ASYNC_REG="TRUE" *) reg [7:0] spi_rx_data_sync_ff1;
    (* ASYNC_REG="TRUE" *) reg [7:0] spi_rx_data_sync_ff2;
    always @(posedge clk_100) begin
        spi_rx_data_sync_ff1 <= spi_rx_data_200;
        spi_rx_data_sync_ff2 <= spi_rx_data_sync_ff1;
    end
    assign spi_rx_data_sig = spi_rx_data_sync_ff2;

    // =========================================================================
    // Phase 06 -- 4-Channel Waveform Engine (Phase 07 bring-up: still uses
    // hardcoded coefficients; Phase 08 will connect FIFO output to evaluator)
    // =========================================================================
    waveform_engine_4ch i_wfm_engine (
        .clk_200        (clk_200),
        .rst            (rst_200),

        // Phase 08/19: load/enable/coefficients driven by instruction_decoder × 4
        // Phase 19: ch_symmetric removed (was hardwired 4'b0000); d4/d5/qmode added.
        .ch_load        ({dec_ch3_load, dec_ch2_load, dec_ch1_load, dec_ch0_load}),
        .ch_enable      ({dec_ch3_en,   dec_ch2_en,   dec_ch1_en,   dec_ch0_en}),

        .ch0_delta_0    (dec_ch0_d0),
        .ch0_delta_1    (dec_ch0_d1),
        .ch0_delta_2    (dec_ch0_d2),
        .ch0_delta_3    (dec_ch0_d3),
        .ch0_delta_4    (dec_ch0_d4),
        .ch0_delta_5    (dec_ch0_d5),
        .ch0_quintic_mode(dec_ch0_qmode),
        .ch0_duration   (dec_ch0_dur),

        .ch1_delta_0    (dec_ch1_d0),
        .ch1_delta_1    (dec_ch1_d1),
        .ch1_delta_2    (dec_ch1_d2),
        .ch1_delta_3    (dec_ch1_d3),
        .ch1_delta_4    (dec_ch1_d4),
        .ch1_delta_5    (dec_ch1_d5),
        .ch1_quintic_mode(dec_ch1_qmode),
        .ch1_duration   (dec_ch1_dur),

        .ch2_delta_0    (dec_ch2_d0),
        .ch2_delta_1    (dec_ch2_d1),
        .ch2_delta_2    (dec_ch2_d2),
        .ch2_delta_3    (dec_ch2_d3),
        .ch2_delta_4    (dec_ch2_d4),
        .ch2_delta_5    (dec_ch2_d5),
        .ch2_quintic_mode(dec_ch2_qmode),
        .ch2_duration   (dec_ch2_dur),

        .ch3_delta_0    (dec_ch3_d0),
        .ch3_delta_1    (dec_ch3_d1),
        .ch3_delta_2    (dec_ch3_d2),
        .ch3_delta_3    (dec_ch3_d3),
        .ch3_delta_4    (dec_ch3_d4),
        .ch3_delta_5    (dec_ch3_d5),
        .ch3_quintic_mode(dec_ch3_qmode),
        .ch3_duration   (dec_ch3_dur),

        .ch_segment_done(ch_segment_done),
        .ch_active      (ch_active),
        .ch_overflow    (ch_overflow),

        .ch0_sample     (ch0_sample),
        .ch1_sample     (ch1_sample),
        .ch2_sample     (ch2_sample),
        .ch3_sample     (ch3_sample),
        .ch_sample_valid(ch_sample_valid),

        // FL-029 (2026-04-28): wire dbg_chN_output to source from pre_go_chN
        // (post-mux: sine/raw/prim/eval) instead of chN_sample (eval-only),
        // so cli.capture sees SINE/CHIRP/RAW/PRIM/KEYFRAME outputs not just
        // RAMP/SPLINE/QUINTIC.  pre_go_chN and chN_sample are both clk_200
        // registered — no new CDC needed, just observation tap rerouting.
        .ch0_dbg_in        (pre_go_ch0),
        .ch1_dbg_in        (pre_go_ch1),
        .ch2_dbg_in        (pre_go_ch2),
        .ch3_dbg_in        (pre_go_ch3),
        .dbg_ch0_output    (dbg_ch0_output),
        .dbg_ch0_remaining (dbg_ch0_remaining),
        .dbg_ch1_output    (dbg_ch1_output),
        .dbg_ch1_remaining (dbg_ch1_remaining),
        .dbg_ch2_output    (dbg_ch2_output),
        .dbg_ch2_remaining (dbg_ch2_remaining),
        .dbg_ch3_output    (dbg_ch3_output),
        .dbg_ch3_remaining (dbg_ch3_remaining)
    );

    // =========================================================================
    // Phase 16 -- 4 x loop_controller (LOOP shadow buffer + replay)
    // Each loop_controller sits between FIFO and decoder, providing idata
    // mux (FIFO passthrough or BRAM replay) and recording consumed words.
    // =========================================================================
    loop_controller i_loop_ch0 (
        .clk              (clk_200),
        .rst              (rst_200),
        .fifo_rd_data     (fifo_ch0_rd_data),
        .fifo_empty       (fifo_ch0_empty),
        .fifo_rd_en_suppress(lc_ch0_fifo_suppress),
        .idata            (lc_ch0_idata),
        .fetch_ok         (lc_ch0_fetch_ok),
        .in_decode        (dec_ch0_lc_in_decode),
        .in_fetch_wx      (dec_ch0_lc_in_fetch),
        .decode_opcode    (dec_ch0_lc_opcode),
        .loop_start       (dec_ch0_lc_start),
        .loop_count       (dec_ch0_lc_count),
        .loop_body_len    (dec_ch0_lc_body_len),
        .preload_valid    (dec_ch0_lc_pl_valid),
        .preload_iter     (dec_ch0_lc_pl_iter),
        .preload_gt1      (dec_ch0_lc_pl_gt1),
        .replaying        (lc_ch0_replaying),
        .global_enable    (eval_enable_200)
    );

    loop_controller i_loop_ch1 (
        .clk              (clk_200),
        .rst              (rst_200),
        .fifo_rd_data     (fifo_ch1_rd_data),
        .fifo_empty       (fifo_ch1_empty),
        .fifo_rd_en_suppress(lc_ch1_fifo_suppress),
        .idata            (lc_ch1_idata),
        .fetch_ok         (lc_ch1_fetch_ok),
        .in_decode        (dec_ch1_lc_in_decode),
        .in_fetch_wx      (dec_ch1_lc_in_fetch),
        .decode_opcode    (dec_ch1_lc_opcode),
        .loop_start       (dec_ch1_lc_start),
        .loop_count       (dec_ch1_lc_count),
        .loop_body_len    (dec_ch1_lc_body_len),
        .preload_valid    (dec_ch1_lc_pl_valid),
        .preload_iter     (dec_ch1_lc_pl_iter),
        .preload_gt1      (dec_ch1_lc_pl_gt1),
        .replaying        (lc_ch1_replaying),
        .global_enable    (eval_enable_200)
    );

    loop_controller i_loop_ch2 (
        .clk              (clk_200),
        .rst              (rst_200),
        .fifo_rd_data     (fifo_ch2_rd_data),
        .fifo_empty       (fifo_ch2_empty),
        .fifo_rd_en_suppress(lc_ch2_fifo_suppress),
        .idata            (lc_ch2_idata),
        .fetch_ok         (lc_ch2_fetch_ok),
        .in_decode        (dec_ch2_lc_in_decode),
        .in_fetch_wx      (dec_ch2_lc_in_fetch),
        .decode_opcode    (dec_ch2_lc_opcode),
        .loop_start       (dec_ch2_lc_start),
        .loop_count       (dec_ch2_lc_count),
        .loop_body_len    (dec_ch2_lc_body_len),
        .preload_valid    (dec_ch2_lc_pl_valid),
        .preload_iter     (dec_ch2_lc_pl_iter),
        .preload_gt1      (dec_ch2_lc_pl_gt1),
        .replaying        (lc_ch2_replaying),
        .global_enable    (eval_enable_200)
    );

    loop_controller i_loop_ch3 (
        .clk              (clk_200),
        .rst              (rst_200),
        .fifo_rd_data     (fifo_ch3_rd_data),
        .fifo_empty       (fifo_ch3_empty),
        .fifo_rd_en_suppress(lc_ch3_fifo_suppress),
        .idata            (lc_ch3_idata),
        .fetch_ok         (lc_ch3_fetch_ok),
        .in_decode        (dec_ch3_lc_in_decode),
        .in_fetch_wx      (dec_ch3_lc_in_fetch),
        .decode_opcode    (dec_ch3_lc_opcode),
        .loop_start       (dec_ch3_lc_start),
        .loop_count       (dec_ch3_lc_count),
        .loop_body_len    (dec_ch3_lc_body_len),
        .preload_valid    (dec_ch3_lc_pl_valid),
        .preload_iter     (dec_ch3_lc_pl_iter),
        .preload_gt1      (dec_ch3_lc_pl_gt1),
        .replaying        (lc_ch3_replaying),
        .global_enable    (eval_enable_200)
    );

    // =========================================================================
    // Phase 17 -- branch_controller (shared, one instance for all 4 channels)
    // TTL[0] reuses trigger_in_pin (async; synchronizer is inside branch_controller).
    // History write port connected to ch0 decoder only; ch1-ch3 wired to stubs.
    // hist_rd_addr/hist_rd_data wired for future AXI readback (Phase 23).
    // =========================================================================
    branch_controller i_branch_ctrl (
        .clk              (clk_200),
        .rst              (rst_200),

        // Branch index sources
        .branch_sel_200   (branch_sel_200),     // CDC'd AXI BRANCH_SEL[2:0]
        .ttl_in           (2'b00),                   // trigger_in_pin disabled 2026-04-24 (W14 now DAC1 RESET)

        // Registered outputs to all instruction_decoder instances
        .branch_idx_sw    (bc_branch_idx_sw),
        .branch_idx_ttl   (bc_branch_idx_ttl),

        // History log write from ch0 decoder
        .hist_wr_en       (dec_ch0_hist_wr_en),
        .hist_source      (dec_ch0_hist_src),
        .hist_index       (dec_ch0_hist_idx),
        .hist_hit         (dec_ch0_hist_hit),
        .hist_timestamp   (dec_ch0_hist_ts),

        // History read (AXI debug readback — Phase 23 will connect)
        .hist_rd_addr     (4'h0),
        .hist_rd_data     (),
        .hist_wr_ptr_out  (bc_hist_wr_ptr)
    );

    // =========================================================================
    // Phase 08/10 -- 4 x instruction_decoder (200 MHz domain)
    // global_enable = eval_enable_200 (CTRL[0] CDC'd)
    // trigger_start = ch_trigger_fire[N] (Phase 10: single-cycle pulse from
    //                 trigger_system; decoder starts/resumes on each pulse)
    // =========================================================================
    instruction_decoder i_dec_ch0 (
        .clk              (clk_200),
        .rst              (rst_200),
        .global_enable    (eval_enable_200),
        .trigger_start    (ch_trigger_fire[0]),
        .fifo_rd_en       (fifo_ch0_rd_en),
        .fifo_rd_data     (fifo_ch0_rd_data),
        .fifo_empty       (fifo_ch0_empty),
        .lc_idata         (lc_ch0_idata),
        .lc_fetch_ok      (lc_ch0_fetch_ok),
        .lc_replaying     (lc_ch0_replaying),
        .lc_loop_start    (dec_ch0_lc_start),
        .lc_loop_count    (dec_ch0_lc_count),
        .lc_loop_body_len (dec_ch0_lc_body_len),
        .lc_in_decode     (dec_ch0_lc_in_decode),
        .lc_in_fetch_wx   (dec_ch0_lc_in_fetch),
        .lc_decode_opcode (dec_ch0_lc_opcode),
        .lc_preload_valid (dec_ch0_lc_pl_valid),
        .lc_preload_iter  (dec_ch0_lc_pl_iter),
        .lc_preload_gt1   (dec_ch0_lc_pl_gt1),
        .lc_fifo_suppress (lc_ch0_fifo_suppress),
        .eval_load        (dec_ch0_load),
        .eval_delta_0     (dec_ch0_d0),
        .eval_delta_1     (dec_ch0_d1),
        .eval_delta_2     (dec_ch0_d2),
        .eval_delta_3     (dec_ch0_d3),
        .eval_delta_4     (dec_ch0_d4),
        .eval_delta_5     (dec_ch0_d5),
        .eval_quintic_mode(dec_ch0_qmode),
        .eval_duration    (dec_ch0_dur),
        .eval_enable      (dec_ch0_en),
        .eval_segment_done(ch_segment_done[0]),
        .eval_active      (ch_active[0]),
        .raw_sample_out   (dec_ch0_raw_out),
        .raw_sample_valid (dec_ch0_raw_valid),
        .sine_start       (dec_ch0_sine_start),
        .chirp_start      (dec_ch0_chirp_start),
        .mod_start        (dec_ch0_mod_start),
        .sine_cfg_phase_inc  (dec_ch0_se_phase_inc),
        .sine_cfg_amplitude  (dec_ch0_se_amplitude),
        .sine_cfg_phase_offset(dec_ch0_se_phase_off),
        .sine_cfg_dc_offset  (dec_ch0_se_dc_off),
        .sine_cfg_duration   (dec_ch0_se_duration),
        .sine_cfg_chirp_step (dec_ch0_se_chirp_step),
        .sine_busy        (se_ch0_busy),
        .sine_done        (se_ch0_done),
        .prim_load        (prim0_load),
        .prim_id          (prim0_id),
        .prim_amplitude   (prim0_ampl),
        .prim_dc_offset   (prim0_dc),
        .prim_duration    (prim0_dur),
        .prim_sample_out  (prim0_sample),
        .prim_sample_valid(prim0_valid),
        .prim_done        (prim0_done),
        .decoder_idle     (),
        .decoder_running  (),
        .ch_gain          (dec_ch0_gain),
        .ch_offset        (dec_ch0_offset),
        // Phase 18
        .ch_cic_rate      (dec_ch0_cic_rate),
        .instruction_count(dec_ch0_instr),
        .current_opcode   (dec_ch0_op),
        .current_state    (dec_ch0_state),
        // Phase 17
        .branch_idx_sw    (bc_branch_idx_sw),
        .branch_idx_ttl   (bc_branch_idx_ttl),
        .branch_request   (dec_ch0_branch_req),
        .branch_request_idx(dec_ch0_branch_idx),
        .branch_hit_out   (dec_ch0_branch_hit),
        .hist_wr_en       (dec_ch0_hist_wr_en),
        .hist_source      (dec_ch0_hist_src),
        .hist_index       (dec_ch0_hist_idx),
        .hist_hit         (dec_ch0_hist_hit),
        .hist_timestamp   (dec_ch0_hist_ts)
    );

    instruction_decoder i_dec_ch1 (
        .clk              (clk_200),
        .rst              (rst_200),
        .global_enable    (eval_enable_200),
        .trigger_start    (ch_trigger_fire[1]),
        .fifo_rd_en       (fifo_ch1_rd_en),
        .fifo_rd_data     (fifo_ch1_rd_data),
        .fifo_empty       (fifo_ch1_empty),
        .lc_idata         (lc_ch1_idata),
        .lc_fetch_ok      (lc_ch1_fetch_ok),
        .lc_replaying     (lc_ch1_replaying),
        .lc_loop_start    (dec_ch1_lc_start),
        .lc_loop_count    (dec_ch1_lc_count),
        .lc_loop_body_len (dec_ch1_lc_body_len),
        .lc_in_decode     (dec_ch1_lc_in_decode),
        .lc_in_fetch_wx   (dec_ch1_lc_in_fetch),
        .lc_decode_opcode (dec_ch1_lc_opcode),
        .lc_preload_valid (dec_ch1_lc_pl_valid),
        .lc_preload_iter  (dec_ch1_lc_pl_iter),
        .lc_preload_gt1   (dec_ch1_lc_pl_gt1),
        .lc_fifo_suppress (lc_ch1_fifo_suppress),
        .eval_load        (dec_ch1_load),
        .eval_delta_0     (dec_ch1_d0),
        .eval_delta_1     (dec_ch1_d1),
        .eval_delta_2     (dec_ch1_d2),
        .eval_delta_3     (dec_ch1_d3),
        .eval_delta_4     (dec_ch1_d4),
        .eval_delta_5     (dec_ch1_d5),
        .eval_quintic_mode(dec_ch1_qmode),
        .eval_duration    (dec_ch1_dur),
        .eval_enable      (dec_ch1_en),
        .eval_segment_done(ch_segment_done[1]),
        .eval_active      (ch_active[1]),
        .raw_sample_out   (dec_ch1_raw_out),
        .raw_sample_valid (dec_ch1_raw_valid),
        .sine_start       (dec_ch1_sine_start),
        .chirp_start      (dec_ch1_chirp_start),
        .mod_start        (dec_ch1_mod_start),
        .sine_cfg_phase_inc  (dec_ch1_se_phase_inc),
        .sine_cfg_amplitude  (dec_ch1_se_amplitude),
        .sine_cfg_phase_offset(dec_ch1_se_phase_off),
        .sine_cfg_dc_offset  (dec_ch1_se_dc_off),
        .sine_cfg_duration   (dec_ch1_se_duration),
        .sine_cfg_chirp_step (dec_ch1_se_chirp_step),
        .sine_busy        (se_ch1_busy),
        .sine_done        (se_ch1_done),
        .prim_load        (prim1_load),
        .prim_id          (prim1_id),
        .prim_amplitude   (prim1_ampl),
        .prim_dc_offset   (prim1_dc),
        .prim_duration    (prim1_dur),
        .prim_sample_out  (prim1_sample),
        .prim_sample_valid(prim1_valid),
        .prim_done        (prim1_done),
        .decoder_idle     (),
        .decoder_running  (),
        .ch_gain          (dec_ch1_gain),
        .ch_offset        (dec_ch1_offset),
        // Phase 18
        .ch_cic_rate      (dec_ch1_cic_rate),
        .instruction_count(dec_ch1_instr),
        .current_opcode   (dec_ch1_op),
        .current_state    (dec_ch1_state),
        // Phase 17 (history outputs unconnected — ch0 only drives shared history log)
        .branch_idx_sw    (bc_branch_idx_sw),
        .branch_idx_ttl   (bc_branch_idx_ttl),
        .branch_request   (dec_ch1_branch_req),
        .branch_request_idx(dec_ch1_branch_idx),
        .branch_hit_out   (dec_ch1_branch_hit),
        .hist_wr_en       (),
        .hist_source      (),
        .hist_index       (),
        .hist_hit         (),
        .hist_timestamp   ()
    );

    instruction_decoder i_dec_ch2 (
        .clk              (clk_200),
        .rst              (rst_200),
        .global_enable    (eval_enable_200),
        .trigger_start    (ch_trigger_fire[2]),
        .fifo_rd_en       (fifo_ch2_rd_en),
        .fifo_rd_data     (fifo_ch2_rd_data),
        .fifo_empty       (fifo_ch2_empty),
        .lc_idata         (lc_ch2_idata),
        .lc_fetch_ok      (lc_ch2_fetch_ok),
        .lc_replaying     (lc_ch2_replaying),
        .lc_loop_start    (dec_ch2_lc_start),
        .lc_loop_count    (dec_ch2_lc_count),
        .lc_loop_body_len (dec_ch2_lc_body_len),
        .lc_in_decode     (dec_ch2_lc_in_decode),
        .lc_in_fetch_wx   (dec_ch2_lc_in_fetch),
        .lc_decode_opcode (dec_ch2_lc_opcode),
        .lc_preload_valid (dec_ch2_lc_pl_valid),
        .lc_preload_iter  (dec_ch2_lc_pl_iter),
        .lc_preload_gt1   (dec_ch2_lc_pl_gt1),
        .lc_fifo_suppress (lc_ch2_fifo_suppress),
        .eval_load        (dec_ch2_load),
        .eval_delta_0     (dec_ch2_d0),
        .eval_delta_1     (dec_ch2_d1),
        .eval_delta_2     (dec_ch2_d2),
        .eval_delta_3     (dec_ch2_d3),
        .eval_delta_4     (dec_ch2_d4),
        .eval_delta_5     (dec_ch2_d5),
        .eval_quintic_mode(dec_ch2_qmode),
        .eval_duration    (dec_ch2_dur),
        .eval_enable      (dec_ch2_en),
        .eval_segment_done(ch_segment_done[2]),
        .eval_active      (ch_active[2]),
        .raw_sample_out   (dec_ch2_raw_out),
        .raw_sample_valid (dec_ch2_raw_valid),
        .sine_start       (dec_ch2_sine_start),
        .chirp_start      (dec_ch2_chirp_start),
        .mod_start        (dec_ch2_mod_start),
        .sine_cfg_phase_inc  (dec_ch2_se_phase_inc),
        .sine_cfg_amplitude  (dec_ch2_se_amplitude),
        .sine_cfg_phase_offset(dec_ch2_se_phase_off),
        .sine_cfg_dc_offset  (dec_ch2_se_dc_off),
        .sine_cfg_duration   (dec_ch2_se_duration),
        .sine_cfg_chirp_step (dec_ch2_se_chirp_step),
        .sine_busy        (se_ch2_busy),
        .sine_done        (se_ch2_done),
        .prim_load        (prim2_load),
        .prim_id          (prim2_id),
        .prim_amplitude   (prim2_ampl),
        .prim_dc_offset   (prim2_dc),
        .prim_duration    (prim2_dur),
        .prim_sample_out  (prim2_sample),
        .prim_sample_valid(prim2_valid),
        .prim_done        (prim2_done),
        .decoder_idle     (),
        .decoder_running  (),
        .ch_gain          (dec_ch2_gain),
        .ch_offset        (dec_ch2_offset),
        // Phase 18
        .ch_cic_rate      (dec_ch2_cic_rate),
        .instruction_count(dec_ch2_instr),
        .current_opcode   (dec_ch2_op),
        .current_state    (dec_ch2_state),
        // Phase 17
        .branch_idx_sw    (bc_branch_idx_sw),
        .branch_idx_ttl   (bc_branch_idx_ttl),
        .branch_request   (dec_ch2_branch_req),
        .branch_request_idx(dec_ch2_branch_idx),
        .branch_hit_out   (dec_ch2_branch_hit),
        .hist_wr_en       (),
        .hist_source      (),
        .hist_index       (),
        .hist_hit         (),
        .hist_timestamp   ()
    );

    instruction_decoder i_dec_ch3 (
        .clk              (clk_200),
        .rst              (rst_200),
        .global_enable    (eval_enable_200),
        .trigger_start    (ch_trigger_fire[3]),
        .fifo_rd_en       (fifo_ch3_rd_en),
        .fifo_rd_data     (fifo_ch3_rd_data),
        .fifo_empty       (fifo_ch3_empty),
        .lc_idata         (lc_ch3_idata),
        .lc_fetch_ok      (lc_ch3_fetch_ok),
        .lc_replaying     (lc_ch3_replaying),
        .lc_loop_start    (dec_ch3_lc_start),
        .lc_loop_count    (dec_ch3_lc_count),
        .lc_loop_body_len (dec_ch3_lc_body_len),
        .lc_in_decode     (dec_ch3_lc_in_decode),
        .lc_in_fetch_wx   (dec_ch3_lc_in_fetch),
        .lc_decode_opcode (dec_ch3_lc_opcode),
        .lc_preload_valid (dec_ch3_lc_pl_valid),
        .lc_preload_iter  (dec_ch3_lc_pl_iter),
        .lc_preload_gt1   (dec_ch3_lc_pl_gt1),
        .lc_fifo_suppress (lc_ch3_fifo_suppress),
        .eval_load        (dec_ch3_load),
        .eval_delta_0     (dec_ch3_d0),
        .eval_delta_1     (dec_ch3_d1),
        .eval_delta_2     (dec_ch3_d2),
        .eval_delta_3     (dec_ch3_d3),
        .eval_delta_4     (dec_ch3_d4),
        .eval_delta_5     (dec_ch3_d5),
        .eval_quintic_mode(dec_ch3_qmode),
        .eval_duration    (dec_ch3_dur),
        .eval_enable      (dec_ch3_en),
        .eval_segment_done(ch_segment_done[3]),
        .eval_active      (ch_active[3]),
        .raw_sample_out   (dec_ch3_raw_out),
        .raw_sample_valid (dec_ch3_raw_valid),
        .sine_start       (dec_ch3_sine_start),
        .chirp_start      (dec_ch3_chirp_start),
        .mod_start        (dec_ch3_mod_start),
        .sine_cfg_phase_inc  (dec_ch3_se_phase_inc),
        .sine_cfg_amplitude  (dec_ch3_se_amplitude),
        .sine_cfg_phase_offset(dec_ch3_se_phase_off),
        .sine_cfg_dc_offset  (dec_ch3_se_dc_off),
        .sine_cfg_duration   (dec_ch3_se_duration),
        .sine_cfg_chirp_step (dec_ch3_se_chirp_step),
        .sine_busy        (se_ch3_busy),
        .sine_done        (se_ch3_done),
        .prim_load        (prim3_load),
        .prim_id          (prim3_id),
        .prim_amplitude   (prim3_ampl),
        .prim_dc_offset   (prim3_dc),
        .prim_duration    (prim3_dur),
        .prim_sample_out  (prim3_sample),
        .prim_sample_valid(prim3_valid),
        .prim_done        (prim3_done),
        .decoder_idle     (),
        .decoder_running  (),
        .ch_gain          (dec_ch3_gain),
        .ch_offset        (dec_ch3_offset),
        // Phase 18
        .ch_cic_rate      (dec_ch3_cic_rate),
        .instruction_count(dec_ch3_instr),
        .current_opcode   (dec_ch3_op),
        .current_state    (dec_ch3_state),
        // Phase 17
        .branch_idx_sw    (bc_branch_idx_sw),
        .branch_idx_ttl   (bc_branch_idx_ttl),
        .branch_request   (dec_ch3_branch_req),
        .branch_request_idx(dec_ch3_branch_idx),
        .branch_hit_out   (dec_ch3_branch_hit),
        .hist_wr_en       (),
        .hist_source      (),
        .hist_index       (),
        .hist_hit         (),
        .hist_timestamp   ()
    );

    // =========================================================================
    // Phase 09 -- 4 x waveform_primitives (Enhancement B: PRIMITIVE opcode)
    // Each instance shares a 1024x16-bit BRAM ROM (primitive_tables.hex).
    // Driven by per-channel decoder prim_* outputs; sample fed back to decoder
    // and routed to DAC via dac_chN_in mux.
    // =========================================================================
    waveform_primitives i_prim_ch0 (
        .clk          (clk_200),
        .rst          (rst_200),
        .load         (prim0_load),
        .prim_id      (prim0_id),
        .amplitude    (prim0_ampl),
        .dc_offset    (prim0_dc),
        .duration     (prim0_dur),
        .enable       (dec_ch0_en),
        .sample_out   (prim0_sample),
        .sample_valid (prim0_valid),
        .done         (prim0_done)
    );

    waveform_primitives i_prim_ch1 (
        .clk          (clk_200),
        .rst          (rst_200),
        .load         (prim1_load),
        .prim_id      (prim1_id),
        .amplitude    (prim1_ampl),
        .dc_offset    (prim1_dc),
        .duration     (prim1_dur),
        .enable       (dec_ch1_en),
        .sample_out   (prim1_sample),
        .sample_valid (prim1_valid),
        .done         (prim1_done)
    );

    waveform_primitives i_prim_ch2 (
        .clk          (clk_200),
        .rst          (rst_200),
        .load         (prim2_load),
        .prim_id      (prim2_id),
        .amplitude    (prim2_ampl),
        .dc_offset    (prim2_dc),
        .duration     (prim2_dur),
        .enable       (dec_ch2_en),
        .sample_out   (prim2_sample),
        .sample_valid (prim2_valid),
        .done         (prim2_done)
    );

    waveform_primitives i_prim_ch3 (
        .clk          (clk_200),
        .rst          (rst_200),
        .load         (prim3_load),
        .prim_id      (prim3_id),
        .amplitude    (prim3_ampl),
        .dc_offset    (prim3_dc),
        .duration     (prim3_dur),
        .enable       (dec_ch3_en),
        .sample_out   (prim3_sample),
        .sample_valid (prim3_valid),
        .done         (prim3_done)
    );

    // =========================================================================
    // Phase 18 -- 4 x cic_interpolator (between DAC mux and gain_offset)
    // Each instance receives pre_go_chN (registered DAC mux output) and passes
    // data through to gain_offset.  Default: rate=1 (bypass, 1-cycle latency,
    // exact passthrough).  rate=2 enables 2nd-order CIC 2× interpolation.
    // cic_rate sourced from decoder ch_cic_rate (registered shadow register,
    // updated by CIC_MODE opcode 0xA).
    // TIMING: cic_interpolator is NOT on the BRAM→decode critical path.
    //   Path: FF(pre_go_chN) → CIC(1 FF stage) → FF(cic_chN_out) → gain_offset
    //   Worst-case CIC internal path: FF→LUT(eq,~4 LUT)→MUX→FF ≈ 0.8 ns. SAFE.
    // =========================================================================
    cic_interpolator i_cic_ch0 (
        .clk             (clk_200),
        .rst             (rst_200),
        .cic_rate        (dec_ch0_cic_rate),
        .sample_in       (pre_go_ch0),
        .sample_valid    (1'b1),
        .sample_out      (cic_ch0_out),
        .sample_valid_out(),
        .debug_phase     ()
    );

    cic_interpolator i_cic_ch1 (
        .clk             (clk_200),
        .rst             (rst_200),
        .cic_rate        (dec_ch1_cic_rate),
        .sample_in       (pre_go_ch1),
        .sample_valid    (1'b1),
        .sample_out      (cic_ch1_out),
        .sample_valid_out(),
        .debug_phase     ()
    );

    cic_interpolator i_cic_ch2 (
        .clk             (clk_200),
        .rst             (rst_200),
        .cic_rate        (dec_ch2_cic_rate),
        .sample_in       (pre_go_ch2),
        .sample_valid    (1'b1),
        .sample_out      (cic_ch2_out),
        .sample_valid_out(),
        .debug_phase     ()
    );

    cic_interpolator i_cic_ch3 (
        .clk             (clk_200),
        .rst             (rst_200),
        .cic_rate        (dec_ch3_cic_rate),
        .sample_in       (pre_go_ch3),
        .sample_valid    (1'b1),
        .sample_out      (cic_ch3_out),
        .sample_valid_out(),
        .debug_phase     ()
    );

    // Phase 11 -- 4 x gain_offset (DSP48E1-inferred, signed pipeline)
    // Each instance sits between the phase-18 CIC output (cic_chN_out) and the
    // Phase 21 dither_gen (go_chN_out).  gain/offset sourced via eff_chN_*
    // (currently hardwired to AXI per BRING-UP comment above; runtime override
    // path is exposed to awg_registers as r_eff_chN_gain_snap @ 0x8C / 0xDC).
    //
    // 2026-04-26: gain_offset.v upgraded to v1.1 — full signed datapath +
    // signed clamp [-0x8000, +0x7FFF]. sat_pos_o/sat_neg_o per channel are
    // 1-cycle pulses fed into awg_registers @ 0x88 SATURATION_STATUS (sticky
    // W1C). sample_valid_in is tied high; LVDS consumes every sample.
    // =========================================================================
    // sat_pos_pulse / sat_neg_pulse declared near top of module, before
    // awg_registers instantiation, to satisfy Verilog declaration-before-use.

    // 2026-04-26 v14.5: gain/offset ports now driven by `_q` pipeline registers
    // declared near the eff_chN_gain wires above, breaking the failing
    // axi_ch0_gain_200 → i_go_ch0/A[15] 0-LUT path. EFFECTIVE_GAIN_* readback
    // (regs 0x8C / 0xDC) still taps the PRE-pipeline `eff_chN_gain` net via the
    // awg_registers `eff_chN_gain_in` ports — software sees the requested gain
    // immediately, while the DSP sees the same value one cycle later.
    gain_offset i_go_ch0 (
        .clk             (clk_200),
        .rst             (rst_200),
        .sample_in       (cic_ch0_out),
        .sample_valid_in (1'b1),
        .gain            (eff_ch0_gain_q),
        .offset          (eff_ch0_offset_q),
        .sample_out      (go_ch0_out),
        .sample_valid_out(),
        .overflow_flag   (),
        .sat_pos_o       (sat_pos_pulse[0]),
        .sat_neg_o       (sat_neg_pulse[0]),
        .debug_product   ()
    );

    gain_offset i_go_ch1 (
        .clk             (clk_200),
        .rst             (rst_200),
        .sample_in       (cic_ch1_out),
        .sample_valid_in (1'b1),
        .gain            (eff_ch1_gain_q),
        .offset          (eff_ch1_offset_q),
        .sample_out      (go_ch1_out),
        .sample_valid_out(),
        .overflow_flag   (),
        .sat_pos_o       (sat_pos_pulse[1]),
        .sat_neg_o       (sat_neg_pulse[1]),
        .debug_product   ()
    );

    gain_offset i_go_ch2 (
        .clk             (clk_200),
        .rst             (rst_200),
        .sample_in       (cic_ch2_out),
        .sample_valid_in (1'b1),
        .gain            (eff_ch2_gain_q),
        .offset          (eff_ch2_offset_q),
        .sample_out      (go_ch2_out),
        .sample_valid_out(),
        .overflow_flag   (),
        .sat_pos_o       (sat_pos_pulse[2]),
        .sat_neg_o       (sat_neg_pulse[2]),
        .debug_product   ()
    );

    gain_offset i_go_ch3 (
        .clk             (clk_200),
        .rst             (rst_200),
        .sample_in       (cic_ch3_out),
        .sample_valid_in (1'b1),
        .gain            (eff_ch3_gain_q),
        .offset          (eff_ch3_offset_q),
        .sample_out      (go_ch3_out),
        .sample_valid_out(),
        .overflow_flag   (),
        .sat_pos_o       (sat_pos_pulse[3]),
        .sat_neg_o       (sat_neg_pulse[3]),
        .debug_product   ()
    );

    // =========================================================================
    // Phase 21 -- 4 x dither_gen (TPDF LFSR dither, 1-cycle pipeline)
    // Each instance sits between gain_offset output (go_chN_out) and the LVDS
    // output driver (dac_chN_in). TPDF noise amplitude controlled by CTRL[11:8]
    // (dither_bits_200, CDC'd from 100 MHz). dither_bits=0 = bypass (registered).
    // Unique LFSR seeds per channel guarantee uncorrelated noise sequences.
    // TIMING: MEDIUM risk -- all outputs registered, no comb path LFSR->output.
    //   Path: FF(go_chN_out) -> dither_gen(LFSR XOR+MUX+SAT, 1 FF) -> dac_chN_in
    //   Worst-case: 3 LUT levels of combinational logic before output register.
    // =========================================================================
    dither_gen #(.LFSR_SEED(32'hDEADBEEF)) i_dither_ch0 (
        .clk             (clk_200),
        .rst             (rst_200),
        .dither_bits     (dither_bits_200),
        .sample_in       (go_ch0_out),
        .sample_valid_in (1'b1),
        .sample_out      (dac_ch0_in),
        .sample_valid_out(),
        .debug_lfsr      ()
    );

    dither_gen #(.LFSR_SEED(32'hCAFEBABE)) i_dither_ch1 (
        .clk             (clk_200),
        .rst             (rst_200),
        .dither_bits     (dither_bits_200),
        .sample_in       (go_ch1_out),
        .sample_valid_in (1'b1),
        .sample_out      (dac_ch1_in),
        .sample_valid_out(),
        .debug_lfsr      ()
    );

    dither_gen #(.LFSR_SEED(32'h13377331)) i_dither_ch2 (
        .clk             (clk_200),
        .rst             (rst_200),
        .dither_bits     (dither_bits_200),
        .sample_in       (go_ch2_out),
        .sample_valid_in (1'b1),
        .sample_out      (dac_ch2_in),
        .sample_valid_out(),
        .debug_lfsr      ()
    );

    dither_gen #(.LFSR_SEED(32'hBAADF00D)) i_dither_ch3 (
        .clk             (clk_200),
        .rst             (rst_200),
        .dither_bits     (dither_bits_200),
        .sample_in       (go_ch3_out),
        .sample_valid_in (1'b1),
        .sample_out      (dac_ch3_in),
        .sample_valid_out(),
        .debug_lfsr      ()
    );

    // =========================================================================
    // Phase 10 -- Trigger System
    // trigger_in_pin tied to 1'b0 on 2026-04-24: pin W14 is now DAC1 RESET.
    // Software-trigger path (TRIGGER_CFG.SW_TRIG) still works through the
    // trigger_system; only the external hardware trigger is disabled.
    // =========================================================================
    trigger_system i_trigger (
        .clk              (clk_200),
        .rst              (rst_200),

        // Physical input (async) — tied to 0 until external trigger pin is relocated.
        .trigger_in_pin   (1'b0),

        // AXI config registers (100 MHz → multi-cycle acceptable)
        .trigger_cfg      (trigger_cfg_sig),
        .trigger_delay    (trigger_delay_sig),
        .ch0_delay        (ch0_delay_sig),
        .ch1_delay        (ch1_delay_sig),
        .ch2_delay        (ch2_delay_sig),
        .ch3_delay        (ch3_delay_sig),

        // Per-channel fire pulses → instruction_decoder trigger_start
        .ch_trigger_fire  (ch_trigger_fire),

        // Status (CDC note: trigger_count and trigger_detected are in 200 MHz
        // domain; awg_registers reads them as slowly-changing RO fields via
        // 2-FF synchronisation on TRIGGER_COUNT word — acceptable for debug)
        .trigger_count    (trigger_count_sig),
        .trigger_detected (trigger_detected_sig),
        .trigger_armed    (trigger_armed_sig),

        // Debug probes (ILA)
        .debug_sync_level (),
        .debug_edge_det   ()
    );

    // =========================================================================
    // Phase 12 -- CORDIC output wires (declared here, driven by CORDIC instances below)
    // =========================================================================
    wire signed [15:0] cordic_ch0_sin, cordic_ch0_cos;
    wire signed [15:0] cordic_ch1_sin, cordic_ch1_cos;
    wire signed [15:0] cordic_ch2_sin, cordic_ch2_cos;
    wire signed [15:0] cordic_ch3_sin, cordic_ch3_cos;
    wire cordic_ch0_valid, cordic_ch1_valid, cordic_ch2_valid, cordic_ch3_valid;

    // =========================================================================
    // Phase 13-15 -- 4 x sine_engine (SINE/CHIRP/MOD DDS, extracted from decoder)
    // Each sine_engine owns its DDS phase accumulator, CORDIC interface,
    // DSP48 amplitude scaling, and DC offset addition.
    // abort = !eval_enable_200: kills active operation when global enable drops.
    // =========================================================================
    sine_engine i_sine_ch0 (
        .clk              (clk_200),
        .rst              (rst_200),
        .start_sine       (dec_ch0_sine_start),
        .start_chirp      (dec_ch0_chirp_start),
        .start_mod        (dec_ch0_mod_start),
        .abort            (~eval_enable_200),
        .cfg_phase_inc    (dec_ch0_se_phase_inc),
        .cfg_amplitude    (dec_ch0_se_amplitude),
        .cfg_phase_offset (dec_ch0_se_phase_off),
        .cfg_dc_offset    (dec_ch0_se_dc_off),
        .cfg_duration     (dec_ch0_se_duration),
        .cfg_chirp_step   (dec_ch0_se_chirp_step),
        .eval_sample_in   (ch0_sample),
        .eval_segment_done(ch_segment_done[0]),
        .cordic_phase_out (se_ch0_cordic_phase),
        .cordic_valid_out (se_ch0_cordic_valid),
        .cordic_sin_in    (cordic_ch0_sin),
        .sample_out       (dec_ch0_sine_out),
        .sample_valid     (dec_ch0_sine_valid),
        .busy             (se_ch0_busy),
        .done             (se_ch0_done)
    );

    sine_engine i_sine_ch1 (
        .clk              (clk_200),
        .rst              (rst_200),
        .start_sine       (dec_ch1_sine_start),
        .start_chirp      (dec_ch1_chirp_start),
        .start_mod        (dec_ch1_mod_start),
        .abort            (~eval_enable_200),
        .cfg_phase_inc    (dec_ch1_se_phase_inc),
        .cfg_amplitude    (dec_ch1_se_amplitude),
        .cfg_phase_offset (dec_ch1_se_phase_off),
        .cfg_dc_offset    (dec_ch1_se_dc_off),
        .cfg_duration     (dec_ch1_se_duration),
        .cfg_chirp_step   (dec_ch1_se_chirp_step),
        .eval_sample_in   (ch1_sample),
        .eval_segment_done(ch_segment_done[1]),
        .cordic_phase_out (se_ch1_cordic_phase),
        .cordic_valid_out (se_ch1_cordic_valid),
        .cordic_sin_in    (cordic_ch1_sin),
        .sample_out       (dec_ch1_sine_out),
        .sample_valid     (dec_ch1_sine_valid),
        .busy             (se_ch1_busy),
        .done             (se_ch1_done)
    );

    sine_engine i_sine_ch2 (
        .clk              (clk_200),
        .rst              (rst_200),
        .start_sine       (dec_ch2_sine_start),
        .start_chirp      (dec_ch2_chirp_start),
        .start_mod        (dec_ch2_mod_start),
        .abort            (~eval_enable_200),
        .cfg_phase_inc    (dec_ch2_se_phase_inc),
        .cfg_amplitude    (dec_ch2_se_amplitude),
        .cfg_phase_offset (dec_ch2_se_phase_off),
        .cfg_dc_offset    (dec_ch2_se_dc_off),
        .cfg_duration     (dec_ch2_se_duration),
        .cfg_chirp_step   (dec_ch2_se_chirp_step),
        .eval_sample_in   (ch2_sample),
        .eval_segment_done(ch_segment_done[2]),
        .cordic_phase_out (se_ch2_cordic_phase),
        .cordic_valid_out (se_ch2_cordic_valid),
        .cordic_sin_in    (cordic_ch2_sin),
        .sample_out       (dec_ch2_sine_out),
        .sample_valid     (dec_ch2_sine_valid),
        .busy             (se_ch2_busy),
        .done             (se_ch2_done)
    );

    sine_engine i_sine_ch3 (
        .clk              (clk_200),
        .rst              (rst_200),
        .start_sine       (dec_ch3_sine_start),
        .start_chirp      (dec_ch3_chirp_start),
        .start_mod        (dec_ch3_mod_start),
        .abort            (~eval_enable_200),
        .cfg_phase_inc    (dec_ch3_se_phase_inc),
        .cfg_amplitude    (dec_ch3_se_amplitude),
        .cfg_phase_offset (dec_ch3_se_phase_off),
        .cfg_dc_offset    (dec_ch3_se_dc_off),
        .cfg_duration     (dec_ch3_se_duration),
        .cfg_chirp_step   (dec_ch3_se_chirp_step),
        .eval_sample_in   (ch3_sample),
        .eval_segment_done(ch_segment_done[3]),
        .cordic_phase_out (se_ch3_cordic_phase),
        .cordic_valid_out (se_ch3_cordic_valid),
        .cordic_sin_in    (cordic_ch3_sin),
        .sample_out       (dec_ch3_sine_out),
        .sample_valid     (dec_ch3_sine_valid),
        .busy             (se_ch3_busy),
        .done             (se_ch3_done)
    );

    // =========================================================================
    // Phase 12 -- 4 x CORDIC Sine/Cosine Generators
    // Now driven by sine_engine outputs instead of decoder directly.
    //
    // TIMING (v2.2, 2026-04-22): (* keep_hierarchy = "soft" *) applied to each
    // instance (belt-and-suspenders with module-level attribute in cordic_sincos.v).
    // Prevents Vivado from merging i_cordic_ch0/ch1 sin_table ROMs onto one shared
    // RAMB36 pair and i_cordic_ch2/ch3 onto another. Without this, ch1 and ch3
    // address CARRY4 chains route 24+ columns cross-chip (WNS=-0.337 ns root cause).
    // "soft" (not "yes"): synthesis prevents ROM deduplication, implementation
    // may freely place cells — fixes Place 46-13 placer failure at 91% SLICE util.
    // Guardian approval: 2026-04-22. See TIMING_CLOSURE_LEARNINGS.md.
    // =========================================================================
    (* keep_hierarchy = "soft" *) cordic_sincos i_cordic_ch0 (
        .clk       (clk_200),
        .rst_n     (rst_200_n),
        .phase_in  (se_ch0_cordic_phase),
        .valid_in  (se_ch0_cordic_valid),
        .sin_out   (cordic_ch0_sin),
        .cos_out   (cordic_ch0_cos),
        .valid_out (cordic_ch0_valid)
    );

    (* keep_hierarchy = "soft" *) cordic_sincos i_cordic_ch1 (
        .clk       (clk_200),
        .rst_n     (rst_200_n),
        .phase_in  (se_ch1_cordic_phase),
        .valid_in  (se_ch1_cordic_valid),
        .sin_out   (cordic_ch1_sin),
        .cos_out   (cordic_ch1_cos),
        .valid_out (cordic_ch1_valid)
    );

    (* keep_hierarchy = "soft" *) cordic_sincos i_cordic_ch2 (
        .clk       (clk_200),
        .rst_n     (rst_200_n),
        .phase_in  (se_ch2_cordic_phase),
        .valid_in  (se_ch2_cordic_valid),
        .sin_out   (cordic_ch2_sin),
        .cos_out   (cordic_ch2_cos),
        .valid_out (cordic_ch2_valid)
    );

    (* keep_hierarchy = "soft" *) cordic_sincos i_cordic_ch3 (
        .clk       (clk_200),
        .rst_n     (rst_200_n),
        .phase_in  (se_ch3_cordic_phase),
        .valid_in  (se_ch3_cordic_valid),
        .sin_out   (cordic_ch3_sin),
        .cos_out   (cordic_ch3_cos),
        .valid_out (cordic_ch3_valid)
    );

endmodule
