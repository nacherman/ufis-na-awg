//============================================================================
// Project:  UFIS_NA AWG System
// File:     instruction_decoder.v
// Author:   Nils_Achermann
// Date:     2026-04-28
// Version:  6.7
//
// Description:
//   Phase 09/10/11/13/14/15/16/17/18/19/21: Per-channel micro-instruction decoder FSM.
//   v6.7: FL-030 — Fix S_RAW_PLAY FIFO over-fetch on last raw sample.
//         PROBLEM: S_RAW_PLAY at slot==3 unconditionally fetched the next FIFO
//         word (via fifo_rd_en<=1; raw_word<=idata) every time the slot wrapped.
//         When the LAST sample of a RAW segment landed on slot 3 (raw_remaining
//         transitioning 1->0 in this cycle), the spurious fetch consumed the
//         FOLLOWING instruction word from the FIFO. Symptom (probe_raw_eval_disable.py
//         Test 2): program [HOLD(0x4321), RAW(6), HOLD(0x5000), END] captured
//         0x4321 throughout — the second HOLD was eaten by RAW, FSM went
//         RAW -> END directly, eval_delta_0 never updated.
//         Empirically reproduced in pure RTL simulation (tb_raw_then_hold.v):
//         t=1013 slot=3 rem=1, fifo_rd_en=1, FIFO ptr advanced past HOLD(0x5000);
//         t=1014 S_FETCH consumed END instead of HOLD; instr_count went 2->3
//         on the END instruction.
//         FIX: Gate the slot==3 fetch on `raw_remaining != 16'h1`. When this is
//         the last sample (rem will be 0 next cycle), do NOT fetch — exit cleanly
//         to S_FETCH which performs its own fetch for the next instruction.
//         Same pattern as the "Terminal fetch — suppress extra pop" idiom used
//         in SPLINE/MOD/KFRAME terminal fetches (e.g. lines 1075, 1110, 1152).
//         Path: FF(raw_remaining) -> LUT(!=16'h1) -> LUT(AND fetch_ok) ->
//         FF(fifo_rd_en CE). 2 LUT levels, registered destination, NOT on the
//         current_opcode_r->eval_delta_1 critical path. WNS-neutral expected.
//         LUT delta: +1-2 LUT (one 16-bit equality reduction).
//   v6.6: FL-RTL-1 — Fix HOLD pre-load bug that hung FSM for short single HOLDs.
//         PROBLEM: S_LOAD else branch (word0[31:16]==0, duration < 65536) set
//         hold_remaining_nz <= |word0[15:0]. For any non-zero short duration this
//         latched hold_remaining_nz=1 with hold_remaining=0. On eval_segment_done,
//         S_EXECUTE:1283 took the "hold_remaining_nz" branch and reloaded the
//         evaluator with eval_duration = hold_remaining[15:0] = 0 → forward_diff_eval
//         never signalled done → decoder stuck in S_EXECUTE forever. Blocked loop
//         replay (tb_phase16 T1/T2/T4) and any stream with a short HOLD before a
//         following op (tb_phase13 T3-T8, tb_phase14 T4-T6).
//         FIX: Replace `hold_remaining_nz <= |word0[15:0]` with `hold_remaining_nz
//         <= 1'b0` in the non-chained else branch. Bit-exact safe for chained HOLD
//         (which uses the |word0[31:16] if-branch at line 725-728 and independent
//         hold_chain_next logic in S_EXECUTE). LUT delta: 0 to -1 (removes a
//         16-bit OR-reduction). WNS neutral (non-critical path).
//   v6.5: Pre-registered opcode flag registers for timing closure (Phase 21 v11).
//         PROBLEM: v10 pre-registered CEs still had 3 synchronous opcode comparisons
//         in the sole driver block (HOLD, RAMP eval_delta_1, KFRAME S_EXECUTE).
//         Vivado ORs all conditions into ONE CE per 64-bit register → still 5 LUT
//         levels deep, WNS=-0.077 ns unchanged from v8/v9/v10.
//         FIX: Add 3 pre-registered 1-bit opcode flags set in S_DECODE:
//           opcode_is_hold_r, opcode_is_ramp_r, opcode_is_kframe_r.
//         ALL CE conditions now use only 1-bit FFs or simple registered signals.
//         CE OR tree collapses to ≤2 LUT levels → expected WNS +0.2..+0.4 ns.
//   v6.4: Pre-registered CEs for eval_delta_0/1 (Phase 21 v10 timing closure fix).
//         PROBLEM: eval_delta_0/1 are 64-bit; one CE LUT drives 64 FDRE CE pins →
//         0.990 ns routing delay. 5-LUT CE decode from current_opcode_r → 49 paths
//         failing at WNS=-0.077 ns. hi/lo split (v9) failed: Vivado merges identical
//         CE conditions back to ONE shared CE net (fanout=64), same routing delay.
//         FIX: Pre-register the CE conditions ONE cycle ahead (same pattern as
//         delta_4/5 from Phase 19 v6.1). FF output → 64 FDRE CEs: ~0.5 ns vs 0.990 ns
//         from LUT. CE depth reduces from 5 LUT levels to 0-1 levels after pre-reg.
//         Sole-driver always block replaces all eval_delta_0/1 assignments in FSM.
//   v6.3: Pre-register hold_hi_nz = |hold_remaining[31:16] to break the 5-LUT
//         critical path in S_EXECUTE (Phase 21 v6 build: WNS = -0.154 ns).
//         Path: hold_remaining_reg[20] → 5×LUT → state_reg[2]_rep__0 (3.920 ns route).
//         With hold_hi_nz (single-bit FF output), S_EXECUTE condition reduces from
//         5 LUT levels to ≤3 LUT levels, recovering ~0.4 ns of WNS budget.
//         hold_hi_nz is updated in every place hold_remaining is written.
//   v6.2: Replace (* dont_touch *) with (* max_fanout = 32 *) on current_opcode_r.
//         Phase 21 v4 build: WNS = -0.198 ns; critical path is current_opcode_r[1]
//         with fo=84 driving eval_delta_1_reg[17]/CE; first-hop routing = 0.996 ns.
//         max_fanout=32 forces synthesis to replicate the 4-bit register into ≈3 copies
//         (≤32 loads each), reducing first-hop routing from ~1.0 ns to ~0.35 ns (+640 ps
//         recovery vs 200 ps needed). dont_touch prevented this replication.
//   v6.1: Pre-registered CEs for eval_delta_4/5 (LUT-inflation timing fix).
//         Physopt replicated CE decode LUTs 64× per channel → +1018 LUT (73.66%,
//         95.5% slice, hard stop violation). Pre-registered CEs (registered from
//         preceding FSM state) prevent replication. Functional behavior unchanged.
//   v6.0: Added QUINTIC opcode (0x3) — 5th-degree polynomial via 7-word fetch.
//         eval_delta_0..3 widened from 48→64 bit (16.32→16.48 format).
//         New ports: eval_delta_4, eval_delta_5 (64-bit), eval_quintic_mode.
//         Backward compat: all cubic opcodes zero-extend to 64-bit as {d48, 16'h0}.
//   v5.0: Added CIC_MODE opcode (0xA) — per-channel CIC interpolation rate
//         control (Phase 18). ch_cic_rate shadow register, zero-duration.
//   v4.5: Added BRANCH opcode (0x9) — conditional waveform branching (Phase 17).
//         S_BRANCH_WAIT state (4'd15) added. branch_controller interface ports added.
//         branch_index selected from registered branch_controller outputs (timing-safe).
//   v4.4: Split S_DECODE into S_DECODE+S_LOAD to break BRAM→decode critical path.
//   v4.2: LOOP shadow buffer + replay extracted to loop_controller.v (redesign R2).
//   v4.1: SINE/CHIRP/MOD DDS logic extracted to sine_engine.v (redesign R1).
//   Extends Phase 08 (HOLD/RAMP/END) with:
//     0x2 SPLINE  -- cubic polynomial segment (4 FIFO words)
//     0x4 SINE    -- DDS sine via CORDIC, phase accumulator (Phase 13)
//     0x5 CHIRP   -- linear frequency sweep via CORDIC (Phase 15)
//     0x6 MOD     -- superposition: envelope (evaluator) x carrier (CORDIC) (Phase 14)
//     0x8 TRIGGER -- pause playback until next trigger_start pulse (Phase 10)
//     0x9 BRANCH  -- conditional waveform branch on SW register or TTL pins (Phase 17)
//     0xA CIC_MODE -- per-channel CIC interpolation rate control (Phase 18)
//     0xB SET_GAIN -- update per-channel gain/offset shadow registers (Phase 11)
//     0xC RAW_PLAY -- raw 16-bit sample stream from FIFO (Enhancement A)
//     0xD PRIMITIVE -- pre-stored waveform shape from BRAM (Enhancement B)
//     0x7 LOOP     -- repeat N instructions M times via shadow buffer (Phase 16)
//     0xE KEYFRAME -- coefficient interpolation across segments (Enhancement D)
//
//   FSM States (4-bit):
//     IDLE(0)         -- waiting for global_enable & trigger_start
//     FETCH(1)        -- assert fifo_rd_en; advance FIFO to word 0
//     DECODE(2)       -- latch word 0; parse opcode
//     FETCH_W1(3)     -- read word 1 (RAMP/SPLINE/KEYFRAME)
//     EXECUTE(4)      -- evaluator running; wait for segment_done
//     DONE(5)         -- END opcode; hold last output
//     FETCH_W2(6)     -- read word 2 (SPLINE/KEYFRAME)
//     FETCH_W3(7)     -- read word 3 (SPLINE/KEYFRAME)
//     FETCH_W4(8)     -- read word 4 (KEYFRAME: Δ0_step; MOD: Δ3 + load)
//     FETCH_W5(9)     -- read word 5 (KEYFRAME: Δ1_step)
//     FETCH_W6(10)    -- read word 6 (KEYFRAME: Δ2_step)
//     FETCH_W7(11)    -- read word 7 (KEYFRAME: Δ3_step)
//     RAW_PLAY(12)    -- unpack and output 4 samples/FIFO word to DAC
//     PRIM_PLAY(13)   -- wait for primitive player to finish
//     LOAD(14)        -- pipeline stage: execute decode from registered word0
//     BRANCH_WAIT(15) -- wait for FIFO data after branch miss (Core 1 DMA)
//
//   KEYFRAME format (Enhancement D):
//     Word 0: [63:60]=0xE, [59:48]=seg_count, [47:0]=Δ0_start
//     Word 1: [63:48]=duration_per_seg, [47:0]=Δ1_start
//     Word 2: [47:0]=Δ2_start
//     Word 3: [47:0]=Δ3_start
//     Word 4: [47:0]=Δ0_step  (pre-computed by ARM: (end-start)/seg_count)
//     Word 5: [47:0]=Δ1_step
//     Word 6: [47:0]=Δ2_step
//     Word 7: [47:0]=Δ3_step
//
//   RAW_PLAY format (Enhancement A):
//     Word 0: [63:60]=0xC, [47:32]=sample0, [31:16]=sample1, [15:0]=sample_count
//     Words 1..N: 4 packed 16-bit samples per 64-bit FIFO word
//     (sample_count includes the 2 samples in word 0)
//
//   PRIMITIVE format (Enhancement B):
//     Word 0: [63:60]=0xD, [59:56]=prim_id[2:0], [55:40]=amplitude,
//             [39:32]=reserved, [31:16]=dc_offset, [15:0]=duration
//
// Dependencies: waveform_primitives.v (Enhancement B BRAM player)
// License:  Proprietary -- All rights reserved
//============================================================================
`timescale 1ns / 1ps

module instruction_decoder (
    input  wire        clk,            // 200 MHz evaluator clock
    input  wire        rst,            // Synchronous active-high reset

    // -------------------------------------------------------------------------
    // Global control
    // -------------------------------------------------------------------------
    input  wire        global_enable,
    input  wire        trigger_start,

    // -------------------------------------------------------------------------
    // FIFO read interface (FWFT)
    // -------------------------------------------------------------------------
    output reg         fifo_rd_en,
    input  wire [63:0] fifo_rd_data,
    input  wire        fifo_empty,

    // -------------------------------------------------------------------------
    // Evaluator load interface (polynomial segments)
    // Phase 19: eval_delta_0..3 widened 48→64 bit (16.32→16.48).
    //   Cubic callers use: {delta48, 16'h0} — integer part stays in [63:48].
    //   Quintic: full 64-bit deltas from FIFO words 2-6.
    // -------------------------------------------------------------------------
    output reg         eval_load,
    output wire signed [63:0] eval_delta_0,   // D0: 16.48 — fanout-split into _hi/_lo (Phase 21 v9 CE fix)
    output wire signed [63:0] eval_delta_1,   // D1: 16.48 — fanout-split into _hi/_lo (Phase 21 v9 CE fix)
    output reg  signed [63:0] eval_delta_2,   // D2: 16.48
    output reg  signed [63:0] eval_delta_3,   // D3: 16.48
    output reg  signed [63:0] eval_delta_4,   // D4: 16.48 (quintic only; 0 for cubic)
    output reg  signed [63:0] eval_delta_5,   // D5: 16.48 (quintic only; 0 for cubic)
    output reg         eval_quintic_mode,     // 0=cubic compat, 1=quintic
    output reg  [15:0] eval_duration,
    output reg         eval_enable,
    input  wire        eval_segment_done,
    input  wire        eval_active,
    // eval_sample_in: removed, now goes directly to sine_engine for MOD mode

    // -------------------------------------------------------------------------
    // RAW_PLAY output (Enhancement A): bypass evaluator, direct to DAC mux
    // -------------------------------------------------------------------------
    output reg  [15:0] raw_sample_out,
    output reg         raw_sample_valid,

    // -------------------------------------------------------------------------
    // sine_engine interface (Phase 13/14/15 — SINE/CHIRP/MOD)
    // -------------------------------------------------------------------------
    output reg         sine_start,
    output reg         chirp_start,
    output reg         mod_start,
    output reg  [31:0] sine_cfg_phase_inc,
    output reg  [15:0] sine_cfg_amplitude,
    output reg  [15:0] sine_cfg_phase_offset,
    output reg  [15:0] sine_cfg_dc_offset,
    output reg  [15:0] sine_cfg_duration,
    output reg  signed [47:0] sine_cfg_chirp_step,
    input  wire        sine_busy,
    input  wire        sine_done,

    // -------------------------------------------------------------------------
    // loop_controller interface (Phase 16 — LOOP replay)
    // -------------------------------------------------------------------------
    input  wire [63:0] lc_idata,       // Instruction word (FIFO or buffer)
    input  wire        lc_fetch_ok,    // 1 = data available (bypass fifo_empty)
    input  wire        lc_replaying,   // 1 = replaying from shadow buffer
    output reg         lc_loop_start,  // Pulse: begin loop replay
    output reg  [15:0] lc_loop_count,  // Iteration count for loop_start (registered)
    output reg  [15:0] lc_loop_body_len, // Body length for loop_start (registered)
    output wire        lc_in_decode,   // Decoder is in S_DECODE (for recording)
    output wire        lc_in_fetch_wx, // Decoder is in S_FETCH_W* (for recording)
    output wire [3:0]  lc_decode_opcode, // idata[63:60] for OP_LOOP filter
    output wire        lc_preload_valid, // Pre-load iter_left (Rule T2 v3.1)
    output wire [15:0] lc_preload_iter,  // Precomputed: idata[47:32] - 1
    output wire        lc_preload_gt1,   // Precomputed: idata[47:32] > 2
    input  wire        lc_fifo_suppress, // 1 = suppress fifo_rd_en

    // -------------------------------------------------------------------------
    // PRIMITIVE output (Enhancement B): from waveform_primitives module
    // -------------------------------------------------------------------------
    output reg         prim_load,
    output reg  [2:0]  prim_id,
    output reg  [15:0] prim_amplitude,
    output reg  [15:0] prim_dc_offset,
    output reg  [15:0] prim_duration,
    input  wire [15:0] prim_sample_out,
    input  wire        prim_sample_valid,
    input  wire        prim_done,

    // -------------------------------------------------------------------------
    // Status outputs
    // -------------------------------------------------------------------------
    output reg         decoder_idle,
    output reg         decoder_running,

    // -------------------------------------------------------------------------
    // Phase 11: Per-channel gain/offset shadow registers (SET_GAIN opcode 0xB)
    // Updated by OP_GAIN instruction; initialised to unity gain / zero offset.
    // -------------------------------------------------------------------------
    output reg  [31:0] ch_gain,          // 16.16 unsigned fixed-point gain
    output reg  [15:0] ch_offset,        // Signed 16-bit DC offset

    // -------------------------------------------------------------------------
    // Phase 18: Per-channel CIC mode shadow register (CIC_MODE opcode 0xA)
    // Updated by OP_CIC instruction; default = 16'd1 (bypass) on reset.
    // Sourced from registered word0 (dont_touch) — timing-safe FF→FF path.
    // -------------------------------------------------------------------------
    output reg  [15:0] ch_cic_rate,      // 1=bypass, 2=CIC 2× interpolation

    // -------------------------------------------------------------------------
    // Debug outputs
    // -------------------------------------------------------------------------
    output reg  [31:0] instruction_count,
    output wire [3:0]  current_opcode,
    output wire [3:0]  current_state,   // 4-bit state (expanded from Phase 08)

    // -------------------------------------------------------------------------
    // Phase 17: Branch controller interface
    // branch_idx_sw/ttl come from branch_controller (registered outputs — safe).
    // branch_request/hist_wr_en are single-cycle output pulses.
    // -------------------------------------------------------------------------
    input  wire [2:0]  branch_idx_sw,      // Registered SW branch index (CDC'd)
    input  wire [2:0]  branch_idx_ttl,     // Registered TTL branch index (sync'd)
    output reg         branch_request,     // Pulse: notify Core 1 of branch event
    output reg  [2:0]  branch_request_idx, // Selected (clamped) branch index
    output reg         branch_hit_out,     // 1=FIFO had data (pre-staged), 0=DMA needed
    output reg         hist_wr_en,         // Pulse: write branch_controller history entry
    output reg         hist_source,        // 0=SW, 1=TTL
    output reg  [2:0]  hist_index,         // Branch index written to history
    output reg         hist_hit,           // 1=pre-staged hit, 0=DMA needed
    output reg  [15:0] hist_timestamp      // Lower 16 bits of cycle_counter at branch time
);

    // =========================================================================
    // FSM state encoding (4-bit)
    // v4.4: Added S_LOAD to split BRAM→decode critical path.
    //   S_DECODE now only registers idata into word0 (pipeline boundary).
    //   S_LOAD uses registered word0 for all decode logic.
    //   This breaks the 6.95 ns path: BRAM Tco → MUX → case decode → eval CE.
    // =========================================================================
    localparam [3:0]
        S_IDLE        = 4'd0,
        S_FETCH       = 4'd1,
        S_DECODE      = 4'd2,
        S_FETCH_W1    = 4'd3,
        S_EXECUTE     = 4'd4,
        S_DONE        = 4'd5,
        S_FETCH_W2    = 4'd6,
        S_FETCH_W3    = 4'd7,
        S_FETCH_W4    = 4'd8,
        S_FETCH_W5    = 4'd9,
        S_FETCH_W6    = 4'd10,
        S_FETCH_W7    = 4'd11,
        S_RAW_PLAY    = 4'd12,
        S_PRIM_PLAY   = 4'd13,
        S_LOAD        = 4'd14,
        S_BRANCH_WAIT = 4'd15;  // Phase 17: wait for DMA after branch miss

    // max_fanout=16: force synthesis to replicate state register near its loads.
    // Without this, one 4-bit register drives ~200 clock-enables through high-
    // fanout routing, adding ~1-2 ns at 87% LUT utilization (Rule T8).
    (* max_fanout = "16" *) reg [3:0] state;
    assign current_state = state;

    // =========================================================================
    // Opcode definitions
    // =========================================================================
    localparam [3:0]
        OP_HOLD    = 4'h0,
        OP_RAMP    = 4'h1,
        OP_SPLINE  = 4'h2,
        OP_QUINTIC = 4'h3,
        OP_SINE    = 4'h4,
        OP_CHIRP   = 4'h5,
        OP_MOD     = 4'h6,
        OP_LOOP    = 4'h7,
        OP_TRIGGER = 4'h8,
        OP_BRANCH  = 4'h9,
        OP_CIC     = 4'hA,
        OP_GAIN    = 4'hB,
        OP_RAW     = 4'hC,
        OP_PRIM    = 4'hD,
        OP_KFRAME  = 4'hE,
        OP_END     = 4'hF;

    // =========================================================================
    // Latched FIFO word registers (for multi-word instructions)
    // v4.4: word0 has dont_touch to prevent Vivado retiming it forward,
    // which would recreate the BRAM→decode combinational path.
    // word0 is the pipeline boundary between idata (BRAM/FIFO) and decode logic.
    // v4.5: current_opcode ALSO needs dont_touch — without it, Vivado substitutes
    // idata[63:60] directly into eval_load CE logic, creating a combinational
    // path from BRAM→idata→CE that bypasses the pipeline split entirely.
    // (Observed in v4.4 build: WNS=-2.060 despite S_DECODE split.)
    // NOTE: dont_touch on 'output reg' ports is IGNORED by Vivado synthesis.
    // Must use internal register + output wire to make it work.
    // =========================================================================
    (* dont_touch = "true" *) reg [63:0] word0;
    (* max_fanout = 32 *) reg [3:0]  current_opcode_r;
    assign current_opcode = current_opcode_r;
    reg [63:0] word1;

    // Phase 21 v11: Per-opcode 1-bit flag registers set in S_DECODE.
    // Replace multi-LUT opcode comparisons with 1-bit FF inputs in CE OR trees.
    // Each flag is valid from S_LOAD onwards (registered one cycle from S_DECODE).
    // opcode_is_hold_r stays 1 through S_EXECUTE for HOLD — cannot be used
    // directly as CE (use d01_hold_ce_r instead, which fires exactly in S_LOAD).
    // opcode_is_kframe_r stays valid through S_EXECUTE segments — safe to use
    // in S_EXECUTE eval_segment_done condition.
    reg opcode_is_hold_r;    // 1 iff current instruction is OP_HOLD (0x0)
    reg opcode_is_ramp_r;    // 1 iff current instruction is OP_RAMP (0x1)
    reg opcode_is_kframe_r;  // 1 iff current instruction is OP_KFRAME (0xE)

    // =========================================================================
    // HOLD duration chaining (Phase 08 feature, unchanged)
    // =========================================================================
    reg [31:0] hold_remaining;
    reg        hold_remaining_nz;  // pre-registered flag: hold_remaining != 0
    // TIMING-CRITICAL: dont_touch prevents physopt from re-routing around this
    // pre-registered flag. Without it, physopt creates state[3]_i_19__2_rewire
    // (5-LUT combinational path from hold_remaining_reg[20] → state_reg[2]).
    // See TIMING_CLOSURE_LEARNINGS.md Rule 1. Guardian review: 2026-04-09.
    (* dont_touch = "true" *) reg hold_hi_nz;  // pre-registered: |hold_remaining[31:16]

    // =========================================================================
    // KEYFRAME state (Enhancement D)
    // kf_seg_remaining: loop counter (segment_count down to 0)
    // kf_stepN: per-segment increment for each delta
    // =========================================================================
    reg [11:0] kf_seg_remaining;  // segment_count field = 12 bits
    reg        kf_seg_nz;        // pre-registered: kf_seg_remaining != 0
    reg [47:0] kf_step0, kf_step1, kf_step2, kf_step3;
    reg [15:0] kf_duration;

    // =========================================================================
    // RAW_PLAY state (Enhancement A)
    // raw_word: current FIFO word being unpacked
    // raw_slot: which 16-bit slot (0-3) we're outputting
    // raw_remaining: samples still to output
    // =========================================================================
    reg [63:0] raw_word;
    reg [1:0]  raw_slot;
    reg [15:0] raw_remaining;

    // SINE/CHIRP/MOD state: extracted to sine_engine.v (v4.1 redesign)
    // LOOP state: extracted to loop_controller.v (v4.2 redesign)

    // =========================================================================
    // loop_controller interface wiring
    // idata comes from loop_controller: FIFO passthrough or BRAM replay.
    // fetch_ok gates fifo_empty during replay (buffer always has data).
    // =========================================================================
    wire [63:0] idata    = lc_idata;
    wire        fetch_ok = lc_fetch_ok;

    // State feedback to loop_controller (for recording and pointer advance)
    assign lc_in_decode    = (state == S_DECODE);
    assign lc_in_fetch_wx  = (state == S_FETCH_W1 || state == S_FETCH_W2 ||
                              state == S_FETCH_W3 || state == S_FETCH_W4 ||
                              state == S_FETCH_W5 || state == S_FETCH_W6 ||
                              state == S_FETCH_W7);
    assign lc_decode_opcode = idata[63:60];

    // Pre-load for Rule T2 v3.1 timing fix.
    // v4.3: iter/gt1 computation MOVED INSIDE loop_controller using registered
    // fifo_rd_data. Eliminates 16-bit subtractor + comparator CARRY4 chains
    // from the idata combinational path (was BRAM→MUX→CARRY4→controller).
    // Ports kept for interface compatibility but driven to constant 0.
    assign lc_preload_valid = (state == S_DECODE) && !lc_replaying;
    assign lc_preload_iter  = 16'h0;  // unused — computed internally in loop_controller
    assign lc_preload_gt1   = 1'b0;   // unused — computed internally in loop_controller

    // OP_LOOP data: registered in OP_LOOP handler (same cycle as lc_loop_start).
    // Cannot be combinational from idata — by the time loop_start arrives at the
    // loop_controller (1 cycle later), idata has advanced to the next FIFO word.

    // Pre-computed subtraction for S_EXECUTE hold chaining (Rule T2 v3.0).
    // v4.5b: REGISTERED to break 32-bit CARRY4 chain that was the critical path
    // (11 logic levels, WNS=-2.161). The 1-cycle lag is safe because hold_remaining
    // is set in S_DECODE/S_LOAD and read in S_EXECUTE (at least 1 cycle later).
    reg [31:0] hold_chain_next;

    // =========================================================================
    // Phase 17: BRANCH opcode working registers
    // =========================================================================
    reg [2:0]  branch_index;       // Clamped branch index latched at decode time
    reg [2:0]  branch_num_max;     // Max valid index = num_branches-1 = word0[59:57]
    reg [2:0]  branch_default_idx; // Default branch on out-of-range or timeout
    reg [7:0]  branch_timeout;     // Timeout field from instruction (0=infinite)
    reg        timeout_en;         // Pre-registered: branch_timeout != 0
    reg [25:0] timeout_remaining;  // Countdown (26-bit: up to ~335 ms at 200 MHz)
    reg [15:0] cycle_counter;      // Free-running 16-bit cycle counter for timestamps

    // =========================================================================
    // Phase 17: Branch decode combinational pre-computation wires.
    // Sources: word0 (dont_touch FF), branch_idx_sw/ttl (registered FFs from
    //          branch_controller). All registered inputs — no BRAM path.
    // TIMING: Max path depth = 4 LUT levels ≈ 2.4 ns at 65% LUT.
    //         Budget: 4.7 ns. SAFE. See TIMING_RISK_PER_PHASE.md Phase 17.
    // =========================================================================
    wire [2:0] br_raw_index    = word0[56] ? branch_idx_ttl : branch_idx_sw;
    wire       br_out_of_range = (br_raw_index > word0[59:57]);   // 3-bit >: 2 LUTs, NO CARRY4
    wire [2:0] br_clamped_idx  = br_out_of_range ? word0[34:32] : br_raw_index;

    // =========================================================================
    // Phase 19: Pre-registered CEs for eval_delta_4/5 (LUT-inflation fix).
    // PROBLEM: Coding delta_4/5 as combinational CEs causes physopt to replicate
    // the CE decode LUT up to 64× per channel (one copy per CE bit), inflating
    // placed LUT from 67.88% → 73.66% (hard stop violation) and slice to 95.5%
    // (routing congestion that stretches critical path routing from ~2 ns to 3.7 ns).
    // FIX: Register the CE signal one cycle ahead. Physopt NEVER replicates FDRE
    // outputs — only combinational LUTs. The fanout-64 from a registered signal
    // is handled by the router directly with ~0.5 ns delay. SAFE at 5 ns budget.
    // TIMING: FF(delta_4_ce_r)→CE(eval_delta_4_reg) path ≈ 0.5 ns. SAFE.
    // See TIMING_CLOSURE_LEARNINGS.md Rule T_PREREG_CE (Phase 19).
    // =========================================================================
    reg delta_4_ce_r;  // CE for eval_delta_4: registered from S_FETCH_W4+fetch_ok+OP_QUINTIC
    reg delta_5_ce_r;  // CE for eval_delta_5: registered from S_FETCH_W5+fetch_ok+OP_QUINTIC

    // =========================================================================
    // Registered CARRY4 pipeline — runs every cycle, no reset needed (Rule T6)
    // =========================================================================
    always @(posedge clk) begin
        hold_chain_next <= hold_remaining - 32'd65535;
    end

    // =========================================================================
    // Phase 19: Pre-registered CE computation (LUT-inflation fix).
    // Registers the CE signal one cycle ahead, preventing physopt from replicating
    // the CE decode LUT (which caused +1018 LUT inflation at 95.5% slice util).
    // delta_4_ce_r fires in S_FETCH_W5 cycle (when idata=Word5=d4). Correct because
    // FIFO advanced from S_FETCH_W4 → S_FETCH_W5 presents Word5 on idata. ✓
    // delta_5_ce_r fires in S_FETCH_W6 cycle (when idata=Word6=d5). Same reasoning. ✓
    // No reset needed per Rule T6: eval_delta_4/5 stale values ignored by evaluator
    // when quintic_mode=0 (Rule T6: data-path regs gated by control).
    // =========================================================================
    always @(posedge clk) begin
        delta_4_ce_r <= (state == S_FETCH_W4) & (current_opcode == OP_QUINTIC) & fetch_ok;
        delta_5_ce_r <= (state == S_FETCH_W5) & (current_opcode == OP_QUINTIC) & fetch_ok;
    end

    // eval_delta_4/5 capture via pre-registered CEs.
    // Multiple-driver prevention: these are the SOLE drivers of eval_delta_4/5.
    // The corresponding `<= idata` lines in the main FSM have been REMOVED.
    always @(posedge clk) begin
        if (delta_4_ce_r) eval_delta_4 <= idata;  // Fires in S_FETCH_W5; idata=Word5(d4). ✓
        if (delta_5_ce_r) eval_delta_5 <= idata;  // Fires in S_FETCH_W6; idata=Word6(d5). ✓
    end

    // =========================================================================
    // Phase 21 v10: eval_delta_0/1 with pre-registered CEs (timing closure fix).
    // PROBLEM: eval_delta_0/1 are 64-bit; CE LUT6 drives 64 FDRE CE pins →
    // 0.990 ns first-hop routing. 5 LUT levels of CE decode from current_opcode_r
    // → 49 failing paths at WNS=-0.077 ns. v9 hi/lo split failed: Vivado merges
    // identical CE conditions back to ONE shared CE net (fanout=64), same delay.
    // FIX: Pre-register CE conditions ONE cycle ahead (Rule T_PREREG_CE, Phase 19).
    // FF output → 64 FDRE CEs: ~0.5 ns. CE depth: 5 LUT → 0-1 LUT → saves ≥0.5 ns.
    // SOLE DRIVER: separate always block is the ONLY driver of eval_delta_0/1_hi/lo.
    // All eval_delta_0/1 assignments REMOVED from main FSM case blocks.
    // =========================================================================
    reg signed [31:0] eval_delta_0_hi;  // D0[63:32]
    reg signed [31:0] eval_delta_0_lo;  // D0[31:0]
    reg signed [31:0] eval_delta_1_hi;  // D1[63:32]
    reg signed [31:0] eval_delta_1_lo;  // D1[31:0]
    assign eval_delta_0 = {eval_delta_0_hi, eval_delta_0_lo};
    assign eval_delta_1 = {eval_delta_1_hi, eval_delta_1_lo};

    // Phase 21 v11: Pre-registered CEs for eval_delta_0/1 (9 signals, 1-bit FFs).
    // Each is SET in the state PRECEDING the capture state (fires on entry to
    // capture state, CE path depth = 0-1 LUT levels from FF output).
    // v11 vs v10: HOLD and RAMP eval_delta_1 now also pre-registered (using
    // opcode flags from S_DECODE), eliminating ALL multi-LUT opcode comparisons
    // from the eval_delta_0/1 CE OR trees.
    //
    // Naming: d<reg>_<opcode>_fw<n>_ce_r = CE for delta<reg>, fires in S_FETCH_W<n>.
    reg d01_hold_ce_r;      // d0+d1 zero-clear; fires in S_LOAD for OP_HOLD
    reg d0_ramp_fw1_ce_r;   // d0 = word0;       fires in S_FETCH_W1 for OP_RAMP
    reg d1_ramp_fw1_ce_r;   // d1 = idata=Word1; fires in S_FETCH_W1 for OP_RAMP
    reg d0_q_fw1_ce_r;      // d0 = word0+idata; fires in S_FETCH_W1 for OP_QUINTIC
    reg d01_kf_fw1_ce_r;    // d0/d1 = word0/idata; fires in S_FETCH_W1 for OP_KFRAME
    reg d01_sp_fw3_ce_r;    // d0/d1 = word0/word1; fires in S_FETCH_W3 for OP_SPLINE
    reg d0_mod_fw4_ce_r;    // d0 = word1;       fires in S_FETCH_W4 for OP_MOD
    reg d1_fw2_q_ce_r;      // d1 = idata;       fires in S_FETCH_W2 for OP_QUINTIC
    reg d1_fw2_mod_ce_r;    // d1 = idata;       fires in S_FETCH_W2 for OP_MOD

    // CE registration: each CE is set in the PRECEDING state.
    // d01_hold_ce_r: pre-registered from S_DECODE (1-pulse in S_LOAD only, then 0).
    //   Uses idata[63:60] (not current_opcode_r) to avoid any combinational chain.
    // d0/d1_ramp_fw1_ce_r: pre-registered from S_LOAD using opcode_is_ramp_r (1-bit FF).
    //   Fires in S_FETCH_W1. d1 uses idata=Word1 (FWFT FIFO: valid when fetch_ok=1).
    //   ASSUMPTION: fetch_ok=1 on first S_FETCH_W1 cycle in normal operation.
    //   FIFO underrun = firmware error; acceptable risk (evaluator gets garbage anyway).
    // d0_q/d01_kf: opcode comparison in S_LOAD is behind a FF boundary (pre-reg CE path
    //   itself runs S_LOAD→FF→CE, not S_LOAD→LUT→CE). CE LUT depth from d0_q/d01_kf = 0.
    // SPLINE/MOD: registered from fetch_ok transition (gate removes spurious early fire).
    // QUINTIC/MOD d1: registered from S_FETCH_W1+fetch_ok (→ fires in S_FETCH_W2). ✓
    // KFRAME S_EXECUTE: uses opcode_is_kframe_r (1-bit FF) instead of 4-bit comparison. ✓
    always @(posedge clk) begin
        d01_hold_ce_r    <= (state == S_DECODE) & (idata[63:60] == OP_HOLD);    // 1-cycle pulse in S_LOAD
        d0_ramp_fw1_ce_r <= (state == S_LOAD)     & opcode_is_ramp_r;           // fires in S_FETCH_W1
        d1_ramp_fw1_ce_r <= (state == S_LOAD)     & opcode_is_ramp_r;           // fires in S_FETCH_W1
        d0_q_fw1_ce_r    <= (state == S_LOAD)     & (current_opcode_r == OP_QUINTIC);
        d01_kf_fw1_ce_r  <= (state == S_LOAD)     & opcode_is_kframe_r;         // fires in S_FETCH_W1
        d01_sp_fw3_ce_r  <= (state == S_FETCH_W2) & fetch_ok & (current_opcode_r == OP_SPLINE);
        d0_mod_fw4_ce_r  <= (state == S_FETCH_W3) & fetch_ok & (current_opcode_r == OP_MOD);
        d1_fw2_q_ce_r    <= (state == S_FETCH_W1) & fetch_ok & (current_opcode_r == OP_QUINTIC);
        d1_fw2_mod_ce_r  <= (state == S_FETCH_W1) & fetch_ok & (current_opcode_r == OP_MOD);
    end

    // Pre-computed 64-bit next values for KEYFRAME eval_delta_0/1 additions.
    // Both operands are registered (eval_delta_X_hi/lo + kf_stepN) — no BRAM path.
    // TIMING: 64-bit CARRY4 add ≈ 3.2 ns + routing; fits 4.7 ns budget.
    wire [63:0] d0_kf_next = eval_delta_0 + {kf_step0, 16'h0};
    wire [63:0] d1_kf_next = eval_delta_1 + {kf_step1, 16'h0};

    // =========================================================================
    // SOLE DRIVER for eval_delta_0/1 hi/lo (Phase 21 v11).
    // This always block is the ONLY place eval_delta_0_hi/lo and eval_delta_1_hi/lo
    // are written. All equivalent assignments removed from the main FSM case blocks.
    // Priority: multiple simultaneous conditions cannot occur (FSM is single-threaded).
    //
    // v11 CE path improvement: ALL conditions are now either 1-bit pre-registered FFs
    // or 4-input AND of registered signals. No multi-LUT opcode comparison on the CE path.
    // Expected CE OR tree depth: 2 LUT levels (vs 5 in v8/v9).
    // Expected WNS improvement: +0.3-0.5 ns → closes timing at ~+0.2 to +0.4 ns.
    //
    // CE firing summary (all pre-registered except KFRAME S_EXECUTE which uses flags):
    //   OP_HOLD    (S_LOAD):     d01_hold_ce_r   — 1-cycle pulse registered from S_DECODE
    //   OP_RAMP    (S_FETCH_W1): d0_ramp/d1_ramp_fw1_ce_r — from S_LOAD+opcode_is_ramp_r
    //   OP_QUINTIC (S_FETCH_W1): d0_q_fw1_ce_r   — d0 from S_LOAD+OP_QUINTIC
    //   OP_QUINTIC (S_FETCH_W2): d1_fw2_q_ce_r   — d1 from S_FETCH_W1+fetch_ok
    //   OP_KFRAME  (S_FETCH_W1): d01_kf_fw1_ce_r — from S_LOAD+opcode_is_kframe_r
    //   OP_MOD     (S_FETCH_W2): d1_fw2_mod_ce_r — d1 from S_FETCH_W1+fetch_ok
    //   OP_MOD     (S_FETCH_W4): d0_mod_fw4_ce_r — d0 from S_FETCH_W3+fetch_ok
    //   OP_SPLINE  (S_FETCH_W3): d01_sp_fw3_ce_r — from S_FETCH_W2+fetch_ok
    //   OP_KFRAME  (S_EXECUTE):  synchronous — uses opcode_is_kframe_r (1-bit FF),
    //                            NOT current_opcode_r comparison (4-bit). CE term = 1 LUT4.
    // =========================================================================
    always @(posedge clk) begin
        // ----- eval_delta_0 -----
        // HOLD (fires in S_LOAD via d01_hold_ce_r): 16-bit value → 16.48 zero-extend
        if (d01_hold_ce_r)
            { eval_delta_0_hi, eval_delta_0_lo } <= { {word0[47:32], 16'h0}, 32'h0 };
        // RAMP (fires in S_FETCH_W1): d0 from word0 only — no idata needed, always valid
        if (d0_ramp_fw1_ce_r)
            { eval_delta_0_hi, eval_delta_0_lo } <= { word0[47:16], {word0[15:0], 16'h0} };
        // QUINTIC (fires in S_FETCH_W1): d0 = {word0[47:0], idata[47:32]} (idata=Word1)
        if (d0_q_fw1_ce_r)
            { eval_delta_0_hi, eval_delta_0_lo } <= { word0[47:16], {word0[15:0], idata[47:32]} };
        // KFRAME (fires in S_FETCH_W1): d0 from word0 (16.32 → 16.48)
        if (d01_kf_fw1_ce_r)
            { eval_delta_0_hi, eval_delta_0_lo } <= { word0[47:16], {word0[15:0], 16'h0} };
        // SPLINE (fires in S_FETCH_W3): d0 from word0 (16.32 → 16.48)
        if (d01_sp_fw3_ce_r)
            { eval_delta_0_hi, eval_delta_0_lo } <= { word0[47:16], {word0[15:0], 16'h0} };
        // MOD (fires in S_FETCH_W4): d0 from word1 (16.32 → 16.48)
        if (d0_mod_fw4_ce_r)
            { eval_delta_0_hi, eval_delta_0_lo } <= { word1[47:16], {word1[15:0], 16'h0} };
        // KEYFRAME S_EXECUTE: accumulate d0 += kf_step0 at each segment boundary.
        // Uses opcode_is_kframe_r (1-bit FF) not current_opcode_r comparison. CE = 1 LUT4.
        if (state == S_EXECUTE && eval_segment_done && opcode_is_kframe_r && kf_seg_nz)
            { eval_delta_0_hi, eval_delta_0_lo } <= { d0_kf_next[63:32], d0_kf_next[31:0] };

        // ----- eval_delta_1 -----
        // HOLD (fires in S_LOAD via d01_hold_ce_r): zero
        if (d01_hold_ce_r)
            { eval_delta_1_hi, eval_delta_1_lo } <= { 32'h0, 32'h0 };
        // RAMP (fires in S_FETCH_W1): d1 from idata=Word1. d1_ramp_fw1_ce_r pre-registered
        // from S_LOAD+opcode_is_ramp_r; fires on first S_FETCH_W1 cycle.
        // ASSUMPTION: fetch_ok=1 in S_FETCH_W1 cycle 1 (FWFT FIFO, normal operation).
        if (d1_ramp_fw1_ce_r)
            { eval_delta_1_hi, eval_delta_1_lo } <= { idata[47:16], {idata[15:0], 16'h0} };
        // KFRAME (fires in S_FETCH_W1): d1 from idata=Word1 (FIFO popped in S_LOAD)
        if (d01_kf_fw1_ce_r)
            { eval_delta_1_hi, eval_delta_1_lo } <= { idata[47:16], {idata[15:0], 16'h0} };
        // QUINTIC (fires in S_FETCH_W2): d1 = idata=Word2 (full 64-bit 16.48)
        if (d1_fw2_q_ce_r)
            { eval_delta_1_hi, eval_delta_1_lo } <= { idata[63:32], idata[31:0] };
        // MOD (fires in S_FETCH_W2): d1 = idata=Word2 (16.32 → 16.48)
        if (d1_fw2_mod_ce_r)
            { eval_delta_1_hi, eval_delta_1_lo } <= { idata[47:16], {idata[15:0], 16'h0} };
        // SPLINE (fires in S_FETCH_W3): d1 from word1 (16.32 → 16.48)
        if (d01_sp_fw3_ce_r)
            { eval_delta_1_hi, eval_delta_1_lo } <= { word1[47:16], {word1[15:0], 16'h0} };
        // KEYFRAME S_EXECUTE: accumulate d1 += kf_step1 at each segment boundary.
        // Uses opcode_is_kframe_r (1-bit FF) not current_opcode_r comparison. CE = 1 LUT4.
        if (state == S_EXECUTE && eval_segment_done && opcode_is_kframe_r && kf_seg_nz)
            { eval_delta_1_hi, eval_delta_1_lo } <= { d1_kf_next[63:32], d1_kf_next[31:0] };
    end

    // =========================================================================
    // Phase 17: Free-running 16-bit cycle counter for branch history timestamps.
    // 16-bit increment: 4 CARRY4 cells = ~1.0 ns + routing ≈ 1.4 ns. SAFE.
    // =========================================================================
    always @(posedge clk) begin
        if (rst)
            cycle_counter <= 16'h0;
        else
            cycle_counter <= cycle_counter + 16'h1;
    end

    // =========================================================================
    // Main FSM
    // =========================================================================
    integer i;

    always @(posedge clk) begin
        if (rst) begin
            state             <= S_IDLE;
            fifo_rd_en        <= 1'b0;
            eval_load         <= 1'b0;
            eval_enable       <= 1'b0;
            // Data-path registers that are never observed while invalid are NOT
            // reset here (Rule T6): eval_delta_0-3, kf_step0-3, word0/1,
            // chirp_inc_step, raw_word — all gated by valid control signals.
            // This eliminates ~400 FFs from the reset net, reducing the fanout
            // of rst and cutting control-set count significantly.
            instruction_count <= 32'h0;
            current_opcode_r  <= 4'h0;
            decoder_idle      <= 1'b1;
            decoder_running   <= 1'b0;
            hold_remaining    <= 32'h0;
            hold_remaining_nz <= 1'b0;
            hold_hi_nz        <= 1'b0;
            raw_sample_valid  <= 1'b0;
            prim_load         <= 1'b0;
            sine_start        <= 1'b0;
            chirp_start       <= 1'b0;
            mod_start         <= 1'b0;
            kf_seg_nz         <= 1'b0;
            lc_loop_start     <= 1'b0;
            // Phase 17 reset
            branch_request    <= 1'b0;
            hist_wr_en        <= 1'b0;
            timeout_en        <= 1'b0;
            // Phase 18 reset: default bypass (rate=1) so pre-Phase-18
            // waveforms behave unchanged.
            ch_cic_rate       <= 16'd1;
        end else begin
            // Default: clear single-cycle pulses
            fifo_rd_en       <= 1'b0;
            eval_load        <= 1'b0;
            prim_load        <= 1'b0;
            raw_sample_valid <= 1'b0;
            sine_start       <= 1'b0;
            chirp_start      <= 1'b0;
            mod_start        <= 1'b0;
            lc_loop_start    <= 1'b0;
            // Phase 17 single-cycle pulses
            branch_request   <= 1'b0;
            hist_wr_en       <= 1'b0;

            case (state)

            // =================================================================
            // IDLE
            // =================================================================
            S_IDLE: begin
                decoder_idle    <= 1'b1;
                decoder_running <= 1'b0;
                eval_enable     <= 1'b0;

                if (global_enable && trigger_start) begin
                    state           <= S_FETCH;
                    decoder_idle    <= 1'b0;
                    decoder_running <= 1'b1;
                end
            end

            // =================================================================
            // FETCH: assert rd_en to advance FIFO; go to DECODE
            // =================================================================
            S_FETCH: begin
                // Loop iteration boundary is now handled by loop_controller.
                // Decoder simply waits for fetch_ok (FIFO data or replay buffer).
                // Guard: when lc_loop_start is still asserted (same cycle it was
                // pulsed), the loop_controller hasn't entered replay yet.  Wait
                // 1 cycle for is_replaying to go high; lc_loop_start is cleared
                // by the default at the top of the always block.
                if (lc_loop_start) begin
                    // Just issued loop_start — wait for controller to engage.
                end else if (fetch_ok) begin
                    if (!lc_replaying)
                        fifo_rd_en <= 1'b1;
                    state <= S_DECODE;
                end
            end

            // =================================================================
            // DECODE: register idata into word0 (pipeline boundary).
            // v4.4: NO decode logic here — only register capture.
            // This breaks the BRAM→MUX→decode critical path (was 6.95 ns).
            // Path A: BRAM Tco (2.454) + MUX (0.1) + routing → word0 ≈ 4 ns
            // Path B: word0 Tco (0.1) + decode logic → eval CE ≈ 2 ns
            // =================================================================
            S_DECODE: begin
                word0            <= idata;
                current_opcode_r <= idata[63:60];
                // Phase 21 v11: pre-compute per-opcode 1-bit flags to replace
                // multi-LUT comparisons in eval_delta_0/1 CE OR trees.
                // These fire in S_LOAD (one cycle later) and beyond.
                opcode_is_hold_r   <= (idata[63:60] == OP_HOLD);
                opcode_is_ramp_r   <= (idata[63:60] == OP_RAMP);
                opcode_is_kframe_r <= (idata[63:60] == OP_KFRAME);
                state            <= S_LOAD;
            end

            // =================================================================
            // LOAD: decode registered word0; parse opcode from current_opcode.
            // v4.4: All decode logic moved here from S_DECODE.
            // Sources are fully registered (word0, current_opcode) — no BRAM path.
            // =================================================================
            S_LOAD: begin
                // Pre-load hold_remaining (Rule T2 v3.0).
                // Source: registered word0 — clean FF→LUT→FF path.
                if (|word0[31:16]) begin
                    hold_remaining    <= word0[31:0];
                    hold_remaining_nz <= 1'b1;
                    hold_hi_nz        <= 1'b1;
                end else begin
                    hold_remaining    <= 32'h0;
                    // FL-RTL-1 fix (2026-04-17): was `|word0[15:0]`, which is
                    // tautologically 0 here (we are in the else of |word0[31:16])
                    // for the *pre-load runtime-chain* semantics but the original
                    // expression confused initial-segment duration (already loaded
                    // into eval_duration at line below) with remaining chain. Result:
                    // a single short HOLD set nz=1 with hold_remaining=0 → S_EXECUTE
                    // at line 1283 reloaded eval with duration=0 → FSM hang forever.
                    // See FIX_LOG.md FL-RTL-1 and /tmp/fl_rtl_1_plan.md.
                    hold_remaining_nz <= 1'b0;
                    hold_hi_nz        <= 1'b0;
                end

                // Pre-load eval_duration (Rule T2 v3.1).
                eval_duration <= |word0[31:16] ? 16'hFFFF : word0[15:0];

                case (current_opcode)

                // -----------------------------------------------------------
                // HOLD (0x0): single word, duration chaining
                // -----------------------------------------------------------
                OP_HOLD: begin
                    // 16-bit value in word0[47:32]; zero-extend to 64-bit 16.48
                    // eval_delta_0/1: written by sole-driver always block (v10 pre-reg CE)
                    eval_delta_2      <= 64'h0;
                    eval_delta_3      <= 64'h0;
                    // eval_delta_4/5: not cleared (quintic_mode=0 makes evaluator ignore them — Rule T6).
                    eval_quintic_mode <= 1'b0;
                    eval_load         <= 1'b1;
                    eval_enable       <= 1'b1;
                    instruction_count <= instruction_count + 1;
                    state             <= S_EXECUTE;
                end

                // -----------------------------------------------------------
                // RAMP (0x1): two words
                // -----------------------------------------------------------
                OP_RAMP: begin
                    state <= S_FETCH_W1;
                end

                // -----------------------------------------------------------
                // SPLINE (0x2): four words
                // -----------------------------------------------------------
                OP_SPLINE: begin
                    fifo_rd_en <= 1'b1;
                    state <= S_FETCH_W1;
                end

                // -----------------------------------------------------------
                // QUINTIC (0x3): seven words — 5th-degree polynomial
                //   Word0: [63:60]=0x3, [47:0]=d0[63:16]
                //   Word1: [63:48]=duration, [47:32]=d0[15:0]
                //   Words2-6: d1..d5 (full 64-bit each)
                // -----------------------------------------------------------
                OP_QUINTIC: begin
                    fifo_rd_en <= 1'b1;
                    state      <= S_FETCH_W1;
                end

                // -----------------------------------------------------------
                // SINE (0x4): two words (Phase 13)
                // -----------------------------------------------------------
                OP_SINE: begin
                    state <= S_FETCH_W1;
                end

                // -----------------------------------------------------------
                // CHIRP (0x5): three words
                // -----------------------------------------------------------
                OP_CHIRP: begin
                    fifo_rd_en <= 1'b1;
                    state <= S_FETCH_W1;
                end

                // -----------------------------------------------------------
                // MOD (0x6): five words
                // -----------------------------------------------------------
                OP_MOD: begin
                    fifo_rd_en <= 1'b1;
                    state <= S_FETCH_W1;
                end

                // -----------------------------------------------------------
                // LOOP (0x7): single word — repeat body M times (Phase 16)
                // -----------------------------------------------------------
                OP_LOOP: begin
                    if (!lc_replaying) begin
                        instruction_count  <= instruction_count + 1;
                        lc_loop_start      <= 1'b1;
                        lc_loop_count      <= word0[47:32];
                        lc_loop_body_len   <= word0[15:0];
                        state              <= S_FETCH;
                    end
                end

                // -----------------------------------------------------------
                // TRIGGER (0x8): single word
                // -----------------------------------------------------------
                OP_TRIGGER: begin
                    eval_enable       <= 1'b0;
                    instruction_count <= instruction_count + 1;
                    state             <= S_IDLE;
                end

                // -----------------------------------------------------------
                // BRANCH (0x9, Phase 17): single word — conditional branch
                //   word0[63:60] = 0x9
                //   word0[59:57] = num_branches-1 (0=2 branches, 7=8 branches)
                //   word0[56]    = source: 0=SW register, 1=TTL pins
                //   word0[55:48] = timeout_ms (0=wait forever)
                //   word0[47:32] = reserved; [34:32] = default branch index (3 bits)
                //
                // TIMING: All decode sources are registered FFs:
                //   word0 (dont_touch), branch_idx_sw/ttl (branch_controller regs).
                //   br_clamped_idx: 4 LUT levels ≈ 2.4 ns << 4.7 ns budget.
                //   fifo_empty: FIFO registered output, ~1.5 ns path. SAFE.
                // -----------------------------------------------------------
                OP_BRANCH: begin
                    // Latch instruction fields from registered word0
                    branch_num_max     <= word0[59:57];
                    branch_default_idx <= word0[34:32];
                    branch_timeout     <= word0[55:48];
                    timeout_en         <= |word0[55:48];
                    instruction_count  <= instruction_count + 1;

                    // Latch final (clamped) index from combinational pre-compute wire
                    // TIMING: br_clamped_idx source = word0 (dont_touch) + branch_idx_sw/ttl
                    //         (registered). 4 LUT levels. SAFE.
                    branch_index       <= br_clamped_idx;

                    // Signal Core 1 of branch event (pulsed for 1 cycle)
                    branch_request     <= 1'b1;
                    branch_request_idx <= br_clamped_idx;

                    // Record history entry (pulsed for 1 cycle)
                    hist_wr_en   <= 1'b1;
                    hist_source  <= word0[56];
                    hist_index   <= br_clamped_idx;
                    hist_hit     <= !fifo_empty;  // FIFO has data = pre-staged hit
                    hist_timestamp <= cycle_counter;

                    // Status output
                    branch_hit_out <= !fifo_empty;

                    // Continue: if FIFO already has next instruction → S_FETCH
                    // Otherwise → S_BRANCH_WAIT until Core 1 DMA completes
                    if (!fifo_empty) begin
                        state <= S_FETCH;
                    end else begin
                        // Load countdown timer: ≈ branch_timeout × 131072 cycles
                        // (~0.655 ms per timeout unit; exact ms precision not needed)
                        // TIMING: 8-bit field shifted to 26-bit register — no carry chain
                        timeout_remaining <= {word0[55:48], 18'h0};
                        state             <= S_BRANCH_WAIT;
                    end
                end

                // -----------------------------------------------------------
                // CIC_MODE (0xA, Phase 18): zero-duration instruction.
                // Updates ch_cic_rate shadow register; immediately continues
                // to next instruction (no evaluator activity).
                //
                // TIMING: Source is word0[47:32] (dont_touch FF).
                //   Path: FF(word0) → FF(ch_cic_rate) — 0 logic levels. SAFE.
                //   ch_cic_rate drives cic_interpolator in data path, which is
                //   NOT on the BRAM→decode FSM critical path.
                // -----------------------------------------------------------
                OP_CIC: begin
                    ch_cic_rate       <= word0[47:32];  // 1=bypass, 2=CIC 2×
                    instruction_count <= instruction_count + 1;
                    state             <= S_FETCH;
                end

                // -----------------------------------------------------------
                // SET_GAIN (0xB, Phase 11): single word
                // -----------------------------------------------------------
                OP_GAIN: begin
                    ch_gain           <= {word0[31:16], word0[47:32]};
                    ch_offset         <= word0[15:0];
                    instruction_count <= instruction_count + 1;
                    state             <= S_FETCH;
                end

                // -----------------------------------------------------------
                // RAW_PLAY (0xC, Enhancement A)
                // -----------------------------------------------------------
                OP_RAW: begin
                    raw_remaining <= word0[15:0];
                    raw_word      <= word0;
                    raw_slot      <= 2'h2;
                    eval_enable   <= 1'b0;
                    raw_sample_out   <= word0[47:32];
                    raw_sample_valid <= 1'b1;
                    state            <= S_RAW_PLAY;
                    instruction_count <= instruction_count + 1;
                end

                // -----------------------------------------------------------
                // PRIMITIVE (0xD, Enhancement B): single word
                // -----------------------------------------------------------
                OP_PRIM: begin
                    prim_id        <= word0[58:56];
                    prim_amplitude <= word0[55:40];
                    prim_dc_offset <= word0[31:16];
                    prim_duration  <= word0[15:0];
                    prim_load      <= 1'b1;
                    eval_enable    <= 1'b0;
                    instruction_count <= instruction_count + 1;
                    state          <= S_PRIM_PLAY;
                end

                // -----------------------------------------------------------
                // KEYFRAME (0xE, Enhancement D): eight words
                // -----------------------------------------------------------
                OP_KFRAME: begin
                    fifo_rd_en       <= 1'b1;
                    kf_seg_remaining <= word0[59:48];
                    kf_seg_nz        <= |word0[59:48];
                    state            <= S_FETCH_W1;
                end

                // -----------------------------------------------------------
                // END (0xF)
                // -----------------------------------------------------------
                OP_END: begin
                    eval_enable       <= 1'b0;
                    instruction_count <= instruction_count + 1;
                    state             <= S_DONE;
                end

                // -----------------------------------------------------------
                // Unknown opcode → treat as END
                // -----------------------------------------------------------
                default: begin
                    // synthesis translate_off
                    $display("WARNING [instruction_decoder]: unknown opcode 0x%X → treating as END",
                             current_opcode);
                    // synthesis translate_on
                    eval_enable <= 1'b0;
                    state       <= S_DONE;
                end

                endcase
            end

            // =================================================================
            // FETCH_W1: read word 1 (RAMP/SPLINE/KEYFRAME)
            // =================================================================
            S_FETCH_W1: begin
                if (fetch_ok) begin
                    fifo_rd_en <= 1'b1;
                    word1      <= idata;

                    case (current_opcode)
                    OP_RAMP: begin
                        // eval_delta_0: written by sole-driver (d0_ramp_fw1_ce_r fires this cycle)
                        // eval_delta_1: written by sole-driver (synchronous condition, this cycle)
                        eval_delta_2      <= 64'h0;
                        eval_delta_3      <= 64'h0;
                        // eval_delta_4/5: not cleared (quintic_mode=0 — evaluator ignores them, Rule T6).
                        eval_quintic_mode <= 1'b0;
                        eval_duration     <= idata[63:48];
                        hold_remaining    <= 32'h0;
                        hold_remaining_nz <= 1'b0;
                        hold_hi_nz        <= 1'b0;
                        eval_load         <= 1'b1;
                        eval_enable       <= 1'b1;
                        instruction_count <= instruction_count + 1;
                        state             <= S_EXECUTE;
                    end
                    OP_SPLINE: begin
                        // word1 has duration + delta_1; need word2 and word3
                        state <= S_FETCH_W2;
                    end
                    OP_QUINTIC: begin
                        // Word1: [63:48]=duration, [47:32]=d0[15:0]
                        // eval_delta_0: written by sole-driver (d0_q_fw1_ce_r fires this cycle)
                        eval_duration     <= idata[63:48];
                        hold_remaining    <= 32'h0;
                        hold_remaining_nz <= 1'b0;
                        hold_hi_nz        <= 1'b0;
                        state             <= S_FETCH_W2;
                    end
                    OP_SINE: begin
                        // Word 1: [63:48]=duration, [47:32]=phase_offset, [31:16]=dc_offset
                        sine_cfg_phase_inc    <= word0[31:0];
                        sine_cfg_amplitude    <= word0[47:32];
                        sine_cfg_duration     <= idata[63:48];
                        sine_cfg_phase_offset <= idata[47:32];
                        sine_cfg_dc_offset    <= idata[31:16];
                        sine_start            <= 1'b1;

                        eval_enable       <= 1'b0;
                        instruction_count <= instruction_count + 1;
                        state             <= S_EXECUTE;
                    end
                    OP_CHIRP: begin
                        // Word 1: [63:48]=duration, [47:0]=phase_inc_step (48-bit signed)
                        // Still need word 2 for phase_offset and dc_offset
                        state <= S_FETCH_W2;
                    end
                    OP_MOD: begin
                        // Word 0: [31:0]=carrier_phase_inc, [47:32]=carrier_phase_offset
                        // Word 1: [63:48]=duration, [47:0]=envelope_delta_0
                        // Save carrier config for sine_engine; word1 stored in word1 register above
                        sine_cfg_phase_inc    <= word0[31:0];
                        sine_cfg_phase_offset <= word0[47:32];
                        state                 <= S_FETCH_W2;
                    end
                    OP_KFRAME: begin
                        // word1: [63:48]=duration_per_seg, [47:0]=Δ1_start (16.32→16.48)
                        kf_duration     <= idata[63:48];
                        // eval_delta_0/1: written by sole-driver (d01_kf_fw1_ce_r fires this cycle)
                        state           <= S_FETCH_W2;
                    end
                    default: state <= S_DONE;
                    endcase
                end
            end

            // =================================================================
            // FETCH_W2: word 2 (SPLINE: Δ2; KEYFRAME: Δ2_start; MOD: Δ1)
            // =================================================================
            S_FETCH_W2: begin
                if (fetch_ok) begin
                    fifo_rd_en <= 1'b1;
                    case (current_opcode)
                    OP_CHIRP: begin
                        // Word 2: [47:32]=phase_offset, [31:16]=dc_offset
                        // word0 has amplitude + start_phase_inc; word1 has duration + step
                        fifo_rd_en              <= 1'b0; // Terminal fetch — suppress extra pop
                        sine_cfg_phase_inc      <= word0[31:0];
                        sine_cfg_amplitude      <= word0[47:32];
                        sine_cfg_duration       <= word1[63:48];
                        sine_cfg_chirp_step     <= $signed(word1[47:0]);
                        sine_cfg_phase_offset   <= idata[47:32];
                        sine_cfg_dc_offset      <= idata[31:16];
                        chirp_start             <= 1'b1;

                        eval_enable          <= 1'b0;
                        instruction_count    <= instruction_count + 1;
                        state                <= S_EXECUTE;
                    end
                    OP_QUINTIC: begin  // Word2 = d1 (full 64-bit 16.48)
                        // eval_delta_1: written by sole-driver (d1_fw2_q_ce_r fires this cycle)
                    end
                    OP_MOD: begin  // 16.32 → 16.48
                        // eval_delta_1: written by sole-driver (d1_fw2_mod_ce_r fires this cycle)
                    end
                    default:    eval_delta_2 <= {idata[47:0], 16'h0};  // SPLINE/KEYFRAME 16.32 → 16.48
                    endcase
                    if (current_opcode != OP_CHIRP)
                        state <= S_FETCH_W3;
                end
            end

            // =================================================================
            // FETCH_W3: word 3 (SPLINE: Δ3 + load; KEYFRAME: Δ3_start; MOD: Δ2)
            // =================================================================
            S_FETCH_W3: begin
                if (fetch_ok) begin
                    fifo_rd_en <= 1'b1;

                    case (current_opcode)
                    OP_SPLINE: begin
                        fifo_rd_en        <= 1'b0; // Terminal fetch — suppress extra pop
                        // eval_delta_0/1: written by sole-driver (d01_sp_fw3_ce_r fires this cycle)
                        // eval_delta_2 set in S_FETCH_W2 default (already 16.48)
                        eval_delta_3      <= {idata[47:0], 16'h0};
                        // eval_delta_4/5: not cleared (quintic_mode=0 — evaluator ignores them, Rule T6).
                        eval_quintic_mode <= 1'b0;
                        eval_duration     <= word1[63:48];
                        hold_remaining    <= 32'h0;
                        hold_remaining_nz <= 1'b0;
                        hold_hi_nz        <= 1'b0;
                        eval_load         <= 1'b1;
                        eval_enable       <= 1'b1;
                        instruction_count <= instruction_count + 1;
                        state             <= S_EXECUTE;
                    end
                    OP_QUINTIC: begin
                        eval_delta_2 <= idata;              // Word3 = d2 (full 64-bit)
                        state        <= S_FETCH_W4;
                    end
                    OP_MOD: begin
                        eval_delta_2 <= {idata[47:0], 16'h0}; // Word3 = Δ2, 16.32 → 16.48
                        state        <= S_FETCH_W4;
                    end
                    OP_KFRAME: begin
                        eval_delta_3 <= {idata[47:0], 16'h0};  // 16.32 → 16.48
                        state        <= S_FETCH_W4;
                    end
                    default: state <= S_DONE;
                    endcase
                end
            end

            // =================================================================
            // FETCH_W4: KEYFRAME word 4 — Δ0_step; MOD word 4 — Δ3 + load
            // =================================================================
            S_FETCH_W4: begin
                if (fetch_ok) begin
                    fifo_rd_en <= 1'b1;

                    case (current_opcode)
                    OP_MOD: begin
                        // All envelope deltas ready; load evaluator + start MOD
                        fifo_rd_en        <= 1'b0; // Terminal fetch — suppress extra pop
                        // eval_delta_0: written by sole-driver (d0_mod_fw4_ce_r fires this cycle)
                        // eval_delta_1 set in S_FETCH_W2 via d1_fw2_mod_ce_r (already 16.48)
                        // eval_delta_2 set in S_FETCH_W3 (already 16.48)
                        eval_delta_3      <= {idata[47:0], 16'h0};  // 16.32 → 16.48
                        // eval_delta_4/5: not cleared (quintic_mode=0 — evaluator ignores them, Rule T6).
                        eval_quintic_mode <= 1'b0;
                        eval_duration     <= word1[63:48];
                        hold_remaining    <= 32'h0;
                        hold_remaining_nz <= 1'b0;
                        hold_hi_nz        <= 1'b0;
                        eval_load         <= 1'b1;
                        eval_enable       <= 1'b1;
                        // Start MOD on sine_engine (carrier config set in S_FETCH_W1)
                        mod_start         <= 1'b1;
                        instruction_count <= instruction_count + 1;
                        state             <= S_EXECUTE;
                    end
                    OP_QUINTIC: begin
                        eval_delta_3 <= idata;   // Word4 = d3 (full 64-bit)
                        state        <= S_FETCH_W5;
                    end
                    default: begin // KEYFRAME
                        kf_step0 <= idata[47:0];
                        state    <= S_FETCH_W5;
                    end
                    endcase
                end
            end

            // =================================================================
            // FETCH_W5: KEYFRAME word 5 — Δ1_step; QUINTIC word 5 — d4
            // =================================================================
            S_FETCH_W5: begin
                if (fetch_ok) begin
                    fifo_rd_en <= 1'b1;
                    // QUINTIC: eval_delta_4 captured via delta_4_ce_r (pre-registered CE).
                    // Removing direct assignment here eliminates the CE-decode LUT that
                    // physopt would replicate 64× per channel (LUT-inflation fix).
                    if (current_opcode != OP_QUINTIC) kf_step1 <= idata[47:0]; // KEYFRAME Δ1_step
                    state <= S_FETCH_W6;
                end
            end

            // =================================================================
            // FETCH_W6: KEYFRAME word 6 — Δ2_step; QUINTIC word 6 — d5 (terminal)
            // =================================================================
            S_FETCH_W6: begin
                if (fetch_ok) begin
                    case (current_opcode)
                    OP_QUINTIC: begin
                        // Word6 = d5: constant 5th forward difference. Terminal fetch.
                        // d0 assembled in S_FETCH_W1; d1..d4 in W2..W5.
                        // eval_delta_5 captured via delta_5_ce_r (pre-registered CE).
                        // delta_5_ce_r was set in S_FETCH_W5+fetch_ok; fires THIS cycle.
                        // eval_delta_5 and eval_load both update at this clock edge →
                        // evaluator sees new eval_delta_5 at the SAME time as eval_load. ✓
                        eval_quintic_mode <= 1'b1;
                        hold_remaining    <= 32'h0;
                        hold_remaining_nz <= 1'b0;
                        hold_hi_nz        <= 1'b0;
                        eval_load         <= 1'b1;
                        eval_enable       <= 1'b1;
                        instruction_count <= instruction_count + 1;
                        state             <= S_EXECUTE;
                        // fifo_rd_en stays 0 — terminal fetch, suppress extra pop
                    end
                    default: begin // KEYFRAME
                        fifo_rd_en <= 1'b1;
                        kf_step2   <= idata[47:0];
                        state      <= S_FETCH_W7;
                    end
                    endcase
                end
            end

            // =================================================================
            // FETCH_W7: KEYFRAME word 7 — Δ3_step; load first segment
            // =================================================================
            S_FETCH_W7: begin
                if (fetch_ok) begin
                    // Terminal fetch — do NOT assert rd_en (suppress extra pop)
                    kf_step3   <= idata[47:0];

                    // Load first interpolated segment into evaluator.
                    // eval_delta_0..3 hold _start values (16.48 format from W1 onward).
                    // eval_delta_4/5: not cleared (quintic_mode=0 — evaluator ignores them, Rule T6).
                    eval_quintic_mode <= 1'b0;
                    eval_duration     <= kf_duration;
                    hold_remaining    <= 32'h0;
                    hold_remaining_nz <= 1'b0;
                    hold_hi_nz        <= 1'b0;
                    eval_load         <= 1'b1;
                    eval_enable       <= 1'b1;
                    instruction_count <= instruction_count + 1;
                    state             <= S_EXECUTE;
                end
            end

            // =================================================================
            // EXECUTE: evaluator/primitive/sine running
            // Handles: HOLD chaining, KEYFRAME loop, SINE generation, normal completion
            // =================================================================
            S_EXECUTE: begin
                if (sine_done) begin
                    // SINE/CHIRP/MOD: sine_engine fires done as a 1-cycle pulse
                    // concurrent with busy deassertion — must check done FIRST,
                    // not nested inside if(busy), or the pulse is missed.
                    if (current_opcode == OP_MOD)
                        eval_enable <= 1'b0;
                    state <= S_FETCH;
                end else if (sine_busy) begin
                    // Still running, wait for done pulse
                end else if (eval_segment_done) begin
                    // KEYFRAME isolated by opcode first — keeps hold_remaining
                    // off the eval_delta CE path (timing fix per NotebookLM analysis)
                    if (current_opcode == OP_KFRAME && kf_seg_nz) begin
                        // kf_stepN are 48-bit 16.32; shift left 16 to add into 64-bit 16.48 deltas
                        // eval_delta_0/1: written by sole-driver always block (v10 pre-reg CE)
                        eval_delta_2     <= eval_delta_2 + {kf_step2, 16'h0};
                        eval_delta_3     <= eval_delta_3 + {kf_step3, 16'h0};
                        kf_seg_remaining <= kf_seg_remaining - 12'h1;
                        kf_seg_nz        <= (kf_seg_remaining != 12'h1);
                        eval_duration    <= kf_duration;
                        hold_remaining   <= 32'h0;
                        hold_remaining_nz <= 1'b0;
                        hold_hi_nz       <= 1'b0;
                        eval_load        <= 1'b1;
                    end else if (hold_hi_nz) begin
                        // Rule T2 v3.0: hold_remaining[31:16] != 0 → need chaining.
                        // hold_hi_nz is pre-registered (v6.3 Phase 21 timing fix) to
                        // break the 5-LUT critical path from hold_remaining_reg[20].
                        // hold_chain_next = hold_remaining - 65535 (registered, Rule T_PREREG_CE).
                        if (|hold_chain_next[31:16]) begin
                            // More segments needed after this one
                            hold_remaining    <= hold_chain_next;
                            hold_remaining_nz <= 1'b1;
                            hold_hi_nz        <= |hold_chain_next[31:16];  // stays 1'b1 here, explicit for clarity
                            eval_duration     <= 16'hFFFF;
                        end else if (|hold_chain_next) begin
                            // Final segment: 0 < remaining < 65536
                            hold_remaining    <= 32'h0;
                            hold_remaining_nz <= 1'b0;
                            hold_hi_nz        <= 1'b0;
                            eval_duration     <= hold_chain_next[15:0];
                        end else begin
                            // Exactly 65535 remaining (hold_chain_next = 0)
                            hold_remaining    <= 32'h0;
                            hold_remaining_nz <= 1'b0;
                            hold_hi_nz        <= 1'b0;
                            eval_duration     <= 16'hFFFF;
                        end
                        eval_load <= 1'b1;
                    end else if (hold_remaining_nz) begin
                        // hold_remaining[31:16] == 0 but lower 16 bits remain — final chained segment
                        // Use hold_remaining_nz (already pre-registered) instead of |hold_remaining[15:0]
                        eval_duration     <= hold_remaining[15:0];
                        hold_remaining    <= 32'h0;
                        hold_remaining_nz <= 1'b0;
                        hold_hi_nz        <= 1'b0;
                        eval_load         <= 1'b1;
                    end else begin
                        // Segment complete; fetch next instruction
                        eval_enable <= 1'b0;
                        state       <= S_FETCH;
                    end
                end

                if (!global_enable) begin
                    eval_enable <= 1'b0;
                    state       <= S_IDLE;
                end
            end

            // =================================================================
            // RAW_PLAY (Enhancement A)
            // Unpack 4 samples per 64-bit FIFO word; output one sample/cycle.
            // raw_slot: 0=bits[63:48], 1=bits[47:32], 2=bits[31:16], 3=bits[15:0]
            // word0 already carried the first sample (slot 0) and sample1 (slot 1).
            // We start here with slot 2 (raw_remaining already decremented for s0).
            // =================================================================
            S_RAW_PLAY: begin
                if (raw_remaining == 16'h0) begin
                    // All samples output
                    raw_sample_valid <= 1'b0;
                    state            <= S_FETCH;
                end else begin
                    // Determine sample value from current slot
                    case (raw_slot)
                    2'd0: raw_sample_out <= raw_word[63:48];
                    2'd1: raw_sample_out <= raw_word[47:32];
                    2'd2: raw_sample_out <= raw_word[31:16];
                    2'd3: raw_sample_out <= raw_word[15:0];
                    endcase
                    raw_sample_valid <= 1'b1;
                    raw_remaining    <= raw_remaining - 16'h1;

                    if (raw_slot == 2'd3) begin
                        // FL-030 (v6.7, 2026-04-28): Suppress extra pop on the
                        // LAST raw sample. Without this guard, slot 3 always
                        // fetched the next FIFO word, consuming the following
                        // instruction. Same "Terminal fetch — suppress extra
                        // pop" pattern as SPLINE/MOD/KFRAME terminal fetches.
                        // Condition: only fetch when more samples are needed
                        // after this one. raw_remaining is the value BEFORE
                        // the decrement assigned this same cycle (NBA), so
                        // raw_remaining > 1 (encoded as != 16'h1 since the
                        // outer else already guarantees rem != 0) means at
                        // least one more sample is needed → fetch.
                        // TIMING: FF(raw_remaining) → LUT(eq) → LUT(AND) →
                        // FF(fifo_rd_en CE). 2 LUT levels into a registered
                        // destination, not on the eval_delta_1 critical path.
                        if (fetch_ok && raw_remaining != 16'h1) begin
                            fifo_rd_en <= 1'b1;
                            raw_word   <= idata;
                        end
                        raw_slot <= 2'h0;
                    end else begin
                        raw_slot <= raw_slot + 2'h1;
                    end
                end
            end

            // =================================================================
            // PRIM_PLAY (Enhancement B): wait for primitive player to finish
            // eval_enable must be 1 here so waveform_primitives.enable is
            // asserted (eval_enable gates the primitive player as well).
            // =================================================================
            S_PRIM_PLAY: begin
                eval_enable <= 1'b1;

                if (prim_done) begin
                    state <= S_FETCH;
                end

                if (!global_enable) begin
                    eval_enable <= 1'b0;
                    state <= S_IDLE;
                end
            end

            // =================================================================
            // BRANCH_WAIT (Phase 17): wait for Core 1 to DMA branch data.
            //
            // Entered when decoder executed BRANCH and FIFO was empty (miss).
            // Core 1 reads branch_request + branch_request_idx (both cleared
            // one cycle after entry), DMA's the branch target into FIFO, then
            // the decoder resumes on the first word of the new branch.
            //
            // Timeout: countdown register decrements each cycle. When it reaches
            // 1, decoder falls through to S_FETCH regardless (using default branch).
            // Timeout = 0 means wait forever (timeout_en = 0, no decrement).
            //
            // TIMING: All paths in this state are register-to-register.
            //   timeout_remaining countdown: 26-bit CARRY4 chain = ~2.5 ns SAFE.
            //   == 26'h1 equality test: ~5 LUTs tree, 2 levels ≈ 1.5 ns. SAFE.
            //   fifo_empty check: ~1.5 ns path. SAFE.
            // =================================================================
            S_BRANCH_WAIT: begin
                if (!fifo_empty) begin
                    // DMA completed — FIFO has branch data, resume execution
                    state <= S_FETCH;
                end else if (timeout_en && (timeout_remaining == 26'h1)) begin
                    // Timeout expired: fall through to S_FETCH with default branch
                    branch_index <= branch_default_idx;
                    state        <= S_FETCH;
                end else begin
                    // Still waiting for DMA
                    if (timeout_en)
                        timeout_remaining <= timeout_remaining - 26'h1;
                end

                if (!global_enable) begin
                    state <= S_IDLE;
                end
            end

            // =================================================================
            // DONE
            // =================================================================
            S_DONE: begin
                decoder_idle    <= 1'b1;
                decoder_running <= 1'b0;
                eval_enable     <= 1'b0;

                if (global_enable && trigger_start) begin
                    state           <= S_FETCH;
                    decoder_idle    <= 1'b0;
                    decoder_running <= 1'b1;
                    instruction_count <= 32'h0;
                end
            end

            default: state <= S_IDLE;

            endcase

            // LOOP recording/replay: now handled by loop_controller.
            // Suppress FIFO reads when loop_controller is replaying.
            if (lc_fifo_suppress)
                fifo_rd_en <= 1'b0;

        end
    end

endmodule
