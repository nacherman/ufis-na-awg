#============================================================================
# Project:  UFIS_NA AWG System
# File:     phase11_timing.xdc
# Author:   Nils_Achermann
# Date:     2026-03-21
# Phase:    11 -- Per-Channel Gain and Offset
#
# Description:
#   Timing exceptions for Phase 11.
#
#   CDC paths:  clk_100 (awg_registers) --> clk_200 (trigger_system, gain_offset)
#   These are slow software-written configuration registers (r_chN_delay,
#   r_trigger_cfg, ch_gain, ch_offset).  The destination logic re-samples them
#   with a 2-FF synchroniser that already exists in the RTL.  A
#   -datapath_only max_delay is safe: it removes the inter-clock setup check
#   and lets the router target a realistic budget.
#
#   Budget chosen as 9 ns  (< clk_100 period = 10 ns, > 1.5x clk_200 = 7.5 ns)
#   so that Vivado can still place them close enough for hold to pass.
#============================================================================

# ---------------------------------------------------------------------------
# CDC: clk_100 → clk_200  (config registers to real-time domain)
# Covers: i_awg_regs/r_chN_delay_reg → i_trigger/ch_delay_cnt_reg
#         i_awg_regs/r_trigger_cfg_reg → i_trigger/*
#         i_dec_chN/ch_gain_reg → i_go_chN/*
#         i_dec_chN/ch_offset_reg → i_go_chN/*
# ---------------------------------------------------------------------------
set_max_delay -datapath_only \
    -from [get_clocks clk_out2_system_clk_wiz_0_0] \
    -to   [get_clocks clk_out1_system_clk_wiz_0_0] \
    9.000

# ---------------------------------------------------------------------------
# CDC: clk_200 → clk_100  (status/readback paths, already met but constrain
#                           explicitly to prevent regression)
# Covers: i_dec_chN/FSM_sequential_state_reg → i_awg_regs/s_axi_rdata_reg
# ---------------------------------------------------------------------------
set_max_delay -datapath_only \
    -from [get_clocks clk_out1_system_clk_wiz_0_0] \
    -to   [get_clocks clk_out2_system_clk_wiz_0_0] \
    9.000

# ---------------------------------------------------------------------------
# Phase 28 DATACLK clock (200 MHz @ +90°) — NO EXPLICIT CONSTRAINT NEEDED
#
# ufis_na_top instantiates:
#   i_dataclk_pll  (PLLE2_BASE)  CLKIN1=clk_200, CLKOUT0_PHASE=90.0  → 200 MHz @ 90°
#   i_dataclk_bufg (BUFG)        BUFG'd to fabric net clk_200_p90
#
# The ONLY load of clk_200_p90 is the DATACLK ODDR forwarding cells in
# dac_lvds_output.v with D1=1, D2=0 constants — i.e. structural clock generation
# only, no data registers and no cross-clock data paths exist that need timing.
# Vivado auto-derives a clock at the PLLE2_BASE CLKOUT0 pin (the standard
# clock-primitive auto-derivation rule), and propagates it through the BUFG.
# That auto-derived clock is sufficient for the DATACLK forwarding output's
# clock-to-pin timing analysis. No user-side `create_generated_clock` or
# `set_clock_groups` is required.
#
# History (do not regress to either approach):
#   * Original `set_clock_groups -asynchronous -group [get_clocks ...] -group
#     [get_pins -hierarchical *i_dataclk_bufg/O]` emitted CRITICAL WARNING
#     [Vivado 12-4739] at synthesis because the BUFG output net is not yet a
#     clock object before the netlist is fully resolved.
#   * 2026-04-25 attempt: replace with `create_generated_clock -source
#     [get_pins -hierarchical -filter {NAME =~ "*/i_dataclk_pll/CLKIN1"}] ...`
#     ALSO emitted CRITICAL WARNING [Vivado 12-4739] because the PLL primitive
#     instance lives at the top-level hierarchy of `ufis_na_top` (no parent
#     wrapper) so the leading `*/` of the wildcard fails to match.
#   * Resolution: leave the auto-derived clock alone. No explicit constraint
#     here. The DATACLK output meets timing because the clock is generated at
#     a phase-related (synchronously-coupled) PLL output that Vivado handles
#     correctly without manual intervention.
# ---------------------------------------------------------------------------
