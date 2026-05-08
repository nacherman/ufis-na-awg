#!/usr/bin/env python3
"""
test_phase24_tcp.py — Phase 24 binary TCP protocol test client.

Tests the awg-server binary protocol on port 33285.
Covers: GET_STATUS, UPLOAD, START, STOP, SET_GAIN, SWAP, DELTA_UPDATE,
        SET_TRIGGER, DELETE_SLOT, UPLOAD_LZ4 (if lz4 available).

Protocol framing: [cmd:1][flags:1][length:2 LE][payload:length]
Response:
  STATUS (0xF0): header + 32-byte status struct
  ERROR  (0xFF): header + code(4 LE) + message string

Usage:
    python3 test_phase24_tcp.py [--host 192.168.2.50] [--port 33285]
    python3 test_phase24_tcp.py --load-bs /path/to/ufis_na_top.bin  # FL-RTL-6 HW verify

FL-RTL-6 hardware verification mode (--load-bs):
  1. Send bitstream (.bin byte-swapped or .bit) to port 5001
  2. SSH-verify FPGA state = "operating"
  3. SSH-check XADC temperature + voltages (ufis-health)
  4. Run full Phase 24 AWG server test suite

Author: Nils_Achermann
Phase:  24 — Linux TCP Server and Waveform Manager
"""

import os
import socket
import struct
import subprocess
import time
import argparse
import sys

try:
    import lz4.frame as lz4frame
    HAVE_LZ4 = True
except ImportError:
    HAVE_LZ4 = False

# ---- Defaults ---------------------------------------------------------------
DEFAULT_HOST         = "192.168.2.50"
DEFAULT_PORT         = 33285
TIMEOUT_S            = 10.0
BITSTREAM_PORT       = 5001
BITSTREAM_TIMEOUT_S  = 30  # fpgautil can take ~10s
SSH_USER             = "root"

# FL-RTL-6 build tag for display
FL_RTL6_TAG  = "fl_rtl6_v74_v66_cold"
FL_RTL6_WNS  = "+0.109 ns"
FL_RTL6_LUT  = "11,744 (66.73%)"

# ---- Command codes ----------------------------------------------------------
CMD_UPLOAD       = 0x10
CMD_START        = 0x20
CMD_STOP         = 0x21
CMD_DELTA_UPDATE = 0x30
CMD_SET_TRIGGER  = 0x40
CMD_SET_GAIN     = 0x50
CMD_SWAP         = 0x60
CMD_GET_STATUS   = 0x70
CMD_STATUS       = 0xF0
CMD_ERROR        = 0xFF
CMD_UPLOAD_LZ4   = 0x04
CMD_PRELOAD      = 0x80
CMD_PLAY_SLOT    = 0x81
CMD_DELETE_SLOT  = 0x83

# ---- Color codes ------------------------------------------------------------
RED   = "\033[91m"
GREEN = "\033[92m"
CYAN  = "\033[96m"
RESET = "\033[0m"
BOLD  = "\033[1m"

_pass = 0
_fail = 0


def ok(name: str, detail: str = "") -> None:
    global _pass
    _pass += 1
    msg = f"{GREEN}PASS{RESET}  {name}"
    if detail:
        msg += f"  ({detail})"
    print(msg)


def fail(name: str, detail: str = "") -> None:
    global _fail
    _fail += 1
    msg = f"{RED}FAIL{RESET}  {name}"
    if detail:
        msg += f"  ({detail})"
    print(msg)


# ---- Status struct (32 bytes, little-endian) ---------------------------------
STATUS_FMT = "<IIIBBBBIIII"  # 4+4+4+1+1+1+1+4+4+4+4 = 32 bytes

def parse_status(data: bytes) -> dict:
    """Parse the 32-byte STATUS response payload into a dict."""
    if len(data) < 32:
        raise ValueError(f"STATUS payload too short: {len(data)} bytes")
    (core1_status, pl_ctrl, pl_magic,
     active_buf, running, core1_ready, _reserved,
     buf_a_size, buf_b_size, upload_count, error_count) = struct.unpack_from(
         STATUS_FMT, data, 0)
    return {
        "core1_status":  core1_status,
        "pl_ctrl":       pl_ctrl,
        "pl_magic":      pl_magic,
        "active_buf":    active_buf,
        "running":       running,
        "core1_ready":   core1_ready,
        "buf_a_size":    buf_a_size,
        "buf_b_size":    buf_b_size,
        "upload_count":  upload_count,
        "error_count":   error_count,
    }


# ---- TCP client helper -------------------------------------------------------

class AWGClient:
    """Binary protocol TCP client for awg-server."""

    def __init__(self, host: str, port: int, timeout: float = TIMEOUT_S):
        self.sock = socket.create_connection((host, port), timeout=timeout)
        self.sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        self._buf = b""

    def close(self) -> None:
        self.sock.close()

    def _readn(self, n: int) -> bytes:
        """Read exactly n bytes from the socket."""
        data = b""
        while len(data) < n:
            chunk = self.sock.recv(n - len(data))
            if not chunk:
                raise EOFError("connection closed")
            data += chunk
        return data

    def send_cmd(self, cmd: int, payload: bytes = b"", flags: int = 0) -> None:
        """Send one binary command."""
        plen = len(payload)
        if plen > 65535:
            raise ValueError(f"Payload too long: {plen} > 65535")
        hdr = struct.pack("<BBBB", cmd, flags, plen & 0xFF, (plen >> 8) & 0xFF)
        self.sock.sendall(hdr + payload)

    def recv_response(self) -> tuple[int, int, bytes]:
        """Receive one response: returns (cmd, flags, payload_bytes)."""
        hdr = self._readn(4)
        cmd, flags, len_lo, len_hi = struct.unpack("<BBBB", hdr)
        plen = len_lo | (len_hi << 8)
        payload = self._readn(plen) if plen > 0 else b""
        return cmd, flags, payload

    def cmd(self, cmd_code: int, payload: bytes = b"") -> tuple[int, bytes]:
        """Send a command and receive one response. Returns (resp_cmd, resp_payload)."""
        self.send_cmd(cmd_code, payload)
        resp_cmd, _flags, resp_payload = self.recv_response()
        return resp_cmd, resp_payload


# ---- Individual tests -------------------------------------------------------

def test_get_status(c: AWGClient):
    resp_cmd, resp_payload = c.cmd(CMD_GET_STATUS)
    if resp_cmd != CMD_STATUS:
        fail("GET_STATUS", f"expected STATUS(0xF0), got 0x{resp_cmd:02x}")
        return None
    if len(resp_payload) < 32:
        fail("GET_STATUS", f"STATUS payload too short: {len(resp_payload)} bytes")
        return None
    st = parse_status(resp_payload)
    magic_ok = st["pl_magic"] == 0xDEA7FACE
    ok("GET_STATUS",
       f"magic={'OK' if magic_ok else 'FAIL(0x' + hex(st['pl_magic']) + ')'} "
       f"core1=0x{st['core1_status']:08x} running={st['running']}")
    if not magic_ok:
        fail("GET_STATUS PL_MAGIC", f"got 0x{st['pl_magic']:08x}, expected 0xDEA7FACE")
    return st


def test_upload(c: AWGClient) -> None:
    """Upload a 512-sample ramp waveform (4096 bytes) to the inactive buffer."""
    num_samples = 512
    samples = []
    for i in range(num_samples):
        val_i = int(i * 0xFFFFFFFF / (num_samples - 1)) & 0xFFFFFFFF
        val_q = int((num_samples - 1 - i) * 0xFFFFFFFF / (num_samples - 1)) & 0xFFFFFFFF
        samples.append(struct.pack("<II", val_i, val_q))
    waveform = b"".join(samples)  # 4096 bytes

    ch_mask = 0x01  # channel 0
    payload = bytes([ch_mask]) + waveform

    resp_cmd, resp_payload = c.cmd(CMD_UPLOAD, payload)
    if resp_cmd != CMD_STATUS:
        fail("UPLOAD", f"expected STATUS, got 0x{resp_cmd:02x}")
        if resp_cmd == CMD_ERROR and len(resp_payload) >= 4:
            code = struct.unpack_from("<I", resp_payload)[0]
            msg  = resp_payload[4:].decode(errors="replace")
            fail("UPLOAD error", f"code={code} msg={msg!r}")
        return
    st = parse_status(resp_payload)
    ok("UPLOAD",
       f"{len(waveform)} bytes, upload_count={st['upload_count']}")


def test_start_stop(c: AWGClient) -> None:
    resp_cmd, resp_payload = c.cmd(CMD_START)
    if resp_cmd != CMD_STATUS:
        fail("START", f"expected STATUS, got 0x{resp_cmd:02x}")
        return
    st = parse_status(resp_payload)
    if st["running"] == 1:
        ok("START", "running=1")
    else:
        fail("START", f"running={st['running']}, expected 1")

    resp_cmd, resp_payload = c.cmd(CMD_STOP)
    if resp_cmd != CMD_STATUS:
        fail("STOP", f"expected STATUS, got 0x{resp_cmd:02x}")
        return
    st = parse_status(resp_payload)
    if st["running"] == 0:
        ok("STOP", "running=0")
    else:
        fail("STOP", f"running={st['running']}, expected 0")


def test_set_gain(c: AWGClient) -> None:
    test_cases = [
        (0, 0x00008000, 0x00000000),
        (1, 0x0000FFFF, 0x00000000),
        (2, 0x00004000, 0x00000100),
        (3, 0x0000C000, 0xFFFFFF00),
    ]
    for ch, gain, offset in test_cases:
        payload = struct.pack("<BIII"[:4], ch, gain, offset)[:9]
        # Pack as: ch(1) + gain(4 LE) + offset(4 LE)
        payload = bytes([ch]) + struct.pack("<II", gain, offset)
        resp_cmd, resp_payload = c.cmd(CMD_SET_GAIN, payload)
        if resp_cmd == CMD_STATUS:
            ok(f"SET_GAIN ch={ch}", f"gain=0x{gain:08x} offset=0x{offset:08x}")
        else:
            fail(f"SET_GAIN ch={ch}", f"got 0x{resp_cmd:02x}")


def test_set_gain_invalid_ch(c: AWGClient) -> None:
    payload = bytes([0x09]) + struct.pack("<II", 0, 0)  # ch=9 is invalid
    resp_cmd, resp_payload = c.cmd(CMD_SET_GAIN, payload)
    if resp_cmd == CMD_ERROR:
        code = struct.unpack_from("<I", resp_payload)[0] if len(resp_payload) >= 4 else 0
        ok("SET_GAIN invalid channel → ERROR", f"code={code}")
    else:
        fail("SET_GAIN invalid channel", f"expected ERROR, got 0x{resp_cmd:02x}")


def test_swap(c: AWGClient) -> None:
    resp_cmd, resp_payload = c.cmd(CMD_SWAP)
    if resp_cmd != CMD_STATUS:
        fail("SWAP", f"expected STATUS, got 0x{resp_cmd:02x}")
        return
    st_after = parse_status(resp_payload)
    ok("SWAP", f"active_buf={st_after['active_buf']}")

    # Swap back
    resp_cmd, resp_payload = c.cmd(CMD_SWAP)
    if resp_cmd == CMD_STATUS:
        st_back = parse_status(resp_payload)
        ok("SWAP back", f"active_buf={st_back['active_buf']}")
    else:
        fail("SWAP back", f"got 0x{resp_cmd:02x}")


def test_delta_update(c: AWGClient) -> None:
    """Patch segment 0 in the inactive buffer (8 bytes at offset 0)."""
    ch  = 0
    idx = 0
    patch = struct.pack("<II", 0xDEADBEEF, 0xCAFEBABE)
    payload = bytes([ch]) + struct.pack("<H", idx) + patch
    resp_cmd, resp_payload = c.cmd(CMD_DELTA_UPDATE, payload)
    if resp_cmd == CMD_STATUS:
        ok("DELTA_UPDATE", f"ch={ch} idx={idx} patched {len(patch)} bytes")
    else:
        fail("DELTA_UPDATE", f"got 0x{resp_cmd:02x}")


def test_set_trigger(c: AWGClient) -> None:
    config = 0x00000001  # trigger mode 1
    delays = struct.pack("<IIII", 100, 200, 300, 400)
    payload = struct.pack("<I", config) + delays
    resp_cmd, resp_payload = c.cmd(CMD_SET_TRIGGER, payload)
    if resp_cmd == CMD_STATUS:
        ok("SET_TRIGGER", f"config=0x{config:08x}")
    else:
        fail("SET_TRIGGER", f"got 0x{resp_cmd:02x}")


def test_delete_slot(c: AWGClient) -> None:
    """DELETE_SLOT on an empty slot should succeed (idempotent)."""
    payload = bytes([0])  # slot 0
    resp_cmd, resp_payload = c.cmd(CMD_DELETE_SLOT, payload)
    if resp_cmd == CMD_STATUS:
        ok("DELETE_SLOT (slot 0)")
    else:
        fail("DELETE_SLOT", f"got 0x{resp_cmd:02x}")


def test_play_slot_invalid(c: AWGClient) -> None:
    """PLAY_SLOT on an empty slot should return ERROR."""
    payload = bytes([7])  # slot 7 (not loaded)
    resp_cmd, resp_payload = c.cmd(CMD_PLAY_SLOT, payload)
    if resp_cmd == CMD_ERROR:
        code = struct.unpack_from("<I", resp_payload)[0] if len(resp_payload) >= 4 else 0
        ok("PLAY_SLOT unloaded slot → ERROR", f"code={code}")
    else:
        fail("PLAY_SLOT unloaded", f"expected ERROR, got 0x{resp_cmd:02x}")


def test_unknown_cmd(c: AWGClient) -> None:
    resp_cmd, resp_payload = c.cmd(0xAB)
    if resp_cmd == CMD_ERROR:
        code = struct.unpack_from("<I", resp_payload)[0] if len(resp_payload) >= 4 else 0
        ok("Unknown command → ERROR", f"code={code}")
    else:
        fail("Unknown command", f"expected ERROR, got 0x{resp_cmd:02x}")


def test_upload_lz4(c: AWGClient) -> None:
    if not HAVE_LZ4:
        print(f"  (skipping UPLOAD_LZ4: lz4 Python package not installed)")
        return

    num_samples = 512
    samples = []
    for i in range(num_samples):
        val_i = int(i * 0xFFFFFFFF / (num_samples - 1)) & 0xFFFFFFFF
        val_q = int((num_samples - 1 - i) * 0xFFFFFFFF / (num_samples - 1)) & 0xFFFFFFFF
        samples.append(struct.pack("<II", val_i, val_q))
    waveform = b"".join(samples)  # 4096 bytes

    compressed = lz4frame.compress(waveform)
    orig_len   = len(waveform)

    ch_mask  = 0x01
    payload  = bytes([ch_mask]) + struct.pack("<I", orig_len) + compressed

    resp_cmd, resp_payload = c.cmd(CMD_UPLOAD_LZ4, payload)
    if resp_cmd == CMD_STATUS:
        st = parse_status(resp_payload)
        ok("UPLOAD_LZ4",
           f"compressed={len(compressed)} bytes → orig={orig_len} bytes, "
           f"ratio={orig_len/len(compressed):.2f}x, "
           f"upload_count={st['upload_count']}")
    elif resp_cmd == CMD_ERROR:
        code = struct.unpack_from("<I", resp_payload)[0] if len(resp_payload) >= 4 else 0
        msg  = resp_payload[4:].decode(errors="replace")
        if code == 0x0005:  # ERR_LZ4_UNAVAIL
            print(f"  (UPLOAD_LZ4: server built without LZ4 support — expected in dev build)")
        else:
            fail("UPLOAD_LZ4", f"ERROR code={code} msg={msg!r}")
    else:
        fail("UPLOAD_LZ4", f"unexpected resp 0x{resp_cmd:02x}")


def test_upload_stress(c: AWGClient, n: int = 20) -> None:
    """Upload n times consecutively, measuring mean upload roundtrip."""
    num_samples = 512
    samples = []
    for i in range(num_samples):
        val = int(i * 0xFFFFFFFF / (num_samples - 1)) & 0xFFFFFFFF
        samples.append(struct.pack("<II", val, val))
    waveform = b"".join(samples)
    payload = bytes([0x01]) + waveform

    times = []
    errors = 0
    for _ in range(n):
        t0 = time.monotonic()
        resp_cmd, resp_payload = c.cmd(CMD_UPLOAD, payload)
        t1 = time.monotonic()
        if resp_cmd == CMD_STATUS:
            times.append((t1 - t0) * 1000.0)
        else:
            errors += 1

    if times:
        mean_ms = sum(times) / len(times)
        min_ms  = min(times)
        max_ms  = max(times)
        ok("UPLOAD stress",
           f"n={n} mean={mean_ms:.1f}ms min={min_ms:.1f}ms max={max_ms:.1f}ms errors={errors}")
    else:
        fail("UPLOAD stress", "all uploads failed")


# ---- FL-RTL-6 hardware preflight tests -------------------------------------

def test_bitstream_load(host: str, bitstream_path: str) -> bool:
    """Send bitstream file to port 5001 (ufis-bitstream-manager). Returns True on success."""
    size = os.path.getsize(bitstream_path)
    print(f"  Loading {os.path.basename(bitstream_path)} ({size:,} bytes) → {host}:{BITSTREAM_PORT}")
    try:
        sock = socket.create_connection((host, BITSTREAM_PORT), timeout=BITSTREAM_TIMEOUT_S)
        sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        with open(bitstream_path, "rb") as f:
            sent = 0
            while True:
                chunk = f.read(65536)
                if not chunk:
                    break
                sock.sendall(chunk)
                sent += len(chunk)
        sock.shutdown(socket.SHUT_WR)
        # Drain any response from the server
        resp = b""
        sock.settimeout(BITSTREAM_TIMEOUT_S)
        try:
            while True:
                data = sock.recv(4096)
                if not data:
                    break
                resp += data
        except socket.timeout:
            pass
        sock.close()
        ok("Bitstream send", f"{sent:,} bytes transmitted")
        return True
    except (OSError, ConnectionRefusedError) as e:
        fail("Bitstream send", str(e))
        return False


def _ssh(host: str, cmd: str, timeout: int = 10) -> tuple[int, str]:
    """Run cmd on board via SSH. Returns (returncode, stdout+stderr)."""
    result = subprocess.run(
        ["ssh", "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null",
         "-o", "LogLevel=ERROR",
         "-o", f"ConnectTimeout={timeout}", f"{SSH_USER}@{host}", cmd],
        capture_output=True, text=True, timeout=timeout + 2
    )
    return result.returncode, (result.stdout + result.stderr).strip()


def test_fpga_state(host: str) -> bool:
    """SSH: verify FPGA manager reports 'operating' after bitstream load."""
    # fpgautil can take several seconds to finish
    for attempt in range(6):
        rc, out = _ssh(host, "cat /sys/class/fpga_manager/fpga0/state")
        state = out.strip()
        if state == "operating":
            ok("FPGA state", "operating")
            return True
        if attempt < 5:
            time.sleep(2)
    fail("FPGA state", f"expected 'operating', got {state!r}")
    return False


def test_xadc(host: str) -> None:
    """SSH: run ufis-health and verify temperature is in sane range (20–85°C)."""
    rc, out = _ssh(host, "ufis-health 2>&1")
    if rc != 0:
        fail("XADC / ufis-health", f"exit {rc}: {out[:120]}")
        return
    print(f"  {out}")
    # Parse temperature from output like "Temp: 56.72 C"
    for line in out.splitlines():
        if "emp" in line and ("°" in line or "C" in line or "c" in line):
            try:
                temp = float(''.join(c for c in line.split()[-2] if c in "0123456789."))
                if 20.0 <= temp <= 85.0:
                    ok("XADC temperature", f"{temp:.1f} °C (in range 20–85)")
                else:
                    fail("XADC temperature", f"{temp:.1f} °C (out of range!)")
                return
            except (ValueError, IndexError):
                pass
    ok("XADC / ufis-health", "ran without error")


def test_axi_registers(host: str) -> None:
    """SSH: read MAGIC and VERSION registers to confirm PL is mapped."""
    rc, magic_out = _ssh(host, "ufis-reg 0x43C000FC")
    if rc != 0:
        fail("AXI MAGIC register", f"ufis-reg failed: {magic_out[:80]}")
        return
    magic_val = magic_out.strip().split()[-1] if magic_out.strip() else "?"
    if "dea7face" in magic_val.lower() or "DEA7FACE" in magic_val:
        ok("AXI MAGIC 0x43C000FC", f"= {magic_val}")
    else:
        fail("AXI MAGIC 0x43C000FC", f"expected 0xDEA7FACE, got {magic_val}")

    rc, ver_out = _ssh(host, "ufis-reg 0x43C000F0")
    ver_val = ver_out.strip().split()[-1] if ver_out.strip() else "?"
    ok("AXI VERSION 0x43C000F0", f"= {ver_val}") if rc == 0 else fail("AXI VERSION", ver_out[:80])


def run_preflight(host: str, bitstream_path: str) -> bool:
    """Load bitstream and verify FPGA+AXI before AWG server tests. Returns True if OK to proceed."""
    print(f"\n{BOLD}=== FL-RTL-6 Hardware Preflight ==={RESET}")
    print(f"  Build:  {FL_RTL6_TAG}")
    print(f"  WNS:    {FL_RTL6_WNS}  LUT: {FL_RTL6_LUT}")
    print(f"  Board:  {host}\n")

    print(f"{CYAN}--- Bitstream load (port {BITSTREAM_PORT}) ---{RESET}")
    if not test_bitstream_load(host, bitstream_path):
        print(f"{RED}Cannot load bitstream — aborting.{RESET}")
        return False

    # Give fpgautil time to finish
    time.sleep(3)

    print(f"\n{CYAN}--- FPGA manager state ---{RESET}")
    fpga_ok = test_fpga_state(host)
    if not fpga_ok:
        print(f"{RED}FPGA not in operating state — AXI access would hang board. Aborting.{RESET}")
        return False

    print(f"\n{CYAN}--- XADC board health ---{RESET}")
    test_xadc(host)

    print(f"\n{CYAN}--- AXI register sanity ---{RESET}")
    test_axi_registers(host)

    return True


# ---- Main test runner -------------------------------------------------------

def run_all_tests(host: str, port: int) -> None:
    print(f"\n{BOLD}=== Phase 24 Binary TCP Server Tests ==={RESET}")
    print(f"  Target: {host}:{port}\n")

    try:
        c = AWGClient(host, port)
    except (ConnectionRefusedError, OSError) as e:
        print(f"{RED}FATAL{RESET} Cannot connect to {host}:{port}: {e}")
        sys.exit(1)

    try:
        print(f"{CYAN}--- Status & basic protocol ---{RESET}")
        st = test_get_status(c)
        test_unknown_cmd(c)

        print(f"\n{CYAN}--- Waveform upload ---{RESET}")
        test_upload(c)
        test_upload_lz4(c)

        print(f"\n{CYAN}--- AWG control ---{RESET}")
        test_start_stop(c)

        print(f"\n{CYAN}--- Gain / offset ---{RESET}")
        test_set_gain(c)
        test_set_gain_invalid_ch(c)

        print(f"\n{CYAN}--- Trigger config ---{RESET}")
        test_set_trigger(c)

        print(f"\n{CYAN}--- Buffer management ---{RESET}")
        test_delta_update(c)
        test_swap(c)

        print(f"\n{CYAN}--- Slot management ---{RESET}")
        test_delete_slot(c)
        test_play_slot_invalid(c)

        print(f"\n{CYAN}--- Upload stress test (n=20) ---{RESET}")
        test_upload_stress(c, n=20)

        print(f"\n{CYAN}--- Final status check ---{RESET}")
        test_get_status(c)

    finally:
        c.close()

    print(f"\n{BOLD}=== Results ==={RESET}")
    total = _pass + _fail
    print(f"  Passed: {GREEN}{_pass}/{total}{RESET}")
    print(f"  Failed: {RED}{_fail}/{total}{RESET}")

    if _fail == 0:
        print(f"\n{GREEN}{BOLD}ALL TESTS PASSED{RESET}")
    else:
        print(f"\n{RED}{BOLD}{_fail} TEST(S) FAILED{RESET}")
        sys.exit(1)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Phase 24 binary TCP server test client")
    parser.add_argument("--host", default=DEFAULT_HOST, help="Board IP address")
    parser.add_argument("--port", type=int, default=DEFAULT_PORT, help="AWG server TCP port")
    parser.add_argument("--load-bs", metavar="BITSTREAM",
                        help="Load .bin (or .bit) to FPGA before tests (FL-RTL-6 preflight). "
                             "Example: --load-bs ufis_na_top_fl_rtl6_wns109.bin")
    args = parser.parse_args()

    if args.load_bs:
        if not os.path.isfile(args.load_bs):
            print(f"{RED}FATAL{RESET} Bitstream not found: {args.load_bs}")
            sys.exit(1)
        ok_to_proceed = run_preflight(args.host, args.load_bs)
        if not ok_to_proceed:
            sys.exit(1)

    run_all_tests(args.host, args.port)
