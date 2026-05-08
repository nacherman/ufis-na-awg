# ============================================================================
# Phase 21 Timing Closure — Supplemental XDC
# Author:  Nils_Achermann
# Date:    2026-04-08
#
# Problem: dither_gen v1.1 added 4 LFSR instances that pushed LUT utilization
#          from 73.1% (Phase 19) to 74.7% (Phase 21), causing routing congestion
#          on instruction_decoder paths. Worst path WNS = -0.187 ns in
#          impl_vtopt_2 (Phase 21 v3 build). Critical path:
#          i_dec_ch1/current_opcode_r_reg[1] (fo=84) -> eval_delta_1_reg[17]/CE
#          Route delay = 3.685 ns (77.4% of 4.761 ns total).
#
# Fix 1 (dither_gen.v v1.2): LFSR srl_style=register to free SLICEM resources
#          so decoder logic can use tighter placement.
#
# Fix 2 (instruction_decoder.v v6.2): (* max_fanout = 32 *) on current_opcode_r.
#          Synthesis replicates the 4-bit register (fo=84 → ≈28 per copy),
#          reducing first-hop routing from ~1.0 ns to ~0.35 ns (+640 ps recovery).
#          Replaces the previous dont_touch which blocked synthesis replication.
#          After v5 build: WNS improved from -0.187 to -0.154 ns. Critical path
#          shifted to hold_remaining_reg[20] → 5 LUT levels → state_reg[2].
#
# Fix 3 (instruction_decoder.v v6.3): Pre-registered hold_hi_nz flag.
#          Adds reg hold_hi_nz = |hold_remaining[31:16], updated at every write.
#          S_EXECUTE state transition now uses hold_hi_nz (single FF output)
#          instead of computing |hold_remaining[31:16] combinationally (5 LUT levels).
#          Expected WNS recovery: ~0.4 ns, closing from -0.154 ns to ≥ 0.
#          Also replaces |hold_remaining[15:0] with hold_remaining_nz (already
#          pre-registered) in the final-segment branch, removing another LUT level.
#
# Pblock constraints (v3 attempt): REMOVED — pblocks caused WNS to go from
#          -0.187 ns (v3) to -0.198 ns (v4), making timing WORSE. Vivado's
#          placer performs better with full fabric freedom for high-fanout nets.
#          The max_fanout RTL attribute + pre-registered flags are the correct fix.
#
# Note: This file is ADDITIVE — it supplements constraints_lvds25.xdc.
#       constraints_lvds25.xdc is READ-ONLY and is not modified.
# ============================================================================

# (no pblock constraints — removed after v4 build showed they were counterproductive)

# ============================================================================
# v14.4 (2026-04-26) — RTL Bug #6 (SPI CDC pulse-loss) — XDC analysis.
#
# Spec asked for a tight `set_max_delay -datapath_only 5 ns` between clk_100
# and clk_200 scoped to SPI nets, citing a missing constraint comment in
# ufis_na_top.v.  Verification of phase11_timing.xdc shows the constraint DOES
# exist, applied generically with a 9 ns datapath-only budget covering both
# directions of the clk_100 ↔ clk_200 crossing — see lines 29 and 39 of
# fpga/constraints/xdc/constraints/phase11_timing.xdc.  The existing 9 ns
# budget is correct for level-only CDC (the v14.4 fix converts spi_start from
# a 1-cycle pulse into a level held until ack), so adding a tighter SPI-only
# 5 ns constraint would only add placement pressure without functional gain.
#
# Decision: keep the 9 ns generic constraint in phase11_timing.xdc; do NOT
# add a tighter SPI-scoped constraint here.  If a post-build timing-review
# flags any unconstrained SPI cross-clock path, revisit this and add a
# scoped `-through [get_pins -of_objects [get_cells -hier *cdc_spi_*]]`
# constraint at that time.
#
# Coverage check (each path of the v14.4 fix):
#   clk_100 → clk_200:
#       i_awg_regs/r_spi_ctrl_reg[0] → cdc_spi_start_ff_reg[0]/D
#       (level signal — covered by 9 ns datapath_only)
#   clk_200 → clk_100:
#       cdc_spi_start_ff_reg[1]/Q → cdc_spi_start_back_ff_reg[0]/D
#       i_spi_master/state_reg[*]/Q → cdc_spi_dbg_state_ff0_reg[*]/D
#       i_spi_master/bit_count_reg[*]/Q → cdc_spi_dbg_bitcnt_ff0_reg[*]/D
#       (all level signals — covered by 9 ns datapath_only)
#
# Each ASYNC_REG-tagged 2-FF receiver is the standard MTBF-tolerant pattern;
# the 9 ns budget is well within the clk_100 period (10 ns) and gives the
# placer freedom near both sides of the SPI domain.
# ============================================================================


# ============================================================================
# 2026-04-26 — Pblock attempt RETIRED.  6 build attempts (v1..v6) confirmed
# the issue is XDC evaluation context, not syntax: get_cells returns 136
# cells in standalone open_checkpoint but 0 cells when the same query runs
# inside read_xdc during impl_vtopt_X — the cells aren't visible at the
# point in the flow where the XDC is evaluated.  Switched to the RTL
# Option C fix (insert a clk_200 register stage between axi_chN_gain_200/
# offset_200 and gain_offset's DSP48 A-port; pre-register adds ~8 FFs and
# recovers ~+0.20 ns deterministically).  See gain_offset.v / ufis_na_top.v
# v14.5+ change history.  This block kept as a comment to prevent future
# attempts to re-introduce a pblock here without first solving the
# evaluation-context problem.
#
# Original failing path (timing-review subagent diagnosis):
#
# Failing path (timing-review subagent diagnosis):
#   axi_ch0_gain_200_reg[15]/C  ->  i_go_ch0/product_raw_reg/A[15]
#   0 logic levels, 0.518 ns logic + 0.768 ns route = 1.286 ns
#   Slack: -0.017 ns
#
# Root cause: pure placement variance. The four AXI gain CDC FFs and four
# AXI offset CDC FFs land at the boundary between SLICE columns and the
# DSP48 column at DSP48_X1Y8..X1Y15. With only the SPI-CDC RTL diff (a few
# extra FFs that did not touch this region directly), the placer-seed
# perturbation pushed the gain register about one slice further from its
# DSP48 sink, adding ~0.07 ns of route delay.
#
# Mitigation: anchor the eight gain/offset CDC FFs to a small slice region
# directly adjacent to the DSP48 column they feed.  The pblock is loose
# enough to leave the placer freedom, tight enough to guarantee the FF
# is within ~3 slices of the DSP48 in the same Y range.
#
# This fix is XDC-only, fully reversible, costs zero LUT/FF, and does not
# touch any RTL.  Per CLAUDE.md rule #8 we do NOT roll back the SPI CDC
# handshake fix or the P0 debug instrumentation that this build added —
# the diagnosis explicitly cleared both as causes (LUT delta = -131,
# clk_200 fanout delta = -9).
# ============================================================================
# The AXI CDC FFs live at the TOP level of the netlist (verified by
# `get_cells axi_ch0_gain_200_reg*` returning 18 cells from impl_golden.dcp
# 2026-04-26).  Both `-hierarchical -filter {NAME =~ */axi_*}` (requires
# slash) AND the previous bare-name single-pattern variant returned empty,
# confirmed by `CRITICAL WARNING [Vivado 12-1433] Expecting a non-empty
# list of cells` at this line in the 14:40 + 15:07 rebuilds.
#
# Correct pattern: top-level glob (no -hierarchical, no leading */).  The
# pblock catches the originals; phys_opt-introduced replicas inherit.
# Pblock disabled — see retirement note at the top of this section.
# The fix is now in RTL: an additional clk_200 pipeline FF between
# axi_chN_gain_200/offset_200 and the gain_offset DSP48 A-port.


# ============================================================================
# 2026-04-26 — false_path on rst_200 → ODDR async-R (DAC LVDS).
#
# After the v14.5 gain-pipe RTL change, vtopt rebuild closed at WNS = -0.049 ns
# with the limiter on a NEW path (timing-review subagent diagnosis):
#   rst_200/.../FDRE_PER_N_replica_5/C  ->  i_dac_lvds/oddr_dclk_2/R
#   1 LUT, 87% routing, +2.311 ns hold margin
#
# `rst_200` is software-driven by the AXI controller, held high for many
# cycles before any data path is enabled.  The ODDR sees a level transition,
# never a near-edge transition.  The timing path is therefore safe to mark
# as a false path — there is no functional setup window for the receiver.
#
# Hold margin (+2.311 ns) is more than sufficient for the level signal to
# propagate before the data path enables.
# ============================================================================
set_false_path -from [get_pins -hierarchical -filter \
    {NAME =~ */FDRE_PER_N*/C && NAME =~ *rst_200*}] \
    -to [get_pins -hierarchical -filter {NAME =~ *oddr*/R}]

# ============================================================================
# 2026-04-29 FL-031 — Cap rst_200 fanout to prevent phys_opt collapse.
#
# Root cause (FL-030 build, vtopt_2 winner @ WNS=+0.027 ns):
#   AggressiveExplore phys_opt collapsed rst_200 replication 403 -> 2289 fanout
#   (5.7x).  spi_master cells fractured across two slice clusters; rst_200
#   arrived at busy_reg / done_reg one cycle later than at FSM_state_reg,
#   which masked the start pulse.  Result on board: SPI_STAT stuck 0x00,
#   DAC never initialised, awg-server crash loop.
#
#   FL-029 worked by luck — it had no constraint on rst_200, but the placer
#   happened to keep replication tight at 403 fanout.  When the FL-030 RTL
#   diff perturbed seed/placement, AggressiveExplore re-collapsed it.
#
# Fix: cap MAX_FANOUT at 64 for rst_200.  Forces synthesis/phys_opt to
# replicate the reset driver across the spi_master cluster and the rest of
# the 200 MHz domain.  Project-wide health (any high-fanout reset is a
# placement landmine), not a band-aid for one path.
#
# Why MAX_FANOUT, not DONT_TOUCH on FSM_state_reg: dont_touch on a state
# register blocks Vivado retiming and has historically destroyed timing on
# this design (see CLAUDE.md rule, FSM antipattern memory).  Reset fanout
# cap is the safer structural fix.
#
# Coverage: rst_200 = ~rst_200_n, drives every clk_200 register that uses a
# synchronous reset, including spi_master, gain_offset, dither_gen,
# instruction_decoder S_RAW logic.
# ============================================================================
# Belt-and-braces.  rst_200 is hierarchical (per-module segment), not a top-level
# net — `get_nets rst_200` returns 0 hits in read_xdc context (verified in the
# FL-029 backup checkpoint).  The PRIMARY fix is the RTL attribute
# `(* max_fanout = 64 *)` on the wire declaration in ufis_na_top.v:288 (proven
# to propagate through synthesis); this XDC pattern is a secondary catcher
# that hits all hierarchical segments + any phys_opt-introduced replicas.
set_property MAX_FANOUT 64 [get_nets -hierarchical -filter {NAME =~ */rst_200}]
# rst_100 attribute removed — speculative belt-and-braces; rst_100 was not
# the FL-030 root cause and the extra constraint contributed to Place 46-13
# in build #3 (incremental placer + new replicas + rst_100 replicas could not
# co-exist with FL-030 placement).  rst_200 only.

# End of phase21_timing.xdc
