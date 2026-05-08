# UFIS_NA AWG — How To Use

Author: Nils_Achermann
Status: Complete user guide for the UFIS_NA AWG hardware and software stack.

---

## 1. What this system is

UFIS_NA is a general-purpose, instruction-driven Arbitrary Waveform Generator
implemented on the Avnet MicroZed (Zynq-7000 XC7Z010-1CLG400C) plus a custom
4-channel DAC carrier board. It generates arbitrary analog signals over four
single-ended outputs at up to 100 MS/s per channel.

It is NOT a quantum, ion-trap, or domain-specific instrument. The hardware
generates whatever waveform the host uploads, encoded as a stream of 64-bit
instructions or as raw samples.

Key numbers:

| Property                | Value                                    |
|-------------------------|------------------------------------------|
| FPGA                    | Xilinx Zynq XC7Z010-1CLG400C (MicroZed)  |
| DACs                    | 2 x Maxim MAX5898 (16-bit, dual I/Q)     |
| Output channels         | 4 (DAC1-I, DAC1-Q, DAC2-I, DAC2-Q)       |
| Output range            | +/- 10 V single-ended                    |
| Data clock              | 200 MHz LVDS DDR                         |
| Per-channel sample rate | 100 MS/s (SELIQ time-multiplex)          |
| AXI clock               | 100 MHz                                  |
| Network interface       | 1 GbE (TCP)                              |
| Default IP              | 192.168.2.50                             |
| SSH credentials         | petalinux / petalinux                    |
| Waveform server port    | TCP 33285                                |
| Bitstream loader port   | TCP 5001                                 |

---

## 2. System architecture at a glance

```
+------------------+   1 GbE    +-------------------+
| Host PC          | <--------> | MicroZed (Zynq)   |
| ufis-na CLI /    |            |  PS Core 0 (Linux)|
| Python client    |            |   awg-server.c    |
+------------------+            |  PS Core 1 (BMAL) |
                                |   awg_core1.c     |
                                |   - DMA program   |
                                |   - SPI bring-up  |
                                +---------+---------+
                                          | AXI 100 MHz
                                          v
                       +------------------+--------------------+
                       |              PL custom IP             |
                       |   trigger -> instr_decoder ->         |
                       |   forward_diff_eval -> gain/offset -> |
                       |   CIC -> dither -> DAC LVDS output    |
                       +------------------+--------------------+
                                          | LVDS 200 MHz DDR
                                          v
                                +-----------------+
                                | 2 x MAX5898 DAC |--> 4 BNCs
                                +-----------------+
```

- Core 0 (Linux, PetaLinux build): TCP server, JSON-free binary protocol,
  bitstream load, IPC dispatch to Core 1.
- Core 1 (bare-metal, OpenAMP): hard real-time DAC bring-up, SPI verify-retry,
  DMA descriptor management, deterministic START/STOP.
- PL fabric: instruction fetch -> opcode decode -> waveform synthesis (forward
  differencing, CORDIC sine, chirp, splines) -> 4-channel evaluator -> per-
  channel gain/offset -> CIC interpolator -> TPDF dither -> LVDS output.

A waveform on the host is compiled to a stream of 64-bit instructions, DMA'd
into one of two 16 MB DDR ping-pong buffers, and played by the PL state machine.

---

## 3. First-time bring-up

### 3.1 Power and link

1. Connect the carrier board to the MicroZed and power up.
2. Plug Ethernet to the board. Set the host PC's NIC to a static IP in
   `192.168.2.0/24` (e.g. `192.168.2.10`, mask `255.255.255.0`).
3. Verify the link: `ping 192.168.2.50` should respond within a few seconds
   of boot.
4. SSH in to confirm: `ssh petalinux@192.168.2.50` (password: `petalinux`).

### 3.2 Loading a bitstream

The PetaLinux image auto-loads a default bitstream from SD card at boot. To
replace it without rebooting:

```
# Send a .bin bitstream over TCP to the bitstream loader on port 5001
nc -w 15 192.168.2.50 5001 < fpga/projects/ufis_na_awg/ufis_na_awg.runs/impl_*/ufis_na_top.bin
```

The loader writes the bitstream to `/lib/firmware/` and calls `fpgautil` to
program the PL. The awg-server restarts automatically once the new PL is up.

Convert a `.bit` to a `.bin` if needed:

```
python3 tools/bit_to_bin.py ufis_na_top.bit ufis_na_top.bin
```

### 3.3 Sanity check

```
# From the host PC, after the bitstream is loaded:
python3 -m ufisna_awg.cli status
```

You should see `core1_ready=1`, `pl_magic=0xDEA7FACE`, `running=0`.

---

## 4. Sending waveforms (Python CLI)

The `ufisna_awg` package on the host PC is the easiest way to drive the board.

### 4.1 Install

```
cd software
pip install -e ufisna_awg/
```

### 4.2 Standard commands

```
ufis-na status
ufis-na upload sine   --freq 1e6  --amp 32767 --ch 0,1
ufis-na upload square --freq 1e3  --ch 0
ufis-na upload ramp   --ch 0
ufis-na upload const  --value 32768 --ch 0,1,2,3
ufis-na upload file   waveform.csv --ch 0 --compress auto
ufis-na start
ufis-na stop
ufis-na swap
ufis-na gain    --ch 0 --gain 0.5 --offset 0
ufis-na trigger --config 0x01 --delays 100,0,0,0
ufis-na preload --file waveform.bin --slot 0
ufis-na play-slot   --slot 0
ufis-na delete-slot --slot 0
ufis-na sequence    --slots 0,1,2
```

`--host` and `--port` override the defaults `192.168.2.50:33285`.

### 4.3 Programmatic use

```python
from ufisna_awg.client import AWGClient

with AWGClient("192.168.2.50") as awg:
    awg.upload_sine(freq=1e6, amp=32767, channels=[0, 1])
    awg.start()
    print(awg.status())
    awg.stop()
```

For higher-level waveform construction (multi-segment, chirp, branching),
use the compiler:

```python
from awg_compiler import AWGCompiler
prog = (AWGCompiler()
        .ramp(channel=0, start=-32768, end=32767, samples=1000)
        .hold(channel=0, value=32767, samples=500)
        .sine(channel=0, freq=1e6, amp=20000, samples=10000)
        .end()
        .build())
```

`prog` is a list of 64-bit instructions ready to be uploaded.

---

## 5. TCP protocol (port 33285)

### 5.1 Frame format

All messages, request and response:

```
+--------+--------+----------------+-----------------+
| cmd    | flags  | length (LE16)  | payload[length] |
| 1 byte | 1 byte | 2 bytes        |                 |
+--------+--------+----------------+-----------------+
```

`length` is the payload size, capped at 65535 bytes. Multi-frame transfers
are not supported by the protocol itself; large waveforms are split by the
client and reassembled by the server through `DELTA_UPDATE`.

### 5.2 Commands

| cmd  | Name           | Payload                                          | Effect                                          |
|------|----------------|--------------------------------------------------|-------------------------------------------------|
| 0x10 | UPLOAD         | raw waveform bytes                               | Write to inactive DDR buffer + DMA + LOAD       |
| 0x04 | UPLOAD_LZ4     | LZ4-compressed waveform                          | Decompress server-side, then UPLOAD             |
| 0x20 | START          | (empty)                                          | Set CTRL[0]=1, AWG begins playing               |
| 0x21 | STOP           | (empty)                                          | Clear CTRL[0]                                   |
| 0x30 | DELTA_UPDATE   | [offset:4][bytes]                                | Patch one segment of the inactive buffer        |
| 0x40 | SET_TRIGGER    | [cfg:4][delay0:4][delay1:4][delay2:4][delay3:4]  | Write trigger config + per-channel delay        |
| 0x50 | SET_GAIN       | [ch:1][gain:4 fixed-point][offset:4]             | Per-channel gain/offset, sent to PL + Core 1    |
| 0x60 | SWAP           | (empty)                                          | Atomic ping-pong: reprogram DMA + IPC SWAP      |
| 0x70 | GET_STATUS     | (empty)                                          | Server replies with STATUS frame (cmd=0xF0)     |
| 0x71 | CMD_CAPTURE    | [channel:1][n_samples:4 LE]                      | Snapshot dbg_chN_output (16384 samples max)     |
| 0x80 | PRELOAD        | [slot:1][bytes]                                  | Load a waveform into one of 8 SD-card slots     |
| 0x81 | PLAY_SLOT      | [slot:1]                                         | DMA from slot N straight into the active buffer |
| 0x83 | DELETE_SLOT    | [slot:1]                                         | Free a preload slot                             |

Responses are issued by the server:

| cmd  | Name   | Payload                                |
|------|--------|----------------------------------------|
| 0xF0 | STATUS | 32-byte `status_resp_t` (see 5.3)      |
| 0xFF | ERROR  | [code:4 LE][message string, no NUL]    |

The server responds to every request, even simple ones (START/STOP echo back
either STATUS or ERROR). 30-second receive timeout, TCP_KEEPALIVE on. Single
client at a time.

### 5.3 STATUS response

```c
struct status_resp_t {
    uint32_t core1_status;   // IPC core1_status value
    uint32_t pl_ctrl;        // PL CTRL register snapshot
    uint32_t pl_magic;       // PL MAGIC register; should be 0xDEA7FACE
    uint8_t  active_buf;     // 0 = Buffer A active, 1 = Buffer B active
    uint8_t  running;        // 1 = AWG output enabled (CTRL[0] = 1)
    uint8_t  core1_ready;    // 1 = Core 1 STATUS_READY or STATUS_RUNNING
    uint8_t  reserved;
    uint32_t buf_a_size;     // Last upload size to Buffer A (bytes)
    uint32_t buf_b_size;     // Last upload size to Buffer B (bytes)
    uint32_t upload_count;   // Total successful uploads since startup
    uint32_t error_count;    // Total errors since startup
};                           // 32 bytes packed
```

---

## 6. Instruction set (PL opcodes)

Waveforms are sequences of 64-bit instructions. Bits [63:60] are the opcode;
the remaining 60 bits are the operand field, layout depending on opcode.

| Opcode | Mnemonic | Description                                                    |
|--------|----------|----------------------------------------------------------------|
| 0x0    | HOLD     | Output a constant DAC code for N samples                       |
| 0x1    | RAMP     | Linear interpolation between two endpoints                     |
| 0x2    | SPLINE   | Cubic spline segment (online forward-difference evaluation)    |
| 0x3    | QUINTIC  | Order-5 spline (5-stage forward-difference accumulator)        |
| 0x4    | SINE     | Single-frequency sine via CORDIC + frequency accumulator       |
| 0x5    | CHIRP    | Linear chirp f0 -> f1 over N samples                           |
| 0x6    | MOD      | Per-segment modulation (amplitude or frequency)                |
| 0x7    | LOOP     | Repeat the next M instructions K times (nested up to 4 deep)   |
| 0x8    | TRIGGER  | Wait for trigger (per-channel, configurable delay)             |
| 0x9    | BRANCH   | Conditional jump on trigger or comparator state                |
| 0xA    | CIC      | Set CIC interpolator decimation factor (1..R) per channel      |
| 0xB    | GAIN     | Set per-channel gain/offset inline (no AXI roundtrip)          |
| 0xC    | RAW      | Stream raw 16-bit samples directly (no synthesis)              |
| 0xD    | PRIM     | Replay a stored primitive (Gaussian, sinc, Hann, exp, etc.)    |
| 0xE    | KFRAME   | Keyframe: marks a synchronisation boundary across channels     |
| 0xF    | END      | Stop and return to idle (or wrap to start if LOOP outermost)   |

Built-in primitives in `primitive_tables.hex` (8 x 128 16-bit samples):
Gaussian, sinc, Hanning, Hamming, raised-cosine, exp-rise, exp-decay,
half-sine. Regenerate with `python3 tools/gen_primitive_tables.py`.

For the bit-level encoding of each opcode see the phase papers in
`docs/implementation/phases/paper_phase08/` (decoder), `paper_phase13/`
(SINE), `paper_phase15/` (CHIRP), `paper_phase16/` (LOOP),
`paper_phase17/` (BRANCH), `paper_phase19/` (QUINTIC), `paper_phase20/`
(variable-degree), `paper_phase21/` (dithering).

---

## 7. AXI register map

Base address: `0x43C00000` (1 KB region, M_AXI_GP0, 100 MHz domain).

| Offset | Name           | R/W | Description                                          |
|--------|----------------|-----|------------------------------------------------------|
| 0x00   | CTRL           | RW  | bit[0] ENABLE; bit[1] reserved; rest reserved        |
| 0x10   | TRIGGER_CFG    | RW  | sw_trigger | ch_mask | edge_sel (see awg_registers.v) |
| 0x18   | TRIG_DELAY[0]  | RW  | Channel 0 trigger delay in samples                   |
| 0x1C   | TRIG_DELAY[1]  | RW  | Channel 1 trigger delay                              |
| 0x20   | TRIG_DELAY[2]  | RW  | Channel 2 trigger delay                              |
| 0x24   | TRIG_DELAY[3]  | RW  | Channel 3 trigger delay                              |
| 0x30   | GAIN[0]        | RW  | Channel 0 gain (Q1.15)                               |
| 0x34   | OFFSET[0]      | RW  | Channel 0 offset (signed 16-bit)                     |
| 0x38   | GAIN[1]        | RW  | Channel 1 gain                                       |
| 0x3C   | OFFSET[1]      | RW  | Channel 1 offset                                     |
| 0x40   | GAIN[2]        | RW  | Channel 2 gain                                       |
| 0x44   | OFFSET[2]      | RW  | Channel 2 offset                                     |
| 0x48   | GAIN[3]        | RW  | Channel 3 gain                                       |
| 0x4C   | OFFSET[3]      | RW  | Channel 3 offset                                     |
| 0x50   | SPI_CTRL       | RW  | DAC SPI command register (chip-select, write-strobe) |
| 0x54   | SPI_DATA       | RW  | DAC SPI write payload (addr | data)                  |
| 0x58   | SPI_STAT       | R   | SPI busy/done/error flags                            |
| 0x5C   | SPI_RX         | R   | DAC SPI readback byte                                |
| 0x70   | DMA_CTRL       | RW  | AXI-DMA control / status                             |
| 0xFC   | MAGIC          | R   | Returns `0xDEA7FACE` if PL alive                     |

You can poke registers directly from Linux:

```
# On the board, as petalinux user:
devmem 0x43C000FC   # should print 0xDEA7FACE
devmem 0x43C00000 32 0x00000001   # ENABLE
```

---

## 8. Memory layout (DDR reserved regions)

| Address      | Size  | Purpose                           |
|--------------|-------|-----------------------------------|
| 0x10000000   | 16 MB | Core 1 firmware code (`.elf`)     |
| 0x11000000   | 16 MB | Waveform Buffer A (ping)          |
| 0x12000000   | 16 MB | Waveform Buffer B (pong)          |
| 0x13000000   | 64 KB | IPC shared area (Linux <-> Core 1) |
| 0x14000000   | 128 MB | SD-card preload slots (16 MB x 8) |

The reservations are declared in
`petalinux/ufis_na_linux/project-spec/meta-user/recipes-bsp/device-tree/files/`.

Single-frame waveform upload via TCP is capped by the 16-bit length field at
65535 bytes (32767 samples). Larger waveforms must use the SD-card preload
path or chunked DELTA_UPDATE patches.

---

## 9. Triggering, gain, and capture

### 9.1 Triggering

`TRIGGER_CFG` bits:

```
[0]     SW_TRIGGER          self-clearing software trigger pulse
[7:4]   CH_MASK             one-hot per channel; 1 = waits for trigger
[9:8]   EDGE_SEL            00 rising, 01 falling, 10 both, 11 high-level
```

`TRIG_DELAY[ch]` is in 100 MHz sample ticks. Range: 0..2^32-1 (~42 s).

Issue:
```
ufis-na trigger --config 0x01 --delays 1000,500,0,0
```
to fire a software trigger that releases channels 0 and 1 with a 10 us and
5 us delay respectively (the others are not gated).

### 9.2 Gain / offset

Both channels' `gain` is Q1.15 fixed-point: `0x8000` is unity, `0x4000` is
0.5x, `0xC000` is 1.5x. `offset` is signed 16-bit in DAC code units. The
SET_GAIN TCP command writes both PL registers atomically and informs Core 1
so any active DMA stays aligned.

### 9.3 Hardware capture (CMD_CAPTURE)

```
ufis-na capture --ch 0 --n 8192 --out trace.npy
```

snapshots `dbg_ch0_output` into the IPC capture buffer and ships it back over
TCP. Capture rate is 5..20 MS/s (best case), max 16384 samples per request.

---

## 10. Building the firmware (host side)

The repository contains source for three independent build artefacts:

### 10.1 Vivado bitstream

```
cd vivado-timing-optimizer        # the project's TCL build wrapper
./vtopt build ../fpga/projects/ufis_na_awg/ufis_na_awg.xpr ufis_release
```

`vtopt` runs the 14-stage timing-optimisation pipeline: synth ->
multi-directive opt_design -> place -> route -> phys_opt with explicit
timing-failure escalation. The final bitstream lands in
`fpga/projects/ufis_na_awg/ufis_na_awg.runs/impl_ufis_release/`.

A zero-WNS build is the hard target. WNS < 0 ns is a blocker; fix at RTL,
not by relaxing constraints.

Resource budget on XC7Z010 (50% of device, never exceed):

| Resource | Budget |
|----------|--------|
| LUT      | 8800   |
| FF       | 17600  |
| DSP48E1  | 40     |
| BRAM     | 30     |

### 10.2 PetaLinux image

```
cd petalinux/ufis_na_linux
petalinux-build
petalinux-package --boot --fsbl images/linux/zynq_fsbl.elf \
                  --fpga ufis_na_top.bit --u-boot --force
# Copy images/linux/{BOOT.BIN,image.ub} to the SD card.
```

The build pulls Yocto layers fresh; `components/yocto/` is regenerable and
not committed to this repo.

### 10.3 Core 1 bare-metal

```
cd firmware/core1
make           # produces awg_core1.elf
```

`awg_core1.elf` is loaded by the awg-server at startup via remoteproc.
Source: `awg_core1.c`, `startup.S`, `lscript.ld`.

### 10.4 Core 0 user-space server

The Linux daemon `awg-server` lives in two places: the canonical source in
`firmware/core0/awg_server.c` and the same file mirrored into the PetaLinux
recipe at
`petalinux/ufis_na_linux/project-spec/meta-user/recipes-apps/awg-server/files/`.
The PetaLinux build picks up the recipe; the standalone copy is for ARM
cross-compile during development:

```
./tools/cross_build_awg_server.sh
scp firmware/core0/awg-server-arm petalinux@192.168.2.50:/tmp/
ssh petalinux@192.168.2.50 'sudo systemctl stop awg-server; sudo cp /tmp/awg-server-arm /usr/bin/awg-server; sudo systemctl start awg-server'
```

---

## 11. Writing your own client

The protocol is small enough to implement from scratch. The reference impl
is `software/ufisna_awg/client.py` (~300 lines). Minimal C example:

```c
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <unistd.h>
#include <string.h>

int awg_send(int fd, uint8_t cmd, const void *payload, uint16_t len) {
    uint8_t hdr[4] = { cmd, 0, len & 0xFF, len >> 8 };
    if (write(fd, hdr, 4) != 4) return -1;
    if (len && write(fd, payload, len) != len) return -1;
    return 0;
}

int main(void) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in a = { .sin_family = AF_INET, .sin_port = htons(33285) };
    inet_pton(AF_INET, "192.168.2.50", &a.sin_addr);
    connect(fd, (void*)&a, sizeof a);

    awg_send(fd, 0x70, NULL, 0);             // GET_STATUS
    /* read 4-byte header then 32-byte status_resp_t ... */

    awg_send(fd, 0x10, my_waveform, 65000);  // UPLOAD
    awg_send(fd, 0x20, NULL, 0);             // START
    sleep(2);
    awg_send(fd, 0x21, NULL, 0);             // STOP
    close(fd);
}
```

The compiler stage (host -> 64-bit instruction stream) is independent of the
network protocol; you only need to talk TCP if you want to drive the board
remotely. The `software/awg_compiler/` package is the canonical reference.

---

## 12. Repository layout

```
fpga/projects/ufis_na_awg/      Vivado project + RTL + XDC
fpga/projects/phase02_ooc/      Out-of-context phase project
fpga/projects/*.tcl             Per-phase build / sim TCL
firmware/core0/                 Linux user-space TCP server
firmware/core1/                 Bare-metal real-time core (DMA, SPI)
firmware/petalinux_sources/     PetaLinux workspace metadata
firmware/device_trees/          Device tree fragments

petalinux/ufis_na_linux/        PetaLinux project (project-spec, docs, tools)

software/awg_compiler/          Waveform -> instruction-stream compiler
software/ufisna_awg/            Python client + CLI (ufis-na ...)
software/pc_control/clients/    Lower-level client utilities
software/pc_control/services_and_ui/  Daemon helpers and UI scaffolding
software/pc_control/waveform_generator/  Waveform construction utilities
software/*.py                   Test / probe / pipeline scripts

tools/                          Build, capture, plot, packaging tools
tools/build_paper.py            LaTeX paper builder
tools/gen_primitive_tables.py   Regenerate primitive_tables.hex
tools/notebooklm_playwright.py  NotebookLM upload automation
tools/timing_budget_analysis.tcl  Timing-margin analysis helpers
tools/wns_regression_tracker.py  WNS history across builds

docs/implementation/doks/       Compiled per-phase paper PDFs (canonical)
docs/implementation/phases/     Per-phase paper folders (PDFs + figures)

primitive_tables.hex            BRAM init for waveform_primitives.v
deploy_and_test.sh              One-shot deploy-and-smoke-test script
redeploy_awg_server.sh          Restart server in place
run_2hz_sine.py                 End-to-end smoke test (2 Hz sine)
run_sine_output.py              Continuous-output regression test
fix_tb.py                       Testbench helper
```

---

## 13. Troubleshooting

| Symptom                          | First check                                                         |
|----------------------------------|---------------------------------------------------------------------|
| No reply on TCP 33285            | `ssh petalinux@... systemctl status awg-server`; check `journalctl -u awg-server -n 100`. |
| `pl_magic != 0xDEA7FACE`         | Bitstream not loaded, or wrong bitstream. Reload via port 5001.     |
| `core1_ready=0` after upload     | Core 1 ELF missing or crashed. `cat /sys/class/remoteproc/remoteproc0/state`. |
| DAC stuck at +/-9 V              | DAC SPI didn't bring up. Run with `--debug`; check `SPI_STAT` errors. Try `UFIS_NO_DAC_VERIFY=1` to bypass for headless dev.  |
| WNS < 0 ns in vtopt build        | Read `docs/implementation/phases/paper_timing_closure/` and the phase papers; never relax the constraint. |
| Gain/offset has no audible effect| Check Q1.15 encoding; `0x8000` is unity, not max. `SET_GAIN` command also re-syncs Core 1.        |
| Triggers fire but no output      | `CTRL[0]` not set. Issue `ufis-na start`.                          |
| LZ4 upload fails with code -3    | LZ4 frame has multiple blocks: known limitation; pre-decompress on host or upgrade. |

Server-side debug logs go to systemd journal:

```
ssh petalinux@192.168.2.50
sudo journalctl -u awg-server -f
sudo systemctl restart awg-server
sudo UFIS_DEBUG=1 systemctl restart awg-server   # verbose mode
```

---

## 14. Limitations and forward work

- Single TCP client at a time (the server is sequential by design — DMA
  ownership is not multiplexable).
- Per-frame upload capped at 65535 bytes (32767 samples). Use SD-card preload
  slots or chunked DELTA_UPDATE for longer waveforms.
- `OP_BRANCH` is supported but stack depth for nested LOOP is 4. Deeper
  nesting raises an instruction error.
- Hardware capture is best-effort 5..20 MS/s; for full-rate capture an
  external scope is still required.
- No floating-point on the data path: gain/offset are Q1.15, samples 16-bit
  signed.
- The FPGA targets the speed-grade-1 device. Speed-grade-2 closes timing
  faster but is not the reference build.

---

## 15. Quick reference

```
Default address                    192.168.2.50:33285
SSH                                petalinux / petalinux
Bitstream loader                   nc -w 15 192.168.2.50 5001 < file.bin
PL alive check                     devmem 0x43C000FC      -> 0xDEA7FACE
Enable / disable                   devmem 0x43C00000 32 0x1   /   0x0
Status from host                   ufis-na status
Sine, 1 MHz, ch 0+1                ufis-na upload sine --freq 1e6 --amp 32767 --ch 0,1
Start / stop                       ufis-na start / ufis-na stop
Hardware capture, 8192 samples     ufis-na capture --ch 0 --n 8192 --out trace.npy
Regenerate primitives              python3 tools/gen_primitive_tables.py
Vivado build                       cd vivado-timing-optimizer && ./vtopt build ../fpga/projects/ufis_na_awg/ufis_na_awg.xpr <tag>
PetaLinux build                    cd petalinux/ufis_na_linux && petalinux-build
Core 1 build                       cd firmware/core1 && make
ARM cross-build server             ./tools/cross_build_awg_server.sh
```
