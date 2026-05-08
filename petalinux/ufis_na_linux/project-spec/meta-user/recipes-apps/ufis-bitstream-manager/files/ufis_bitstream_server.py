#!/usr/bin/env python3
# =============================================================================
# Project: UFIS_NA AWG System
# File:    ufis_bitstream_server.py
# Author:  Nils_Achermann
# Date:    2026-04-18
# Version: 1.2  (Task #11 + 2026-04-18 NLM review: real SYNC_WORD detect,
#                O_EXCL temp file to close symlink-TOCTOU, fail-closed format)
#
# Description:
#   TCP bitstream receive server (PetaLinux).  Listens on port 5001, streams a
#   .bit / .bin payload to /tmp/, validates the magic header, and programs the
#   PL via fpgautil (preferred) or sysfs (fallback).
#
#   Runs under systemd — logs are structured for journald:
#     <3>ERROR: ...   (LOG_ERR)
#     <4>WARN:  ...   (LOG_WARNING)
#     <6>INFO:  ...   (LOG_INFO)
#     <7>DEBUG: ...   (LOG_DEBUG — enabled via UFIS_DEBUG=1)
# =============================================================================

import logging
import logging.handlers
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time

PORT           = 5001
TEMP_DIR       = "/tmp"
TEMP_PREFIX    = "ufis_bit_"
FIRMWARE_DEST  = "/lib/firmware/ufis_received.bin"
SYSFS_STATE    = "/sys/class/fpga_manager/fpga0/state"
SYSFS_FLAGS    = "/sys/class/fpga_manager/fpga0/flags"
SYSFS_FIRMWARE = "/sys/class/fpga_manager/fpga0/firmware"

# .bit starts with Xilinx header marker {00 09 0F F0 ...}
BIT_HEADER     = b'\x00\x09\x0f\xf0'
# Real Xilinx 7-series bitstream SYNC word (UG470): 0xAA995566 big-endian.
SYNC_WORD      = b'\xaa\x99\x55\x66'
# Bus-width detection dummy padding that precedes SYNC in a .bin
DUMMY_PAD      = b'\xff\xff\xff\xff'
# How far to scan for SYNC in a .bit (headers can exceed 256 B in CI builds)
HEADER_PROBE   = 4096

MIN_BITSTREAM_SIZE = 512 * 1024      # 512 KB — XC7Z010 is ~2 MB uncompressed
MAX_BITSTREAM_SIZE = 16 * 1024 * 1024  # 16 MB cap against runaway transfers
RECV_CHUNK         = 65536
RECV_TIMEOUT_SEC   = 30
FPGAUTIL_TIMEOUT   = 30


# -------------------------- logging setup -----------------------------------

def _setup_logging():
    level = logging.DEBUG if os.environ.get("UFIS_DEBUG") == "1" else logging.INFO
    # Systemd-friendly format; journald honors <N> level prefix (RFC 5424).
    fmt = "%(sdlevel)s%(levelname)s [bitstream-mgr] %(message)s"
    logger = logging.getLogger("ufis-bitstream")
    logger.setLevel(level)
    handler = logging.StreamHandler(sys.stdout)
    handler.setFormatter(_SDFormatter(fmt))
    logger.addHandler(handler)
    logger.propagate = False
    return logger


class _SDFormatter(logging.Formatter):
    _LEVEL_MAP = {
        "DEBUG":    "<7>",
        "INFO":     "<6>",
        "WARNING":  "<4>",
        "ERROR":    "<3>",
        "CRITICAL": "<2>",
    }

    def format(self, record):
        record.sdlevel = self._LEVEL_MAP.get(record.levelname, "<6>")
        return super().format(record)


log = _setup_logging()


# -------------------------- bitstream helpers -------------------------------

def detect_format(path):
    """Return 'bit', 'bin', or 'unknown' based on Xilinx UG470 signatures.

    Identification uses the real SYNC word 0xAA995566.  A file qualifies as
    'bit' when it begins with the 0x00090FF0 container marker *and* contains
    SYNC.  It qualifies as 'bin' when SYNC is present and either the file
    starts with dummy bus-width padding 0xFFFFFFFF or no BIT header marker
    is seen.  Anything else is rejected — we fail closed on unknown input.
    """
    try:
        with open(path, 'rb') as f:
            probe = f.read(HEADER_PROBE)
    except OSError as e:
        log.error("cannot read header of %s: %s", path, e)
        return 'unknown'
    has_bit_header = probe.startswith(BIT_HEADER)
    has_sync       = SYNC_WORD in probe
    has_dummy_pad  = probe.startswith(DUMMY_PAD)
    if has_bit_header and has_sync:
        return 'bit'
    if has_sync and (has_dummy_pad or not has_bit_header):
        return 'bin'
    return 'unknown'


def validate_bitstream(path):
    """Size + header validation.  Returns (ok, reason)."""
    try:
        size = os.path.getsize(path)
    except OSError as e:
        return False, f"stat failed: {e}"
    if size < MIN_BITSTREAM_SIZE:
        return False, f"file too small ({size} < {MIN_BITSTREAM_SIZE} B)"
    if size > MAX_BITSTREAM_SIZE:
        return False, f"file too large ({size} > {MAX_BITSTREAM_SIZE} B)"
    fmt = detect_format(path)
    if fmt == 'unknown':
        return False, "no recognised .bit / .bin magic in header"
    log.debug("validated %s bitstream, %d bytes, format=%s", path, size, fmt)
    return True, fmt


def _read_fpga_state():
    try:
        with open(SYSFS_STATE) as f:
            return f.read().strip()
    except OSError as e:
        log.debug("fpga state unavailable: %s", e)
        return None


def _load_via_fpgautil(path):
    log.debug("invoking: fpgautil -b %s", path)
    try:
        result = subprocess.run(
            ["fpgautil", "-b", path],
            capture_output=True, text=True,
            timeout=FPGAUTIL_TIMEOUT,
        )
    except FileNotFoundError:
        return False, "fpgautil binary not found"
    except subprocess.TimeoutExpired:
        return False, f"fpgautil timed out after {FPGAUTIL_TIMEOUT}s"
    except OSError as e:
        return False, f"fpgautil spawn failed: {e}"

    if result.returncode != 0:
        return False, (
            f"fpgautil rc={result.returncode} "
            f"stdout={result.stdout.strip()!r} "
            f"stderr={result.stderr.strip()!r}"
        )
    return True, result.stdout.strip()


def _load_via_sysfs(path):
    log.debug("falling back to sysfs FPGA manager at %s", SYSFS_FIRMWARE)
    try:
        shutil.copy2(path, FIRMWARE_DEST)
    except OSError as e:
        return False, f"copy to {FIRMWARE_DEST} failed: {e}"
    try:
        with open(SYSFS_FLAGS, "w") as f:
            f.write("0\n")
        with open(SYSFS_FIRMWARE, "w") as f:
            f.write(os.path.basename(FIRMWARE_DEST) + "\n")
    except OSError as e:
        return False, f"sysfs write failed: {e}"
    return True, "sysfs load triggered"


def load_bitstream(path):
    ok, info = validate_bitstream(path)
    if not ok:
        log.error("bitstream validation failed: %s", info)
        return False
    fmt = info
    log.info("loading %s bitstream: %s (%d bytes)",
             fmt.upper(), path, os.path.getsize(path))

    t0 = time.monotonic()
    ok, msg = _load_via_fpgautil(path)
    if not ok and "fpgautil binary not found" in msg:
        log.warning("%s — trying sysfs fallback", msg)
        ok, msg = _load_via_sysfs(path)

    elapsed = time.monotonic() - t0
    state = _read_fpga_state()
    if ok:
        log.info("bitstream loaded in %.2fs (fpga_state=%s) — %s",
                 elapsed, state, msg)
        return True
    log.error("bitstream load FAILED after %.2fs (fpga_state=%s): %s",
              elapsed, state, msg)
    return False


# -------------------------- TCP server --------------------------------------

def _recv_file(conn, dest_fd, dest_path):
    """Stream bytes from `conn` into the already-open O_EXCL `dest_fd`."""
    received = 0
    try:
        with os.fdopen(dest_fd, 'wb') as f:
            while True:
                try:
                    data = conn.recv(RECV_CHUNK)
                except socket.timeout:
                    raise RuntimeError(
                        f"recv timed out after {RECV_TIMEOUT_SEC}s "
                        f"({received} bytes received)")
                except OSError as e:
                    raise RuntimeError(f"recv failed: {e} "
                                       f"({received} bytes received)")
                if not data:
                    break
                f.write(data)
                received += len(data)
                if received > MAX_BITSTREAM_SIZE:
                    raise RuntimeError(
                        f"transfer exceeded {MAX_BITSTREAM_SIZE} B cap "
                        f"({received} bytes, aborting)")
    except OSError as e:
        raise RuntimeError(f"cannot write {dest_path}: {e}")
    return received


def handle_connection(conn, addr):
    log.info("connection from %s:%d", addr[0], addr[1])
    conn.settimeout(RECV_TIMEOUT_SEC)
    t0 = time.monotonic()
    # Open O_EXCL first, then hand the fd to recv — never reuse a predictable
    # /tmp path (see C1 in the 2026-04-18 review).
    fd, dest_path = tempfile.mkstemp(prefix=TEMP_PREFIX, suffix='.bin',
                                     dir=TEMP_DIR)
    try:
        received = _recv_file(conn, fd, dest_path)
    except RuntimeError as e:
        log.error("%s — closing client %s:%d", e, addr[0], addr[1])
        try:
            os.unlink(dest_path)
        except OSError:
            pass
        return
    log.info("received %d bytes in %.2fs from %s:%d — loading",
             received, time.monotonic() - t0, addr[0], addr[1])
    try:
        load_bitstream(dest_path)
    finally:
        try:
            os.unlink(dest_path)
        except OSError:
            pass


def start_server():
    log.info("UFIS bitstream server starting on port %d (pid=%d)",
             PORT, os.getpid())
    try:
        sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        sock.bind(('0.0.0.0', PORT))
        sock.listen(4)
    except OSError as e:
        log.critical("cannot bind port %d: %s", PORT, e)
        sys.exit(2)

    log.info("listening on 0.0.0.0:%d (debug=%s)",
             PORT, os.environ.get("UFIS_DEBUG") == "1")

    with sock:
        while True:
            try:
                conn, addr = sock.accept()
            except KeyboardInterrupt:
                log.info("SIGINT — shutting down")
                return
            except OSError as e:
                log.error("accept() failed: %s — retrying in 1s", e)
                time.sleep(1.0)
                continue
            try:
                with conn:
                    handle_connection(conn, addr)
            except Exception:  # pylint: disable=broad-except
                log.exception("unhandled exception in connection handler")


if __name__ == "__main__":
    try:
        start_server()
    except SystemExit:
        raise
    except Exception:  # pylint: disable=broad-except
        log.exception("fatal: uncaught exception in main")
        sys.exit(1)
