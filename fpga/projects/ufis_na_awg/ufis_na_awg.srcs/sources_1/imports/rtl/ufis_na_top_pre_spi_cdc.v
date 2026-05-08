//============================================================================
// Project:  UFIS_NA AWG System
// File:     ufis_na_top.v
// Author:   Nils_Achermann
// Date:     2026-04-08
// Version:  14.0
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
//     200 MHz --> 100 MHz: per-channel overflow (4 x 2-FF), underrun (4 x 2-FF)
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
    // Phase 10 -- External trigger input (Bank 34, LVCMOS25, W14)
    // -----------------------------------------------------------------------
    input  wire        trigger_in_pin   // Raw async trigger from external equipment
);

    // =========================================================================
    // Internal wires -- clocks and resets from block design
    // =========================================================================
    wire        clk_200;        // 200 MHz from clk_wiz_0/clk_out1
    wire        rst_200_n;      // Active-low reset for 200 MHz domain
    wire        clk_100;        // 100 MHz from clk_wiz_0/clk_out2
    wire        rst_100_n;      // Active-low reset for 100 MHz domain

    // Active-high resets (convenience aliases)
    wire        rst_200;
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
    // =========================================================================
    wire        spi_start_reg;
    wire        spi_dac_select_reg;
    wire [7:0]  spi_tx_addr_reg;
    wire [7:0]  spi_tx_data_reg;
    wire        spi_busy_sig;
    wire        spi_done_sig;

    // =========================================================================
    // Phase 06 -- waveform_engine_4ch control wires
    // =========================================================================
    wire [31:0] ctrl_reg_sig;       // CTRL register (100 MHz)
    wire        soft_rst_sig;       // SOFT_RST self-clearing pulse (100 MHz)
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
    // -------------------------------------------------------------------------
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
    wire [3:0]  ch_overflow;
    wire [15:0] ch0_sample, ch1_sample, ch2_sample, ch3_sample;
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
    wire [15:0] ch0_underrun_200, ch1_underrun_200;
    wire [15:0] ch2_underrun_200, ch3_underrun_200;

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

    // Phase 11 -- per-channel gain/offset shadow wires from decoders
    wire [31:0] dec_ch0_gain,  dec_ch1_gain,  dec_ch2_gain,  dec_ch3_gain;
    wire [15:0] dec_ch0_offset, dec_ch1_offset, dec_ch2_offset, dec_ch3_offset;

    // Phase 18 -- per-channel CIC rate wires from decoders (1=bypass, 2=2×)
    wire [15:0] dec_ch0_cic_rate, dec_ch1_cic_rate, dec_ch2_cic_rate, dec_ch3_cic_rate;

    // Phase 18 -- CIC interpolator output wires (to gain_offset sample_in)
    wire [15:0] cic_ch0_out, cic_ch1_out, cic_ch2_out, cic_ch3_out;

    // =========================================================================
    // Phase 10 -- trigger_system outputs / awg_registers trigger config
    // =========================================================================
    wire [31:0] trigger_cfg_sig;
    wire [31:0] trigger_delay_sig;
    wire [31:0] ch0_delay_sig, ch1_delay_sig, ch2_delay_sig, ch3_delay_sig;

    wire [3:0]  ch_trigger_fire;    // Single-cycle per-channel fire pulses
    wire [31:0] trigger_count_sig;  // Cumulative trigger event counter
    wire        trigger_detected_sig;
    // trigger_armed not used in this version (debug only)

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
        .ch0_gain_out    (),
        .ch0_offset_out  (),
        .ch1_gain_out    (),
        .ch1_offset_out  (),
        .ch2_gain_out    (),
        .ch2_offset_out  (),
        .ch3_gain_out    (),
        .ch3_offset_out  (),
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
        .irq_out         ()
    );

    // =========================================================================
    // Phase 07 -- Coefficient FIFO Bank
    // Receives 64-bit words from AXI DMA MM2S stream (100 MHz write side).
    // Provides 64-bit words to instruction decoder (200 MHz read side).
    // Channel routing: dma_ctrl_sig[1:0] from DMA_CTRL AXI register.
    // =========================================================================
    coeff_fifo_bank i_coeff_fifo_bank (
        .wr_clk         (clk_100),
        .rd_clk         (clk_200),
        .rst            (rst_100),      // Active-high, 100 MHz domain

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
    // =========================================================================
    dac_lvds_output i_dac_lvds (
        .clk_200        (clk_200),
        .rst            (rst_200),

        // Phase 21: dither_gen outputs (last processing stage before LVDS)
        .dac_a_i_data   (dac_ch0_in),
        .dac_a_q_data   (dac_ch1_in),
        .dac_b_i_data   (dac_ch2_in),
        .dac_b_q_data   (dac_ch3_in),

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
        .start          (spi_start_reg),
        .dac_select     (spi_dac_select_reg),
        .tx_addr        (spi_tx_addr_reg),
        .tx_data        (spi_tx_data_reg),
        .busy           (spi_busy_sig),
        .done           (spi_done_sig),
        .spi_sclk_a     (spi_sclk_a),
        .spi_mosi_a     (spi_mosi_a),
        .spi_miso_a     (spi_miso_a),
        .spi_dac1_cs_n  (spi_dac1_cs_n),
        .spi_sclk_b     (spi_sclk_b),
        .spi_mosi_b     (spi_mosi_b),
        .spi_miso_b     (spi_miso_b),
        .spi_dac2_cs_n  (spi_dac2_cs_n),
        .debug_bit_count(),
        .debug_state    ()
    );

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
        .ttl_in           ({1'b0, trigger_in_pin}), // TTL[0]=trigger_in, TTL[1]=0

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

    // Phase 11 -- 4 x gain_offset (DSP48E1-inferred, 2-stage pipeline)
    // Each instance sits between the phase-18 CIC output (cic_chN_out) and the
    // Phase 21 dither_gen (go_chN_out).  gain/offset sourced from the channel's
    // instruction_decoder shadow registers (ch_gain/ch_offset), which default
    // to unity gain (0x00010000) and zero offset and are updated by SET_GAIN.
    // sample_valid_in is tied high; the LVDS driver consumes every sample.
    // =========================================================================
    gain_offset i_go_ch0 (
        .clk             (clk_200),
        .rst             (rst_200),
        .sample_in       (cic_ch0_out),
        .sample_valid_in (1'b1),
        .gain            (dec_ch0_gain),
        .offset          (dec_ch0_offset),
        .sample_out      (go_ch0_out),
        .sample_valid_out(),
        .overflow_flag   (),
        .debug_product   ()
    );

    gain_offset i_go_ch1 (
        .clk             (clk_200),
        .rst             (rst_200),
        .sample_in       (cic_ch1_out),
        .sample_valid_in (1'b1),
        .gain            (dec_ch1_gain),
        .offset          (dec_ch1_offset),
        .sample_out      (go_ch1_out),
        .sample_valid_out(),
        .overflow_flag   (),
        .debug_product   ()
    );

    gain_offset i_go_ch2 (
        .clk             (clk_200),
        .rst             (rst_200),
        .sample_in       (cic_ch2_out),
        .sample_valid_in (1'b1),
        .gain            (dec_ch2_gain),
        .offset          (dec_ch2_offset),
        .sample_out      (go_ch2_out),
        .sample_valid_out(),
        .overflow_flag   (),
        .debug_product   ()
    );

    gain_offset i_go_ch3 (
        .clk             (clk_200),
        .rst             (rst_200),
        .sample_in       (cic_ch3_out),
        .sample_valid_in (1'b1),
        .gain            (dec_ch3_gain),
        .offset          (dec_ch3_offset),
        .sample_out      (go_ch3_out),
        .sample_valid_out(),
        .overflow_flag   (),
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
    // trigger_in_pin: raw async input from Bank 34 pin W14 (LVCMOS25).
    // Config registers come from awg_registers (100 MHz); multi-cycle path
    // is acceptable because registers change at most once per ms.
    // ch_trigger_fire[N] drives trigger_start of each instruction_decoder.
    // =========================================================================
    trigger_system i_trigger (
        .clk              (clk_200),
        .rst              (rst_200),

        // Physical input (async)
        .trigger_in_pin   (trigger_in_pin),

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
        .trigger_armed    (),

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
    // =========================================================================
    cordic_sincos i_cordic_ch0 (
        .clk       (clk_200),
        .rst_n     (rst_200_n),
        .phase_in  (se_ch0_cordic_phase),
        .valid_in  (se_ch0_cordic_valid),
        .sin_out   (cordic_ch0_sin),
        .cos_out   (cordic_ch0_cos),
        .valid_out (cordic_ch0_valid)
    );

    cordic_sincos i_cordic_ch1 (
        .clk       (clk_200),
        .rst_n     (rst_200_n),
        .phase_in  (se_ch1_cordic_phase),
        .valid_in  (se_ch1_cordic_valid),
        .sin_out   (cordic_ch1_sin),
        .cos_out   (cordic_ch1_cos),
        .valid_out (cordic_ch1_valid)
    );

    cordic_sincos i_cordic_ch2 (
        .clk       (clk_200),
        .rst_n     (rst_200_n),
        .phase_in  (se_ch2_cordic_phase),
        .valid_in  (se_ch2_cordic_valid),
        .sin_out   (cordic_ch2_sin),
        .cos_out   (cordic_ch2_cos),
        .valid_out (cordic_ch2_valid)
    );

    cordic_sincos i_cordic_ch3 (
        .clk       (clk_200),
        .rst_n     (rst_200_n),
        .phase_in  (se_ch3_cordic_phase),
        .valid_in  (se_ch3_cordic_valid),
        .sin_out   (cordic_ch3_sin),
        .cos_out   (cordic_ch3_cos),
        .valid_out (cordic_ch3_valid)
    );

endmodule
