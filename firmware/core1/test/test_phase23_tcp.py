#!/usr/bin/env python3
"""
test_phase23_tcp.py — Phase 23 TCP server test client

Tests the awg-amp-daemon TCP server on port 33285.
Covers: STATUS, INIT_DACS, START, STOP, SET_GAIN, SWAP, ECHO, LOAD.

Usage:
    python3 test_phase23_tcp.py [--host 192.168.2.50] [--port 33285]

Author: Nils_Achermann
Phase:  23 — Bare-Metal Firmware + TCP Server
"""

import socket
import struct
import time
import argparse
import sys

# ---- Defaults ---------------------------------------------------------------
DEFAULT_HOST = "192.168.2.50"
DEFAULT_PORT = 33285
TIMEOUT_S    = 10.0

# ---- Color codes for terminal output ----------------------------------------
RED   = "\033[91m"
GREEN = "\033[92m"
CYAN  = "\033[96m"
RESET = "\033[0m"
BOLD  = "\033[1m"

# ---- Pass/fail counters ------------------------------------------------------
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


# ---- TCP client helper -------------------------------------------------------

class AWGClient:
    """Simple line-based TCP client for the awg-amp-daemon server."""

    def __init__(self, host: str, port: int, timeout: float = TIMEOUT_S):
        self.sock = socket.create_connection((host, port), timeout=timeout)
        self.sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        self._buf = b""

    def close(self) -> None:
        self.sock.close()

    def send(self, cmd: str) -> None:
        """Send a text command (newline appended)."""
        self.sock.sendall((cmd + "\n").encode())

    def recv_line(self, timeout: float = TIMEOUT_S) -> str:
        """Receive one response line (blocking up to timeout seconds)."""
        self.sock.settimeout(timeout)
        while b"\n" not in self._buf:
            chunk = self.sock.recv(4096)
            if not chunk:
                raise EOFError("connection closed")
            self._buf += chunk
        line, _, self._buf = self._buf.partition(b"\n")
        return line.decode().strip()

    def send_recv(self, cmd: str) -> str:
        """Send a command and return the server's response line."""
        self.send(cmd)
        return self.recv_line()

    def send_binary(self, data: bytes) -> None:
        """Send raw binary data (no newline)."""
        self.sock.sendall(data)


# ---- Individual tests -------------------------------------------------------

def test_status(c: AWGClient) -> None:
    resp = c.send_recv("STATUS")
    if resp.startswith("OK status="):
        ok("STATUS", resp)
    else:
        fail("STATUS", f"unexpected: {resp!r}")


def test_echo(c: AWGClient) -> None:
    text = "Phase23-echo-test"
    resp = c.send_recv(f"ECHO {text}")
    if "OK roundtrip=" in resp:
        # Extract roundtrip time
        try:
            ns = int(resp.split("roundtrip=")[1].split("ns")[0])
            ok("ECHO", f"roundtrip={ns} ns ({ns/1000:.1f} µs)")
            if ns > 100_000:
                fail("ECHO latency", f"{ns/1000:.1f} µs exceeds 100 µs target")
            else:
                ok("ECHO latency", f"{ns/1000:.1f} µs < 100 µs target")
        except (IndexError, ValueError):
            ok("ECHO", resp)
    else:
        fail("ECHO", f"unexpected: {resp!r}")


def test_init_dacs(c: AWGClient) -> None:
    resp = c.send_recv("INIT_DACS")
    if resp.startswith("OK dacs_initialized"):
        ok("INIT_DACS")
    else:
        fail("INIT_DACS", f"unexpected: {resp!r}")


def test_start_stop(c: AWGClient) -> None:
    resp = c.send_recv("START")
    if resp.startswith("OK started"):
        ok("START")
    else:
        fail("START", f"unexpected: {resp!r}")

    # Check STATUS shows running=1
    status_resp = c.send_recv("STATUS")
    if "running=1" in status_resp:
        ok("STATUS after START shows running=1", status_resp)
    else:
        fail("STATUS after START", f"expected running=1, got: {status_resp!r}")

    resp = c.send_recv("STOP")
    if resp.startswith("OK stopped"):
        ok("STOP")
    else:
        fail("STOP", f"unexpected: {resp!r}")

    # Check STATUS shows running=0
    status_resp = c.send_recv("STATUS")
    if "running=0" in status_resp:
        ok("STATUS after STOP shows running=0", status_resp)
    else:
        fail("STATUS after STOP", f"expected running=0, got: {status_resp!r}")


def test_set_gain(c: AWGClient) -> None:
    # Set gain and offset for each channel
    test_cases = [
        (0, 0x00008000, 0x00000000),    # ch0: gain=50%, offset=0
        (1, 0x0000FFFF, 0x00000000),    # ch1: gain=100%, offset=0
        (2, 0x00004000, 0x00000100),    # ch2: gain=25%, small +offset
        (3, 0x0000C000, 0xFFFFFF00),    # ch3: gain=75%, small -offset
    ]
    for ch, gain, offset in test_cases:
        resp = c.send_recv(f"SET_GAIN {ch} {gain:08x} {offset:08x}")
        if resp.startswith("OK"):
            ok(f"SET_GAIN ch={ch}", f"gain=0x{gain:08x} offset=0x{offset:08x}")
        else:
            fail(f"SET_GAIN ch={ch}", f"unexpected: {resp!r}")


def test_load(c: AWGClient) -> None:
    """Generate a test waveform (64 Hz sine, 16-bit samples, 4096 bytes) and load it."""
    import math

    num_samples = 512    # 512 × 8 bytes (64-bit) = 4096 bytes
    # Generate a simple ramp wave (easier to verify than sine)
    # 16-bit unsigned samples: 0x0000 to 0xFFFF linearly
    samples = []
    for i in range(num_samples):
        # Two 32-bit values per 64-bit word (I and Q channels)
        val_i = int(i * 0xFFFFFFFF / (num_samples - 1))
        val_q = int((num_samples - 1 - i) * 0xFFFFFFFF / (num_samples - 1))
        samples.append(struct.pack("<II", val_i, val_q))

    waveform = b"".join(samples)
    assert len(waveform) == 4096

    # LOAD channel 0 with 4096 bytes
    c.send(f"LOAD 0 {len(waveform)}")
    ready = c.recv_line()
    if ready != "READY":
        fail("LOAD handshake", f"expected READY, got {ready!r}")
        return

    # Send waveform data
    c.send_binary(waveform)

    resp = c.recv_line(timeout=5.0)
    if resp.startswith("OK dma_done"):
        ok("LOAD", f"{len(waveform)} bytes loaded to ch=0, {resp}")
    else:
        fail("LOAD", f"unexpected: {resp!r}")


def test_swap(c: AWGClient) -> None:
    resp = c.send_recv("SWAP 1")
    if resp.startswith("OK swapped=1"):
        ok("SWAP to buffer B")
    else:
        fail("SWAP to buffer B", f"unexpected: {resp!r}")

    resp = c.send_recv("SWAP 0")
    if resp.startswith("OK swapped=0"):
        ok("SWAP back to buffer A")
    else:
        fail("SWAP back to buffer A", f"unexpected: {resp!r}")


def test_unknown_command(c: AWGClient) -> None:
    resp = c.send_recv("TOTALLY_INVALID_CMD")
    if resp.startswith("ERR unknown_command"):
        ok("Unknown command returns ERR")
    else:
        fail("Unknown command", f"expected ERR, got {resp!r}")


def test_load_invalid_len(c: AWGClient) -> None:
    """Test LOAD with length > 4096 bytes (should be rejected)."""
    resp = c.send_recv("LOAD 0 99999")
    if resp.startswith("ERR len must be"):
        ok("LOAD rejects oversized length")
    else:
        fail("LOAD oversized length", f"expected ERR, got {resp!r}")


def test_set_gain_invalid_ch(c: AWGClient) -> None:
    resp = c.send_recv("SET_GAIN 9 0 0")
    if resp.startswith("ERR channel must be 0-3"):
        ok("SET_GAIN rejects invalid channel")
    else:
        fail("SET_GAIN invalid channel", f"expected ERR, got {resp!r}")


def test_echo_roundtrip_repeated(c: AWGClient, n: int = 6) -> None:
    """Run N echo tests and report mean roundtrip (Phase 22 regression check)."""
    times = []
    for i in range(n):
        t0 = time.monotonic_ns()
        resp = c.send_recv(f"ECHO run{i}")
        t1 = time.monotonic_ns()
        if "OK roundtrip=" in resp:
            try:
                ns = int(resp.split("roundtrip=")[1].split("ns")[0])
                times.append(ns)
            except (IndexError, ValueError):
                pass

    if len(times) == n:
        mean_us = sum(times) / len(times) / 1000.0
        min_us  = min(times) / 1000.0
        max_us  = max(times) / 1000.0
        ok("ECHO repeated roundtrips",
           f"n={n} mean={mean_us:.1f}µs min={min_us:.1f}µs max={max_us:.1f}µs")
        if mean_us < 100.0:
            ok("ECHO mean < 100 µs target", f"{mean_us:.1f} µs")
        else:
            fail("ECHO mean exceeds 100 µs", f"{mean_us:.1f} µs")
    else:
        fail("ECHO repeated roundtrips", f"only {len(times)}/{n} responses received")


# ---- Main test runner -------------------------------------------------------

def run_all_tests(host: str, port: int) -> None:
    print(f"\n{BOLD}=== Phase 23 TCP Server Tests ==={RESET}")
    print(f"Target: {host}:{port}\n")

    try:
        c = AWGClient(host, port)
    except (ConnectionRefusedError, OSError) as e:
        print(f"{RED}FATAL{RESET} Cannot connect to {host}:{port}: {e}")
        sys.exit(1)

    try:
        print(f"{CYAN}--- Basic protocol ---{RESET}")
        test_status(c)
        test_unknown_command(c)

        print(f"\n{CYAN}--- Echo / IPC latency ---{RESET}")
        test_echo(c)
        test_echo_roundtrip_repeated(c, n=6)

        print(f"\n{CYAN}--- DAC initialization ---{RESET}")
        test_init_dacs(c)

        print(f"\n{CYAN}--- AWG control (START/STOP) ---{RESET}")
        test_start_stop(c)

        print(f"\n{CYAN}--- Gain / offset registers ---{RESET}")
        test_set_gain(c)
        test_set_gain_invalid_ch(c)

        print(f"\n{CYAN}--- Waveform load (DMA) ---{RESET}")
        test_load_invalid_len(c)
        test_load(c)

        print(f"\n{CYAN}--- Buffer swap ---{RESET}")
        test_swap(c)

        print(f"\n{CYAN}--- Final status check ---{RESET}")
        test_status(c)

    finally:
        c.send("QUIT")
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
    parser = argparse.ArgumentParser(description="Phase 23 TCP server test client")
    parser.add_argument("--host", default=DEFAULT_HOST, help="Board IP address")
    parser.add_argument("--port", type=int, default=DEFAULT_PORT, help="TCP port")
    args = parser.parse_args()
    run_all_tests(args.host, args.port)
