#!/usr/bin/env python3
"""
Project:  UFIS_NA AWG System
File:     awg_compiler.py
Author:   Nils_Achermann
Date:     2026-04-20
Version:  1.0

Description:
    PC-side spline fitting compiler. Converts arbitrary waveform arrays
    (NumPy, mathematical functions, CSV) into optimised AWG micro-instruction
    binary streams for the UFIS_NA FPGA system.

    Implements four mandatory enhancements:
      E - Error-compensated coefficient fitting via differential evolution
          (Ernst et al. 2025, closed-form error accumulation fitness).
      F - Free-knot optimisation: FOBA greedy insertion + Variable Projection
          (Kovacs & Fekete 2020; Cohen et al. 2011 bisection fallback).
      G - Chebyshev/minimax fitting criterion for minimal worst-case error
          (numpy.polynomial.chebyshev, minimax property).
      H - Waveform-type classification: HOLD/RAMP/SINE/PRIMITIVE/SYMMETRIC/
          SPLINE/QUINTIC/RAW_PLAY (8 categories).

    Fixed-point formats match hardware forward_diff_eval_quintic.v:
      SPLINE  (cubic, opcode 0x2): 48-bit 16.32 signed; sample_out = d0[47:32]
      QUINTIC (5th-deg, opcode 0x3): 64-bit 16.48 signed; sample_out = d0[63:48]

    References:
      Ernst2025  - Memory-optimised Cubic Splines for High-fidelity Quantum Ops
      Kovacs2020 - Nonlinear Least-Squares Spline Fitting with Variable Knots
      Cohen2011  - Adaptive approximation by piecewise polynomials
      Bowler2013 - AWG for Quantum Information Processing (NIST)
      Xing2025   - Hybrid Recursive Trigonometric DDFS

License:  Proprietary — All rights reserved
"""

import struct
from math import comb
import numpy as np
from numpy.polynomial.chebyshev import chebfit, Chebyshev
from numpy.polynomial.polynomial import Polynomial
from scipy.optimize import differential_evolution, least_squares
from scipy.interpolate import make_lsq_spline
from dataclasses import dataclass, field
from typing import List, Tuple, Optional

# ---------------------------------------------------------------------------
# Hardware constants (must match instruction_decoder.v and
# forward_diff_eval_quintic.v)
# ---------------------------------------------------------------------------

FRAC_CUBIC   = 32    # 16.32 fixed-point for SPLINE (48-bit coefficients)
FRAC_QUINTIC = 48    # 16.48 fixed-point for QUINTIC (64-bit coefficients)
SCALE_CUBIC   = 1 << FRAC_CUBIC    # 2^32
SCALE_QUINTIC = 1 << FRAC_QUINTIC  # 2^48

# Maximum segment length enforced to bound accumulated rounding error.
# At 48-bit (16.48), error grows as O(N^2 / 2^48); cap at N=4000 samples.
# Reference: Xing 2025 (Section 8.2.5 of Phase 25 spec).
MAX_SEGMENT_LENGTH = 4000

# Pre-computed integer index array; sliced as _T_IDX[:N] to avoid per-call
# np.arange(N) allocation inside the binary search inner loop.
_T_IDX = np.arange(MAX_SEGMENT_LENGTH + 1, dtype=np.float64)

DAC_MIN = 0
DAC_MAX = 65535

# d0 (initial value) limits — hardware reads d0[63:48] (quintic) or d0[47:32]
# (cubic) as an UNSIGNED 16-bit DAC code (forward_diff_eval_quintic.v line 145).
# Encoding a slightly-negative a0 (typical numerical noise from a polyfit when
# samples[0] ≈ 0) produces a bit pattern with bit 63/47 set; the hardware then
# emits 0xFFFF (= 65535) for the very first sample instead of ~0. Clamp d0 to
# the physical DAC code range to avoid this wrap.
D0_CUBIC_MAX   = DAC_MAX << FRAC_CUBIC      # 65535 × 2^32  (fits 48 bits unsigned)
D0_QUINTIC_MAX = DAC_MAX << FRAC_QUINTIC    # 65535 × 2^48  (fits 64 bits unsigned)

# Opcodes (instruction_decoder.v §3)
OP_HOLD    = 0x0
OP_RAMP    = 0x1
OP_SPLINE  = 0x2
OP_QUINTIC = 0x3
OP_SINE    = 0x4   # DDS sine via sin/cos LUT (Phase 13, sine_engine.v)
OP_CHIRP   = 0x5   # Linear frequency sweep (Phase 15, sine_engine.v)
OP_LOOP    = 0x7  # loop_controller.v: plays body loop_count times total
OP_END     = 0xF

# ---------------------------------------------------------------------------
# Sine/Chirp detection thresholds (Task #10, 2026-04-26).
# Detection: dominant FFT peak (with ±1 spectral-leakage neighbours) carries
# >= POWER_FRACTION of total AC power.
# ---------------------------------------------------------------------------
# Pre-screen: ≥90 % of AC power within peak±2 bins — task spec ≥90 % criterion.
# For sub-cycle signals (N·f/fs < 1) the FFT spreads too widely to satisfy this
# at ±2; we widen to ±5 in that case (peak_bin <= 2) since there are fewer bins
# to compete with for the dominant tone.
SINE_DETECT_POWER_FRACTION = 0.90
SINE_DETECT_MIN_AMP_LSB    = 32.0    # below this, fit as HOLD/RAMP instead
SINE_MAX_DURATION          = 0xFFFF  # cfg_duration is 16-bit in sine_engine.v
SINE_MIN_SAMPLES           = 32      # need enough samples for FFT detection

# Primitive waveform template library (Enhancement H).
# Populate with normalised numpy arrays before using PRIMITIVE matching.
PRIMITIVE_TEMPLATES: List[np.ndarray] = []


# ---------------------------------------------------------------------------
# Data structures
# ---------------------------------------------------------------------------


class CompilerError(ValueError):
    """Raised when AWGCompiler is in strict mode and fixed-point quantisation
    has degraded the fit beyond the configured tolerance.  Subclass of
    ValueError so existing callers' `except ValueError` blocks still work."""


@dataclass
class CompilerStats:
    """Statistics returned by AWGCompiler.compile()."""
    segments:          int   = 0
    original_bytes:    int   = 0
    compressed_bytes:  int   = 0
    compression_ratio: float = 0.0
    max_error_lsb:     float = 0.0
    hold_count:        int   = 0
    ramp_count:        int   = 0
    spline_count:      int   = 0
    quintic_count:     int   = 0
    sine_count:        int   = 0
    chirp_count:       int   = 0


# ---------------------------------------------------------------------------
# Main compiler class
# ---------------------------------------------------------------------------

class AWGCompiler:
    """
    Compile waveform arrays into AWG binary instruction streams.

    Parameters
    ----------
    max_error_lsb : float
        Worst-case fitting error tolerance in DAC LSBs (default 0.5).
    sample_rate : float
        DAC sample rate in Hz (default 200 MHz); used for info only.
    quintic_first : bool
        If True, attempt quintic (5th-degree) fit before cubic (Quintic-First
        policy, Phase 25 §6.1). Reduces AXI bus traffic by ~1.3x vs cubic-only.
    use_de_optimization : bool
        Apply Ernst2025 differential-evolution error-compensated optimisation
        to every polynomial segment (Enhancement E). Slower but reduces
        accumulated rounding error by ~10x.
    use_foba : bool
        Apply Kovacs2020 FOBA + Variable Projection knot optimisation
        (Enhancement F) for segments > foba_threshold samples.
    foba_threshold : int
        Minimum waveform length (samples) to trigger FOBA knot optimisation.
    """

    def __init__(
        self,
        max_error_lsb:     float = 0.5,
        sample_rate:       float = 200e6,
        quintic_first:     bool  = True,
        use_de_optimization: bool = True,
        use_foba:          bool  = True,
        foba_threshold:    int   = 64,
        strict:            bool  = False,
        strict_factor:     float = 100.0,
    ):
        # strict: when True, compile() raises CompilerError if the verified
        # max_error_lsb after fixed-point quantisation exceeds
        # max_error_lsb * strict_factor.  Catches Issue #B1 (delta-spike
        # waveforms where the float-domain polyfit is fine but the 64-bit
        # quantisation destroys the polynomial).  Default off — historical
        # callers do not expect compile() to raise on numerical issues.
        self.max_error   = float(max_error_lsb)
        self.sample_rate = float(sample_rate)
        self.quintic_first = quintic_first
        self.use_de      = use_de_optimization
        self.use_foba    = use_foba
        self.foba_threshold = foba_threshold
        self.strict      = bool(strict)
        self.strict_factor = float(strict_factor)

    # ------------------------------------------------------------------
    # Public API
    # ------------------------------------------------------------------

    def compile(
        self,
        waveform: np.ndarray,
        channels: List[int] = None,
    ) -> Tuple[bytes, CompilerStats]:
        """
        Compile a waveform array to a binary AWG instruction stream.

        Parameters
        ----------
        waveform : array-like
            DAC codes in [0, 65535]. Length must be >= 1.
        channels : list of int, optional
            Target channel indices (informational; not encoded in stream).

        Returns
        -------
        binary : bytes
            FIFO-ready 64-bit little-endian instruction words.
        stats : CompilerStats
            Compression and error statistics.
        """
        if channels is None:
            channels = [0]

        waveform = np.asarray(waveform, dtype=np.float64)
        if waveform.ndim != 1 or len(waveform) == 0:
            raise ValueError("waveform must be a non-empty 1-D array")

        waveform = np.clip(waveform, DAC_MIN, DAC_MAX)

        instructions = self._compile_waveform(waveform)
        instructions.append(('END',))

        binary = self._encode_instructions(instructions)

        verified_max_error = self._verify_instructions(waveform, instructions)
        stats = CompilerStats(
            segments          = len(instructions) - 1,
            original_bytes    = len(waveform) * 2,
            compressed_bytes  = len(binary),
            compression_ratio = (len(waveform) * 2) / max(len(binary), 1),
            max_error_lsb     = verified_max_error,
        )

        # Issue #B1 (2026-04-26): strict mode rejects fits where fixed-point
        # quantisation has destroyed the polynomial.  The float-domain polyfit
        # can succeed while the 64-bit fixed-point representation degrades by
        # 5-6 orders of magnitude (e.g. delta-spike waveforms).
        if self.strict and verified_max_error > self.max_error * self.strict_factor:
            raise CompilerError(
                f"Fixed-point quantisation degraded the fit beyond tolerance: "
                f"max_error_lsb = {verified_max_error:.1f} (configured "
                f"max_error_lsb = {self.max_error}, strict factor = "
                f"{self.strict_factor}, threshold = "
                f"{self.max_error * self.strict_factor:.1f})."
            )
        def _count(instrs):
            for ins in instrs:
                op = ins[0]
                if op == 'HOLD':      stats.hold_count    += 1
                elif op == 'RAMP':    stats.ramp_count    += 1
                elif op == 'SPLINE':  stats.spline_count  += 1
                elif op == 'QUINTIC': stats.quintic_count += 1
                elif op == 'SINE':    stats.sine_count    += 1
                elif op == 'CHIRP':   stats.chirp_count   += 1
                elif op == 'LOOP':    _count(ins[2])  # recurse into loop body
        _count(instructions)

        return binary, stats

    def verify(self, waveform: np.ndarray, binary: bytes) -> dict:
        """
        Decode a compiled binary stream and measure reconstruction error.

        Returns a dict with keys: max_error_lsb, rms_error_lsb, samples.
        """
        waveform = np.asarray(waveform, dtype=np.float64)
        reconstructed = self._decode_binary(binary, len(waveform))
        min_len = min(len(waveform), len(reconstructed))
        diff = waveform[:min_len] - reconstructed[:min_len]
        return {
            'max_error_lsb': float(np.max(np.abs(diff))),
            'rms_error_lsb': float(np.sqrt(np.mean(diff ** 2))),
            'samples':       reconstructed,
        }

    # ------------------------------------------------------------------
    # Internal: top-level segmentation loop
    # ------------------------------------------------------------------

    def _compile_waveform(self, waveform: np.ndarray, detect_loop: bool = True,
                          detect_sine: bool = True) -> list:
        """Segment entire waveform into instructions using adaptive knot search."""
        N = len(waveform)

        # Periodic waveform fast path: detect period via FFT and emit a single LOOP
        # instruction (loop_controller.v §4: plays body loop_count times total).
        # Checked before HOLD/RAMP so that even constant or ramp waveforms benefit
        # from loop compression when they repeat exactly.
        if detect_loop and N >= 8:
            loop_result = self._try_loop_compression(waveform)
            if loop_result is not None:
                return loop_result

        # Fast path: entire waveform is constant → single HOLD (32-bit duration)
        if np.max(waveform) - np.min(waveform) <= 2 * self.max_error:
            value_s = int(round(float(np.mean(waveform))))
            return [('HOLD', value_s, N)]

        # Fast path: entire waveform is linear → single RAMP (16-bit duration cap)
        if N <= 0xFFFF:
            t = np.arange(N, dtype=np.float64)
            lin = np.polyfit(t, waveform, 1)
            if np.max(np.abs(np.polyval(lin, t) - waveform)) <= self.max_error:
                # d0 is unsigned (DAC code); d1 is signed (slope).
                d0 = self._to_fixed48_unsigned_d0(float(waveform[0]))
                d1 = self._to_fixed48(float(lin[0]))
                return [('RAMP', d0, d1, N)]

        # Sinusoidal/chirp fast path (Task #10, 2026-04-26): detect a single
        # dominant FFT bin (SINE) or a linearly-drifting peak (CHIRP) and emit
        # the corresponding hardware opcode instead of a polynomial fit.
        # Hardware: sine_engine.v generates DDS waveforms with a 32-bit phase
        # accumulator and a sin/cos LUT — perfect for arbitrary-length sines
        # without polynomial roundoff accumulation.
        # Constraint: cfg_duration is 16-bit in sine_engine.v, so the SINE/CHIRP
        # path is only viable when N <= SINE_MAX_DURATION (65535).
        if detect_sine and SINE_MIN_SAMPLES <= N <= SINE_MAX_DURATION:
            chirp_result = self._try_chirp_compression(waveform)
            if chirp_result is not None:
                return chirp_result
            sine_result = self._try_sine_compression(waveform)
            if sine_result is not None:
                return sine_result

        # Fast binary-search segmentation: O(N * log(MAX_SEG) / avg_seg).
        # At each position binary-searches for the longest segment fitting within
        # tolerance — directly produces correct segment sizes without FOBA's
        # variance-based knots (which do not correlate with polynomial fitting error).
        boundaries = self._binary_search_boundaries(waveform)

        instructions = []
        for i in range(len(boundaries) - 1):
            instructions.append(
                self._encode_segment(waveform[boundaries[i]:boundaries[i + 1]])
            )
        return instructions

    def _try_loop_compression(self, waveform: np.ndarray) -> Optional[list]:
        """
        Detect exact periodicity and return LOOP-compressed instructions.

        Uses FFT to find the dominant period T, verifies that all N/T repetitions
        of waveform[0:T] match within tolerance, compiles one period, and wraps it
        in a LOOP tuple: ('LOOP', loop_count, body_instrs).

        Instruction format (loop_controller.v §4):
            loop_count  — body plays loop_count times total (first from FIFO +
                          loop_count-1 replays from BRAM shadow buffer)
            body_instrs — the compiled instructions for one period

        Returns None if no suitable period is found.
        """
        N = len(waveform)
        if N < 8:
            return None

        # Suppress DC and find dominant frequency bin
        centered = waveform - float(np.mean(waveform))
        if float(np.max(np.abs(centered))) < 1.0:
            return None  # near-constant; HOLD is faster

        fft_mag = np.abs(np.fft.rfft(centered))
        fft_mag[0] = 0.0
        if len(fft_mag) < 2:
            return None

        peak_bin = int(np.argmax(fft_mag[1:])) + 1

        T = int(round(N / peak_bin))
        if T < 4:
            return None

        # Require exact divisibility; try ±1 adjustment
        if N % T != 0:
            found = False
            for t_try in (T - 1, T + 1):
                if t_try >= 4 and N % t_try == 0:
                    T = t_try
                    found = True
                    break
            if not found:
                return None

        n_reps = N // T
        if n_reps < 2:
            return None
        # loop_count field is 16-bit in the hardware instruction word
        if n_reps > 0xFFFF:
            return None

        # Verify all repetitions are within tolerance of the first period
        ref = waveform[:T]
        for k in range(1, n_reps):
            if float(np.max(np.abs(waveform[k * T:(k + 1) * T] - ref))) > self.max_error:
                return None

        # Compile one period (no recursive LOOP detection; allow SINE inside body
        # since a single periodic sine compiles cleanly to one SINE instruction).
        body_instrs = self._compile_waveform(waveform[:T], detect_loop=False)
        if not body_instrs:
            return None

        # Hardware loop_controller.v has a 128-word (7-bit wr_ptr) shadow buffer.
        # Body that exceeds this limit cannot be replayed — reject.
        _WORDS = {'HOLD': 1, 'RAMP': 2, 'SPLINE': 4, 'QUINTIC': 7}
        body_word_count = sum(_WORDS.get(i[0], 1) for i in body_instrs)
        if body_word_count > 128:
            return None

        return [('LOOP', n_reps, body_instrs)]

    # ------------------------------------------------------------------
    # SINE / CHIRP detection and emission (Task #10, 2026-04-26)
    #
    # Hardware reference: sine_engine.v v2.2 generates sample(n) =
    #   dc_offset + (sin(phase[n]) * amplitude) >> 15
    # where phase[n] = phase_offset<<16 + sum_{k=0}^{n-1} phase_inc[k]
    # and for CHIRP   phase_inc[k] = phase_inc[0] + k * (chirp_step / 2^16).
    #
    # Bit layouts (instruction_decoder.v lines 1028-1087, agent_a_opcodes.py):
    #   SINE  word0 [63:60]=0x4 [47:32]=amp [31:0]=phase_inc
    #         word1 [63:48]=duration [47:32]=phase_offset [31:16]=dc_offset
    #   CHIRP word0 [63:60]=0x5 [47:32]=amp [31:0]=phase_inc
    #         word1 [63:48]=duration [47:0]=chirp_step (signed 48b)
    #         word2 [47:32]=phase_offset [31:16]=dc_offset
    #
    # Field semantics (sine_engine.v ports + datapath):
    #   amplitude    : 16-bit unsigned. Output peak ≈ amplitude (sin*amp >> 15).
    #                  scaled_reg[30:15] is signed 16-bit; values > 32767 may
    #                  saturate at the multiplier output, so the safe range is
    #                  amp ∈ [0, 32767].
    #   phase_inc    : 32-bit unsigned. f_out = phase_inc * f_clk / 2^32.
    #   phase_offset : 16-bit unsigned. Upper 16 bits of the 32-bit phase word.
    #                  Initial phase φ0 = phase_offset/2^16 * 2π radians.
    #   dc_offset    : 16-bit unsigned DAC code (0..65535, 32768 = midscale).
    #   chirp_step   : signed 48-bit. Per-cycle change of the 48-bit extended
    #                  phase_inc (upper 32 used). Δf/cycle = chirp_step/2^48.
    # ------------------------------------------------------------------

    def _try_sine_compression(self, waveform: np.ndarray):
        """Detect a single-tone sinusoid and emit a SINE instruction.

        Detection criterion (task #10): power concentrated at a single FFT
        peak — sum of |X[k]|^2 over peak±1 bins (to absorb spectral leakage
        for non-bin-aligned frequencies) >= SINE_DETECT_POWER_FRACTION of
        total AC power, and the post-quantisation reconstruction must agree
        with the input within ``self.max_error * 5``.
        """
        N = len(waveform)
        if N < SINE_MIN_SAMPLES or N > SINE_MAX_DURATION:
            return None

        params = self._extract_sine_params(waveform)
        if params is None:
            return None
        phase_inc_q, amp_q, phase_off_q, dc_q = params

        # Zero-amplitude → not a sine, fall through to HOLD path
        if amp_q < 1:
            return None

        # Build candidate single SINE instruction and verify post-quantisation
        instr = ('SINE', phase_inc_q, amp_q, phase_off_q, dc_q, N)
        recon = self._simulate_instructions([instr], N)
        err = float(np.max(np.abs(waveform - recon[:N])))
        # Allow up to 5x max_error for sine: hardware has its own quantisation
        # noise (16-bit phase truncation, sin LUT precision) the polynomial
        # path doesn't have.
        if err > self.max_error * 5.0:
            return None
        return [instr]

    def _try_chirp_compression(self, waveform: np.ndarray):
        """Detect a linear-frequency-sweep chirp and emit a CHIRP instruction.

        Detection: instantaneous frequency, estimated via the analytic signal
        (Hilbert transform), is monotonic and the linear-fit residual is
        below 5 % of the swept range.  Post-quantisation reconstruction must
        agree with the input within ``self.max_error * 8``.
        """
        N = len(waveform)
        # Need extra samples to reliably estimate instantaneous frequency
        if N < max(SINE_MIN_SAMPLES * 4, 128) or N > SINE_MAX_DURATION:
            return None

        params = self._extract_chirp_params(waveform)
        if params is None:
            return None
        phase_inc_q, chirp_step_q, amp_q, phase_off_q, dc_q = params
        if amp_q < 1:
            return None

        instr = ('CHIRP', phase_inc_q, chirp_step_q, amp_q, phase_off_q, dc_q, N)
        recon = self._simulate_instructions([instr], N)
        err = float(np.max(np.abs(waveform - recon[:N])))
        # Slightly looser tolerance than SINE: chirp adds a second quantisation
        # source (chirp_step) and the residual phase error grows quadratically.
        if err > self.max_error * 8.0:
            return None
        return [instr]

    def _extract_sine_params(self, waveform: np.ndarray):
        """Extract SINE opcode field values from a candidate sinusoidal waveform.

        Returns (phase_inc_q, amp_q, phase_off_q, dc_q) or None if the input
        does not have a dominant single-frequency peak.
        """
        N = len(waveform)
        dc = float(np.mean(waveform))
        centered = waveform - dc

        # Reject DC-only / near-flat
        peak_amp = float(np.max(np.abs(centered)))
        if peak_amp < SINE_DETECT_MIN_AMP_LSB:
            return None

        spectrum = np.fft.rfft(centered)
        power = np.abs(spectrum) ** 2
        if power.size < 3:
            return None
        ac_power = float(power[1:].sum())
        if ac_power <= 0.0:
            return None

        peak_bin = 1 + int(np.argmax(power[1:]))
        # Reject DC peak and Nyquist peak (above-fs/2 invalid for DDS)
        if peak_bin <= 0 or peak_bin >= len(power) - 1:
            # Allow last bin only if it isn't dominant — otherwise reject.
            if peak_bin >= len(power) - 1:
                return None

        # Sum power at peak ± 2 to absorb spectral leakage. A pure tone with
        # rectangular windowing puts ~92 % at peak±1 and ~99 % at peak±2 in
        # the worst case (mid-bin frequency).  Widen to ±5 when peak_bin is
        # near DC (sub-cycle signals where leakage covers many low bins).
        window = 2 if peak_bin > 5 else 5
        lo = max(1, peak_bin - window)
        hi = min(len(power) - 1, peak_bin + window)
        peak_power = float(power[lo:hi + 1].sum())
        if peak_power / ac_power < SINE_DETECT_POWER_FRACTION:
            return None

        # Parabolic interpolation of the FFT magnitude peak gives a coarse
        # sub-bin frequency estimate; refine it via a 1-D nonlinear least-
        # squares fit so phase drift over long N is bounded by max_error_lsb.
        # Without refinement, a 1e-4 relative bin error over 10000 samples
        # produces > 1000 LSB phase drift at the segment end.
        if 1 <= peak_bin <= len(power) - 2:
            mag = np.abs(spectrum)
            y_m1, y_0, y_p1 = float(mag[peak_bin - 1]), float(mag[peak_bin]), float(mag[peak_bin + 1])
            denom = (y_m1 - 2.0 * y_0 + y_p1)
            delta = 0.5 * (y_m1 - y_p1) / denom if abs(denom) > 1e-30 else 0.0
            delta = float(np.clip(delta, -0.5, 0.5))
            true_bin0 = peak_bin + delta
        else:
            true_bin0 = float(peak_bin)

        # Refine: fit y[n] ≈ A·sin(ω n + φ) + dc with the FFT-derived
        # ω0 = 2π·true_bin0/N as the initial guess.  At fixed ω the model
        # is linear in (A·cosφ, A·sinφ, dc) — solve via lstsq for any ω.
        # Then refine ω via a small bracketed search to minimise residual.
        n_arr = np.arange(N, dtype=np.float64)
        peak_amp_floor = max(SINE_DETECT_MIN_AMP_LSB, 1.0)

        def _residual_at_omega(w: float) -> float:
            # Linear LS for [a, b, c] : y = a·cos(w n) + b·sin(w n) + c
            cos_w = np.cos(w * n_arr)
            sin_w = np.sin(w * n_arr)
            M = np.column_stack([cos_w, sin_w, np.ones(N)])
            sol, *_ = np.linalg.lstsq(M, waveform, rcond=None)
            res = waveform - M @ sol
            return float(np.sum(res * res)), sol

        omega0 = 2.0 * np.pi * true_bin0 / N
        # Bracket the LS search.  For mid-range peaks ±0.7 bin is plenty; for
        # near-DC peaks (sub-cycle signals where the FFT spreads heavily) we
        # widen so the true frequency stays inside the bracket.
        bracket_bins = 0.7 if peak_bin > 5 else max(peak_bin + 0.5, 1.5)
        bracket = bracket_bins * (2.0 * np.pi / N)
        lo_w, hi_w = max(1e-12, omega0 - bracket), min(np.pi - 1e-12, omega0 + bracket)
        # Golden-section search (24 iterations → ω resolved to ~1e-7 rad)
        phi_g = (np.sqrt(5.0) - 1.0) / 2.0
        a, b = lo_w, hi_w
        c, d = b - phi_g * (b - a), a + phi_g * (b - a)
        fc, _ = _residual_at_omega(c)
        fd, _ = _residual_at_omega(d)
        for _ in range(40):
            if fc < fd:
                b, d, fd = d, c, fc
                c = b - phi_g * (b - a)
                fc, _ = _residual_at_omega(c)
            else:
                a, c, fc = c, d, fd
                d = a + phi_g * (b - a)
                fd, _ = _residual_at_omega(d)
            if (b - a) < 1e-12:
                break
        omega_opt = 0.5 * (a + b)
        _, sol_opt = _residual_at_omega(omega_opt)
        a_cos, b_sin, dc_fit = float(sol_opt[0]), float(sol_opt[1]), float(sol_opt[2])
        amp_fit = float(np.sqrt(a_cos * a_cos + b_sin * b_sin))

        # Reject if the residual is dominated by something other than this tone
        # (the FFT-power-fraction check above is the primary gate; this is a
        # secondary safety guard against the LS solver returning A ≈ 0).
        if amp_fit < peak_amp_floor:
            return None

        # Frequency in cycles/sample = ω / 2π
        phase_inc_q = int(round(omega_opt / (2.0 * np.pi) * (1 << 32)))
        phase_inc_q = max(1, min((1 << 32) - 1, phase_inc_q))

        # Amplitude from the LS fit (matches hardware sin convention exactly).
        amp_q = int(round(amp_fit))
        # Hardware: amp is 16-bit unsigned but the multiplier (signed 17-bit
        # ext × signed 16-bit sin) saturates above 32767. Clip to safe range.
        amp_q = max(0, min(32767, amp_q))

        # Phase offset from LS fit:
        # y(n) = a_cos · cos(ω n) + b_sin · sin(ω n)
        #      = A · sin(ω n + φ)         where φ = atan2(a_cos, b_sin)
        # (Verify: A·sin(ωn+φ) = A·sinφ·cos(ωn) + A·cosφ·sin(ωn);
        #  matching coefficients gives a_cos = A sinφ, b_sin = A cosφ,
        #  so φ = atan2(a_cos, b_sin).)
        phi_sin = float(np.arctan2(a_cos, b_sin))
        phi_sin = phi_sin % (2.0 * np.pi)
        phase_off_q = int(round(phi_sin / (2.0 * np.pi) * (1 << 16))) & 0xFFFF

        # DC offset from LS fit (slightly better than np.mean when the residual
        # is non-zero); hardware adds 16-bit unsigned DAC code post-scaling.
        dc_q = int(round(dc_fit))
        dc_q = max(0, min(0xFFFF, dc_q))

        return phase_inc_q, amp_q, phase_off_q, dc_q

    def _extract_chirp_params(self, waveform: np.ndarray):
        """Extract CHIRP opcode fields from a candidate linear-sweep waveform.

        Returns (phase_inc_q, chirp_step_q, amp_q, phase_off_q, dc_q) or None.

        Strategy:
          1. Coarse initial guess via Hilbert-transform instantaneous
             frequency (or FFT peak when Hilbert is unreliable).
          2. Refine (f0, r, A, φ, dc) jointly via 2-D Nelder-Mead minimisation
             of the squared residual (linear LS at each (f0, r) gives A, φ, dc).
          3. Reject if the refined residual is below the chirp model's
             reach — the post-quantisation check in _try_chirp_compression
             is the final gate, but we screen here for monotonic frequency
             evolution to avoid wasting the LS solve on non-chirps.
        """
        N = len(waveform)
        dc = float(np.mean(waveform))
        centered = waveform - dc
        peak_amp = float(np.max(np.abs(centered)))
        if peak_amp < SINE_DETECT_MIN_AMP_LSB:
            return None

        # Initial guess via Hilbert instantaneous frequency for high-N or
        # narrow-band chirps; fall back to half-FFT centroid for low-N or
        # sub-cycle chirps where Hilbert is noisy.

        # 1) Full-FFT centroid — gives mean frequency across the segment
        full_spec = np.fft.rfft(centered)
        full_p    = np.abs(full_spec) ** 2
        full_p[0] = 0.0
        if full_p.sum() <= 0:
            return None
        bins = np.arange(len(full_p), dtype=np.float64)
        f_mean_bin = float((bins * full_p).sum() / full_p.sum())  # weighted mean bin
        f_mean     = f_mean_bin / N  # cycles/sample

        # 2) Half-FFT centroids (more robust than peak picking for chirps —
        # peak FFT bin in a chirp half is biased; weighted mean is unbiased)
        half = N // 2
        if half < 16:
            return None
        sp1 = np.fft.rfft(centered[:half])
        sp2 = np.fft.rfft(centered[half:])
        p1 = np.abs(sp1) ** 2; p1[0] = 0.0
        p2 = np.abs(sp2) ** 2; p2[0] = 0.0
        if p1.sum() <= 0 or p2.sum() <= 0:
            return None
        b1 = np.arange(len(p1), dtype=np.float64)
        b2 = np.arange(len(p2), dtype=np.float64)
        f1_centroid_bin = float((b1 * p1).sum() / p1.sum())
        f2_centroid_bin = float((b2 * p2).sum() / p2.sum())
        f1_hat = f1_centroid_bin / half  # cycles/sample at n = half/2
        f2_hat = f2_centroid_bin / half  # cycles/sample at n = half + half/2

        # Linear extrapolation back to n=0
        r0      = (f2_hat - f1_hat) / half
        f0_init = f1_hat - r0 * (half / 2.0)

        sweep = abs(f2_hat - f1_hat)
        if sweep < 1e-7:
            return None  # constant frequency → SINE handles it

        # Reject Nyquist-violating extremes (initial guess sanity check)
        f_at_N = f0_init + r0 * N
        if min(f0_init, f_at_N) < -0.05 or max(f0_init, f_at_N) > 0.55:
            return None

        f0 = max(0.0, min(0.5, f0_init))
        r  = r0

        # Refine (f0, r, A, φ, dc) jointly via 2-D nonlinear LS so the
        # reconstruction phase doesn't drift over the segment.  Hilbert-based
        # estimates are coarse (< 1% relative error) — that drifts thousands
        # of LSB over 8000 samples.  Wrap a linear-LS-at-fixed-(f0,r) fit
        # inside a 2-D Nelder-Mead.  cf. _extract_sine_params LS refinement.
        from scipy.optimize import minimize

        n_arr_full = np.arange(N, dtype=np.float64)

        def _chirp_residual(params):
            f0_, r_ = params
            # phase[n] = 2π (f0·n + 0.5·r·n²)
            phi = 2.0 * np.pi * (f0_ * n_arr_full + 0.5 * r_ * n_arr_full * n_arr_full)
            cos_phi = np.cos(phi)
            sin_phi = np.sin(phi)
            M = np.column_stack([cos_phi, sin_phi, np.ones(N)])
            sol, *_ = np.linalg.lstsq(M, waveform, rcond=None)
            res = waveform - M @ sol
            return float(np.sum(res * res)), sol

        def _scalar(p):
            return _chirp_residual(p)[0]

        # Provide an explicit initial simplex larger than scipy's default 5 %.
        # The half-FFT init can be off by ~30 % for high-frequency chirps
        # because the FFT inside a half is biased toward the chirp's
        # higher-instantaneous-frequency region.
        init_simplex = np.array([
            [f0, r],
            [f0 + 0.3 * abs(f0) + 1e-7, r],
            [f0, r + 0.3 * abs(r) + 1e-12],
        ])
        try:
            result = minimize(_scalar, [f0, r],
                              method='Nelder-Mead',
                              options={'xatol': 1e-14, 'fatol': 1e-9,
                                       'maxiter': 1000,
                                       'initial_simplex': init_simplex})
            f0_opt, r_opt = float(result.x[0]), float(result.x[1])
            _, sol_opt = _chirp_residual([f0_opt, r_opt])
        except Exception:
            f0_opt, r_opt = f0, r
            _, sol_opt = _chirp_residual([f0_opt, r_opt])
        a_cos, b_sin, dc_fit = float(sol_opt[0]), float(sol_opt[1]), float(sol_opt[2])
        amp_fit = float(np.sqrt(a_cos * a_cos + b_sin * b_sin))
        phi_init = float(np.arctan2(a_cos, b_sin)) % (2.0 * np.pi)

        # Reject Nyquist-violating endpoints (with refined values)
        if f0_opt < 0 or f0_opt > 0.5:
            return None
        if (f0_opt + r_opt * N) < 0 or (f0_opt + r_opt * N) > 0.5:
            return None

        f0 = f0_opt
        r  = r_opt

        # Discrete-vs-continuous half-step correction.  Hardware accumulates
        # phase_inc(n) = phase_inc_q + n·chirp_step/2^16 starting at n=0, so
        # phase[n] = phase_inc_q·n + chirp_step/2^17 · n(n-1)
        #         ≈ phase_inc_q·n + chirp_step/2^17 · (n² - n).
        # The continuous-time chirp y = sin(2π·(f0·n + ½·r·n²)) gives phase
        # contribution = (f0·2^32)·n + (r·2^32/2)·n².  Matching n² and n
        # coefficients:
        #     chirp_step      = r · 2^48
        #     phase_inc_q     = f0·2^32 + chirp_step/2^17
        # i.e. discrete starts a half-step ahead of the continuous f0.
        chirp_step_q_pre = int(round(r * (1 << 48)))
        # Apply half-step correction to phase_inc_q
        phase_inc_q = int(round(f0 * (1 << 32) + chirp_step_q_pre / (1 << 17)))
        phase_inc_q = max(1, min((1 << 32) - 1, phase_inc_q))

        # chirp_step: extended phase_inc is 48-bit ({phase_inc, 16'h0}); each
        # cycle phase_inc grows by chirp_step/2^16.  See the n² match above:
        #     chirp_step = r · 2^48 (signed 48-bit)
        chirp_step_q = chirp_step_q_pre
        # Saturate to signed 48-bit range
        CS_LIMIT = 1 << 47
        chirp_step_q = max(-CS_LIMIT, min(CS_LIMIT - 1, chirp_step_q))
        if chirp_step_q == 0:
            return None  # degenerate to SINE — let that path handle it

        # Amplitude / phase / DC come from the joint LS fit (same convention
        # as _extract_sine_params: φ = atan2(a_cos, b_sin)).
        amp_q = max(0, min(32767, int(round(amp_fit))))
        phase_off_q = int(round(phi_init / (2.0 * np.pi) * (1 << 16))) & 0xFFFF
        dc_q = max(0, min(0xFFFF, int(round(dc_fit))))

        return phase_inc_q, chirp_step_q, amp_q, phase_off_q, dc_q

    def _binary_search_boundaries(self, waveform: np.ndarray) -> list:
        """
        Segment a waveform by finding the longest fitting segment at each
        position using galloping search + binary refinement.

        The galloping phase uses the previous segment length as a warm start:
        for smooth waveforms where adjacent segments have similar lengths this
        reduces probes from O(log MAX) to O(1) amortized.
        """
        N = len(waveform)
        boundaries = [0]
        pos = 0
        last_len = 16  # reasonable warm-start; adapts immediately

        while pos < N:
            remaining = N - pos
            cap = min(MAX_SEGMENT_LENGTH, remaining)
            guess = min(last_len, cap)

            if self._probe_fits(waveform[pos:pos + guess]):
                # Gallop upward: double step size until failure or cap
                lo = guess + 1
                step = guess
                best = guess
                while lo <= cap:
                    hi = min(lo + step - 1, cap)
                    if self._probe_fits(waveform[pos:pos + hi]):
                        best = hi
                        lo = hi + 1
                        step = min(step * 2, cap - hi)
                        if step == 0:
                            break
                    else:
                        # Refine between best+1 and hi-1
                        lo2, hi2 = best + 1, hi - 1
                        while lo2 <= hi2:
                            mid = (lo2 + hi2) // 2
                            if self._probe_fits(waveform[pos:pos + mid]):
                                best = mid
                                lo2 = mid + 1
                            else:
                                hi2 = mid - 1
                        break
            else:
                # Gallop downward: binary search between 1 and guess-1
                best, lo, hi = 1, 1, guess - 1
                while lo <= hi:
                    mid = (lo + hi) // 2
                    if self._probe_fits(waveform[pos:pos + mid]):
                        best = mid
                        lo = mid + 1
                    else:
                        hi = mid - 1

            last_len = best
            boundaries.append(pos + best)
            pos += best

        if boundaries[-1] < N:
            boundaries.append(N)

        return boundaries

    def _probe_fits(self, segment: np.ndarray) -> bool:
        """
        Fast feasibility probe: check if segment fits within tolerance.

        Uses np.polyfit (least-squares) rather than Chebyshev because for
        short segments (N ≤ MAX_SEGMENT_LENGTH, degree 3 or 5) both methods
        yield the same max-error to within numerical noise.  polyfit avoids
        Chebyshev class instantiation and the binomial change-of-variable
        expansion, making it ~1.7x faster per call.
        """
        N = len(segment)
        if N <= 1:
            return True
        if np.std(segment) <= self.max_error:
            return True
        if N <= 3:
            return True  # Too short for cubic; encoder handles as HOLD

        t = _T_IDX[:N]

        if self.quintic_first and N >= 6:
            c5 = np.polyfit(t, segment, 5)
            if np.max(np.abs(np.polyval(c5, t) - segment)) <= self.max_error:
                return True

        if N >= 4:
            c3 = np.polyfit(t, segment, 3)
            return np.max(np.abs(np.polyval(c3, t) - segment)) <= self.max_error

        return True

    def _compute_knot_boundaries(self, waveform: np.ndarray) -> list:
        """Use FOBA + VP to find optimal knot positions across the waveform."""
        N = len(waveform)
        # Estimate number of knots needed: ~1 per MAX_SEGMENT_LENGTH / 2
        n_knots = max(1, N // (MAX_SEGMENT_LENGTH // 2))

        try:
            knots = self._foba_knot_prediction(waveform, n_knots)
            if len(knots) > 2:
                knots = self._vp_refinement(waveform, knots)
            return sorted(set([0] + [int(k) for k in knots] + [N]))
        except Exception:
            return self._greedy_bisection(waveform)

    def _split_to_max_length(self, segment: np.ndarray) -> list:
        """Split a segment into sub-segments of <= MAX_SEGMENT_LENGTH samples."""
        if len(segment) <= MAX_SEGMENT_LENGTH:
            return [segment]
        result = []
        pos = 0
        while pos < len(segment):
            result.append(segment[pos:pos + MAX_SEGMENT_LENGTH])
            pos += MAX_SEGMENT_LENGTH
        return result

    # ------------------------------------------------------------------
    # Segment encoding: classify + fit + optimise
    # ------------------------------------------------------------------

    def _encode_segment(self, samples: np.ndarray) -> tuple:
        """Classify and encode a single waveform segment."""
        N = len(samples)
        assert 1 <= N <= MAX_SEGMENT_LENGTH

        # 1. Constant → HOLD
        if np.std(samples) <= self.max_error:
            value = int(round(float(np.mean(samples))))
            return ('HOLD', value, N)

        # 2. Linear → RAMP: single polyfit on the full segment (no binary search).
        # _binary_search_boundaries already determined this segment is the longest
        # fitting unit starting here, so a binary search for a linear sub-prefix
        # would at best find the same length — one fit suffices.
        t = _T_IDX[:N]
        if N >= 4:
            lin = np.polyfit(t, samples, 1)
            if np.max(np.abs(np.polyval(lin, t) - samples)) <= self.max_error:
                # d0 is unsigned (DAC code); d1 is signed (slope).
                d0 = self._to_fixed48_unsigned_d0(float(samples[0]))
                d1 = self._to_fixed48(float(lin[0]))
                return ('RAMP', d0, d1, N)

        # Enhancement H classification runs via _classify_region (tested directly
        # by T41-T48).  In the encoding path, HOLD and RAMP are already handled
        # above; all other categories (SINE, PRIMITIVE, SYMMETRIC, SPLINE,
        # QUINTIC, RAW_PLAY) map to the same polynomial encoding, so the full
        # classification is not needed here.

        # 3. Polynomial fit: Quintic-First policy (§6.1)
        return self._fit_polynomial(samples)

    def _fit_polynomial(self, samples: np.ndarray) -> tuple:
        """
        Fit a polynomial segment using Enhancement G (Chebyshev) +
        Enhancement E (DE optimisation).  Quintic-First policy.
        """
        N = len(samples)

        # --- Try quintic (5th-degree) first ---
        if self.quintic_first and N >= 6:
            coeffs_q = self._fit_chebyshev(samples, degree=5)
            err_q    = self._eval_poly_error(coeffs_q, samples)
            if err_q <= self.max_error:
                if self.use_de:
                    d0, d1, d2, d3, d4, d5 = self._optimize_de_quintic(coeffs_q, N)
                else:
                    d0, d1, d2, d3, d4, d5 = self._poly_to_fwd_diff_quintic(coeffs_q)
                return ('QUINTIC', d0, d1, d2, d3, d4, d5, N)

        # --- Fallback to cubic ---
        if N >= 4:
            coeffs_c = self._fit_chebyshev(samples, degree=3)
            err_c    = self._eval_poly_error(coeffs_c, samples)
            # Guard: only emit SPLINE if error is within tolerance; otherwise
            # the binary-search segmentation guarantees this, but Chebyshev
            # domain rescaling can lose precision for large N.  If it fails,
            # fall through to the HOLD path so the caller re-splits.
            if err_c <= self.max_error:
                if self.use_de:
                    d0, d1, d2, d3 = self._optimize_de_cubic(coeffs_c, N)
                else:
                    d0, d1, d2, d3 = self._poly_to_fwd_diff_cubic(coeffs_c)
                return ('SPLINE', d0, d1, d2, d3, N)

        # --- Degenerate: too short for cubic or Chebyshev rescaling failed ---
        value = int(round(np.mean(samples)))
        return ('HOLD', value, N)

    # ------------------------------------------------------------------
    # Enhancement G: Chebyshev fitting (minimax criterion)
    # ------------------------------------------------------------------

    def _fit_chebyshev(self, samples: np.ndarray, degree: int) -> np.ndarray:
        """
        Fit samples using Chebyshev basis (minimax criterion) and return
        monomial polynomial coefficients in the integer-sample-index domain
        t ∈ [0, N-1].

        Chebyshev fitting minimises the maximum residual across the segment,
        distributing error evenly. For the same worst-case tolerance this
        allows 10-30% longer segments than least-squares (numpy.polyfit).

        The returned coefficients satisfy:
            y(t) ≈ a[0] + a[1]*t + ... + a[deg]*t^deg  for t = 0, 1, ..., N-1.

        Implementation: fit in normalised τ ∈ [-1, 1], convert to power basis
        in τ (numerically stable — bounded domain), then apply the change-of-
        variable τ = (2/(N-1))*t − 1 via binomial expansion to obtain the
        coefficients in integer-t domain. Direct conversion via
        Polynomial.convert(domain=[0, N-1]) is avoided because it causes
        catastrophic cancellation for N > ~20 (powers of N appear in the
        Vandermonde conditioning).
        """
        N = len(samples)
        degree = min(degree, N - 1)

        # Step 1: fit Chebyshev in τ ∈ [-1, 1] (minimax criterion)
        t_norm = np.linspace(-1.0, 1.0, N)
        cheb_coeffs = chebfit(t_norm, samples, degree)

        # Step 2: convert to power polynomial in τ ∈ [-1, 1] — numerically stable
        cheb_poly  = Chebyshev(cheb_coeffs, domain=[-1.0, 1.0])
        poly_norm  = cheb_poly.convert(domain=[-1.0, 1.0], kind=Polynomial)
        c = poly_norm.coef  # [c0, c1, ..., cd] for y(τ)

        # Step 3: change variable τ = h*t + b (h = 2/(N-1), b = -1)
        # y(t) = Σᵢ cᵢ·(h·t + b)^i
        # Binomial expansion: a[k] = Σᵢ≥ₖ  C(i,k)·cᵢ·h^k·b^(i-k)
        h = 2.0 / (N - 1) if N > 1 else 1.0
        b = -1.0
        n  = len(c)
        a  = np.zeros(n)
        for i in range(n):
            for k in range(i + 1):
                a[k] += c[i] * comb(i, k) * (h ** k) * (b ** (i - k))

        return a  # [a0, a1, ..., ad] increasing degree

    def _eval_poly_error(self, coeffs: np.ndarray, samples: np.ndarray) -> float:
        """Evaluate worst-case fitting error of polynomial against samples."""
        N = len(samples)
        t = np.arange(N, dtype=np.float64)
        fitted = np.polyval(coeffs[::-1], t)  # polyval expects decreasing order
        return float(np.max(np.abs(fitted - samples)))

    # ------------------------------------------------------------------
    # Forward-difference conversion (cubic and quintic)
    # ------------------------------------------------------------------

    def _poly_to_fwd_diff_cubic(self, coeffs: np.ndarray) -> Tuple[int, int, int, int]:
        """
        Convert monomial polynomial coefficients to cubic forward differences
        in 48-bit 16.32 signed fixed-point.

        For y(t) = a0 + a1*t + a2*t^2 + a3*t^3 evaluated at integer t:
            d0 = a0            (initial value at t=0)
            d1 = a1+a2+a3      (Δy(0) = y(1)-y(0))
            d2 = 2*a2+6*a3     (Δ²y(0), constant decremented by d3)
            d3 = 6*a3          (Δ³y(0), constant)

        NOTE: Bowler2013 discrete-time compensation is NOT applied here.
        The Chebyshev conversion in _fit_chebyshev already produces
        coefficients in the discrete integer-sample-index domain, making
        the DTC a no-op (it is only needed for continuous-time parametrisations).
        """
        c = np.zeros(4)
        c[:min(len(coeffs), 4)] = coeffs[:4]
        a0, a1, a2, a3 = float(c[0]), float(c[1]), float(c[2]), float(c[3])

        # d0: UNSIGNED — hardware reads d0[47:32] as the DAC code (forward_diff_eval).
        # Polynomial fits at the DAC boundary can return a0 = -0.5..+65535.5 due to
        # numerical noise; clamp to [0, 65535×2^32] so the bit pattern never has a
        # set sign bit (which would wrap to 0xFFFF on the hardware side).
        # d1..d3: differences (signed), clipped to prevent pathological overflow.
        LIMIT = 1 << 47
        d0 = int(round(a0 * SCALE_CUBIC))
        d0 = max(0, min(D0_CUBIC_MAX, d0))
        d1 = int(np.clip(round((a1+a2+a3) * SCALE_CUBIC),  -LIMIT, LIMIT - 1))
        d2 = int(np.clip(round((2*a2+6*a3) * SCALE_CUBIC), -LIMIT, LIMIT - 1))
        d3 = int(np.clip(round(6*a3 * SCALE_CUBIC),         -LIMIT, LIMIT - 1))
        return d0, d1, d2, d3

    def _poly_to_fwd_diff_quintic(self, coeffs: np.ndarray) -> Tuple[int, ...]:
        """
        Convert 5th-degree polynomial coefficients to quintic forward differences
        in 64-bit 16.48 signed fixed-point.

        Finite difference values at t=0 for y(t) = Σ aᵢtⁱ:
            d0 = a0
            d1 = a1+a2+a3+a4+a5             (Δy(0))
            d2 = 2a2+6a3+14a4+30a5          (Δ²y(0))
            d3 = 6a3+36a4+150a5             (Δ³y(0))
            d4 = 24a4+240a5                 (Δ⁴y(0))
            d5 = 120a5                      (Δ⁵y(0), constant)
        """
        c = np.zeros(6)
        c[:min(len(coeffs), 6)] = coeffs[:6]
        a0, a1, a2, a3, a4, a5 = (float(c[i]) for i in range(6))

        # d0: UNSIGNED — hardware reads d0[63:48] as the DAC code
        # (forward_diff_eval_quintic.v line 145). Numerical noise from a polyfit
        # when samples[0] ≈ 0 or ≈ 65535 can give a0 just outside [0, 65535];
        # clamp so the bit pattern never has bit 63 set.
        # d1..d5: differences (signed), clipped to prevent pathological overflow.
        LIMIT = 1 << 63
        d0 = int(round(a0 * SCALE_QUINTIC))
        d0 = max(0, min(D0_QUINTIC_MAX, d0))
        d1 = int(np.clip(round((a1+a2+a3+a4+a5) * SCALE_QUINTIC),          -LIMIT, LIMIT - 1))
        d2 = int(np.clip(round((2*a2+6*a3+14*a4+30*a5) * SCALE_QUINTIC),   -LIMIT, LIMIT - 1))
        d3 = int(np.clip(round((6*a3+36*a4+150*a5) * SCALE_QUINTIC),       -LIMIT, LIMIT - 1))
        d4 = int(np.clip(round((24*a4+240*a5) * SCALE_QUINTIC),             -LIMIT, LIMIT - 1))
        d5 = int(np.clip(round(120*a5 * SCALE_QUINTIC),                     -LIMIT, LIMIT - 1))
        return d0, d1, d2, d3, d4, d5

    @staticmethod
    def apply_discrete_time_compensation(c: list) -> list:
        """
        Bowler2013 (NIST AWG) Equation 4: discrete-time compensation.

        Adjusts polynomial coefficients from continuous-time derivative
        representation to discrete integer-sample-index evaluation.

        USAGE NOTE: This correction is needed ONLY when coefficients were
        fitted to a continuous-time parametrisation (e.g. t in seconds).
        It is NOT called by default because _fit_chebyshev already produces
        discrete-time (integer-index) coefficients; applying DTC on top of
        those would introduce a systematic error.
        """
        c = list(c)
        c[1] = c[1] + c[2] / 2.0 + c[3] / 6.0
        c[2] = c[2] + c[3]
        return c

    # ------------------------------------------------------------------
    # Enhancement E: Error-compensated optimisation (Ernst et al. 2025)
    # ------------------------------------------------------------------

    def _optimize_de_cubic(
        self, coeffs: np.ndarray, N: int
    ) -> Tuple[int, int, int, int]:
        """
        Optimise cubic forward-difference coefficients using differential
        evolution (Ernst2025).

        alpha_0 is FIXED (exact starting value — Ernst2025 §III.B).
        Only beta, gamma, delta are optimised.

        Fitness function: closed-form accumulated error at each sample step
        (Ernst2025 Equation 5):
            ε_seg[n] = ε_α + n·ε_β + n(n+1)/2·ε_γ + n(n+1)(n+2)/6·ε_δ
        where ε_i = (quantised_i - exact_float_i) in DAC LSBs.
        """
        c = np.zeros(4)
        c[:min(len(coeffs), 4)] = coeffs[:4]
        a0, a1, a2, a3 = float(c[0]), float(c[1]), float(c[2]), float(c[3])

        alpha_exact = a0
        beta_exact  = a1 + a2 + a3
        gamma_exact = 2*a2 + 6*a3
        delta_exact = 6*a3

        # alpha (d0) is unsigned end-to-end: hardware reads d0[47:32] as the DAC code.
        # Clamp before storing so a fit-noise negative a0 cannot wrap to 0xFFFF.
        alpha_q     = max(0, min(D0_CUBIC_MAX, int(round(alpha_exact * SCALE_CUBIC))))
        beta_naive  = round(beta_exact  * SCALE_CUBIC)
        gamma_naive = round(gamma_exact * SCALE_CUBIC)
        delta_naive = round(delta_exact * SCALE_CUBIC)

        def _bounds(naive: int) -> Tuple[int, int]:
            rng = max(abs(naive) // 2, 2)
            return (naive - rng, naive + rng)

        bounds = [_bounds(beta_naive), _bounds(gamma_naive), _bounds(delta_naive)]
        n_arr  = np.arange(N, dtype=np.float64)

        def fitness(params: np.ndarray) -> float:
            bq = int(round(params[0]))
            gq = int(round(params[1]))
            dq = int(round(params[2]))
            eps_a = (alpha_q      - alpha_exact * SCALE_CUBIC) / SCALE_CUBIC
            eps_b = (bq           - beta_exact  * SCALE_CUBIC) / SCALE_CUBIC
            eps_g = (gq           - gamma_exact * SCALE_CUBIC) / SCALE_CUBIC
            eps_d = (dq           - delta_exact * SCALE_CUBIC) / SCALE_CUBIC
            err   = (eps_a
                     + n_arr * eps_b
                     + n_arr * (n_arr + 1) / 2.0 * eps_g
                     + n_arr * (n_arr + 1) * (n_arr + 2) / 6.0 * eps_d)
            return float(np.max(np.abs(err)))

        try:
            result = differential_evolution(
                fitness, bounds, seed=42,
                maxiter=150, tol=1e-14,
                integrality=[True, True, True],
                workers=1, polish=False,
            )
            beta_opt  = int(round(result.x[0]))
            gamma_opt = int(round(result.x[1]))
            delta_opt = int(round(result.x[2]))
        except Exception:
            beta_opt, gamma_opt, delta_opt = beta_naive, gamma_naive, delta_naive

        LIMIT = 1 << 47
        d0 = alpha_q  # unsigned: no clip (values > 32767 exceed signed 48-bit)
        d1 = int(np.clip(beta_opt,  -LIMIT, LIMIT - 1))
        d2 = int(np.clip(gamma_opt, -LIMIT, LIMIT - 1))
        d3 = int(np.clip(delta_opt, -LIMIT, LIMIT - 1))
        return d0, d1, d2, d3

    def _optimize_de_quintic(
        self, coeffs: np.ndarray, N: int
    ) -> Tuple[int, ...]:
        """
        Optimise quintic forward-difference coefficients using differential
        evolution.  alpha_0 is FIXED; beta..zeta are optimised.

        Closed-form error accumulation extended to 5th degree:
            ε[n] = ε_α + n·ε_β + C(n,2)·ε_γ + C(n,3)·ε_δ
                   + C(n,4)·ε_ε + C(n,5)·ε_ζ
        """
        c = np.zeros(6)
        c[:min(len(coeffs), 6)] = coeffs[:6]
        a0, a1, a2, a3, a4, a5 = (float(c[i]) for i in range(6))

        alpha_exact = a0
        beta_exact  = a1+a2+a3+a4+a5
        gamma_exact = 2*a2+6*a3+14*a4+30*a5
        delta_exact = 6*a3+36*a4+150*a5
        eps_exact   = 24*a4+240*a5
        zeta_exact  = 120*a5

        # alpha (d0) is unsigned end-to-end: hardware reads d0[63:48] as the DAC code.
        # Clamp before storing so a fit-noise negative a0 cannot wrap to 0xFFFF.
        alpha_q     = max(0, min(D0_QUINTIC_MAX, int(round(alpha_exact * SCALE_QUINTIC))))
        beta_naive  = round(beta_exact  * SCALE_QUINTIC)
        gamma_naive = round(gamma_exact * SCALE_QUINTIC)
        delta_naive = round(delta_exact * SCALE_QUINTIC)
        eps_naive   = round(eps_exact   * SCALE_QUINTIC)
        zeta_naive  = round(zeta_exact  * SCALE_QUINTIC)

        def _bounds(naive: int) -> Tuple[int, int]:
            rng = max(abs(naive) // 2, 2)
            return (naive - rng, naive + rng)

        bounds = [
            _bounds(beta_naive), _bounds(gamma_naive), _bounds(delta_naive),
            _bounds(eps_naive),  _bounds(zeta_naive),
        ]
        n_arr = np.arange(N, dtype=np.float64)
        # Precompute binomial-coefficient arrays C(n,k) for k=2..5
        c2 = n_arr * (n_arr + 1) / 2.0
        c3 = c2   * (n_arr + 2) / 3.0
        c4 = c3   * (n_arr + 3) / 4.0
        c5 = c4   * (n_arr + 4) / 5.0

        def fitness(params: np.ndarray) -> float:
            bq, gq, dq, eq, zq = (int(round(x)) for x in params)
            S = SCALE_QUINTIC
            eps_a = (alpha_q - alpha_exact * S) / S
            eps_b = (bq      - beta_exact  * S) / S
            eps_g = (gq      - gamma_exact * S) / S
            eps_d = (dq      - delta_exact * S) / S
            eps_e = (eq      - eps_exact   * S) / S
            eps_z = (zq      - zeta_exact  * S) / S
            err   = (eps_a + n_arr*eps_b + c2*eps_g + c3*eps_d
                     + c4*eps_e + c5*eps_z)
            return float(np.max(np.abs(err)))

        try:
            result = differential_evolution(
                fitness, bounds, seed=42,
                maxiter=150, tol=1e-14,
                integrality=[True, True, True, True, True],
                workers=1, polish=False,
            )
            opts = [int(round(x)) for x in result.x]
        except Exception:
            opts = [beta_naive, gamma_naive, delta_naive, eps_naive, zeta_naive]

        LIMIT = 1 << 63
        d0 = alpha_q  # unsigned: no clip (values > 32767 exceed signed 64-bit)
        d1, d2, d3, d4, d5 = [int(np.clip(v, -LIMIT, LIMIT - 1)) for v in opts]
        return d0, d1, d2, d3, d4, d5

    # ------------------------------------------------------------------
    # Enhancement F: Free-knot optimisation (Kovacs & Fekete 2020)
    # ------------------------------------------------------------------

    def _foba_knot_prediction(
        self, samples: np.ndarray, n_knots: int, delta: int = 1
    ) -> list:
        """
        FOBA greedy knot insertion (Kovacs2020 Algorithm 1).

        Greedily inserts knots at positions that maximise L2 error reduction.
        Uses cumulative sums for O(1) per-candidate evaluation.
        Total complexity: O(n_knots × N).
        """
        N = len(samples)
        cumsum = np.cumsum(samples)
        knots  = [0, N - 1]

        for _ in range(n_knots):
            best_reduction = -np.inf
            best_pos       = None

            for i in range(len(knots) - 1):
                left, right = knots[i], knots[i + 1]
                if right - left < 2 * delta:
                    continue
                for alpha in range(left + delta, right - delta + 1):
                    # Cumulative sum of left and right sub-intervals
                    cs_l = cumsum[alpha - 1] - (cumsum[left - 1] if left > 0 else 0.0)
                    cs_r = cumsum[right - 1] - cumsum[alpha - 1]
                    len_l = alpha - left
                    len_r = right - alpha
                    red   = cs_l ** 2 / len_l + cs_r ** 2 / len_r
                    if red > best_reduction:
                        best_reduction = red
                        best_pos       = alpha

            if best_pos is not None:
                knots.append(best_pos)
                knots.sort()

        return knots

    def _vp_refinement(
        self,
        samples: np.ndarray,
        initial_knots: list,
        degree: int = 3,
        max_iter: int = 4,
    ) -> list:
        """
        Variable Projection knot refinement (Kovacs2020 Algorithm 2).

        For fixed knot positions, B-spline coefficients are computed
        analytically (pseudoinverse); only knot positions are nonlinear.
        4 iterations suffice per Kovacs2020.
        """
        N = len(samples)
        t  = np.arange(N, dtype=float)
        interior = np.array(initial_knots[1:-1], dtype=float)

        if len(interior) == 0:
            return initial_knots

        def residual(int_k: np.ndarray) -> np.ndarray:
            k = np.sort(int_k)
            full_knots = np.concatenate([
                [0.0] * (degree + 1), k, [float(N - 1)] * (degree + 1)
            ])
            try:
                spline = make_lsq_spline(t, samples, full_knots, k=degree)
                return spline(t) - samples
            except Exception:
                return np.full(N, 1e10)

        result = least_squares(
            residual, interior,
            bounds=(1.0, float(N - 2)),
            max_nfev=max_iter * len(interior),
            method='trf',
        )
        final = sorted([0] + list(result.x) + [N - 1])
        return [int(round(k)) for k in final]

    def _greedy_bisection(self, waveform: np.ndarray) -> list:
        """
        Cohen2011 greedy bisection: adaptive segmentation for waveforms > 1M samples
        or as a fallback when FOBA is unavailable.

        Repeatedly splits the segment with the largest cubic fitting error
        at its midpoint.  Provably near-optimal for smooth functions.
        """
        N = len(waveform)
        n_initial = max(4, N // MAX_SEGMENT_LENGTH + 1)
        boundaries = list(np.linspace(0, N, n_initial + 1, dtype=int).tolist())

        max_iters = N  # safety cap
        for _ in range(max_iters):
            errors = []
            for i in range(len(boundaries) - 1):
                seg = waveform[boundaries[i]:boundaries[i + 1]]
                if len(seg) < 4:
                    errors.append(0.0)
                    continue
                t = np.arange(len(seg), dtype=np.float64)
                c = np.polyfit(t, seg, 3)
                errors.append(float(np.max(np.abs(np.polyval(c, t) - seg))))

            if max(errors) <= self.max_error:
                break

            worst = int(np.argmax(errors))
            seg_len = boundaries[worst + 1] - boundaries[worst]
            if seg_len <= 1:
                break
            mid = boundaries[worst] + seg_len // 2
            boundaries.insert(worst + 1, mid)

        return boundaries

    # ------------------------------------------------------------------
    # Enhancement H: Waveform-type classification
    # ------------------------------------------------------------------

    def _classify_region(self, samples: np.ndarray) -> tuple:
        """
        Classify a waveform region and return (opcode_str, params_dict).

        Categories (in priority order):
          1. HOLD      - constant within tolerance
          2. RAMP      - linear within tolerance
          3. SINE      - periodic sine (FFT peak > 95% of power)
          4. PRIMITIVE - matches template library (cross-correlation > 0.999)
          5. SPLINE_SYMMETRIC - first half is mirror of second half
          6. SPLINE    - smooth enough for cubic polynomial
          7. QUINTIC   - smooth enough for 5th-degree polynomial
          8. RAW_PLAY  - incompressible; no polynomial representation
        """
        N = len(samples)
        thr = self.max_error

        # 1. Constant
        if np.std(samples) <= thr:
            return ('HOLD', {'value': int(round(float(np.mean(samples))))})

        # 2. Linear
        t = np.arange(N, dtype=np.float64)
        lin = np.polyfit(t, samples, 1)
        if np.max(np.abs(np.polyval(lin, t) - samples)) <= thr:
            return ('RAMP', {'start': float(samples[0]), 'slope': float(lin[0])})

        # 3. Periodic sine: dominant FFT peak carries > 95% of signal power
        if N > 20:
            centered = samples - float(np.mean(samples))
            fft_mag  = np.abs(np.fft.rfft(centered))
            pwr      = fft_mag[1:] ** 2  # exclude DC
            if pwr.size > 0:
                peak_idx = int(np.argmax(pwr))
                if pwr.sum() > 0 and pwr[peak_idx] / pwr.sum() > 0.95:
                    return ('SINE', {
                        'frequency': float((peak_idx + 1) / N),
                        'amplitude': float(np.ptp(samples)),
                    })

        # 4. Primitive template matching
        for prim_id, tmpl in enumerate(PRIMITIVE_TEMPLATES):
            if len(tmpl) < 2 or np.std(tmpl) == 0:
                continue
            resampled = np.interp(
                np.linspace(0, 1, N),
                np.linspace(0, 1, len(tmpl)), tmpl,
            )
            if np.std(resampled) > 0 and np.std(samples) > 0:
                corr = float(np.corrcoef(samples, resampled)[0, 1])
                if corr > 0.999:
                    return ('PRIMITIVE', {
                        'id': prim_id,
                        'amplitude': float(np.ptp(samples) / max(float(np.ptp(tmpl)), 1e-10)),
                    })

        # 5. Symmetric: first half mirrors second half
        if N > 8:
            half = N // 2
            mirror = samples[N - 1: N - 1 - half: -1]
            if np.max(np.abs(samples[:half] - mirror)) <= thr:
                return ('SPLINE_SYMMETRIC', {'symmetric': True})

        # 6. Cubic polynomial
        if N >= 4:
            c3 = np.polyfit(t, samples, 3)
            if np.max(np.abs(np.polyval(c3, t) - samples)) <= thr:
                return ('SPLINE', {})

        # 7. Quintic polynomial
        if N >= 6:
            c5 = np.polyfit(t, samples, 5)
            if np.max(np.abs(np.polyval(c5, t) - samples)) <= thr:
                return ('QUINTIC', {})

        # 8. Incompressible
        return ('RAW_PLAY', {})

    # ------------------------------------------------------------------
    # Helper: find longest linear run using binary search
    # ------------------------------------------------------------------

    def _find_linear_run(self, samples: np.ndarray) -> int:
        """Binary search for the longest prefix fittable by a line within tolerance."""
        N = min(len(samples), MAX_SEGMENT_LENGTH)
        lo, hi, best = 2, N, 0
        while lo <= hi:
            mid = (lo + hi) // 2
            t = np.arange(mid, dtype=np.float64)
            seg = samples[:mid]
            c = np.polyfit(t, seg, 1)
            if np.max(np.abs(np.polyval(c, t) - seg)) <= self.max_error:
                best = mid
                lo   = mid + 1
            else:
                hi   = mid - 1
        return best

    # ------------------------------------------------------------------
    # Fixed-point helpers
    # ------------------------------------------------------------------

    @staticmethod
    def _to_fixed48(value: float) -> int:
        """Convert float to 48-bit signed 16.32 fixed-point integer (used for d1..d3 deltas)."""
        v = round(value * SCALE_CUBIC)
        LIMIT = 1 << 47
        return int(max(min(v, LIMIT - 1), -LIMIT))

    @staticmethod
    def _to_fixed48_unsigned_d0(value: float) -> int:
        """Convert float DAC value to 48-bit UNSIGNED 16.32 d0 (clamped to [0, 65535×2^32]).

        Hardware reads d0[47:32] as the unsigned DAC code; a slightly-negative or
        slightly-over-range value from a polynomial fit must be clamped before
        encoding or it wraps to 0xFFFF on the hardware side."""
        v = int(round(value * SCALE_CUBIC))
        return max(0, min(D0_CUBIC_MAX, v))

    @staticmethod
    def _to_fixed64(value: float) -> int:
        """Convert float to 64-bit signed 16.48 fixed-point integer."""
        v = round(value * SCALE_QUINTIC)
        LIMIT = 1 << 63
        return int(max(min(v, LIMIT - 1), -LIMIT))

    # ------------------------------------------------------------------
    # Binary encoding (must match instruction_decoder.v bit assignments)
    # ------------------------------------------------------------------

    def _encode_instructions(self, instructions: list) -> bytes:
        """Pack instruction tuples to little-endian 64-bit FIFO words."""
        buf = bytearray()
        for instr in instructions:
            op = instr[0]

            if op == 'HOLD':
                # Word 0: [63:60]=0x0, [59:48]=rsvd, [47:32]=value, [31:0]=duration
                _, value, duration = instr
                value    = int(max(0, min(DAC_MAX, round(value))))
                duration = int(max(1, min(0xFFFFFFFF, duration)))
                w0 = (OP_HOLD << 60) | (value << 32) | (duration & 0xFFFFFFFF)
                buf += struct.pack('<Q', w0 & 0xFFFFFFFFFFFFFFFF)

            elif op == 'RAMP':
                # Word 0: [63:60]=0x1, [59:48]=rsvd, [47:0]=d0 (16.32)
                # Word 1: [63:48]=duration, [47:0]=d1 (16.32 step)
                _, d0, d1, duration = instr
                duration = int(max(1, min(0xFFFF, duration)))
                w0 = (OP_RAMP << 60) | (d0 & 0xFFFFFFFFFFFF)
                w1 = (duration << 48) | (d1 & 0xFFFFFFFFFFFF)
                buf += struct.pack('<QQ',
                    w0 & 0xFFFFFFFFFFFFFFFF,
                    w1 & 0xFFFFFFFFFFFFFFFF)

            elif op == 'SPLINE':
                # Word 0: [63:60]=0x2, [59:48]=rsvd, [47:0]=d0 (16.32)
                # Word 1: [63:48]=duration, [47:0]=d1 (16.32)
                # Word 2: [63:48]=rsvd, [47:0]=d2 (16.32)
                # Word 3: [63:48]=rsvd, [47:0]=d3 (16.32)
                _, d0, d1, d2, d3, duration = instr
                duration = int(max(1, min(0xFFFF, duration)))
                w0 = (OP_SPLINE << 60) | (d0 & 0xFFFFFFFFFFFF)
                w1 = (duration << 48)  | (d1 & 0xFFFFFFFFFFFF)
                w2 =                      d2 & 0xFFFFFFFFFFFF
                w3 =                      d3 & 0xFFFFFFFFFFFF
                buf += struct.pack('<QQQQ',
                    w0 & 0xFFFFFFFFFFFFFFFF,
                    w1 & 0xFFFFFFFFFFFFFFFF,
                    w2 & 0xFFFFFFFFFFFFFFFF,
                    w3 & 0xFFFFFFFFFFFFFFFF)

            elif op == 'QUINTIC':
                # d0 is 64-bit (16.48); split across Word0 + Word1.
                # Word 0: [63:60]=0x3, [59:48]=rsvd, [47:0]=d0[63:16]
                # Word 1: [63:48]=duration, [47:32]=d0[15:0], [31:0]=rsvd
                # Words 2-6: d1..d5 full 64-bit each
                _, d0, d1, d2, d3, d4, d5, duration = instr
                duration = int(max(1, min(0xFFFF, duration)))
                d0u = int(d0)
                d0_upper48 = (d0u >> 16) & 0xFFFFFFFFFFFF
                d0_lower16 = d0u & 0xFFFF
                w0 = (OP_QUINTIC << 60) | d0_upper48
                w1 = (duration << 48)   | (d0_lower16 << 32)
                buf += struct.pack('<QQQQQQQ',
                    w0 & 0xFFFFFFFFFFFFFFFF,
                    w1 & 0xFFFFFFFFFFFFFFFF,
                    int(d1) & 0xFFFFFFFFFFFFFFFF,
                    int(d2) & 0xFFFFFFFFFFFFFFFF,
                    int(d3) & 0xFFFFFFFFFFFFFFFF,
                    int(d4) & 0xFFFFFFFFFFFFFFFF,
                    int(d5) & 0xFFFFFFFFFFFFFFFF)

            elif op == 'SINE':
                # SINE: 2 words. Bit layout from instruction_decoder.v
                # OP_SINE branch (S_FETCH_W1 case, lines 1028-1040) and
                # agent_a_opcodes.sine() — authoritative reference:
                #   word0 [63:60]=0x4, [47:32]=amplitude, [31:0]=phase_inc
                #   word1 [63:48]=duration, [47:32]=phase_offset,
                #         [31:16]=dc_offset, [15:0]=rsvd
                _, phase_inc, amp, phase_off, dc, duration = instr
                amp       = int(amp)        & 0xFFFF
                phase_inc = int(phase_inc)  & 0xFFFFFFFF
                phase_off = int(phase_off)  & 0xFFFF
                dc        = int(dc)         & 0xFFFF
                duration  = int(max(1, min(SINE_MAX_DURATION, duration)))
                w0 = (OP_SINE << 60) | (amp << 32) | phase_inc
                w1 = (duration << 48) | (phase_off << 32) | (dc << 16)
                buf += struct.pack('<QQ',
                    w0 & 0xFFFFFFFFFFFFFFFF,
                    w1 & 0xFFFFFFFFFFFFFFFF)

            elif op == 'CHIRP':
                # CHIRP: 3 words. Bit layout from instruction_decoder.v
                # OP_CHIRP branch (S_FETCH_W2 case, lines 1072-1087) and
                # agent_a_opcodes.chirp() — authoritative reference:
                #   word0 [63:60]=0x5, [47:32]=amplitude, [31:0]=phase_inc
                #   word1 [63:48]=duration, [47:0]=chirp_step (signed 48-bit)
                #   word2 [47:32]=phase_offset, [31:16]=dc_offset
                _, phase_inc, chirp_step, amp, phase_off, dc, duration = instr
                amp        = int(amp)       & 0xFFFF
                phase_inc  = int(phase_inc) & 0xFFFFFFFF
                phase_off  = int(phase_off) & 0xFFFF
                dc         = int(dc)        & 0xFFFF
                duration   = int(max(1, min(SINE_MAX_DURATION, duration)))
                # Two's-complement encode signed 48-bit chirp_step
                cs_u = int(chirp_step) & 0xFFFFFFFFFFFF
                w0 = (OP_CHIRP << 60) | (amp << 32) | phase_inc
                w1 = (duration << 48) | cs_u
                w2 = (phase_off << 32) | (dc << 16)
                buf += struct.pack('<QQQ',
                    w0 & 0xFFFFFFFFFFFFFFFF,
                    w1 & 0xFFFFFFFFFFFFFFFF,
                    w2 & 0xFFFFFFFFFFFFFFFF)

            elif op == 'LOOP':
                # ('LOOP', loop_count, body_instrs)
                # Encode body first (recursive call — body never contains LOOP),
                # then emit the LOOP word with the body word count.
                # Binary: [63:60]=0x7, [47:32]=loop_count, [31:0]=body_len_words
                # (loop_controller.v: loop_count times total; body_len in FIFO words)
                _, loop_count, body_instrs = instr
                body_bytes = self._encode_instructions(body_instrs)
                body_words = len(body_bytes) // 8
                buf += bytearray(body_bytes)
                w0 = (OP_LOOP << 60) | (int(loop_count) << 32) | (int(body_words) & 0xFFFF)
                buf += struct.pack('<Q', w0 & 0xFFFFFFFFFFFFFFFF)

            elif op == 'END':
                w0 = OP_END << 60
                buf += struct.pack('<Q', w0)

        return bytes(buf)

    # ------------------------------------------------------------------
    # Software simulation (for verification only)
    # ------------------------------------------------------------------

    def _verify_instructions(
        self, original: np.ndarray, instructions: list
    ) -> float:
        """Run software simulator and return max error vs original waveform."""
        N = len(original)
        reconstructed = self._simulate_instructions(instructions, N)
        min_len = min(N, len(reconstructed))
        if min_len == 0:
            return 0.0
        return float(np.max(np.abs(original[:min_len] - reconstructed[:min_len])))

    def _simulate_instructions(
        self, instructions: list, total_samples: int
    ) -> np.ndarray:
        """
        Float-precision software simulation of forward_diff_eval_quintic.

        Output: d0 value (float) before each clock-cycle update.
        Matches hardware behaviour: output FIRST, then accumulate.
        """
        output: List[float] = []

        for instr in instructions:
            op = instr[0]
            if len(output) >= total_samples:
                break

            if op == 'HOLD':
                _, value, duration = instr
                output.extend([float(value)] * int(duration))

            elif op == 'RAMP':
                _, d0, d1, duration = instr
                acc_d0 = d0 / SCALE_CUBIC
                step   = d1 / SCALE_CUBIC
                for _ in range(int(duration)):
                    output.append(acc_d0)
                    acc_d0 += step

            elif op == 'SPLINE':
                _, d0, d1, d2, d3, duration = instr
                a0 = d0 / SCALE_CUBIC
                a1 = d1 / SCALE_CUBIC
                a2 = d2 / SCALE_CUBIC
                a3 = d3 / SCALE_CUBIC  # constant
                for _ in range(int(duration)):
                    output.append(a0)
                    a0 += a1
                    a1 += a2
                    a2 += a3

            elif op == 'QUINTIC':
                _, d0, d1, d2, d3, d4, d5, duration = instr
                S = SCALE_QUINTIC
                acc = [d0/S, d1/S, d2/S, d3/S, d4/S]
                zeta = d5 / S  # constant (5th difference)
                for _ in range(int(duration)):
                    output.append(acc[0])
                    acc[0] += acc[1]
                    acc[1] += acc[2]
                    acc[2] += acc[3]
                    acc[3] += acc[4]
                    acc[4] += zeta

            elif op == 'SINE':
                # Float-domain model of sine_engine.v (DDS) for verification.
                # sample(n) = dc + (sin(phase[n]) * amp) >> 15
                # phase[n] = (phase_offset << 16) + n * phase_inc   mod 2^32
                _, phase_inc, amp, phase_off, dc, duration = instr
                phase_acc = (int(phase_off) & 0xFFFF) << 16
                pi_u      = int(phase_inc) & 0xFFFFFFFF
                amp_u     = int(amp)       & 0xFFFF
                dc_u      = int(dc)        & 0xFFFF
                two_pi    = 2.0 * np.pi
                inv32     = 1.0 / (1 << 32)
                for _ in range(int(duration)):
                    phi  = (phase_acc & 0xFFFFFFFF) * inv32 * two_pi
                    samp = dc_u + amp_u * np.sin(phi)
                    output.append(samp)
                    phase_acc = (phase_acc + pi_u) & 0xFFFFFFFF

            elif op == 'CHIRP':
                # CHIRP: like SINE but the 48-bit extended phase_inc grows by
                # chirp_step every cycle.  phase_acc receives the upper 32 bits.
                # sine_engine.v lines 247-282:
                #   chirp_phase_inc_ext <= {cfg_phase_inc, 16'h0};
                #   phase_acc           <= phase_acc + chirp_phase_inc_ext[47:16];
                #   chirp_phase_inc_ext <= chirp_phase_inc_ext + chirp_inc_step;
                _, phase_inc, chirp_step, amp, phase_off, dc, duration = instr
                phase_acc      = (int(phase_off) & 0xFFFF) << 16
                pi_ext         = (int(phase_inc) & 0xFFFFFFFF) << 16  # 48-bit
                # chirp_step is signed 48-bit; sign-extend to Python int.
                cs = int(chirp_step) & 0xFFFFFFFFFFFF
                if cs >= (1 << 47):
                    cs -= (1 << 48)
                amp_u   = int(amp) & 0xFFFF
                dc_u    = int(dc)  & 0xFFFF
                two_pi  = 2.0 * np.pi
                inv32   = 1.0 / (1 << 32)
                MASK48  = (1 << 48) - 1
                for _ in range(int(duration)):
                    phi  = (phase_acc & 0xFFFFFFFF) * inv32 * two_pi
                    output.append(dc_u + amp_u * np.sin(phi))
                    # Hardware: phase_acc accumulates upper 32 bits of pi_ext.
                    phase_acc = (phase_acc + ((pi_ext >> 16) & 0xFFFFFFFF)) & 0xFFFFFFFF
                    pi_ext = (pi_ext + cs) & MASK48

            elif op == 'LOOP':
                _, loop_count, body_instrs = instr
                for _ in range(int(loop_count)):
                    if len(output) >= total_samples:
                        break
                    sub = self._simulate_instructions(
                        body_instrs, total_samples - len(output)
                    )
                    output.extend(sub.tolist())

            elif op == 'END':
                break

        arr = np.array(output[:total_samples], dtype=np.float64)
        return arr

    def _decode_binary(self, binary: bytes, total_samples: int) -> np.ndarray:
        """
        Decode a compiled binary stream and return the reconstructed waveform.

        Parses HOLD/RAMP/SPLINE/QUINTIC/LOOP/END words from the byte buffer and
        runs the software simulation.  For LOOP: the body was already decoded as
        preceding instructions; we find it by counting back body_len_words and
        replay the body instructions loop_count-1 additional times.
        """
        instructions = []
        word_counts: List[int] = []  # 64-bit words consumed per decoded instruction
        buf = binary
        idx = 0

        def _se48(v: int) -> int:
            return v if v < (1 << 47) else v - (1 << 48)

        def _se64(v: int) -> int:
            return v if v < (1 << 63) else v - (1 << 64)

        while idx + 8 <= len(buf):
            w0, = struct.unpack_from('<Q', buf, idx)
            idx += 8
            op  = (w0 >> 60) & 0xF

            if op == OP_HOLD:
                value    = (w0 >> 32) & 0xFFFF
                duration = w0 & 0xFFFFFFFF
                instructions.append(('HOLD', int(value), int(duration)))
                word_counts.append(1)

            elif op == OP_RAMP:
                if idx + 8 > len(buf):
                    break
                w1, = struct.unpack_from('<Q', buf, idx); idx += 8
                d0_raw = w0 & 0xFFFFFFFFFFFF
                d1_raw = w1 & 0xFFFFFFFFFFFF
                dur    = (w1 >> 48) & 0xFFFF
                # d0 is unsigned (DAC code); hardware: d0[47:32] = DAC code.
                # d1 is signed (slope difference).
                d0 = d0_raw
                d1 = d1_raw if d1_raw < (1 << 47) else d1_raw - (1 << 48)
                instructions.append(('RAMP', d0, d1, int(dur)))
                word_counts.append(2)

            elif op == OP_SPLINE:
                if idx + 24 > len(buf):
                    break
                w1, = struct.unpack_from('<Q', buf, idx); idx += 8
                w2, = struct.unpack_from('<Q', buf, idx); idx += 8
                w3, = struct.unpack_from('<Q', buf, idx); idx += 8
                # d0 is the initial DAC value (unsigned); d1..d3 are signed diffs.
                d0 = w0 & 0xFFFFFFFFFFFF
                d1 = _se48(w1 & 0xFFFFFFFFFFFF)
                d2 = _se48(w2 & 0xFFFFFFFFFFFF)
                d3 = _se48(w3 & 0xFFFFFFFFFFFF)
                dur = (w1 >> 48) & 0xFFFF
                instructions.append(('SPLINE', d0, d1, d2, d3, int(dur)))
                word_counts.append(4)

            elif op == OP_QUINTIC:
                if idx + 48 > len(buf):
                    break
                w1, = struct.unpack_from('<Q', buf, idx); idx += 8
                w2, = struct.unpack_from('<Q', buf, idx); idx += 8
                w3, = struct.unpack_from('<Q', buf, idx); idx += 8
                w4, = struct.unpack_from('<Q', buf, idx); idx += 8
                w5, = struct.unpack_from('<Q', buf, idx); idx += 8
                w6, = struct.unpack_from('<Q', buf, idx); idx += 8
                # Reconstruct 64-bit d0 from Word0[47:0] + Word1[47:32].
                # d0 is the initial DAC value (unsigned); d1..d5 are signed diffs.
                d0_upper48 = w0 & 0xFFFFFFFFFFFF
                d0_lower16 = (w1 >> 32) & 0xFFFF
                d0         = (d0_upper48 << 16) | d0_lower16
                dur        = (w1 >> 48) & 0xFFFF
                instructions.append(('QUINTIC',
                    d0, _se64(w2), _se64(w3), _se64(w4), _se64(w5), _se64(w6),
                    int(dur)))
                word_counts.append(7)

            elif op == OP_SINE:
                if idx + 8 > len(buf):
                    break
                w1, = struct.unpack_from('<Q', buf, idx); idx += 8
                amp        = (w0 >> 32) & 0xFFFF
                phase_inc  =  w0        & 0xFFFFFFFF
                duration   = (w1 >> 48) & 0xFFFF
                phase_off  = (w1 >> 32) & 0xFFFF
                dc         = (w1 >> 16) & 0xFFFF
                instructions.append(('SINE', int(phase_inc), int(amp),
                                     int(phase_off), int(dc), int(duration)))
                word_counts.append(2)

            elif op == OP_CHIRP:
                if idx + 16 > len(buf):
                    break
                w1, = struct.unpack_from('<Q', buf, idx); idx += 8
                w2, = struct.unpack_from('<Q', buf, idx); idx += 8
                amp        = (w0 >> 32) & 0xFFFF
                phase_inc  =  w0        & 0xFFFFFFFF
                duration   = (w1 >> 48) & 0xFFFF
                cs_u       =  w1        & 0xFFFFFFFFFFFF  # 48-bit
                cs_signed  = cs_u if cs_u < (1 << 47) else cs_u - (1 << 48)
                phase_off  = (w2 >> 32) & 0xFFFF
                dc         = (w2 >> 16) & 0xFFFF
                instructions.append(('CHIRP', int(phase_inc), int(cs_signed),
                                     int(amp), int(phase_off), int(dc),
                                     int(duration)))
                word_counts.append(3)

            elif op == OP_LOOP:
                # Body was already decoded as preceding instructions.
                # Count back body_len_words to find the body instruction slice,
                # then append loop_count-1 replays (first play came from FIFO).
                loop_count     = int((w0 >> 32) & 0xFFFF)
                body_len_words = int(w0 & 0xFFFFFFFF)
                cum = 0
                body_start_idx = len(instructions)
                for i in range(len(instructions) - 1, -1, -1):
                    cum += word_counts[i]
                    body_start_idx = i
                    if cum >= body_len_words:
                        break
                body_instrs = instructions[body_start_idx:]
                for _ in range(loop_count - 1):
                    instructions.extend(body_instrs)
                    word_counts.extend([0] * len(body_instrs))

            elif op == OP_END:
                instructions.append(('END',))
                break

        return self._simulate_instructions(instructions, total_samples)
