#!/usr/bin/env python3
"""
==========================================================================
Project:  UFIS_NA AWG System
File:     ufisna_awg/cli.py
Author:   Nils_Achermann
Date:     2026-04-20
Version:  1.0

Description:
    Command-line interface for the UFIS_NA AWG board.

    Usage examples:
      ufis-na status
      ufis-na upload sine --freq 1e6 --amp 32767 --ch 0,1
      ufis-na upload square --freq 1e3 --ch 0
      ufis-na upload ramp --ch 0
      ufis-na upload const --value 32768 --ch 0,1,2,3
      ufis-na upload file waveform.csv --ch 0 --compress auto
      ufis-na start
      ufis-na stop
      ufis-na swap
      ufis-na gain --ch 0 --gain 0.5 --offset 0
      ufis-na trigger --config 0x01 --delays 100,0,0,0
      ufis-na preload --file waveform.bin --slot 0
      ufis-na play-slot --slot 0
      ufis-na delete-slot --slot 0
      ufis-na sequence --slots 0,1,2

License:  Proprietary — All rights reserved
==========================================================================
"""

import argparse
import sys
import os

import numpy as np

from .client import AWGClient, AWGError

# Board defaults (match board_access.md)
_DEFAULT_HOST = '192.168.2.50'
_DEFAULT_PORT = 33285
_SAMPLE_RATE  = 200e6      # Hz


# ---------------------------------------------------------------------------
# Waveform generators
# ---------------------------------------------------------------------------

def _gen_sine(freq: float, amp: float, offset: float,
              n_periods: int = 10) -> np.ndarray:
    """Generate sine waveform: offset + amp * sin(2π·freq·t)."""
    n_samples = min(int(round(n_periods * _SAMPLE_RATE / freq)), 20_000)
    n_samples = max(n_samples, 2)
    t   = np.arange(n_samples) / _SAMPLE_RATE
    wfm = offset + amp * np.sin(2.0 * np.pi * freq * t)
    return np.clip(wfm, 0, 65535)


def _gen_square(freq: float, amp: float, offset: float,
                duty: float = 0.5) -> np.ndarray:
    """Generate square wave: high = offset+amp, low = offset-amp."""
    n_samples = min(int(round(10 * _SAMPLE_RATE / freq)), 20_000)
    n_samples = max(n_samples, 2)
    t   = np.arange(n_samples) / _SAMPLE_RATE
    wfm = np.where((t * freq) % 1.0 < duty,
                   offset + amp,
                   offset - amp)
    return np.clip(wfm, 0, 65535)


def _gen_ramp(n_samples: int = 2000) -> np.ndarray:
    """Generate linear ramp from 0 to 65535."""
    return np.linspace(0, 65535, n_samples)


def _gen_const(value: float, n_samples: int = 64) -> np.ndarray:
    """Generate constant waveform."""
    return np.full(n_samples, value, dtype=np.float64)


def _load_csv(path: str) -> np.ndarray:
    """Load waveform from CSV file (one sample per line, DAC codes 0–65535)."""
    if not os.path.isfile(path):
        raise FileNotFoundError(f"waveform file not found: {path}")
    data = np.loadtxt(path, delimiter=',')
    if data.ndim == 2:
        data = data[:, 0]  # first column if multi-column
    return np.clip(data.astype(np.float64), 0, 65535)


# ---------------------------------------------------------------------------
# Argument parser
# ---------------------------------------------------------------------------

def _build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        prog='ufis-na',
        description='UFIS_NA AWG Board Control CLI',
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    p.add_argument('--host', default=_DEFAULT_HOST,
                   help='Board IP address')
    p.add_argument('--port', type=int, default=_DEFAULT_PORT,
                   help='awg-server TCP port')
    p.add_argument('--timeout', type=float, default=10.0,
                   help='Socket timeout (seconds)')
    p.add_argument('--error', type=float, default=0.5, dest='max_error',
                   help='Compiler max fitting error (LSBs)')

    sub = p.add_subparsers(dest='command', required=True)

    # --- upload -------------------------------------------------------
    up = sub.add_parser('upload', help='Compile and upload a waveform')
    up.add_argument('type', choices=['sine', 'square', 'ramp', 'const', 'file'],
                    help='Waveform type')
    up.add_argument('--freq', type=float, default=1e6,
                    help='Frequency (Hz); used by sine and square')
    up.add_argument('--amp', type=float, default=32767.0,
                    help='Amplitude (DAC LSBs); used by sine and square')
    up.add_argument('--dc', type=float, default=32768.0, dest='offset',
                    help='DC offset (DAC codes); default = mid-scale')
    up.add_argument('--duty', type=float, default=0.5,
                    help='Duty cycle [0,1]; used by square')
    up.add_argument('--value', type=float, default=32768.0,
                    help='Constant value (DAC codes); used by const')
    up.add_argument('--samples', type=int, default=2000,
                    help='Number of samples; used by ramp and const')
    up.add_argument('--periods', type=int, default=10,
                    help='Number of periods; used by sine and square')
    up.add_argument('--file', type=str, dest='csv_file',
                    help='Path to CSV file (one DAC code per line)')
    up.add_argument('--ch', default='0',
                    help='Comma-separated channel list, e.g. 0,1')
    up.add_argument('--compress', choices=['auto', 'always', 'never'],
                    default='auto',
                    help='LZ4 compression mode (Enhancement I)')
    up.add_argument('--no-compile', action='store_true',
                    help='Upload raw samples without spline compilation '
                         '(not recommended for large waveforms)')

    # --- start / stop / swap ------------------------------------------
    sub.add_parser('start', help='Start AWG output')
    sub.add_parser('stop',  help='Stop AWG output')
    sub.add_parser('swap',  help='Atomically swap double-buffer')
    sub.add_parser('status', help='Query board status')

    # --- gain ---------------------------------------------------------
    g = sub.add_parser('gain', help='Set per-channel gain and DC offset')
    g.add_argument('--ch', type=int, required=True, help='Channel [0–3]')
    g.add_argument('--gain', type=float, default=1.0, help='Gain (1.0 = unity)')
    g.add_argument('--offset', type=int, default=0,
                   help='DC offset (raw 32-bit hardware units)')

    # --- trigger ------------------------------------------------------
    t = sub.add_parser('trigger', help='Configure hardware trigger')
    t.add_argument('--config', type=lambda x: int(x, 0), default=0x00000001,
                   help='32-bit trigger config word (e.g. 0x01)')
    t.add_argument('--delays', default='0,0,0,0',
                   help='Four channel delays in samples, e.g. 100,0,0,0')

    # --- preload / play-slot / delete-slot / sequence -----------------
    pr = sub.add_parser('preload',
                        help='Load a waveform file from SD card into a DDR slot')
    pr.add_argument('--file', required=True, dest='sd_file',
                    help='Filename on the board SD card (/mnt/sdcard/)')
    pr.add_argument('--slot', type=int, required=True,
                    help='DDR slot index [0–7]')

    ps = sub.add_parser('play-slot', help='Play from a preloaded DDR slot')
    ps.add_argument('--slot', type=int, required=True,
                    help='DDR slot index [0–7]')

    ds = sub.add_parser('delete-slot', help='Free a DDR slot entry')
    ds.add_argument('--slot', type=int, required=True,
                    help='DDR slot index [0–7]')

    sq = sub.add_parser('sequence', help='Play multiple DDR slots in order')
    sq.add_argument('--slots', required=True,
                    help='Comma-separated slot IDs, e.g. 0,1,2')

    return p


# ---------------------------------------------------------------------------
# Command handlers
# ---------------------------------------------------------------------------

def _handle_upload(client: AWGClient, args) -> None:
    channels = [int(c.strip()) for c in args.ch.split(',')]

    if args.type == 'sine':
        wfm = _gen_sine(args.freq, args.amp, args.offset, args.periods)
    elif args.type == 'square':
        wfm = _gen_square(args.freq, args.amp, args.offset,
                          args.duty)
    elif args.type == 'ramp':
        wfm = _gen_ramp(args.samples)
    elif args.type == 'const':
        wfm = _gen_const(args.value, args.samples)
    elif args.type == 'file':
        if not args.csv_file:
            print("ERROR: --file is required for type 'file'", file=sys.stderr)
            sys.exit(1)
        wfm = _load_csv(args.csv_file)
    else:
        print(f"ERROR: unknown waveform type {args.type!r}", file=sys.stderr)
        sys.exit(1)

    stats = client.upload_compressed(
        wfm, channels,
        max_error=args.max_error,
        compress=args.compress,
    )

    print(f"Uploaded {len(wfm)} samples → {stats.segments} segments, "
          f"{stats.compression_ratio:.1f}:1 compression, "
          f"max error {stats.max_error_lsb:.3f} LSB")

    lz4_ratio = getattr(stats, 'lz4_ratio', None)
    if lz4_ratio is not None and lz4_ratio > 1.0:
        tx = getattr(stats, 'transfer_bytes', 0)
        print(f"  LZ4 transfer: {lz4_ratio:.2f}x compression, {tx} bytes sent")


def _handle_status(client: AWGClient) -> None:
    st = client.get_status()
    magic_ok = st['pl_magic'] == 0xDEA7FACE
    print(f"Board status:")
    print(f"  Core 1:      0x{st['core1_status']:08X}  "
          f"ready={st['core1_ready']}")
    print(f"  PL magic:    0x{st['pl_magic']:08X}  "
          f"({'OK' if magic_ok else 'MISMATCH'})")
    print(f"  Running:     {st['running']}")
    print(f"  Active buf:  {st['active_buf']}")
    print(f"  Uploads:     {st['upload_count']}  errors: {st['error_count']}")
    print(f"  Buf A/B:     {st['buf_a_size']}/{st['buf_b_size']} bytes")


# ---------------------------------------------------------------------------
# Entry point
# ---------------------------------------------------------------------------

def main(argv=None) -> None:
    parser = _build_parser()
    args   = parser.parse_args(argv)

    client = AWGClient(
        host=args.host,
        port=args.port,
        timeout=args.timeout,
        max_error_lsb=args.max_error,
    )

    try:
        client.connect()
    except (ConnectionRefusedError, OSError) as exc:
        print(f"ERROR: cannot connect to {args.host}:{args.port}: {exc}",
              file=sys.stderr)
        sys.exit(1)

    try:
        if args.command == 'upload':
            _handle_upload(client, args)

        elif args.command == 'start':
            st = client.start()
            print(f"Playback started (running={st['running']})")

        elif args.command == 'stop':
            st = client.stop()
            print(f"Playback stopped (running={st['running']})")

        elif args.command == 'swap':
            st = client.swap()
            print(f"Buffer swapped (active_buf={st['active_buf']})")

        elif args.command == 'status':
            _handle_status(client)

        elif args.command == 'gain':
            st = client.set_gain(args.ch, args.gain, args.offset)
            print(f"Ch{args.ch}: gain={args.gain:.4f}, offset={args.offset} "
                  f"(upload_count={st['upload_count']})")

        elif args.command == 'trigger':
            delays = tuple(int(d.strip()) for d in args.delays.split(','))
            while len(delays) < 4:
                delays += (0,)
            st = client.set_trigger(args.config, delays[:4])
            print(f"Trigger configured (config=0x{args.config:08X}, "
                  f"delays={delays[:4]})")

        elif args.command == 'preload':
            st = client.preload(args.sd_file, args.slot)
            print(f"Slot {args.slot} loaded from '{args.sd_file}' "
                  f"(buf_a={st['buf_a_size']}, buf_b={st['buf_b_size']})")

        elif args.command == 'play-slot':
            st = client.play_slot(args.slot)
            print(f"Slot {args.slot} playing (running={st['running']})")

        elif args.command == 'delete-slot':
            st = client.delete_slot(args.slot)
            print(f"Slot {args.slot} freed")

        elif args.command == 'sequence':
            slots = [int(s.strip()) for s in args.slots.split(',')]
            results = client.sequence(slots)
            print(f"Sequence {slots} played ({len(results)} steps)")

    except AWGError as exc:
        print(f"AWG ERROR: {exc}", file=sys.stderr)
        sys.exit(1)
    except (ConnectionResetError, EOFError, TimeoutError) as exc:
        print(f"CONNECTION ERROR: {exc}", file=sys.stderr)
        sys.exit(1)
    finally:
        client.disconnect()


if __name__ == '__main__':
    main()
