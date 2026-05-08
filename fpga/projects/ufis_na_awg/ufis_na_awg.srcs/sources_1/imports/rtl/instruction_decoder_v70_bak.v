//============================================================================
// Project:  UFIS_NA AWG System
// File:     instruction_decoder.v
// Author:   Nils_Achermann
// Date:     2026-04-18
// Version:  7.0
//
// Description:
//   Per-channel micro-instruction decoder FSM (FL-RTL-6 slim rewrite).
//
//   v7.0 (FL-RTL-6) — slim rewrite. Replaces the 1444-line, 16-state monolithic
//   FSM of v6.6 with a three-always-block architecture:
//
//     1. fetch_sm   (3-bit, 7-state) — sole driver of fifo_rd_en, word0/word1,
//                   op_*_r flags, word_ctr_r, hold/raw/timeout countdown loads,
//                   ch_*, prim_*, branch_*, hist_*, decoder_*, instruction_count,
//                   and the HOLD-chain / KFRAME-segment / RAW-stream control that
//                   runs while fetch_state==F_EXEC.
//     2. exec_sm    (3-bit, 5-state) — passive tracker: drives only exec_state
//                   and eval_enable. Reads eval_segment_done, sine_done, prim_done,
//                   raw_remaining_nz. Signals completion back to fetch_sm.
//     3. datapath   (sole driver)    — writes eval_delta_0..5, eval_load,
//                   eval_duration, eval_quintic_mode, sine_cfg_*, sine_start,
//                   chirp_start, mod_start. Takes CE/mux-select wires from the
//                   two FSMs (Rule 12: sole driver).
//
//   Timing win over v6.6:
//     - Monolithic next-state function ORing 10+ inputs → two independent
//       next-state functions each depending on ≤5 registered inputs.
//     - Pre-decoded opcode register bank (op_*_r) — replaces multi-LUT 4-bit
//       opcode comparisons in CE OR trees with 1-bit FF outputs.
//     - All hand-tuned (* max_fanout *) pragmas removed; only (* dont_touch *)
//       remains on word0 (retimer protection, A2).
//     - countdown.v helper (Rule 14 count-down + equality-to-zero) handles
//       hold_remaining (32b), raw_remaining (16b), timeout_remaining (26b).
//       The `nz` output is COMBINATIONAL (A4).
//
//   Simulation equivalence is the pass condition — no opcode semantics change.
//
//   Legacy current_state encoding:
//     F_IDLE    → 4'd0  (tb_phase08 asserts cur_state == 0)
//     F_BRWAIT  → 4'd15 (tb_phase08 asserts cur_state == 15)
//     Other codes follow the v6.6 layout as closely as possible via a
//     combinational case in the datapath block.
//
// Dependencies: countdown.v (new helper), waveform_primitives.v.
// License:  Proprietary -- All rights reserved
//============================================================================
`timescale 1ns / 1ps

module instruction_decoder (
    input  wire        clk,
    input  wire        rst,

    input  wire        global_enable,
    input  wire        trigger_start,

    output reg         fifo_rd_en,
    input  wire [63:0] fifo_rd_data,
    input  wire        fifo_empty,

    output reg         eval_load,
    output reg  signed [63:0] eval_delta_0,
    output reg  signed [63:0] eval_delta_1,
    output reg  signed [63:0] eval_delta_2,
    output reg  signed [63:0] eval_delta_3,
    output reg  signed [63:0] eval_delta_4,
    output reg  signed [63:0] eval_delta_5,
    output reg         eval_quintic_mode,
    output reg  [15:0] eval_duration,
    output reg         eval_enable,
    input  wire        eval_segment_done,
    input  wire        eval_active,

    output reg  [15:0] raw_sample_out,
    output reg         raw_sample_valid,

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

    input  wire [63:0] lc_idata,
    input  wire        lc_fetch_ok,
    input  wire        lc_replaying,
    output reg         lc_loop_start,
    output reg  [15:0] lc_loop_count,
    output reg  [15:0] lc_loop_body_len,
    output wire        lc_in_decode,
    output wire        lc_in_fetch_wx,
    output wire [3:0]  lc_decode_opcode,
    output wire        lc_preload_valid,
    output wire [15:0] lc_preload_iter,
    output wire        lc_preload_gt1,
    input  wire        lc_fifo_suppress,

    output reg         prim_load,
    output reg  [2:0]  prim_id,
    output reg  [15:0] prim_amplitude,
    output reg  [15:0] prim_dc_offset,
    output reg  [15:0] prim_duration,
    input  wire [15:0] prim_sample_out,
    input  wire        prim_sample_valid,
    input  wire        prim_done,

    output reg         decoder_idle,
    output reg         decoder_running,

    output reg  [31:0] ch_gain,
    output reg  [15:0] ch_offset,
    output reg  [15:0] ch_cic_rate,

    output reg  [31:0] instruction_count,
    output wire [3:0]  current_opcode,
    output reg  [3:0]  current_state,

    input  wire [2:0]  branch_idx_sw,
    input  wire [2:0]  branch_idx_ttl,
    output reg         branch_request,
    output reg  [2:0]  branch_request_idx,
    output reg         branch_hit_out,
    output reg         hist_wr_en,
    output reg         hist_source,
    output reg  [2:0]  hist_index,
    output reg         hist_hit,
    output reg  [15:0] hist_timestamp
);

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
    // fetch_sm state encoding (3-bit, 7 states)
    // =========================================================================
    localparam [2:0]
        F_IDLE     = 3'd0,
        F_FETCH    = 3'd1,
        F_DECODE   = 3'd2,
        F_LOAD     = 3'd3,
        F_FETCH_WX = 3'd4,
        F_EXEC     = 3'd5,
        F_BRWAIT   = 3'd6;

    reg [2:0] fetch_state;

    // =========================================================================
    // exec_sm state encoding (3-bit, 5 states)
    // =========================================================================
    localparam [2:0]
        X_IDLE     = 3'd0,
        X_RUN_EVAL = 3'd1,
        X_RUN_SINE = 3'd2,
        X_RUN_PRIM = 3'd3,
        X_RUN_RAW  = 3'd4;

    reg [2:0] exec_state;

    // Latch that sets once exec_sm has acknowledged F_EXEC entry (exec_state
    // becomes non-IDLE). fetch_sm may only return to F_FETCH after this flag
    // has set — otherwise the first cycle in F_EXEC sees exec_state == X_IDLE
    // (exec_sm still pending its transition) and exits prematurely.
    reg       exec_ran_r;
    reg       done_r;           // set on END, cleared on rst/trigger; gates S_DONE vs S_IDLE

    // op_kind_r drives exec_sm dispatch.
    localparam [2:0]
        K_EVAL      = 3'd0,
        K_SINE      = 3'd1,
        K_SINE_EVAL = 3'd2,  // MOD
        K_PRIM      = 3'd3,
        K_RAW       = 3'd4,
        K_ZERO      = 3'd5;

    // =========================================================================
    // Pre-decoded opcode register bank (populated in F_DECODE).
    // =========================================================================
    reg [3:0] op_code_r;
    reg [2:0] op_num_words_r;
    reg [2:0] op_kind_r;
    reg       op_is_kframe_r;
    reg       op_is_quintic_r;
    reg       op_is_mod_r;
    reg       op_is_spline_r;
    reg       op_is_ramp_r;
    reg       op_is_hold_r;
    reg       op_is_sine_r;
    reg       op_is_chirp_r;
    reg       op_is_loop_r;
    reg       op_is_trigger_r;
    reg       op_is_branch_r;
    reg       op_is_cic_r;
    reg       op_is_gain_r;
    reg       op_is_raw_r;
    reg       op_is_prim_r;
    reg       op_is_end_r;

    assign current_opcode = op_code_r;

    // =========================================================================
    // Registered FIFO words.
    // word0 dont_touch: Vivado netlist retiming does NOT respect always-block
    // boundaries, so explicit protection is required (A2) to keep word0 as a
    // pipeline boundary between BRAM/FIFO output and decode logic.
    // =========================================================================
    (* dont_touch = "true" *) reg [63:0] word0;
    reg [63:0] word1;
    reg [2:0]  word_ctr_r;

    // =========================================================================
    // KEYFRAME state
    // =========================================================================
    reg [11:0] kf_seg_remaining;
    reg        kf_seg_nz;
    reg [47:0] kf_step0, kf_step1, kf_step2, kf_step3;
    reg [15:0] kf_duration;

    wire [63:0] d0_kf_next = eval_delta_0 + {kf_step0, 16'h0};
    wire [63:0] d1_kf_next = eval_delta_1 + {kf_step1, 16'h0};

    // =========================================================================
    // HOLD chaining — countdown helper.
    // Driven by fetch_sm's hold_load/hold_init combinational wires.
    // =========================================================================
    reg  [31:0] hold_init;
    reg         hold_load;
    wire [31:0] hold_remaining_val;
    wire        hold_remaining_nz;

    countdown #(.W(32)) u_hold_cd (
        .clk     (clk),
        .rst     (rst),
        .load    (hold_load),
        .en      (1'b0),
        .init_val(hold_init),
        .value   (hold_remaining_val),
        .nz      (hold_remaining_nz)
    );

    wire hold_hi_nz = |hold_remaining_val[31:16];

    reg  [31:0] hold_chain_next;
    always @(posedge clk) begin
        hold_chain_next <= hold_remaining_val - 32'd65535;
    end

    // =========================================================================
    // RAW_PLAY state
    // =========================================================================
    reg [63:0] raw_word;
    reg [1:0]  raw_slot;

    reg         raw_load;
    reg  [15:0] raw_init;
    reg         raw_dec_en;
    wire [15:0] raw_remaining_val;
    wire        raw_remaining_nz;

    countdown #(.W(16)) u_raw_cd (
        .clk     (clk),
        .rst     (rst),
        .load    (raw_load),
        .en      (raw_dec_en),
        .init_val(raw_init),
        .value   (raw_remaining_val),
        .nz      (raw_remaining_nz)
    );

    // =========================================================================
    // BRANCH state
    // =========================================================================
    reg [2:0]  branch_index;
    reg [2:0]  branch_num_max;
    reg [2:0]  branch_default_idx;
    reg [7:0]  branch_timeout;
    reg        timeout_en;
    reg [15:0] cycle_counter;

    reg         to_load;
    reg  [25:0] to_init;
    wire [25:0] timeout_remaining;
    wire        timeout_nz;

    countdown #(.W(26)) u_to_cd (
        .clk     (clk),
        .rst     (rst),
        .load    (to_load),
        .en      (timeout_en & (fetch_state == F_BRWAIT)),
        .init_val(to_init),
        .value   (timeout_remaining),
        .nz      (timeout_nz)
    );

    wire [2:0] br_raw_index    = word0[56] ? branch_idx_ttl : branch_idx_sw;
    wire       br_out_of_range = (br_raw_index > word0[59:57]);
    wire [2:0] br_clamped_idx  = br_out_of_range ? word0[34:32] : br_raw_index;

    // =========================================================================
    // loop_controller interface wiring
    // =========================================================================
    wire [63:0] idata    = lc_idata;
    wire        fetch_ok = lc_fetch_ok;

    assign lc_in_decode     = (fetch_state == F_DECODE);
    assign lc_in_fetch_wx   = (fetch_state == F_FETCH_WX);
    assign lc_decode_opcode = idata[63:60];
    assign lc_preload_valid = (fetch_state == F_DECODE) && !lc_replaying;
    assign lc_preload_iter  = 16'h0;
    assign lc_preload_gt1   = 1'b0;

    // =========================================================================
    // Free-running 16-bit cycle counter
    // =========================================================================
    always @(posedge clk) begin
        if (rst) cycle_counter <= 16'h0;
        else     cycle_counter <= cycle_counter + 16'h1;
    end

    // =========================================================================
    // CE / mux-select wires (combinational) consumed by datapath block.
    // Depth: 1 LUT level from FF outputs (fetch_state/exec_state/op_*_r/word_ctr_r).
    // =========================================================================
    wire in_fwx     = (fetch_state == F_FETCH_WX);
    wire in_load    = (fetch_state == F_LOAD);
    wire in_exec    = (fetch_state == F_EXEC);
    wire exec_eval  = (exec_state  == X_RUN_EVAL);

    // Terminal fetch: the cycle in F_FETCH_WX when word_ctr_r == op_num_words_r
    // AND fetch_ok. (op_num_words_r is total extra words; word_ctr_r 0 = first
    // extra word 1; terminal = when we've seen all extra words.)
    wire terminal_fwx = in_fwx & fetch_ok & (word_ctr_r == op_num_words_r);
    wire load_hold_now = in_load & op_is_hold_r;

    // Per-delta CE wires — pure combinational AND of registered bits.
    wire d0_w_hold   = load_hold_now;
    wire d0_w_ramp   = in_fwx & fetch_ok & op_is_ramp_r    & (word_ctr_r == 3'd0);
    wire d0_w_spline = in_fwx & fetch_ok & op_is_spline_r  & (word_ctr_r == 3'd2);
    wire d0_w_qui    = in_fwx & fetch_ok & op_is_quintic_r & (word_ctr_r == 3'd0);
    wire d0_w_kf     = in_fwx & fetch_ok & op_is_kframe_r  & (word_ctr_r == 3'd0);
    wire d0_w_mod    = in_fwx & fetch_ok & op_is_mod_r     & (word_ctr_r == 3'd3);
    wire d0_w_kfacc  = in_exec & exec_eval & eval_segment_done & op_is_kframe_r & kf_seg_nz;
    wire d0_we       = d0_w_hold | d0_w_ramp | d0_w_spline | d0_w_qui | d0_w_kf | d0_w_mod | d0_w_kfacc;

    wire d1_w_hold   = load_hold_now;
    wire d1_w_ramp   = in_fwx & fetch_ok & op_is_ramp_r    & (word_ctr_r == 3'd0);
    wire d1_w_spline = in_fwx & fetch_ok & op_is_spline_r  & (word_ctr_r == 3'd2);
    wire d1_w_qui    = in_fwx & fetch_ok & op_is_quintic_r & (word_ctr_r == 3'd1);
    wire d1_w_kf     = in_fwx & fetch_ok & op_is_kframe_r  & (word_ctr_r == 3'd0);
    wire d1_w_mod    = in_fwx & fetch_ok & op_is_mod_r     & (word_ctr_r == 3'd1);
    wire d1_w_kfacc  = d0_w_kfacc;
    wire d1_we       = d1_w_hold | d1_w_ramp | d1_w_spline | d1_w_qui | d1_w_kf | d1_w_mod | d1_w_kfacc;

    wire d2_w_hold   = load_hold_now;
    wire d2_w_ramp   = in_fwx & fetch_ok & op_is_ramp_r    & (word_ctr_r == 3'd0);
    wire d2_w_spline = in_fwx & fetch_ok & op_is_spline_r  & (word_ctr_r == 3'd1);
    wire d2_w_qui    = in_fwx & fetch_ok & op_is_quintic_r & (word_ctr_r == 3'd2);
    wire d2_w_kf     = in_fwx & fetch_ok & op_is_kframe_r  & (word_ctr_r == 3'd1);
    wire d2_w_mod    = in_fwx & fetch_ok & op_is_mod_r     & (word_ctr_r == 3'd2);
    wire d2_w_kfacc  = d0_w_kfacc;

    wire d3_w_hold   = load_hold_now;
    wire d3_w_ramp   = in_fwx & fetch_ok & op_is_ramp_r    & (word_ctr_r == 3'd0);
    wire d3_w_spline = in_fwx & fetch_ok & op_is_spline_r  & (word_ctr_r == 3'd2);
    wire d3_w_qui    = in_fwx & fetch_ok & op_is_quintic_r & (word_ctr_r == 3'd3);
    wire d3_w_kf     = in_fwx & fetch_ok & op_is_kframe_r  & (word_ctr_r == 3'd2);
    wire d3_w_mod    = in_fwx & fetch_ok & op_is_mod_r     & (word_ctr_r == 3'd3);
    wire d3_w_kfacc  = d0_w_kfacc;

    wire d4_we = in_fwx & fetch_ok & op_is_quintic_r & (word_ctr_r == 3'd4);
    wire d5_we = in_fwx & fetch_ok & op_is_quintic_r & (word_ctr_r == 3'd5);

    // =========================================================================
    // fetch_sm — SOLE DRIVER of everything except eval_delta_*, eval_load,
    // eval_duration, eval_quintic_mode, sine_cfg_*, sine_start/chirp_start/mod_start
    // (datapath block), exec_state, eval_enable (exec_sm).
    // =========================================================================
    always @(posedge clk) begin
        if (rst) begin
            fetch_state       <= F_IDLE;
            fifo_rd_en        <= 1'b0;
            word_ctr_r        <= 3'd0;
            word0             <= 64'h0;
            word1             <= 64'h0;
            op_code_r         <= 4'h0;
            op_num_words_r    <= 3'd0;
            op_kind_r         <= K_EVAL;
            op_is_kframe_r    <= 1'b0;
            op_is_quintic_r   <= 1'b0;
            op_is_mod_r       <= 1'b0;
            op_is_spline_r    <= 1'b0;
            op_is_ramp_r      <= 1'b0;
            op_is_hold_r      <= 1'b0;
            op_is_sine_r      <= 1'b0;
            op_is_chirp_r     <= 1'b0;
            op_is_loop_r      <= 1'b0;
            op_is_trigger_r   <= 1'b0;
            op_is_branch_r    <= 1'b0;
            op_is_cic_r       <= 1'b0;
            op_is_gain_r      <= 1'b0;
            op_is_raw_r       <= 1'b0;
            op_is_prim_r      <= 1'b0;
            op_is_end_r       <= 1'b0;
            instruction_count <= 32'h0;
            decoder_idle      <= 1'b1;
            decoder_running   <= 1'b0;

            lc_loop_start     <= 1'b0;
            lc_loop_count     <= 16'h0;
            lc_loop_body_len  <= 16'h0;

            branch_request    <= 1'b0;
            hist_wr_en        <= 1'b0;
            branch_hit_out    <= 1'b0;
            branch_index      <= 3'h0;
            branch_num_max    <= 3'h0;
            branch_default_idx<= 3'h0;
            branch_timeout    <= 8'h0;
            timeout_en        <= 1'b0;
            branch_request_idx<= 3'h0;
            hist_source       <= 1'b0;
            hist_index        <= 3'h0;
            hist_hit          <= 1'b0;
            hist_timestamp    <= 16'h0;

            prim_load         <= 1'b0;
            prim_id           <= 3'h0;
            prim_amplitude    <= 16'h0;
            prim_dc_offset    <= 16'h0;
            prim_duration     <= 16'h0;

            raw_sample_out    <= 16'h0;
            raw_sample_valid  <= 1'b0;
            raw_slot          <= 2'h0;
            raw_word          <= 64'h0;
            raw_load          <= 1'b0;
            raw_init          <= 16'h0;
            raw_dec_en        <= 1'b0;

            hold_load         <= 1'b0;
            hold_init         <= 32'h0;
            to_load           <= 1'b0;
            to_init           <= 26'h0;

            kf_seg_remaining  <= 12'h0;
            kf_seg_nz         <= 1'b0;
            kf_duration       <= 16'h0;

            exec_ran_r        <= 1'b0;
            done_r            <= 1'b0;
            kf_step0          <= 48'h0;
            kf_step1          <= 48'h0;
            kf_step2          <= 48'h0;
            kf_step3          <= 48'h0;

            ch_gain           <= 32'h0001_0000;
            ch_offset         <= 16'h0;
            ch_cic_rate       <= 16'd1;
        end else begin
            // Default: clear pulses / streaming flags
            fifo_rd_en        <= 1'b0;
            lc_loop_start     <= 1'b0;
            branch_request    <= 1'b0;
            hist_wr_en        <= 1'b0;
            prim_load         <= 1'b0;
            hold_load         <= 1'b0;
            to_load           <= 1'b0;
            raw_load          <= 1'b0;
            raw_dec_en        <= 1'b0;
            raw_sample_valid  <= 1'b0;

            case (fetch_state)

            F_IDLE: begin
                decoder_idle    <= 1'b1;
                decoder_running <= 1'b0;
                if (global_enable && trigger_start) begin
                    fetch_state     <= F_FETCH;
                    decoder_idle    <= 1'b0;
                    decoder_running <= 1'b1;
                    done_r          <= 1'b0;
                end
            end

            F_FETCH: begin
                if (lc_loop_start) begin
                    // wait 1 cycle for loop_controller to engage
                end else if (fetch_ok) begin
                    if (!lc_replaying) fifo_rd_en <= 1'b1;
                    fetch_state <= F_DECODE;
                end
            end

            F_DECODE: begin
                word0           <= idata;
                op_code_r       <= idata[63:60];
                op_is_hold_r    <= (idata[63:60] == OP_HOLD);
                op_is_ramp_r    <= (idata[63:60] == OP_RAMP);
                op_is_spline_r  <= (idata[63:60] == OP_SPLINE);
                op_is_quintic_r <= (idata[63:60] == OP_QUINTIC);
                op_is_sine_r    <= (idata[63:60] == OP_SINE);
                op_is_chirp_r   <= (idata[63:60] == OP_CHIRP);
                op_is_mod_r     <= (idata[63:60] == OP_MOD);
                op_is_loop_r    <= (idata[63:60] == OP_LOOP);
                op_is_trigger_r <= (idata[63:60] == OP_TRIGGER);
                op_is_branch_r  <= (idata[63:60] == OP_BRANCH);
                op_is_cic_r     <= (idata[63:60] == OP_CIC);
                op_is_gain_r    <= (idata[63:60] == OP_GAIN);
                op_is_raw_r     <= (idata[63:60] == OP_RAW);
                op_is_prim_r    <= (idata[63:60] == OP_PRIM);
                op_is_kframe_r  <= (idata[63:60] == OP_KFRAME);
                op_is_end_r     <= (idata[63:60] == OP_END);

                // op_num_words_r = TERMINAL WORD INDEX in F_FETCH_WX
                //   (i.e., extras_count - 1). Terminal fires when
                //   word_ctr_r == op_num_words_r, at which cycle idata
                //   carries the FINAL payload word (not the next-instr word0).
                case (idata[63:60])
                    OP_HOLD:    op_num_words_r <= 3'd0;  // unused — HOLD skips F_FETCH_WX
                    OP_RAMP:    op_num_words_r <= 3'd0;  // 1 extra (word1); terminal at idx 0
                    OP_SPLINE:  op_num_words_r <= 3'd2;  // 3 extras; terminal at idx 2
                    OP_QUINTIC: op_num_words_r <= 3'd5;  // 6 extras; terminal at idx 5
                    OP_SINE:    op_num_words_r <= 3'd0;  // 1 extra (word1); terminal at idx 0
                    OP_CHIRP:   op_num_words_r <= 3'd1;  // 2 extras; terminal at idx 1
                    OP_MOD:     op_num_words_r <= 3'd3;  // 4 extras; terminal at idx 3
                    OP_KFRAME:  op_num_words_r <= 3'd6;  // 7 extras; terminal at idx 6
                    default:    op_num_words_r <= 3'd0;
                endcase

                case (idata[63:60])
                    OP_HOLD, OP_RAMP, OP_SPLINE, OP_QUINTIC, OP_KFRAME: op_kind_r <= K_EVAL;
                    OP_SINE, OP_CHIRP:                                   op_kind_r <= K_SINE;
                    OP_MOD:                                              op_kind_r <= K_SINE_EVAL;
                    OP_RAW:                                              op_kind_r <= K_RAW;
                    OP_PRIM:                                             op_kind_r <= K_PRIM;
                    default:                                             op_kind_r <= K_ZERO;
                endcase

                fetch_state <= F_LOAD;
            end

            F_LOAD: begin
                word_ctr_r <= 3'd0;

                if (op_is_hold_r) begin
                    hold_load <= 1'b1;
                    hold_init <= (|word0[31:16]) ? word0[31:0] : 32'h0;
                    instruction_count <= instruction_count + 1;
                    fetch_state <= F_EXEC;
                end else if (op_is_trigger_r) begin
                    instruction_count <= instruction_count + 1;
                    fetch_state <= F_IDLE;
                end else if (op_is_end_r) begin
                    instruction_count <= instruction_count + 1;
                    decoder_idle      <= 1'b1;
                    decoder_running   <= 1'b0;
                    done_r            <= 1'b1;
                    fetch_state       <= F_IDLE;
                end else if (op_is_loop_r) begin
                    if (!lc_replaying) begin
                        instruction_count <= instruction_count + 1;
                        lc_loop_start     <= 1'b1;
                        lc_loop_count     <= word0[47:32];
                        lc_loop_body_len  <= word0[15:0];
                        fetch_state       <= F_FETCH;
                    end
                end else if (op_is_cic_r) begin
                    ch_cic_rate       <= word0[47:32];
                    instruction_count <= instruction_count + 1;
                    fetch_state       <= F_FETCH;
                end else if (op_is_gain_r) begin
                    ch_gain           <= {word0[31:16], word0[47:32]};
                    ch_offset         <= word0[15:0];
                    instruction_count <= instruction_count + 1;
                    fetch_state       <= F_FETCH;
                end else if (op_is_branch_r) begin
                    branch_num_max     <= word0[59:57];
                    branch_default_idx <= word0[34:32];
                    branch_timeout     <= word0[55:48];
                    timeout_en         <= |word0[55:48];
                    branch_index       <= br_clamped_idx;
                    instruction_count  <= instruction_count + 1;
                    branch_request     <= 1'b1;
                    branch_request_idx <= br_clamped_idx;
                    hist_wr_en         <= 1'b1;
                    hist_source        <= word0[56];
                    hist_index         <= br_clamped_idx;
                    hist_hit           <= !fifo_empty;
                    hist_timestamp     <= cycle_counter;
                    branch_hit_out     <= !fifo_empty;
                    if (!fifo_empty) begin
                        fetch_state <= F_FETCH;
                    end else begin
                        to_load <= 1'b1;
                        to_init <= {word0[55:48], 18'h0};
                        fetch_state <= F_BRWAIT;
                    end
                end else if (op_is_raw_r) begin
                    raw_slot         <= 2'h2;
                    raw_word         <= word0;
                    raw_sample_out   <= word0[47:32];
                    raw_sample_valid <= 1'b1;
                    raw_load         <= 1'b1;
                    raw_init         <= word0[15:0];
                    instruction_count <= instruction_count + 1;
                    fetch_state      <= F_EXEC;
                end else if (op_is_prim_r) begin
                    prim_id        <= word0[58:56];
                    prim_amplitude <= word0[55:40];
                    prim_dc_offset <= word0[31:16];
                    prim_duration  <= word0[15:0];
                    prim_load      <= 1'b1;
                    instruction_count <= instruction_count + 1;
                    fetch_state    <= F_EXEC;
                end else begin
                    // Multi-word: RAMP/SPLINE/QUINTIC/SINE/CHIRP/MOD/KFRAME.
                    // F_LOAD pre-pops the NEXT word so that F_FETCH_WX starts
                    // with idata pointing at word1. For 2-word ops (RAMP/SINE)
                    // the pre-pop IS the last pop (F_FETCH_WX terminal at
                    // word_ctr_r == 0 suppresses rd_en).
                    if (op_is_ramp_r | op_is_sine_r | op_is_spline_r | op_is_quintic_r |
                        op_is_chirp_r | op_is_mod_r | op_is_kframe_r) begin
                        if (!lc_replaying) fifo_rd_en <= 1'b1;
                    end
                    if (op_is_kframe_r) begin
                        kf_seg_remaining <= word0[59:48];
                        kf_seg_nz        <= |word0[59:48];
                    end
                    fetch_state <= F_FETCH_WX;
                end
            end

            F_FETCH_WX: begin
                if (fetch_ok) begin
                    // Latch word1 on first fetched word (word_ctr_r == 0)
                    if (word_ctr_r == 3'd0) begin
                        word1 <= idata;
                    end
                    // KFRAME step capture
                    if (op_is_kframe_r) begin
                        case (word_ctr_r)
                            3'd3: kf_step0 <= idata[47:0];
                            3'd4: kf_step1 <= idata[47:0];
                            3'd5: kf_step2 <= idata[47:0];
                            3'd6: kf_step3 <= idata[47:0];
                            default: ;
                        endcase
                    end
                    // KFRAME duration capture (word1[63:48])
                    if (op_is_kframe_r & (word_ctr_r == 3'd0)) begin
                        kf_duration <= idata[63:48];
                    end

                    if (word_ctr_r == op_num_words_r) begin
                        // terminal — FINAL payload word was popped by the
                        // previous non-terminal fifo_rd_en (or by F_LOAD for
                        // 1-extra-word ops). Do NOT pop again here — the
                        // 1-cycle rd_en pulse would leak into F_EXEC.
                        word_ctr_r        <= 3'd0;
                        instruction_count <= instruction_count + 1;
                        fetch_state       <= F_EXEC;
                    end else begin
                        if (!lc_replaying) fifo_rd_en <= 1'b1;
                        word_ctr_r <= word_ctr_r + 3'd1;
                    end
                end
            end

            F_EXEC: begin
                // Stream RAW samples while exec_state == X_RUN_RAW
                if (exec_state == X_RUN_RAW) begin
                    if (raw_remaining_nz) begin
                        case (raw_slot)
                            2'd0: raw_sample_out <= raw_word[63:48];
                            2'd1: raw_sample_out <= raw_word[47:32];
                            2'd2: raw_sample_out <= raw_word[31:16];
                            2'd3: raw_sample_out <= raw_word[15:0];
                        endcase
                        raw_sample_valid <= 1'b1;
                        raw_dec_en       <= 1'b1;
                        if (raw_slot == 2'd3) begin
                            if (fetch_ok) begin
                                fifo_rd_en <= 1'b1;
                                raw_word   <= idata;
                            end
                            raw_slot <= 2'h0;
                        end else begin
                            raw_slot <= raw_slot + 2'h1;
                        end
                    end
                end

                // HOLD chain decisions — fire on the cycle exec_sm sees segment_done
                if (exec_state == X_RUN_EVAL && eval_segment_done && !op_is_kframe_r) begin
                    if (hold_hi_nz) begin
                        // Continue HOLD chain
                        hold_load <= 1'b1;
                        hold_init <= (|hold_chain_next[31:16]) ? hold_chain_next : 32'h0;
                    end else if (hold_remaining_nz) begin
                        // Final chained segment — countdown to 0
                        hold_load <= 1'b1;
                        hold_init <= 32'h0;
                    end
                end

                // Track that exec_sm acknowledged dispatch (went non-IDLE).
                // Exit to F_FETCH only after exec_sm has ran and returned to X_IDLE.
                if (exec_state != X_IDLE) exec_ran_r <= 1'b1;
                if (exec_ran_r && exec_state == X_IDLE) begin
                    fetch_state <= F_FETCH;
                    exec_ran_r  <= 1'b0;
                end
                if (!global_enable) begin
                    fetch_state <= F_IDLE;
                    exec_ran_r  <= 1'b0;
                end
            end

            F_BRWAIT: begin
                if (!fifo_empty) begin
                    fetch_state <= F_FETCH;
                end else if (timeout_en && !timeout_nz) begin
                    branch_index <= branch_default_idx;
                    fetch_state  <= F_FETCH;
                end
                if (!global_enable) fetch_state <= F_IDLE;
            end

            default: fetch_state <= F_IDLE;
            endcase

            // KFRAME segment counter update when exec_sm is processing segment boundary
            if (d0_w_kfacc) begin
                kf_seg_remaining <= kf_seg_remaining - 12'h1;
                kf_seg_nz        <= (kf_seg_remaining != 12'h1);
            end

            if (lc_fifo_suppress) fifo_rd_en <= 1'b0;
        end
    end

    // =========================================================================
    // exec_sm — PASSIVE: drives exec_state + eval_enable only.
    // =========================================================================
    always @(posedge clk) begin
        if (rst) begin
            exec_state  <= X_IDLE;
            eval_enable <= 1'b0;
        end else begin
            case (exec_state)

            X_IDLE: begin
                // Dispatch ONCE on fetch_sm hand-off to F_EXEC. exec_ran_r is set
                // by fetch_sm the cycle after dispatch, which gates re-dispatch
                // while exec_sm naturally returns to X_IDLE on completion — the
                // fetch_sm exit condition (exec_ran_r && X_IDLE) fires next cycle.
                if (fetch_state == F_EXEC && !exec_ran_r) begin
                    case (op_kind_r)
                        K_EVAL: begin
                            eval_enable <= 1'b1;
                            exec_state  <= X_RUN_EVAL;
                        end
                        K_SINE: begin
                            eval_enable <= 1'b0;
                            exec_state  <= X_RUN_SINE;
                        end
                        K_SINE_EVAL: begin
                            eval_enable <= 1'b1;
                            exec_state  <= X_RUN_SINE;
                        end
                        K_PRIM: begin
                            eval_enable <= 1'b1;
                            exec_state  <= X_RUN_PRIM;
                        end
                        K_RAW: begin
                            eval_enable <= 1'b0;
                            exec_state  <= X_RUN_RAW;
                        end
                        default: exec_state <= X_IDLE;
                    endcase
                end
            end

            X_RUN_EVAL: begin
                if (eval_segment_done) begin
                    if (op_is_kframe_r && kf_seg_nz) begin
                        // Segment boundary — stay in X_RUN_EVAL; datapath reloads.
                    end else if (hold_hi_nz || hold_remaining_nz) begin
                        // HOLD chain continues — stay in X_RUN_EVAL.
                    end else begin
                        eval_enable <= 1'b0;
                        exec_state  <= X_IDLE;
                    end
                end
                if (!global_enable) begin
                    eval_enable <= 1'b0;
                    exec_state  <= X_IDLE;
                end
            end

            X_RUN_SINE: begin
                if (sine_done) begin
                    if (op_kind_r == K_SINE_EVAL) eval_enable <= 1'b0;
                    exec_state <= X_IDLE;
                end
                if (!global_enable) begin
                    eval_enable <= 1'b0;
                    exec_state  <= X_IDLE;
                end
            end

            X_RUN_PRIM: begin
                eval_enable <= 1'b1;
                if (prim_done) begin
                    exec_state <= X_IDLE;
                end
                if (!global_enable) begin
                    eval_enable <= 1'b0;
                    exec_state  <= X_IDLE;
                end
            end

            X_RUN_RAW: begin
                if (!raw_remaining_nz) begin
                    exec_state <= X_IDLE;
                end
                if (!global_enable) begin
                    exec_state <= X_IDLE;
                end
            end

            default: exec_state <= X_IDLE;
            endcase
        end
    end

    // =========================================================================
    // Datapath block — SOLE DRIVER of eval_delta_0..5, eval_load, eval_duration,
    // eval_quintic_mode, sine_cfg_*, sine_start/chirp_start/mod_start.
    // =========================================================================
    always @(posedge clk) begin
        if (rst) begin
            eval_load             <= 1'b0;
            eval_duration         <= 16'h0;
            eval_quintic_mode     <= 1'b0;
            sine_start            <= 1'b0;
            chirp_start           <= 1'b0;
            mod_start             <= 1'b0;
            sine_cfg_phase_inc    <= 32'h0;
            sine_cfg_amplitude    <= 16'h0;
            sine_cfg_phase_offset <= 16'h0;
            sine_cfg_dc_offset    <= 16'h0;
            sine_cfg_duration     <= 16'h0;
            sine_cfg_chirp_step   <= 48'h0;
            // eval_delta_* not reset (Rule T6)
        end else begin
            eval_load   <= 1'b0;
            sine_start  <= 1'b0;
            chirp_start <= 1'b0;
            mod_start   <= 1'b0;

            // eval_delta_0
            if (d0_w_hold)   eval_delta_0 <= {word0[47:32], 48'h0};
            if (d0_w_ramp)   eval_delta_0 <= {word0[47:16], word0[15:0], 16'h0};
            if (d0_w_qui)    eval_delta_0 <= {word0[47:16], word0[15:0], idata[47:32]};
            if (d0_w_kf)     eval_delta_0 <= {word0[47:16], word0[15:0], 16'h0};
            if (d0_w_spline) eval_delta_0 <= {word0[47:16], word0[15:0], 16'h0};
            if (d0_w_mod)    eval_delta_0 <= {word1[47:16], word1[15:0], 16'h0};
            if (d0_w_kfacc)  eval_delta_0 <= d0_kf_next;

            // eval_delta_1
            if (d1_w_hold)   eval_delta_1 <= 64'h0;
            if (d1_w_ramp)   eval_delta_1 <= {idata[47:16], idata[15:0], 16'h0};
            if (d1_w_qui)    eval_delta_1 <= idata;
            if (d1_w_kf)     eval_delta_1 <= {idata[47:16], idata[15:0], 16'h0};
            if (d1_w_spline) eval_delta_1 <= {word1[47:16], word1[15:0], 16'h0};
            if (d1_w_mod)    eval_delta_1 <= {idata[47:16], idata[15:0], 16'h0};
            if (d1_w_kfacc)  eval_delta_1 <= d1_kf_next;

            // eval_delta_2
            if (d2_w_hold)   eval_delta_2 <= 64'h0;
            if (d2_w_ramp)   eval_delta_2 <= 64'h0;
            if (d2_w_spline) eval_delta_2 <= {idata[47:0], 16'h0};
            if (d2_w_qui)    eval_delta_2 <= idata;
            if (d2_w_kf)     eval_delta_2 <= {idata[47:0], 16'h0};
            if (d2_w_mod)    eval_delta_2 <= {idata[47:0], 16'h0};
            if (d2_w_kfacc)  eval_delta_2 <= eval_delta_2 + {kf_step2, 16'h0};

            // eval_delta_3
            if (d3_w_hold)   eval_delta_3 <= 64'h0;
            if (d3_w_ramp)   eval_delta_3 <= 64'h0;
            if (d3_w_spline) eval_delta_3 <= {idata[47:0], 16'h0};
            if (d3_w_qui)    eval_delta_3 <= idata;
            if (d3_w_kf)     eval_delta_3 <= {idata[47:0], 16'h0};
            if (d3_w_mod)    eval_delta_3 <= {idata[47:0], 16'h0};
            if (d3_w_kfacc)  eval_delta_3 <= eval_delta_3 + {kf_step3, 16'h0};

            // eval_delta_4/5 (QUINTIC)
            if (d4_we) eval_delta_4 <= idata;
            if (d5_we) eval_delta_5 <= idata;

            // eval_quintic_mode
            if (terminal_fwx & op_is_quintic_r) eval_quintic_mode <= 1'b1;
            if (terminal_fwx & (op_is_spline_r | op_is_ramp_r | op_is_kframe_r | op_is_mod_r)) eval_quintic_mode <= 1'b0;
            if (load_hold_now) eval_quintic_mode <= 1'b0;

            // eval_duration
            if (load_hold_now) begin
                eval_duration <= (|word0[31:16]) ? 16'hFFFF : word0[15:0];
            end
            if (terminal_fwx & op_is_ramp_r)    eval_duration <= idata[63:48];
            if (terminal_fwx & op_is_spline_r)  eval_duration <= word1[63:48];
            if (terminal_fwx & op_is_quintic_r) eval_duration <= word1[63:48];
            if (terminal_fwx & op_is_mod_r)     eval_duration <= word1[63:48];
            if (terminal_fwx & op_is_kframe_r)  eval_duration <= kf_duration;
            if (d0_w_kfacc)                     eval_duration <= kf_duration;
            // HOLD chain update: eval_duration follows next countdown value
            if (in_exec && exec_eval && eval_segment_done && !op_is_kframe_r) begin
                if (hold_hi_nz) begin
                    eval_duration <= (|hold_chain_next[31:16]) ? 16'hFFFF : hold_chain_next[15:0];
                end else if (hold_remaining_nz) begin
                    eval_duration <= hold_remaining_val[15:0];
                end
            end

            // eval_load — registered pulse (A5)
            eval_load <= load_hold_now | terminal_fwx | d0_w_kfacc |
                         (in_exec & exec_eval & eval_segment_done & !op_is_kframe_r & (hold_hi_nz | hold_remaining_nz));

            // sine_cfg_* + sine_start/chirp_start/mod_start pulses
            if (terminal_fwx & op_is_sine_r) begin
                sine_cfg_phase_inc    <= word0[31:0];
                sine_cfg_amplitude    <= word0[47:32];
                sine_cfg_duration     <= idata[63:48];
                sine_cfg_phase_offset <= idata[47:32];
                sine_cfg_dc_offset    <= idata[31:16];
                sine_start            <= 1'b1;
            end
            if (terminal_fwx & op_is_chirp_r) begin
                sine_cfg_phase_inc    <= word0[31:0];
                sine_cfg_amplitude    <= word0[47:32];
                sine_cfg_duration     <= word1[63:48];
                sine_cfg_chirp_step   <= $signed(word1[47:0]);
                sine_cfg_phase_offset <= idata[47:32];
                sine_cfg_dc_offset    <= idata[31:16];
                chirp_start           <= 1'b1;
            end
            if (terminal_fwx & op_is_mod_r) begin
                sine_cfg_phase_inc    <= word0[31:0];
                sine_cfg_phase_offset <= word0[47:32];
                mod_start             <= 1'b1;
            end
        end
    end

    // =========================================================================
    // Legacy current_state mapping (A6)
    //   F_IDLE    → 4'd0  (tb_phase08 asserts cur_state == 0)
    //   F_BRWAIT  → 4'd15 (tb_phase08 asserts cur_state == 15)
    // =========================================================================
    always @(*) begin
        case (fetch_state)
            F_IDLE:     current_state = done_r ? 4'd5 : 4'd0;
            F_FETCH:    current_state = 4'd1;
            F_DECODE:   current_state = 4'd2;
            F_LOAD:     current_state = 4'd14;
            F_FETCH_WX: begin
                case (word_ctr_r)
                    3'd0:    current_state = 4'd3;
                    3'd1:    current_state = 4'd6;
                    3'd2:    current_state = 4'd7;
                    3'd3:    current_state = 4'd8;
                    3'd4:    current_state = 4'd9;
                    3'd5:    current_state = 4'd10;
                    default: current_state = 4'd11;
                endcase
            end
            F_EXEC: begin
                case (exec_state)
                    X_RUN_EVAL: current_state = 4'd4;
                    X_RUN_SINE: current_state = 4'd4;
                    X_RUN_PRIM: current_state = 4'd13;
                    X_RUN_RAW:  current_state = 4'd12;
                    default:    current_state = 4'd5;
                endcase
            end
            F_BRWAIT:   current_state = 4'd15;
            default:    current_state = 4'd0;
        endcase
    end

endmodule
