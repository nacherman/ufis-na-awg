#!/usr/bin/env python3
"""
==========================================================================
Project:  UFIS_NA AWG System
File:     ufisna_awg/client.py
Author:   Nils_Achermann
Date:     2026-04-26
Version:  1.1   (2026-04-26: Issue #3 — capture(channel, n_samples) primitive
                  that wraps CMD_CAPTURE (0x71).  Snapshots dbg_chN_output via
                  Core 1 polling and returns a numpy uint16 array.  Replaces
                  the 3.7 s/SSH ufis-reg poll loop in agent_a_opcodes.py.)

Description:
    TCP client library for the UFIS_NA AWG board.  Wraps the binary
    protocol exposed by awg-server (Phase 24) and integrates the
    AWGCompiler (Phase 25) so callers can upload waveforms with a single
    call.

    Protocol (port 33285):
      Header: [cmd:1][flags:1][len_lo:1][len_hi:1]  (4 bytes, all LE)
      Commands implemented:
        UPLOAD       0x10 — compile + upload waveform to inactive buffer
        START        0x20 — enable AWG output
        STOP         0x21 — disable AWG output
        DELTA_UPDATE 0x30 — patch bytes in inactive buffer
        SET_TRIGGER  0x40 — configure trigger
        SET_GAIN     0x50 — set per-channel gain/offset
        SWAP         0x60 — atomic double-buffer swap
        GET_STATUS   0x70 — read 32-byte STATUS struct
        CAPTURE      0x71 — snapshot dbg_chN_output samples (Issue #3)
        UPLOAD_LZ4   0x04 — LZ4-compressed upload (Enhancement I)
        PRELOAD      0x80 — load waveform from SD card into DDR slot
        PLAY_SLOT    0x81 — play from a preloaded DDR slot
        DELETE_SLOT  0x83 — free a DDR slot entry
      Responses:
        STATUS 0xF0 — 32-byte status payload
        ERROR  0xFF — 4-byte code + error string

    Enhancement I — LZ4 Transfer Compression:
      upload_compressed() compresses the segment table with LZ4 before
      sending CMD_UPLOAD_LZ4 (0x04).  Falls back to uncompressed upload
      when the lz4 package is not installed or compression would expand
      the payload.

License:  Proprietary — All rights reserved
==========================================================================
"""

import socket
import struct
import subprocess
import os

import numpy as np

from .compiler import AWGCompiler, CompilerStats

# ---------------------------------------------------------------------------
# Optional LZ4 support (Enhancement I)
# ---------------------------------------------------------------------------
try:
    import lz4.frame as _lz4
    _HAVE_LZ4 = True
except ImportError:
    _HAVE_LZ4 = False

# ---------------------------------------------------------------------------
# Protocol constants (must match firmware/core0/awg_server.c)
# ---------------------------------------------------------------------------
_CMD_UPLOAD       = 0x10
_CMD_START        = 0x20
_CMD_STOP         = 0x21
_CMD_FIFO_FLUSH   = 0x22  # FL-028 / Task #82 — drain coeff_fifo_bank
_CMD_DELTA_UPDATE = 0x30
_CMD_SET_TRIGGER  = 0x40
_CMD_SET_GAIN     = 0x50
_CMD_SWAP         = 0x60
_CMD_GET_STATUS   = 0x70
_CMD_CAPTURE      = 0x71
_CMD_STATUS       = 0xF0
_CMD_ERROR        = 0xFF
_CMD_UPLOAD_LZ4   = 0x04
_CMD_PRELOAD      = 0x80
_CMD_PLAY_SLOT    = 0x81
_CMD_DELETE_SLOT  = 0x83
_CMD_SPI_READ     = 0x72  # Diagnostic: read one MAX5898 register

_HDR_LEN   = 4
_STATUS_FMT = "<IIIBBBBIIII"   # 32 bytes
_STATUS_LEN = struct.calcsize(_STATUS_FMT)   # = 32

# Gain register uses Q16.16 fixed-point: float_gain * 2^16 -> uint32
_GAIN_SCALE = 65536

# Slot ID range enforced by server
_SLOT_COUNT = 8

# Issue #3 — CMD_CAPTURE limits.  Mirrored from firmware/core0/awg_server.c
# (MAX_CAPTURE_SAMPLES) and firmware/core1/awg_core1.c.  The host enforces
# the same cap so a misuse is reported with a clear Python exception
# instead of an opaque board-side ERR_CAPTURE_RANGE round-trip.
MAX_CAPTURE_SAMPLES = 16384
_CAPTURE_TIMEOUT_S  = 30.0

# Sentinel used by capture() to distinguish "no prior timeout to restore"
# from "prior timeout was None (blocking)".  socket.gettimeout() can
# legitimately return None on blocking sockets, so a plain `None` cannot
# double as the "not saved" marker.
_UNSET = object()


class AWGError(Exception):
    """Raised when the AWG server returns an ERROR (0xFF) response."""
    def __init__(self, code: int, message: str):
        super().__init__(f"AWG error 0x{code:04X}: {message}")
        self.code = code


class AWGProtocolError(Exception):
    """Raised on unexpected response command codes."""


class AWGClient:
    """
    TCP client for the UFIS_NA AWG board.

    Manages one persistent TCP connection to awg-server and provides a
    high-level API for waveform upload, playback control, and board status.

    Parameters
    ----------
    host : str
        Board IP address (default: 192.168.2.50).
    port : int
        awg-server TCP port (default: 33285).
    timeout : float
        Socket timeout in seconds (default: 10.0).
    max_error_lsb : float
        Default compiler fitting tolerance in DAC LSBs (default: 0.5).
    """

    def __init__(self, host: str = '192.168.2.50', port: int = 33285,
                 timeout: float = 10.0, max_error_lsb: float = 0.5):
        self.host          = host
        self.port          = port
        self.timeout       = timeout
        self.max_error_lsb = max_error_lsb
        self._sock: socket.socket | None = None

    # ------------------------------------------------------------------
    # Connection management
    # ------------------------------------------------------------------

    def connect(self) -> None:
        """Open TCP connection to the AWG board."""
        self._sock = socket.create_connection((self.host, self.port),
                                              timeout=self.timeout)
        self._sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)

    def disconnect(self) -> None:
        """Close the TCP connection."""
        if self._sock is not None:
            try:
                self._sock.close()
            finally:
                self._sock = None

    def __enter__(self) -> 'AWGClient':
        self.connect()
        return self

    def __exit__(self, *_) -> None:
        self.disconnect()

    # ------------------------------------------------------------------
    # Status and control
    # ------------------------------------------------------------------

    def get_status(self) -> dict:
        """
        Query board status.

        Returns
        -------
        dict with keys: core1_status, pl_ctrl, pl_magic, active_buf,
            running, core1_ready, buf_a_size, buf_b_size,
            upload_count, error_count.
        """
        self._send_cmd(_CMD_GET_STATUS)
        return self._recv_status()

    def capture(self, channel: int, n_samples: int) -> np.ndarray:
        """
        Snapshot N consecutive samples of ``dbg_chN_output`` from one channel.

        Issue #3 primitive: replaces the 3.7 s/SSH ``ufis-reg`` poll loop
        used by ``software/agent_a_opcodes.py``.  Core 1 polls the AXI
        debug register at ~5–20 Msps into IPC shared memory, then Core 0
        ships the buffer back over TCP.

        Parameters
        ----------
        channel : int
            Channel index in ``[0, 3]``.
        n_samples : int
            Number of 16-bit samples to capture.  Must satisfy
            ``1 <= n_samples <= MAX_CAPTURE_SAMPLES``.

        Returns
        -------
        np.ndarray
            ``shape=(n_samples,)``, ``dtype=np.uint16`` — the low 16 bits
            of ``dbg_chN_output`` at each capture step.

        Raises
        ------
        ValueError
            If ``channel`` is out of range, or ``n_samples`` is zero or
            exceeds :data:`MAX_CAPTURE_SAMPLES`.
        AWGError
            On a server-side error response (timeout, range, IPC fault).
        AWGProtocolError
            On a malformed response (wrong cmd, short payload, length mismatch).
        """
        if not isinstance(channel, (int, np.integer)) or channel < 0 or channel > 3:
            raise ValueError(f"channel {channel!r} out of range [0, 3]")
        if not isinstance(n_samples, (int, np.integer)):
            raise ValueError(f"n_samples must be int, got {type(n_samples).__name__}")
        if n_samples <= 0:
            raise ValueError(f"n_samples must be > 0 (got {n_samples})")
        if n_samples > MAX_CAPTURE_SAMPLES:
            raise ValueError(
                f"n_samples {n_samples} exceeds MAX_CAPTURE_SAMPLES "
                f"({MAX_CAPTURE_SAMPLES})"
            )

        # Core 1 reads up to 16 384 samples; at the slowest realistic
        # 5 Msps that is ~3.3 ms of polling.  Add network round-trip slack
        # by using a 30 s socket timeout for this command only.
        # NOTE: gettimeout() can legitimately return None (blocking socket).
        # We use a sentinel object to distinguish "no save needed" (sock was
        # None at entry) from "saved value was None" — otherwise a blocking
        # socket would be silently left at the 30 s timeout after capture()
        # returns.
        prev_timeout = _UNSET
        if self._sock is not None:
            prev_timeout = self._sock.gettimeout()
            self._sock.settimeout(_CAPTURE_TIMEOUT_S)
        try:
            payload = bytes([int(channel) & 0xFF]) + struct.pack(
                '<I', int(n_samples) & 0xFFFFFFFF
            )
            self._send_cmd(_CMD_CAPTURE, payload)

            cmd, _flags, plen = self._recv_header()
            if cmd == _CMD_ERROR:
                # ERROR responses are a normal protocol path: drain the
                # exact `plen` bytes the server framed and surface as
                # AWGError.  The socket invariant remains intact.
                raw = self._readn(plen) if plen > 0 else b''
                code = struct.unpack_from('<I', raw)[0] if len(raw) >= 4 else 0
                msg  = raw[4:].decode(errors='replace') if len(raw) > 4 else ''
                raise AWGError(code, msg)
            if cmd != _CMD_CAPTURE:
                # The server framed a response we cannot interpret.  We
                # cannot trust the framing any longer (the bug could be in
                # the length field too), so the *only* safe recovery is to
                # close the socket and force the caller to reconnect.
                # Best-effort drain first so the OS recv buffer is empty
                # before we close — keeps the failure mode clean even
                # under a partial-flush server bug.
                if plen > 0:
                    try:
                        self._readn(plen)
                    except (EOFError, OSError):
                        pass
                self._fail_socket()
                raise AWGProtocolError(
                    f"unexpected response to CAPTURE: cmd=0x{cmd:02X} "
                    f"(expected 0x{_CMD_CAPTURE:02X})"
                )

            expected = int(n_samples) * 2
            if plen != expected:
                # Same reasoning as above: framing has been violated, so
                # any subsequent command on this socket cannot be trusted
                # to lock onto the next header.  Drain best-effort then
                # invalidate the connection.
                if plen > 0:
                    try:
                        self._readn(plen)
                    except (EOFError, OSError):
                        pass
                self._fail_socket()
                raise AWGProtocolError(
                    f"CAPTURE response length {plen} bytes does not match "
                    f"expected {expected} (n_samples={n_samples})"
                )

            raw = self._readn(plen) if plen > 0 else b''
            if len(raw) != expected:
                # _readn raises EOFError on real EOF, so reaching this branch
                # means a future change to _readn has weakened the invariant.
                # Treat it as a protocol violation: invalidate the socket.
                self._fail_socket()
                raise AWGProtocolError(
                    f"CAPTURE short read: got {len(raw)} bytes, expected {expected}"
                )

            return np.frombuffer(raw, dtype='<u2').copy()
        finally:
            # Restore the original socket timeout — including the case where
            # it was None (blocking).  _fail_socket() on the error paths sets
            # self._sock to None; check for that here too.
            if prev_timeout is not _UNSET and self._sock is not None:
                self._sock.settimeout(prev_timeout)

    def _fail_socket(self) -> None:
        """Close and invalidate the current socket on an unrecoverable
        protocol error.  Subsequent calls must reconnect (or the AWGClient
        context-manager pattern handles that automatically)."""
        if self._sock is not None:
            try:
                self._sock.close()
            except (OSError, AttributeError):
                pass
            finally:
                self._sock = None

    def start(self) -> dict:
        """Start AWG output on all channels."""
        self._send_cmd(_CMD_START)
        return self._recv_status()

    def stop(self) -> dict:
        """Stop AWG output on all channels."""
        self._send_cmd(_CMD_STOP)
        return self._recv_status()

    def fifo_flush(self) -> dict:
        """Pulse CTRL[2] = FIFO_FLUSH to drain coeff_fifo_bank.

        FL-028 / Task #82.  Used between tests to prevent FIFO contamination
        from prior tests bleeding into the current test (FIX_LOG.md FL-027).

        Caller MUST ensure:
            1. Engine is stopped (call ``stop()`` first)
            2. No DMA in flight (no concurrent ``upload_raw()``)

        Recommended sequence::

            cli.stop()
            cli.fifo_flush()
            cli.upload_raw(binary, ch_mask)
            cli.start()
        """
        self._send_cmd(_CMD_FIFO_FLUSH)
        return self._recv_status()

    def swap(self) -> dict:
        """Atomically swap the active double-buffer."""
        self._send_cmd(_CMD_SWAP)
        return self._recv_status()

    # ------------------------------------------------------------------
    # Waveform upload
    # ------------------------------------------------------------------

    def upload(self, waveform, channels=None, max_error: float | None = None
               ) -> CompilerStats:
        """
        Compile and upload a waveform to the inactive buffer.

        Parameters
        ----------
        waveform : array-like or callable
            DAC codes in [0, 65535].  If callable, evaluated over
            t = numpy.arange(0, 1e-3, 1/200e6) (1 ms at 200 MHz).
        channels : list of int, optional
            Target channel indices [0–3].  Default: [0].
        max_error : float, optional
            Fitting error tolerance in LSBs.  Defaults to self.max_error_lsb.

        Returns
        -------
        CompilerStats
            Compression and error statistics from the compiler.
        """
        binary, stats = self._compile(waveform, channels, max_error)
        ch_mask = self._ch_mask(channels or [0])
        payload = bytes([ch_mask]) + binary
        self._send_cmd(_CMD_UPLOAD, payload)
        self._recv_status()
        return stats

    def upload_raw(self, binary: bytes, ch_mask: int) -> dict:
        """
        Upload a pre-compiled binary instruction stream.

        Parameters
        ----------
        binary : bytes
            AWG instruction stream (output of AWGCompiler.compile()).
        ch_mask : int
            Channel bitmask (bit N = channel N).

        Returns
        -------
        dict
            Status response from the server.
        """
        if len(binary) > 65534:
            raise ValueError(
                f"binary stream {len(binary)} bytes exceeds the 16-bit protocol "
                "limit (65534); use upload_compressed() for large waveforms"
            )
        payload = bytes([ch_mask & 0xFF]) + binary
        self._send_cmd(_CMD_UPLOAD, payload)
        return self._recv_status()

    def upload_compressed(self, waveform, channels=None,
                          max_error: float | None = None,
                          compress: str = 'auto') -> CompilerStats:
        """
        Compile and upload with optional LZ4 compression (Enhancement I).

        Parameters
        ----------
        waveform : array-like or callable
            As for upload().
        channels : list of int, optional
            Target channel indices [0–3].
        max_error : float, optional
            Fitting error tolerance in LSBs.
        compress : {'auto', 'always', 'never'}
            'auto'   — compress when payload > 1 KB and ratio > 1.1×
            'always' — always compress (requires lz4 package)
            'never'  — always send uncompressed

        Returns
        -------
        CompilerStats
            Stats with optional lz4_ratio and transfer_bytes attributes
            set when LZ4 compression was applied.
        """
        if channels is None:
            channels = [0]
        binary, stats = self._compile(waveform, channels, max_error)
        ch_mask = self._ch_mask(channels)

        use_lz4 = (
            _HAVE_LZ4 and
            compress != 'never' and
            (compress == 'always' or len(binary) > 1024)
        )

        if use_lz4:
            compressed = _lz4.compress(binary)
            ratio = len(binary) / max(len(compressed), 1)
            if compress == 'always' or ratio > 1.1:
                orig_len = len(binary)
                payload  = bytes([ch_mask]) + struct.pack('<I', orig_len) + compressed
                self._send_cmd(_CMD_UPLOAD_LZ4, payload)
                self._recv_status()
                stats.lz4_ratio      = ratio        # type: ignore[attr-defined]
                stats.transfer_bytes = len(compressed)  # type: ignore[attr-defined]
                return stats
        elif not _HAVE_LZ4 and compress == 'always':
            import warnings
            warnings.warn("lz4 package not installed; falling back to uncompressed upload",
                          RuntimeWarning, stacklevel=2)

        # Uncompressed path
        payload = bytes([ch_mask]) + binary
        self._send_cmd(_CMD_UPLOAD, payload)
        self._recv_status()
        stats.transfer_bytes = len(binary)   # type: ignore[attr-defined]
        return stats

    # ------------------------------------------------------------------
    # Configuration
    # ------------------------------------------------------------------

    def set_gain(self, channel: int, gain: float = 1.0,
                 offset: int = 0) -> dict:
        """
        Set per-channel gain and DC offset.

        Parameters
        ----------
        channel : int
            Channel index [0–3].
        gain : float
            Multiplicative gain factor (Q16.16 fixed-point internally).
            1.0 = unity gain.
        offset : int
            DC offset in raw 32-bit hardware units (sign-extended).
        """
        gain_raw   = int(gain * _GAIN_SCALE) & 0xFFFFFFFF
        offset_raw = offset & 0xFFFFFFFF
        payload = bytes([channel & 0xFF]) + struct.pack('<II', gain_raw, offset_raw)
        self._send_cmd(_CMD_SET_GAIN, payload)
        return self._recv_status()

    def set_trigger(self, config: int = 0x00000001,
                    delays: tuple = (0, 0, 0, 0)) -> dict:
        """
        Configure the hardware trigger.

        Parameters
        ----------
        config : int
            32-bit trigger configuration word written to PL register.
        delays : tuple of int
            Four per-channel delay values (sample counts) for channels 0–3.
        """
        payload = struct.pack('<I', config)
        padded = list(delays[:4]) + [0] * (4 - len(delays[:4]))
        for d in padded:
            payload += struct.pack('<I', int(d) & 0xFFFFFFFF)
        self._send_cmd(_CMD_SET_TRIGGER, payload)
        return self._recv_status()

    def spi_read(self, dac: int, addr: int) -> int:
        """
        Read one MAX5898 register via the SPI master on the FPGA.

        Parameters
        ----------
        dac : int
            0 = DAC A (ch0/ch1, BNC 1/2),  1 = DAC B (ch2/ch3, BNC 3/4).
        addr : int
            MAX5898 register address 0x00–0x0F.

        Returns
        -------
        int
            8-bit register value (0–255).

        Raises
        ------
        AWGError
            If the SPI master times out or parameters are invalid.
        """
        if dac not in (0, 1):
            raise ValueError(f"dac must be 0 or 1, got {dac!r}")
        if not (0 <= addr <= 0x0F):
            raise ValueError(f"addr must be 0x00–0x0F, got 0x{addr:02X}")
        self._send_cmd(_CMD_SPI_READ, bytes([dac & 0xFF, addr & 0xFF]))
        cmd, _flags, plen = self._recv_header()
        if cmd == _CMD_ERROR:
            raw  = self._readn(plen) if plen > 0 else b''
            code = struct.unpack_from('<I', raw)[0] if len(raw) >= 4 else 0
            msg  = raw[4:].decode(errors='replace') if len(raw) > 4 else ''
            raise AWGError(code, msg)
        if cmd != _CMD_SPI_READ:
            if plen > 0:
                try:
                    self._readn(plen)
                except (EOFError, OSError):
                    pass
            self._fail_socket()
            raise AWGProtocolError(
                f"unexpected response to SPI_READ: cmd=0x{cmd:02X}")
        raw = self._readn(plen) if plen > 0 else b''
        if len(raw) < 1:
            self._fail_socket()
            raise AWGProtocolError("SPI_READ response too short")
        return raw[0]

    def delta_update(self, channel: int, idx: int, data: bytes) -> dict:
        """
        Patch bytes at index *idx* in the inactive waveform buffer.

        Parameters
        ----------
        channel : int
            Channel index [0–3].
        idx : int
            Word index (8-byte units) within the buffer.
        data : bytes
            Replacement bytes; must be a multiple of 8.
        """
        if len(data) == 0 or len(data) % 8 != 0:
            raise ValueError(
                f"delta_update data length {len(data)} is not a multiple of 8"
            )
        payload = bytes([channel & 0xFF]) + struct.pack('<H', idx & 0xFFFF) + data
        self._send_cmd(_CMD_DELTA_UPDATE, payload)
        return self._recv_status()

    # ------------------------------------------------------------------
    # SD-card slot management (Section 5 hybrid commands)
    # ------------------------------------------------------------------

    def preload(self, filename: str, slot_id: int) -> dict:
        """
        Load a waveform file from the board's SD card into DDR slot *slot_id*.

        Parameters
        ----------
        filename : str
            Filename on the board's SD card (relative to /mnt/sdcard/).
        slot_id : int
            DDR slot index [0–7].
        """
        name_bytes = filename.encode('utf-8')
        if len(name_bytes) > 255:
            raise ValueError("filename too long (max 255 bytes)")
        payload = (struct.pack('<H', len(name_bytes)) +
                   name_bytes +
                   bytes([slot_id & 0xFF]))
        self._send_cmd(_CMD_PRELOAD, payload)
        return self._recv_status()

    def play_slot(self, slot_id: int) -> dict:
        """
        Play from a preloaded DDR slot.  The slot must have been loaded
        with preload() first.

        Parameters
        ----------
        slot_id : int
            DDR slot index [0–7].
        """
        self._send_cmd(_CMD_PLAY_SLOT, bytes([slot_id & 0xFF]))
        return self._recv_status()

    def delete_slot(self, slot_id: int) -> dict:
        """
        Free a DDR slot entry (idempotent).

        Parameters
        ----------
        slot_id : int
            DDR slot index [0–7].
        """
        self._send_cmd(_CMD_DELETE_SLOT, bytes([slot_id & 0xFF]))
        return self._recv_status()

    def sequence(self, slots: list) -> list:
        """
        Play multiple preloaded DDR slots in order.

        Parameters
        ----------
        slots : list of int
            Ordered list of slot IDs to play.  Each must be preloaded.

        Returns
        -------
        list of dict
            Status response from each play_slot call.
        """
        return [self.play_slot(s) for s in slots]

    def sync_library(self, local_dir: str, remote_dir: str,
                     user: str = 'root') -> None:
        """
        Sync a local directory of waveform files to the board's SD card
        via rsync over SSH.

        Parameters
        ----------
        local_dir : str
            Path to the local waveform directory.
        remote_dir : str
            Destination path on the board (e.g. '/mnt/sdcard/waveforms').
        user : str, optional
            SSH username on the board (default: 'root').
        """
        cmd = [
            'rsync', '-avz', '--progress',
            local_dir,
            f'{user}@{self.host}:{remote_dir}',
        ]
        subprocess.run(cmd, check=True)

    # ------------------------------------------------------------------
    # Internal helpers
    # ------------------------------------------------------------------

    def _compile(self, waveform, channels, max_error):
        """Compile waveform to binary; handle callable inputs."""
        if callable(waveform):
            t = np.arange(0, 1e-3, 1.0 / 200e6)
            waveform = waveform(t)
        waveform = np.asarray(waveform, dtype=np.float64)
        compiler = AWGCompiler(
            max_error_lsb=max_error if max_error is not None else self.max_error_lsb
        )
        return compiler.compile(waveform, channels or [0])

    @staticmethod
    def _ch_mask(channels: list) -> int:
        mask = 0
        for ch in channels:
            if ch < 0 or ch > 3:
                raise ValueError(f"channel {ch} out of range [0–3]")
            mask |= (1 << ch)
        return mask

    def _send_cmd(self, cmd: int, payload: bytes = b'', flags: int = 0) -> None:
        if self._sock is None:
            raise RuntimeError("Not connected — call connect() first")
        plen = len(payload)
        if plen > 65535:
            raise ValueError(f"payload too large: {plen} bytes (max 65535)")
        hdr = struct.pack('<BBBB', cmd, flags, plen & 0xFF, (plen >> 8) & 0xFF)
        self._sock.sendall(hdr + payload)

    def _readn(self, n: int) -> bytes:
        data = b''
        while len(data) < n:
            chunk = self._sock.recv(n - len(data))
            if not chunk:
                raise EOFError("connection closed by server")
            data += chunk
        return data

    def _recv_header(self) -> tuple:
        """Read a 4-byte response header and return (cmd, flags, plen)."""
        hdr = self._readn(_HDR_LEN)
        cmd, flags, len_lo, len_hi = struct.unpack('<BBBB', hdr)
        plen = len_lo | (len_hi << 8)
        return cmd, flags, plen

    def _recv_status(self) -> dict:
        """Receive one response; raise AWGError on ERROR; return status dict."""
        hdr = self._readn(_HDR_LEN)
        cmd, flags, len_lo, len_hi = struct.unpack('<BBBB', hdr)
        plen = len_lo | (len_hi << 8)
        payload = self._readn(plen) if plen > 0 else b''

        if cmd == _CMD_STATUS:
            if len(payload) < _STATUS_LEN:
                raise AWGProtocolError(
                    f"STATUS payload too short: {len(payload)} bytes")
            return self._parse_status(payload)

        if cmd == _CMD_ERROR:
            code = struct.unpack_from('<I', payload)[0] if len(payload) >= 4 else 0
            msg  = payload[4:].decode(errors='replace') if len(payload) > 4 else ''
            raise AWGError(code, msg)

        raise AWGProtocolError(
            f"unexpected response command 0x{cmd:02X}")

    @staticmethod
    def _parse_status(data: bytes) -> dict:
        """Decode the 32-byte STATUS payload."""
        (core1_status, pl_ctrl, pl_magic,
         active_buf, running, core1_ready, _reserved,
         buf_a_size, buf_b_size, upload_count, error_count
         ) = struct.unpack_from(_STATUS_FMT, data)
        return {
            'core1_status':  core1_status,
            'pl_ctrl':       pl_ctrl,
            'pl_magic':      pl_magic,
            'active_buf':    active_buf,
            'running':       bool(running),
            'core1_ready':   bool(core1_ready),
            'buf_a_size':    buf_a_size,
            'buf_b_size':    buf_b_size,
            'upload_count':  upload_count,
            'error_count':   error_count,
        }
