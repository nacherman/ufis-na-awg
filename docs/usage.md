
Project:  UFIS_NA AWG System
File:     docs/usage.md
Author:   Nils_Achermann
Date:     2026-05-06
Version:  1.0

# UFIS_NA AWG — Diagnostic & Usage Log

---

## System Overview

- **Board**: Avnet MicroZed (Zynq XC7Z010)
- **DAC**: 2× MAX5898 (16-bit, dual I/Q)
  - DAC A (chip 1): ch0 (I) + ch1 (Q) → BNC 1/2
  - DAC B (chip 2): ch2 (I) + ch3 (Q) → BNC 3/4
- **Sample rate**: 100 MS/s
- **TCP port**: 33285 (192.168.2.50 default, override with `AWG_HOST` env var)
- **PL AXI base**: 0x43C00000

---

## Known Issues and Fixes (2026-05-06)

### Fix 1 — Core 1 never reached STATUS_RUNNING

`handle_start()` in `firmware/core0/awg_server.c` was writing `CTRL_ENABLE` directly
to the PL register instead of sending `IPC_CMD_START` (0x02) to Core 1. This made the
status report `running=True` while Core 1 remained in READY state and the waveform engine
produced DC-zero output.

**Fixed**: `handle_start()` and `handle_stop()` now use `send_ipc_cmd(IPC_CMD_START/STOP)`.

File: `firmware/core0/awg_server.c` — `handle_start()`, `handle_stop()`

---

### Fix 2 — Waveform played once then stopped

Single-period waveforms produced an `END` instruction immediately after the body, so
the engine played exactly N samples and went idle. The fix wraps the binary in
`LOOP(loop_count=0)` before upload. `loop_controller.v` interprets count=0 as infinite.

**Fixed**: `_wrap_infinite_loop(binary)` in `software/preview/_scope_style.py`.
`awg_upload()` calls compile → wrap → `upload_raw()`.

File: `software/preview/_scope_style.py`

---

### Fix 3 — Large waveforms exceeded upload limit

Waveforms >65,535 samples produce >65,534 bytes of instruction data, exceeding the
TCP 16-bit length field cap. Truncated to `samples[:65535]` before compilation.

**Fixed**: `_MAX_UPLOAD_SAMPLES = 65535` in `awg_upload()`.

File: `software/preview/_scope_style.py`

---

## Current Issue — ch0/ch1 (DAC A, BNC 1/2) no analog output

**Status**: Under investigation as of 2026-05-06.

BNC 3/4 (DAC B, ch2/ch3) output correctly after the three fixes above.
BNC 1/2 (DAC A, ch0/ch1) produce no analog output.

### Digital path confirmed active

Capture via `dbg_chN_output` (pre_go signal, before gain_offset/dither/LVDS):

| Channel | Capture span (DAC codes) | Status       |
|---------|--------------------------|--------------|
| ch0     | 24,573                   | ~54% of max  |
| ch1     | 45,055                   | full range   |
| ch2     | 45,051                   | full range   |
| ch3     | 45,055                   | full range   |

All 4 channels have an active digital signal. The fault is in the analog output path of DAC A.

ch0 span (~24k) vs ch1/ch2/ch3 (~45k): may reflect that ch0 carries only the I component
of the complex SINE instruction output, which is normal.

### DC injection test

Ran `set_gain(ch, gain=0.0, offset=24576)` on ch0 and ch1 for 3 s to force a constant
mid-scale DC output through gain_offset → dither → LVDS → DAC. This bypasses the waveform
instruction decoder entirely.

**Pending**: user scope observation of BNC 1/2 during injection.
- DC voltage observed → analog path alive; bug is in LVDS/dither/XOR mask
- 0 V observed → DAC A chip not driving; investigate SPI register readback or CLK_A

### Hypotheses

1. **SPI init for DAC A silently skipped** — `pl_spi_write_verify()` in `awg_server.c`
   retries 3× then returns -1. The server calls `if (init() != 0) return 1`, which should
   exit the process. If the server is responding on TCP, init likely succeeded, but the
   DAC register state should be verified via readback.

2. **CLK_A forwarding absent** — `ufis_na_top.v` lines 1462-1481 route 200 MHz to DAC1 CLK
   via U14 LVDS buffer. In 1x interpolation mode (reg 0x01=0x04) the chip uses DATACLK, not
   CLK_A, so this is probably not the cause.

3. **LVDS XOR mask** — `dac_lvds_output.v`: DAC1 mask=0xFFE4, DAC2=0xFFFE. Wrong mask would
   garble data, not silence it.

---

### SPI register readback (added 2026-05-06)

Added `CMD_SPI_READ = 0x72` to `awg_server.c` and `spi_read(dac, addr)` to `client.py`.
Requires server rebuild + redeploy.

**Deploy and test in one step:**
```bash
pip install paramiko          # one-time
python software/deploy_and_readback.py
```

This script: clears stale SSH host key → authenticates → copies source → builds on board → deploys → reads all DAC A/B registers and compares against expected init values.

**Expected init values (awg_server.c):**

| Register | Value | Meaning                       |
|----------|-------|-------------------------------|
| 0x00     | 0x00  | Clear reset (bit[5] self-clears) |
| 0x01     | 0x04  | No interp, LP mode, REAL      |
| 0x02     | 0x00  | Reserved                      |
| 0x05     | 0x0F  | Gain coarse I                 |
| 0x09     | 0x0F  | Gain coarse Q                 |
| others   | 0x00  | Offsets                       |

---

## Minimal Upload Sequence

```python
from ufisna_awg.client import AWGClient
from awg_compiler import AWGCompiler
import struct

OP_LOOP, OP_END = 0x7, 0xF

def wrap_infinite(binary: bytes) -> bytes:
    n = len(binary) // 8
    words = list(struct.unpack('<' + 'Q' * n, binary))
    if (words[-1] >> 60) != OP_END:
        return binary
    if n >= 2 and (words[-2] >> 60) == OP_LOOP:
        words[-2] = (OP_LOOP << 60) | (words[-2] & 0xFFFFFFFF)
    else:
        words.insert(-1, (OP_LOOP << 60) | (n - 1))
    return struct.pack('<' + 'Q' * len(words), *words)

compiler = AWGCompiler(use_de_optimization=False, use_foba=False)

with AWGClient("192.168.2.50") as cli:
    cli.stop()
    for ch, waveform in channel_waveforms.items():   # normalised [-1, 1]
        dac_codes = norm_to_dac(waveform[:65535])
        binary, _ = compiler.compile(dac_codes, channels=[ch])
        cli.upload_raw(wrap_infinite(binary), ch_mask=1 << ch)
    cli.swap()
    cli.set_trigger(config=0xFC)   # arm + sw_trigger, all 4 channels
    cli.start()
```

---

## Register Map (PL AXI, base = 0x43C00000)

| Name            | Byte offset | Notes                                     |
|-----------------|-------------|-------------------------------------------|
| CTRL            | 0x00        | bit[0]=ENABLE, bit[30]=TEST_MODE_DC       |
| TRIGGER_CFG     | 0x10        | config=0xFC → all ch + sw_trigger         |
| GAIN_CH(n)      | 0x30+n*8    | Q16.16, default 0x00010000 = 1.0          |
| OFFSET_CH(n)    | 0x34+n*8    | signed 16-bit, default 0                  |
| SPI_CTRL        | 0x50        |                                           |
| SPI_DATA        | 0x54        |                                           |
| SPI_STATUS      | 0x58        |                                           |
| SPI_RX_DATA     | 0x5C        |                                           |
| DBG_OUTPUT_CH(n)| 0x90+n*0x10 | pre_go_chN (before gain_offset)           |

---

## SSH Access

Default credentials: `root` / `root` (PetaLinux default).
After board restart, clear stale host key: `ssh-keygen -R 192.168.2.50`.
