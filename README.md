<div align="center">

# UFIS_NA — 4-Channel Arbitrary Waveform Generator

**Avnet MicroZed (Zynq XC7Z010-1CLG400C) · 2 × Maxim MAX5898 · 4 × ±10 V SE · 100 MS/s/ch · 16-bit · 200 MHz LVDS DDR (SELIQ) · 1 GbE TCP · 8 × 16 MB persistent SD waveform slots**

</div>

---

## 1 · Project goal

the goal off the sytem was to crtee a sytem wich achifes  **full per-channel bandwidth on all four channels ** across a single 1 GbE link. A multi-layer compression stack is what makes that fit.

**Bandwidth budget.**

| Quantity                                        | Value                                          |
|-------------------------------------------------|------------------------------------------------|
| Raw payload, 4 ch × 16 b × 100 MS/s             | 6.4 Gbit/s                                     |
| 1 GbE wire rate, less framing/protocol overhead | ≈ 0.94 Gbit/s (typical TCP application rate)  |
| Required compression ratio, sustained           | ≈ 7×                                           |

Raw samples are never transmitted. The host compiles each waveform into a stream of 64-bit synthesis instructions. The PL reconstructs samples one DAC cycle at a time, using forward-difference and CORDIC-class datapaths that do not consume DSP48 (DSP slice) multipliers. A per-channel CIC interpolator and a TPDF dither stage drive the LVDS DDR output to the DACs.

**Hardware and firmware.**

| Property                  | Value                                              |
|---------------------------|----------------------------------------------------|
| FPGA                      | Xilinx Zynq XC7Z010-1CLG400C (Avnet MicroZed)      |
| DACs                      | 2 × Maxim MAX5898 (16-bit dual I/Q)                |
| Output channels           | 4 single-ended (CH I…CH IV via BNC)                |
| Output range              | ± 10 V                                             |
| Per-channel sample rate   | 100 MS/s (SELIQ time-multiplex)                    |
| LVDS data clock           | 200 MHz DDR                                        |
| AXI clock                 | 100 MHz                                            |
| Network                   | 1 GbE TCP, default `192.168.2.50:33285`            |
| TCP single-frame limit    | 65 535 B payload (32 767 samples)                  |
| SD-card waveform slots    | 8 × 16 MB, persistent across reboots               |
| Tooling                   | Vivado 2025.2, PetaLinux 2025.2 / Linux 6.12.40    |

**Two ingress paths to the playback engine.** The TCP path and the SD-card path are not alternatives; they serve different durations and lifetimes.

1. **TCP / 1 GbE — live.** Compressed instruction streams up to 65 535 bytes per frame, optionally LZ4-framed. `awg-server` on Core 0 decompresses straight into the inactive DDR ping-pong buffer (`CMD_UPLOAD 0x10`, `CMD_UPLOAD_LZ4 0x04`, then `CMD_SWAP 0x60`). For waveforms that overflow a single frame, the client splits and reassembles via `CMD_DELTA_UPDATE 0x30`.
2. **SD-card slots — persistent.** Eight 16 MB slots mapped at DDR offset `0x14000000`. `CMD_PRELOAD 0x80` writes a slot, `CMD_PLAY_SLOT 0x81` DMAs it into the active buffer, `CMD_DELETE_SLOT 0x83` frees it. **The slots survive a reboot.** They exist for two reasons: (a) waveforms larger than the single-frame TCP limit, and (b) waveforms the user wants kept loaded across power cycles. They are not an "offline" mode of operation; the device runs the same firmware and the same protocol regardless of which path was used to populate the buffer.

The full register map, command set, opcode encodings, troubleshooting table, and bring-up sequence are in [`HOW_TO_USE.md`](HOW_TO_USE.md)
---

## 2 · End-to-end signal pipeline

The full host-to-DAC datapath, including both ingress paths and every compression / encoding stage in between:

![End-to-end signal pipeline](docs/Images/readme_figures/e2e_pipeline.png)

Colour key: **yellow** = compression / encoding stages, **blue** = data, **green** = IPC / control, **red** = analog. Host side runs the Python toolchain (`ufisna_awg`, the spline-fit compiler, the LZ4 transport). Board side runs Linux on Core 0 (TCP server, decompression, segment table, SD-slot store) and bare-metal on Core 1 (DMA descriptor program, SPI bring-up, IPC). The PL implements the waveform engine: instruction fetch, opcode decode, forward-difference and CORDIC synthesis, 4-channel evaluator, gain/offset, CIC interpolator, TPDF dither, LVDS DDR.

From the monograph — system-level block diagram and the swim-lane timing of one upload-to-DAC pass:

|                                                                                                                        |                                                                                                                       |
|------------------------------------------------------------------------------------------------------------------------|-----------------------------------------------------------------------------------------------------------------------|
| ![System block from the monograph](docs/implementation/phases/full_project_monograph/figures/fig1_system_block.png)    | ![End-to-end swim-lane timing](docs/implementation/phases/full_project_monograph/figures/fig7_e2e_swimlane.png)       |
| Block diagram: host → Linux (Core 0) → bare-metal (Core 1) → PL → MAX5898 → BNC.                                       | Latency budget across compile, TCP, decompress, DDR write, DMA, decode, evaluator, CIC, dither, LVDS (M1 → M6).       |

---

## 3 · Compression stack

Nine independent stages span the host compiler, the TCP transport, and the PL waveform engine. Each one removes a different class of redundancy. They are not alternatives — they compose along the same datapath.

![Software → FPGA compression stack](docs/Images/readme_figures/compression_dataflow.png)

Measured ratios from the compression review (figure further below) span a wide range across waveform classes: smooth analytic signals like sines and Gaussians compress between **1.2× and 2.2×**, flat-top pulses reach **150×–250×**, and incompressible random noise drops below 1× (the encoded form is larger than the raw samples). Most well-behaved programs comfortably exceed the **≈ 7×** the bandwidth budget demands; degenerate cases that do not are caught by the host client and forwarded uncompressed.

### 3.1 Spline-fit compiler — host

Replaces the raw 16-bit sample stream with a piecewise polynomial of degree 0…5. Each segment becomes a 64-bit `HOLD`, `RAMP`, `SPLINE`, or `QUINTIC` opcode. Per the paper-phase 25 pipeline figure, knot placement uses an FOBA + Variable-Projection stage; per-segment polynomial fit is Chebyshev minimax with a differential-evolution refinement pass. Periodic inputs are detected by an FFT pre-pass and emitted as a `LOOP { … }` block, collapsing N repetitions of a body to a single body plus an iteration count.

→ Paper · [`paper_phase25/`](docs/implementation/phases/paper_phase25/) · PDF [`phase25_spline_fitter.pdf`](docs/implementation/doks/phase25_spline_fitter.pdf)

![Spline-fit compiler pipeline](docs/Images/readme_figures/spline_compiler_pipeline.png)

### 3.2 Adaptive degree selection

Per segment, the compiler picks the lowest polynomial degree that still meets the LSB-tolerance budget instead of forcing a uniform cubic. On a representative 40-segment program this drops the stream from a fixed-cubic 2 560 B to an adaptive 1 200 B — a further **2.1×** on top of whatever §3.1 already achieved. The PL decoder accepts mixed-degree segments back-to-back; the forward-difference register file is sized for the worst case (quintic, see §3.4).

→ Paper · [`paper_phase20/`](docs/implementation/phases/paper_phase20/) · PDF [`phase20_variable_degree.pdf`](docs/implementation/doks/phase20_variable_degree.pdf)

![Variable-degree compression](docs/Images/readme_figures/vardeg_compression.png)

### 3.3 LZ4 transport — host → board

A second compression pass runs on the wire payload itself. The client opportunistically LZ4-frames the instruction stream — see the decision-flow figure below for the exact predicates (`lz4` module available on the host, payload **> 1 KiB**, and compressed size below the threshold of `0.91 × original`); otherwise the uncompressed `CMD_UPLOAD 0x10` is used. The server-side `awg-server` handles `CMD_UPLOAD_LZ4 0x04` by decompressing the LZ4 frame and writing the result into the inactive DDR ping-pong buffer.

→ Paper · [`paper_compression/`](docs/implementation/phases/paper_compression/) · PDF [`compression_systems.pdf`](docs/implementation/phases/paper_compression/compression_systems.pdf)

| LZ4 opportunistic decision                                                       | Measured combined ratios                                                       |
|----------------------------------------------------------------------------------|--------------------------------------------------------------------------------|
| ![LZ4 decision flow](docs/Images/readme_figures/compression_lz4_decision.png)    | ![Measured spline + LZ4 ratios](docs/Images/readme_figures/compression_chart.png) |

### 3.4 Forward-difference evaluator — PL

The XC7Z010 has 80 DSP48E1 slices and the project's build budget reserves 50 % of the device, so cubic and quintic segments are evaluated multiplier-free. A degree-d forward-difference evaluator carries d+1 chained Δ-registers and updates them with d adders per DAC cycle: **4 × 48-bit Δ-registers chained by 3 × 48-bit adders for `SPLINE` (16.32 fixed-point)** and **6 × 64-bit Δ-registers chained by 5 × 64-bit adders for `QUINTIC` (16.48 fixed-point)**. One sample per 200 MHz clock; 0 DSP48E1, 0 multipliers. The Δ-register file is preloaded by the decoder at segment boundaries.

→ Papers · [`paper_phase05/`](docs/implementation/phases/paper_phase05/) · [`paper_phase19/`](docs/implementation/phases/paper_phase19/) · PDFs [`phase05_forward_diff.pdf`](docs/implementation/doks/phase05_forward_diff.pdf) · [`phase19_quintic.pdf`](docs/implementation/doks/phase19_quintic.pdf)

|                                                                                                                |                                                                                                                |
|----------------------------------------------------------------------------------------------------------------|----------------------------------------------------------------------------------------------------------------|
| ![Forward-diff datapath](docs/Images/readme_figures/fdiff_datapath.png)                                        | ![Forward-diff trajectory](docs/implementation/phases/full_project_monograph/figures/fig3_fdiff_trajectory.png) |
| Forward-difference accumulator chain. Cubic = 3 adds, quintic = 5 adds, both at 200 MHz.                       | Trajectory of the four Δ registers across one cubic segment.                                                   |

### 3.5 DDS + sine LUT for `SINE` and `CHIRP` — PL

Sines and chirps bypass the polynomial path. A 32-bit DDS phase accumulator addresses a **4096-entry quarter-wave sine table in dual-port BRAM** (one BRAM36 per channel), with quadrant symmetry providing the full 360° coverage. Output is 16-bit signed sin/cos, one sample per 200 MHz cycle, 4-cycle latency, ~72 dB SFDR. Per-channel amplitude scaling is done by a single DSP48E1 in `sine_engine.v`.

Current RTL (`cordic_sincos.v`, v2.2) replaces the original 16-stage rotational-mode CORDIC pipeline (documented in [`paper_phase12/`](docs/implementation/phases/paper_phase12/)) with a BRAM LUT. The CORDIC consumed ~1 037 LUTs per instance and pushed device utilisation to 86 %, breaking timing; the BRAM LUT uses ~20 LUTs per instance.

`CHIRP` reuses the same datapath, adding a second accumulator that increments the phase-increment register each sample to give a linear sweep from f₀ to f₁ over N samples. Multi-tone outputs are handled by the superposition path documented in [`paper_phase14/`](docs/implementation/phases/paper_phase14/).

→ Papers · [`paper_phase12/`](docs/implementation/phases/paper_phase12/) (original CORDIC, superseded by BRAM LUT in shipping v2.2 RTL) · [`paper_phase13/`](docs/implementation/phases/paper_phase13/) · [`paper_phase15/`](docs/implementation/phases/paper_phase15/) · PDFs [`phase12_cordic.pdf`](docs/implementation/doks/phase12_cordic.pdf) · [`phase13_sine.pdf`](docs/implementation/doks/phase13_sine.pdf) · [`phase15_chirp.pdf`](docs/implementation/doks/phase15_chirp.pdf)

The figure below shows the original CORDIC microarchitecture and the SINE opcode signal path. The current shipping RTL keeps the surrounding pipeline (DDS → sin → DSP scaling → output mux) but uses a BRAM sine LUT in place of the 16-stage CORDIC.

|                                                                                                          |                                                                                                              |
|----------------------------------------------------------------------------------------------------------|--------------------------------------------------------------------------------------------------------------|
| ![CORDIC microarchitecture (original phase-12 design)](docs/implementation/phases/paper_phase12/figures/cordic_microarch.png) | ![SINE opcode signal path](docs/implementation/phases/paper_phase13/figures/sine_architecture.png)           |
| Original 16-stage CORDIC, since superseded by a 4096-entry quarter-wave BRAM sine LUT.                   | DDS phase accumulator → sin LUT → DSP48E1 amplitude scaling → channel evaluator.                             |

### 3.6 Primitive-table replay — `PRIM` opcode, PL

An 8 × 128-sample BRAM ROM holds eight stock pulse shapes: Gaussian, sinc, Hanning, Hamming, raised-cosine, exp-rise, exp-decay, half-sine. The 64-bit `PRIM` opcode replays one of them by index plus a sample-stride field, so a Gaussian pulse encodes to a single instruction rather than a polynomial fit. The ROM is regenerable from `tools/gen_primitive_tables.py`; the on-chip image is `primitive_tables.hex`.

→ Source · [`primitive_tables.hex`](primitive_tables.hex) · generator [`tools/gen_primitive_tables.py`](tools/gen_primitive_tables.py)

### 3.7 CIC interpolator — PL

A 2nd-order CIC interpolator (two comb + two integrator stages) with a phase-toggle zero-insert front-end provides a per-channel **2× rate-up** mode (R = 2) and a passthrough mode (R = 1). Adder-only datapath, 18-bit internal precision, ÷2 final gain compensation by right-shift. The interpolation rate is selected per channel via the `CIC` opcode (HOW_TO_USE.md, opcode `0xA`), so different channels can run at different effective synthesis rates while the LVDS clock stays at the DAC's 200 MHz.

→ Paper · [`paper_phase18/`](docs/implementation/phases/paper_phase18/) · PDF [`phase18_cic.pdf`](docs/implementation/doks/phase18_cic.pdf)

![CIC interpolator pipeline](docs/Images/readme_figures/cic_pipeline.png)

### 3.8 TPDF dither — PL, last stage before LVDS

Truncation of the 16-bit synthesis path produces tonal quantisation harmonics at low amplitudes. A per-channel triangular-PDF dither, generated from a 32-bit LFSR as `Uₐ + U_b − 255` per the paper-phase 21 architecture figure, is added to the sample stream before the LVDS DDR output stage. Dither amplitude is AXI-configurable from 1 to 8 LSBs (`CTRL[11:8] = dither_bits`). The error spectrum decorrelates from the signal — see the SFDR comparison in [`paper_phase21/`](docs/implementation/phases/paper_phase21/).

→ Paper · [`paper_phase21/`](docs/implementation/phases/paper_phase21/) · PDF [`phase21_dithering.pdf`](docs/implementation/doks/phase21_dithering.pdf)

|                                                                                |                                                                                |
|--------------------------------------------------------------------------------|--------------------------------------------------------------------------------|
| ![Dither block-level architecture](docs/Images/readme_figures/dither_arch.png) | ![TPDF distribution](docs/Images/readme_figures/dither_tpdf.png)               |

### 3.9 Delta-update and DDR ping-pong

Two 16 MB DDR buffers sit at `0x11000000` (Buffer A) and `0x12000000` (Buffer B); one is active for DMA into the PL, the other is the staging target. `CMD_DELTA_UPDATE 0x30` carries a payload of `[offset:4][bytes]` and patches that region of the inactive buffer in place (the patch length is implicit in the frame header), so a long waveform can be edited segment-by-segment without re-uploading the whole stream. `CMD_SWAP 0x60` then atomically retargets the AXI-DMA descriptor and the IPC `active_buf` pointer to the patched buffer. The DAC continues to be fed from the previously active buffer until the swap commits, so the transition is glitch-free.

→ Paper · [`paper_phase27/`](docs/implementation/phases/paper_phase27/) · PDF [`phase27_double_buffer.pdf`](docs/implementation/doks/phase27_double_buffer.pdf)

---

## 4 · Phases and papers

The system was built in 27 numbered phases plus an integration phase, each documented as a self-contained paper covering design, simulation, hardware test, and timing. The papers are the canonical reference for the bit-level encoding of every opcode and the function of every register.

> The full project monograph stitches all phases together → [`docs/implementation/phases/full_project_monograph/monograph.pdf`](docs/implementation/phases/full_project_monograph/monograph.pdf)
>
> Compiled per-phase PDFs → [`docs/implementation/doks/`](docs/implementation/doks/)

| #  | Phase                      | Paper                                                                                                                                   | PDF                                                                                                          |
|----|----------------------------|-----------------------------------------------------------------------------------------------------------------------------------------|--------------------------------------------------------------------------------------------------------------|
| 01 | Vivado / PS clocks         | [`paper_phase01/`](docs/implementation/phases/paper_phase01/)                                                                           | [`phase01_vivado_ps_clocks.pdf`](docs/implementation/doks/phase01_vivado_ps_clocks.pdf)                      |
| 02 | DAC LVDS interface         | [`paper_phase02/`](docs/implementation/phases/paper_phase02/)                                                                           | [`phase02_dac_lvds_interface.pdf`](docs/implementation/doks/phase02_dac_lvds_interface.pdf)                  |
| 03 | DAC SPI master             | [`paper_phase03/`](docs/implementation/phases/paper_phase03/)                                                                           | [`phase03_spi_master.pdf`](docs/implementation/doks/phase03_spi_master.pdf)                                  |
| 04 | AXI register file          | [`paper_phase04/`](docs/implementation/phases/paper_phase04/)                                                                           | [`phase04_axi_registers.pdf`](docs/implementation/doks/phase04_axi_registers.pdf)                            |
| 05 | Forward differencing       | [`paper_phase05/`](docs/implementation/phases/paper_phase05/)                                                                           | [`phase05_forward_diff.pdf`](docs/implementation/doks/phase05_forward_diff.pdf)                              |
| 06 | 4-channel evaluator        | [`paper_phase06/`](docs/implementation/phases/paper_phase06/)                                                                           | [`phase06_4ch_evaluator.pdf`](docs/implementation/doks/phase06_4ch_evaluator.pdf)                            |
| 07 | Coefficient FIFO           | [`paper_phase07/`](docs/implementation/phases/paper_phase07/)                                                                           | [`phase07_coeff_fifo.pdf`](docs/implementation/doks/phase07_coeff_fifo.pdf)                                  |
| 08 | Instruction decoder        | [`paper_phase08/`](docs/implementation/phases/paper_phase08/)                                                                           | [`phase08_instruction_decoder.pdf`](docs/implementation/doks/phase08_instruction_decoder.pdf)                |
| 09 | Decoder enhancements       | [`paper_phase09/`](docs/implementation/phases/paper_phase09/)                                                                           | [`phase09_decoder_enhancements.pdf`](docs/implementation/doks/phase09_decoder_enhancements.pdf)              |
| 10 | Trigger system             | [`paper_phase10/`](docs/implementation/phases/paper_phase10/)                                                                           | [`phase10_trigger_system.pdf`](docs/implementation/doks/phase10_trigger_system.pdf)                          |
| 11 | Gain / offset              | [`paper_phase11/`](docs/implementation/phases/paper_phase11/)                                                                           | [`phase11_gain_offset.pdf`](docs/implementation/doks/phase11_gain_offset.pdf)                                |
| 12 | CORDIC                     | [`paper_phase12/`](docs/implementation/phases/paper_phase12/)                                                                           | [`phase12_cordic.pdf`](docs/implementation/doks/phase12_cordic.pdf)                                          |
| 13 | SINE opcode                | [`paper_phase13/`](docs/implementation/phases/paper_phase13/)                                                                           | [`phase13_sine.pdf`](docs/implementation/doks/phase13_sine.pdf)                                              |
| 14 | Superposition              | [`paper_phase14/`](docs/implementation/phases/paper_phase14/)                                                                           | [`phase14_superposition.pdf`](docs/implementation/doks/phase14_superposition.pdf)                            |
| 15 | CHIRP                      | [`paper_phase15/`](docs/implementation/phases/paper_phase15/)                                                                           | [`phase15_chirp.pdf`](docs/implementation/doks/phase15_chirp.pdf)                                            |
| 16 | LOOP                       | [`paper_phase16/`](docs/implementation/phases/paper_phase16/)                                                                           | [`phase16_loop.pdf`](docs/implementation/doks/phase16_loop.pdf)                                              |
| 17 | BRANCH                     | [`paper_phase17/`](docs/implementation/phases/paper_phase17/)                                                                           | [`phase17_branch.pdf`](docs/implementation/doks/phase17_branch.pdf)                                          |
| 18 | CIC interpolator           | [`paper_phase18/`](docs/implementation/phases/paper_phase18/)                                                                           | [`phase18_cic.pdf`](docs/implementation/doks/phase18_cic.pdf)                                                |
| 19 | Quintic accumulator        | [`paper_phase19/`](docs/implementation/phases/paper_phase19/)                                                                           | [`phase19_quintic.pdf`](docs/implementation/doks/phase19_quintic.pdf)                                        |
| 20 | Variable degree            | [`paper_phase20/`](docs/implementation/phases/paper_phase20/)                                                                           | [`phase20_variable_degree.pdf`](docs/implementation/doks/phase20_variable_degree.pdf)                        |
| 21 | TPDF dither                | [`paper_phase21/`](docs/implementation/phases/paper_phase21/)                                                                           | [`phase21_dithering.pdf`](docs/implementation/doks/phase21_dithering.pdf)                                    |
| 22 | PetaLinux + OpenAMP        | [`paper_phase22/`](docs/implementation/phases/paper_phase22/)                                                                           | [`phase22_petalinux_openamp.pdf`](docs/implementation/doks/phase22_petalinux_openamp.pdf)                    |
| 23 | Bare-metal Core 1          | [`paper_phase23/`](docs/implementation/phases/paper_phase23/)                                                                           | [`phase23_baremetal_core1.pdf`](docs/implementation/doks/phase23_baremetal_core1.pdf)                        |
| 24 | TCP server                 | [`paper_phase24/`](docs/implementation/phases/paper_phase24/)                                                                           | [`phase24_tcp_server.pdf`](docs/implementation/doks/phase24_tcp_server.pdf)                                  |
| 25 | Spline fitter              | [`paper_phase25/`](docs/implementation/phases/paper_phase25/)                                                                           | [`phase25_spline_fitter.pdf`](docs/implementation/doks/phase25_spline_fitter.pdf)                            |
| 26 | PC client                  | [`paper_phase26/`](docs/implementation/phases/paper_phase26/)                                                                           | [`phase26_pc_client.pdf`](docs/implementation/doks/phase26_pc_client.pdf)                                    |
| 27 | Double-buffer              | [`paper_phase27/`](docs/implementation/phases/paper_phase27/)                                                                           | [`phase27_double_buffer.pdf`](docs/implementation/doks/phase27_double_buffer.pdf)                            |
| 28 | Integration notes          | [`paper_phase28/`](docs/implementation/phases/paper_phase28/)                                                                           | [`phase28_integration.pdf`](docs/implementation/phases/paper_phase28/phase28_integration.pdf)                |
| —  | FSM documentation          | [`paper_fsm_documentation/`](docs/implementation/phases/paper_fsm_documentation/)                                                       | [`fsm_documentation.pdf`](docs/implementation/doks/fsm_documentation.pdf)                                    |
| —  | Timing-closure paper       | [`paper_timing_closure/`](docs/implementation/phases/paper_timing_closure/)                                                             | [`timing_closure.pdf`](docs/implementation/doks/timing_closure.pdf)                                          |
| —  | Optimisation framework     | [`paper_opt/`](docs/implementation/phases/paper_opt/)                                                                                   | [`opt_timing_framework.pdf`](docs/implementation/doks/opt_timing_framework.pdf)                              |
| —  | Compression review         | [`paper_compression/`](docs/implementation/phases/paper_compression/)                                                                   | [`compression_systems.pdf`](docs/implementation/phases/paper_compression/compression_systems.pdf)            |
| —  | Complete project document  | —                                                                                                                                       | [`ufis_na_awg_complete_documentation.pdf`](docs/implementation/doks/ufis_na_awg_complete_documentation.pdf)  |

### Build artefacts

| Artefact                   | Location                                                                                |
|----------------------------|-----------------------------------------------------------------------------------------|
| Vivado bitstream project   | [`fpga/projects/ufis_na_awg/`](fpga/projects/ufis_na_awg/)                              |
| RTL sources (Verilog + XDC)| [`fpga/projects/ufis_na_awg/`](fpga/projects/ufis_na_awg/)                              |
| Out-of-context phase tree  | [`fpga/projects/phase02_ooc/`](fpga/projects/phase02_ooc/)                              |
| PetaLinux project          | [`petalinux/ufis_na_linux/`](petalinux/ufis_na_linux/)                                  |
| Core 0 firmware            | [`firmware/core0/awg_server.c`](firmware/core0/awg_server.c)                            |
| Core 1 firmware            | [`firmware/core1/`](firmware/core1/) (`awg_core1.c`, `startup.S`, `lscript.ld`)         |
| Host CLI / Python client   | [`software/ufisna_awg/`](software/ufisna_awg/)                                          |
| Waveform compiler          | [`software/awg_compiler/`](software/awg_compiler/)                                      |
| Tools (build / capture)    | [`tools/`](tools/)                                                                      |
| SD-card image layout       | [`sd_card/`](sd_card/)                                                                  |

The build target is **WNS = 0 ns** under a 50 %-of-device resource budget (LUT 8 800 / FF 17 600 / DSP 40 / BRAM 30); the timing-closure paper documents how that is held.

---

## 5 · Output measurements

Bench captures of the device output:

|                                                                                              |                                                                                                            |
|----------------------------------------------------------------------------------------------|------------------------------------------------------------------------------------------------------------|
| ![Sinus capture](docs/Images/Image-Sinus.bmp)                                                | ![Mixed-signal sinus capture](docs/Images/Mixed_Signal_sinual.bmp)                                         |
| Sine output.                                                                                 | Mixed-signal sine capture.                                                                                 |
| ![Rectangle](docs/Images/Rechteck.bmp)                                                       | ![Mixed-signal capture with triangle](docs/Images/Mixed_Signal_Dreieck.bmp)                                |
| Rectangle output.                                                                            | Mixed-signal capture with a triangle.                                                                      |

A note on the measurement chain: lab-grade test equipment was not available for these captures, and **DIY-built BNC↔SMA connectors** were used in the signal path. The captures should be read with that in mind.

![Bench setup with the device, the V1 PSU and the DIY BNC↔SMA leads](docs/Images/Board-tests/PXL_20260507_061606647.jpg)

---

## 6 · Versions and devices

### 6.1 V1 — metal-case prototype

The project was first built around a metal case. This was the prototype.

> Bench archive: [`docs/Images/Board-tests/`](docs/Images/Board-tests/)
> V1 photos: [`docs/Images/Board-tests/V1_Prototype/`](docs/Images/Board-tests/V1_Prototype/)

The prototype worked, but it had cooling issues — there was no airflow path over the FPGA and DAC heatsinks. The fix in later versions was custom internal air channels. At this time the system was powered by a compact custom-built PSU, housed in the same case style, containing a Ringkerntrafo (toroidal mains transformer) and Spannungsregler (voltage regulators).

### 6.2 V2 — SLA 3D-printed chassis (sky-blue and grey)

V2 used an SLA 3D-printed case — one in sky-blue, one in grey. The material was chosen for fast availability and its lack of conduction. In hindsight a thin conductive layer for shielding would have been good given the electrical noise and emissions involved.

The case is closed by an FDM-printed top, a slid-in cover with custom-printed air channels and a fan mounted directly above the chip heatsinks. The channels route air over the board and out through slits at the front and back. I reused the same cover geometry for both ends, so the back slit ended up undersized — most of the airflow exits through the front. A redesign would widen the back slit. The cover also has a slit for the LAN connector.

### 6.3 Power supplies

**V1 PSU.** Custom-built in the same compact case as the V1 main unit. Built around a Ringkerntrafo (toroidal mains transformer) plus voltage regulators (Spannungsregler).

**V2 PSU — modded HP Proliant 460W.**

![V2 PSU — modded HP Proliant 460W](docs/Images/Board-tests/PXL_20260506_174746518.jpg)

V2 was also driven by a larger PSU, shown above. Built around an **HP Proliant 460W** server PSU, modded to output the needed rail voltages, then fed through DC–DC isolation circuitry and finally regulated by low-dropout regulators (LDOs). It is physically larger than the V1 box but offers higher efficiency, higher headroom, and no thermal issues under load.

The PSU exposes three output connectors:

- one for the AWG board,
- one for frequency-meter / multimeter devices,
- one as a standard power connector.

This is because the PSU was designed — and is still in use — in my homelab for powering different projects. It features a symmetric positive-and-negative **±15 V, ±12 V, ±9 V, ±5 V, ±3.3 V, ±1.8 V** rail map. All rails together can draw up to **400 W**, each individual rail is limited to **10 A**, and the GND return can sink up to **15 A**.

---

## 7 · AI architecture used to build this

Several AI tools were used during development.

**Hosted models.** OpenAI, Anthropic, and Google.

**Local LLMs.** Qwen 3.6, Gemma 3, and Qwen Coder 3.5, served through **TurboQuant** and **AirLLM**. The local fleet was used mostly for monitoring the progress of automated tasks and for indexing work, and was run in swarms to reduce hallucination and bad outputs. Most hallucinations and bad outputs were caught and dropped by the two-module architecture before they reached me.

**Key system.** AI tools were not bound only by rules files (e.g. `claude.md` files); they were also gated by a key system that blocked any model from advancing past a review or "skipping" it on its own. A key — issuable only by reviewer models — was required to unlock the next file or step. This is what kept long automated runs from getting sloppy.

**Multi-stage agent architecture.** The actual implementation work was performed by a multi-stage AI agent architecture, reviewed across **at least three AI review stages plus a final human review stage**.

**Where it ran.** Development on a Linux system, using **Vivado 2025.2** and **PetaLinux 2025.2** (Linux 6.12.40). The development interface and the human review stream were on an Ubuntu system. The build pipeline ran on a SUSE server.

---

## 8 · Knowledge management — Graphify

Knowledge was managed through a **Graphify** pipeline. The structure:

1. Every file in the project was indexed and managed in a graph-based note system.
2. Relevant files were tagged as such; learnings about subsystems were labelled and versioned.
3. Every three days of active development a *cleaning cycle* re-read every version-tagged file for relevance.
4. The pipeline prunes itself: only true content, and content that belongs to ongoing development, testing, debugging, or version work, is kept.

At peak the graph reached **≈ 25.7 k files**. Two snapshots that visualise the knowledge system:

|                                                                                  |                                                                                  |
|----------------------------------------------------------------------------------|----------------------------------------------------------------------------------|
| ![Graphify ~12 k snapshot](docs/Images/Grafity_graph_12k_v2.png)                 | ![Graphify ~20 k snapshot](docs/Images/Grafity_graph_20k_v2.png)                 |

---

## 9 · Repository layout

```
HOW_TO_USE.md                 Full user manual — register map, protocol, troubleshooting
README.md                     ← this file

docs/
  implementation/
    phases/                   Per-phase paper folders (LaTeX + figures)
    doks/                     Compiled per-phase paper PDFs
  Images/                     Bench photos, scope captures, graph snapshots
  Images/readme_figures/      Renders used in this README

fpga/projects/ufis_na_awg/    Vivado 2025.2 project + RTL + XDC
fpga/projects/phase02_ooc/    OOC phase project

firmware/core0/               Linux user-space TCP server (awg-server)
firmware/core1/               Bare-metal real-time core (DMA + SPI)
firmware/petalinux_sources/   PetaLinux workspace metadata
firmware/device_trees/        Device-tree fragments

petalinux/ufis_na_linux/      PetaLinux 2025.2 project (project-spec, recipes, docs)

software/ufisna_awg/          Python CLI + client lib (`ufis-na ...`)
software/awg_compiler/        Waveform → 64-bit instruction compiler
software/pc_control/          Lower-level clients, daemons, UI scaffolding

sd_card/                      SD-card image layout (boot + persistent slots)
primitive_tables.hex          BRAM init for the 8 × 128 primitive ROM
tools/                        Build, timing, packaging, and figure-generation helpers
                              (e.g. `bit_to_bin.py`, `cross_build_awg_server.sh`,
                              `optimized_build.tcl`, `multi_seed_build.tcl`,
                              `wns_regression_tracker.py`, `plot_cordic_error.py`,
                              `gen_primitive_tables.py`)
```

For the exact register map, opcode bit-layouts, command frames, troubleshooting table, and bring-up sequence, go directly to [`HOW_TO_USE.md`](HOW_TO_USE.md).

---

## 10 · Closing

Building this system was an opportunity to go deeper on FPGAs, and on the software and tooling that surrounds them. I came out of it knowing a lot more than when I started. If you have questions about any subsystem, I am happy to answer them.

— Nils Achermann

*Fueled by passion and a lot of mate.*
