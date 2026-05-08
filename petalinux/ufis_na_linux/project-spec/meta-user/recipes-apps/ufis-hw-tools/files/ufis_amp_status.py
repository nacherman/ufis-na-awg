#!/usr/bin/env python3
# ufis_amp_status.py — Phase 22 AMP on-device verification tool
#
# Reads Core 1 IPC shared memory, checks UIO devices, optionally runs
# an echo test to verify end-to-end AMP communication.
#
# Usage:
#   ufis-amp-status           — show IPC status snapshot
#   ufis-amp-status --echo    — run live echo test (sends CMD_ECHO)
#   ufis-amp-status --watch   — poll status every second
#   ufis-amp-status --dump    — hex dump entire IPC region
#
# IPC layout (0x13000000, 64 KB reserved):
#   0x000: core1_status  (Core 1 -> Core 0)
#   0x004: core0_cmd     (Core 0 -> Core 1)
#   0x008: payload[256]  (Core 0 -> Core 1)
#   0x108: response[256] (Core 1 -> Core 0)
#   0x208: echo_len      (uint32)
#   0x20C: echo_data[252]
#
# Author: Nils_Achermann
# Phase:  22

import sys
import os
import struct
import mmap
import time
import argparse

IPC_BASE    = 0x13000000
IPC_SIZE    = 0x10000      # 64 KB reserved, map first 4 KB (one page)
PAGE_SIZE   = 4096

STATUS_INIT    = 0x00000000
STATUS_READY   = 0xA5000001
STATUS_RUNNING = 0xA5000002
STATUS_ERROR   = 0xA5DEAD00

CMD_IDLE   = 0x00000000
CMD_ECHO   = 0x00000022

AXI_BASE   = 0x43C00000    # FPGA AXI GP0 base

STATUS_NAMES = {
    STATUS_INIT:    "INIT (Core 1 not started)",
    STATUS_READY:   "READY (echo test available)",
    STATUS_RUNNING: "RUNNING (waveform active)",
}


def _reexec_sudo():
    if os.geteuid() != 0:
        os.execvp("sudo", ["sudo", sys.executable] + sys.argv)


def open_mem_page(addr):
    """Open /dev/mem and mmap one page at addr. Returns (mm, offset)."""
    try:
        page_addr = addr & ~(PAGE_SIZE - 1)
        offset = addr - page_addr
        f = open('/dev/mem', 'r+b')
        mm = mmap.mmap(f.fileno(), PAGE_SIZE, offset=page_addr)
        f.close()
        return mm, offset
    except PermissionError:
        _reexec_sudo()
        sys.exit(1)


def read_ipc():
    """Read the full IPC block (first 512 bytes) into a bytes object."""
    try:
        page_addr = IPC_BASE & ~(PAGE_SIZE - 1)
        offset = IPC_BASE - page_addr
        f = open('/dev/mem', 'r+b')
        mm = mmap.mmap(f.fileno(), PAGE_SIZE, offset=page_addr)
        f.close()
        raw = bytes(mm[offset:offset + 528])
        mm.close()
        return raw
    except PermissionError:
        _reexec_sudo()
        sys.exit(1)


def parse_ipc(raw):
    core1_status = struct.unpack_from('<I', raw, 0x000)[0]
    core0_cmd    = struct.unpack_from('<I', raw, 0x004)[0]
    payload      = raw[0x008:0x108]
    response     = raw[0x108:0x208]
    echo_len     = struct.unpack_from('<I', raw, 0x208)[0]
    echo_data    = raw[0x20C:0x20C + 252]
    return core1_status, core0_cmd, payload, response, echo_len, echo_data


def status_str(s):
    if s in STATUS_NAMES:
        return STATUS_NAMES[s]
    if (s & 0xFFFFFF00) == 0xA5DEAD00:
        return f"ERROR (last cmd=0x{s & 0xFF:02X})"
    return f"UNKNOWN (0x{s:08X})"


def check_uio():
    """List UIO devices and their names (for SGI interrupt)."""
    uio_dir = '/sys/class/uio'
    if not os.path.isdir(uio_dir):
        return []
    devs = []
    for d in sorted(os.listdir(uio_dir)):
        name_file = f'{uio_dir}/{d}/name'
        try:
            name = open(name_file).read().strip()
        except Exception:
            name = '?'
        devs.append((d, name))
    return devs


def check_devtree_reserved():
    """Check /proc/iomem for expected reserved regions."""
    regions = {}
    try:
        for line in open('/proc/iomem'):
            line = line.strip()
            if any(addr in line for addr in ['10000000', '11000000', '12000000', '13000000']):
                regions[line.split(':')[0].strip()] = line.split(':')[1].strip() if ':' in line else '?'
    except Exception:
        pass
    return regions


def read_fpga_reg(offset):
    """Read a 32-bit FPGA AXI register at AXI_BASE+offset."""
    addr = AXI_BASE + offset
    mm, off = open_mem_page(addr)
    val = struct.unpack_from('<I', mm, off)[0]
    mm.close()
    return val


def do_echo_test():
    """Send CMD_ECHO and verify response via /dev/mem directly."""
    print("\n[ECHO TEST]")
    TEST_DATA = b"UFIS-NA Phase-22 AMP echo test 01234567"
    TEST_LEN  = len(TEST_DATA)

    try:
        page_addr = IPC_BASE & ~(PAGE_SIZE - 1)
        offset = IPC_BASE - page_addr
        f = open('/dev/mem', 'r+b')
        mm = mmap.mmap(f.fileno(), PAGE_SIZE, offset=page_addr)
        f.close()
    except PermissionError:
        _reexec_sudo()
        sys.exit(1)

    # 1. Check Core 1 is READY
    status = struct.unpack_from('<I', mm, offset + 0x000)[0]
    if status != STATUS_READY:
        print(f"  SKIP: Core 1 not ready (status=0x{status:08X})")
        mm.close()
        return False

    # 2. Write echo_data and echo_len
    for i, b in enumerate(TEST_DATA):
        mm[offset + 0x20C + i] = b
    struct.pack_into('<I', mm, offset + 0x208, TEST_LEN)

    # 3. Memory barrier (Python mmap flush)
    mm.flush()

    # 4. Send CMD_ECHO
    struct.pack_into('<I', mm, offset + 0x004, CMD_ECHO)
    mm.flush()

    print(f"  Sent CMD_ECHO, payload={TEST_LEN} bytes: {TEST_DATA[:20]}...")

    # 5. Wait for Core 1 to clear CMD_IDLE (poll, 500 ms timeout)
    deadline = time.monotonic() + 0.5
    while time.monotonic() < deadline:
        mm.flush()  # force re-read from memory-mapped region
        cmd = struct.unpack_from('<I', mm, offset + 0x004)[0]
        if cmd == CMD_IDLE:
            break
        time.sleep(0.001)
    else:
        print("  FAIL: Timeout waiting for Core 1 response (CMD_IDLE not seen)")
        mm.close()
        return False

    # 6. Read response
    resp_len_lo = mm[offset + 0x108 + 252]
    resp_len_hi = mm[offset + 0x108 + 253]
    resp_len = resp_len_lo | (resp_len_hi << 8)
    resp_data = bytes(mm[offset + 0x108:offset + 0x108 + min(resp_len, 252)])

    mm.close()

    print(f"  Response length: {resp_len}")
    print(f"  Response data:   {resp_data[:20]}...")

    if resp_data == TEST_DATA[:resp_len] and resp_len == TEST_LEN:
        print("  RESULT: PASS — echo matches")
        return True
    else:
        print("  RESULT: FAIL — echo mismatch")
        print(f"    Expected: {TEST_DATA}")
        print(f"    Got:      {resp_data}")
        return False


def do_status():
    raw = read_ipc()
    core1_status, core0_cmd, payload, response, echo_len, echo_data = parse_ipc(raw)

    print("=" * 60)
    print("UFIS-NA Phase 22 — AMP Status")
    print("=" * 60)
    print(f"  IPC base:       0x{IPC_BASE:08X}")
    print(f"  core1_status:   0x{core1_status:08X}  ({status_str(core1_status)})")
    print(f"  core0_cmd:      0x{core0_cmd:08X}  ({'IDLE' if core0_cmd == CMD_IDLE else f'CMD=0x{core0_cmd:08X}'})")
    print(f"  echo_len:       {echo_len}")

    # UIO
    uios = check_uio()
    print(f"\n  UIO devices ({len(uios)}):")
    if uios:
        for dev, name in uios:
            print(f"    /dev/{dev}  name={name}")
    else:
        print("    (none — UIO driver not loaded or no device tree node)")

    # Reserved memory
    regions = check_devtree_reserved()
    print(f"\n  /proc/iomem reserved regions (AMP):")
    if regions:
        for r, n in regions.items():
            print(f"    {r}: {n}")
    else:
        print("    (none found — check device tree reserved-memory nodes)")

    # awg-amp-daemon running?
    try:
        pids = [p for p in os.listdir('/proc') if p.isdigit()]
        daemon_running = False
        for pid in pids:
            try:
                cmdline = open(f'/proc/{pid}/cmdline').read().replace('\x00', ' ')
                if 'awg-amp-daemon' in cmdline:
                    daemon_running = True
                    break
            except Exception:
                pass
        print(f"\n  awg-amp-daemon: {'RUNNING' if daemon_running else 'not running'}")
    except Exception:
        pass

    print("=" * 60)
    return core1_status == STATUS_READY


def do_dump():
    raw = read_ipc()
    print(f"IPC region dump (0x{IPC_BASE:08X}, 528 bytes):")
    for i in range(0, 528, 16):
        row = raw[i:i+16]
        hex_str = ' '.join(f'{b:02X}' for b in row)
        asc_str = ''.join(chr(b) if 32 <= b < 127 else '.' for b in row)
        print(f"  +{i:04X}: {hex_str:<48}  {asc_str}")


def main():
    parser = argparse.ArgumentParser(description='UFIS-NA Phase 22 AMP status and test tool')
    parser.add_argument('--echo',  action='store_true', help='Run live echo test')
    parser.add_argument('--watch', action='store_true', help='Poll status every second')
    parser.add_argument('--dump',  action='store_true', help='Hex dump IPC region')
    args = parser.parse_args()

    if args.dump:
        do_dump()
    elif args.watch:
        try:
            while True:
                os.system('clear')
                do_status()
                time.sleep(1.0)
        except KeyboardInterrupt:
            pass
    elif args.echo:
        do_status()
        do_echo_test()
    else:
        do_status()


if __name__ == '__main__':
    main()
