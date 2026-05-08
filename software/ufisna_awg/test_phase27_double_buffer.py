#!/usr/bin/env python3
"""
==========================================================================
Project:  UFIS_NA AWG System
File:     ufisna_awg/test_phase27_double_buffer.py
Author:   Nils_Achermann
Date:     2026-04-20
Version:  1.0

Description:
    Phase 27 test suite: Double-Buffered Streaming and Delta Updates.

    Offline tests use unittest.mock to simulate the TCP socket; they run
    without a board connection.

    Live tests (marked pytest.mark.live) require the AWG board at
    192.168.2.50:33285 with awg-server running.  Run them with:
        pytest test_phase27_double_buffer.py -m live --live-host 192.168.2.50

Test organisation:
  T31      CMD_SWAP payload encoding (no payload, correct opcode)
  T32      swap() returns parsed STATUS dict with active_buf toggled
  T33      delta_update() payload layout (ch, idx LE, data)
  T34      delta_update() rejects empty data
  T35      delta_update() rejects data not multiple of 8
  T36      100× swap stress: offline mock correctness
  T37      Live: upload→swap cycle changes active_buf on board
  T38      Live: delta_update patches inactive buffer
  T39      Live: 100× swap stress on hardware (0 errors)
  T40      Live: consecutive upload+swap throughput (>1 round-trip/s)

License:  Proprietary — All rights reserved
==========================================================================
"""

import os
import struct
import sys
import time

import numpy as np
import pytest

# ---------------------------------------------------------------------------
# Path setup (allow running from software/ or software/ufisna_awg/)
# ---------------------------------------------------------------------------
_HERE     = os.path.dirname(os.path.abspath(__file__))
_SOFTWARE = os.path.join(_HERE, '..')
if _SOFTWARE not in sys.path:
    sys.path.insert(0, _SOFTWARE)

from ufisna_awg.client import (AWGClient, AWGError,
                                _CMD_SWAP, _CMD_DELTA_UPDATE,
                                _CMD_STATUS, _CMD_ERROR,
                                _STATUS_FMT)

# ---------------------------------------------------------------------------
# Live test infrastructure
# ---------------------------------------------------------------------------

def pytest_addoption(parser):
    try:
        parser.addoption('--live-host', default='192.168.2.50',
                         help='AWG board host for live tests')
        parser.addoption('--live-port', type=int, default=33285,
                         help='AWG server port for live tests')
    except ValueError:
        pass


@pytest.fixture(scope='module')
def live_host(request):
    return request.config.getoption('--live-host', default='192.168.2.50')


@pytest.fixture(scope='module')
def live_port(request):
    return int(request.config.getoption('--live-port', default=33285))


@pytest.fixture(scope='module')
def live_client(live_host, live_port):
    """Connected AWGClient for live board tests."""
    client = AWGClient(host=live_host, port=live_port, timeout=20.0)
    client.connect()
    yield client
    client.disconnect()


# ---------------------------------------------------------------------------
# Mock helpers (re-used from Phase 26 pattern)
# ---------------------------------------------------------------------------

def _make_status_payload(**overrides) -> bytes:
    defaults = dict(
        core1_status=0xA5000001,
        pl_ctrl=0x00000001,
        pl_magic=0xDEA7FACE,
        active_buf=0,
        running=1,
        core1_ready=1,
        _reserved=0,
        buf_a_size=4096,
        buf_b_size=4096,
        upload_count=1,
        error_count=0,
    )
    defaults.update(overrides)
    return struct.pack(_STATUS_FMT,
                       defaults['core1_status'],
                       defaults['pl_ctrl'],
                       defaults['pl_magic'],
                       defaults['active_buf'],
                       defaults['running'],
                       defaults['core1_ready'],
                       defaults['_reserved'],
                       defaults['buf_a_size'],
                       defaults['buf_b_size'],
                       defaults['upload_count'],
                       defaults['error_count'])


def _make_status_response(**overrides) -> bytes:
    payload = _make_status_payload(**overrides)
    plen    = len(payload)
    hdr     = struct.pack('<BBBB', _CMD_STATUS, 0,
                          plen & 0xFF, (plen >> 8) & 0xFF)
    return hdr + payload


class _MockSocket:
    """Minimal socket mock that feeds pre-built response bytes."""
    def __init__(self, response_bytes: bytes):
        self._buf = bytearray(response_bytes)
        self.sent = bytearray()

    def recv(self, n: int) -> bytes:
        chunk = bytes(self._buf[:n])
        del self._buf[:n]
        return chunk

    def sendall(self, data: bytes) -> None:
        self.sent.extend(data)

    def setsockopt(self, *_):
        pass

    def close(self):
        pass


def _client_with_response(response_bytes: bytes):
    mock_sock = _MockSocket(response_bytes)
    client    = AWGClient.__new__(AWGClient)
    client.host          = '192.168.2.50'
    client.port          = 33285
    client.timeout       = 5.0
    client.max_error_lsb = 0.5
    client._sock         = mock_sock
    return client, mock_sock


# ===========================================================================
# T31–T36  Offline mock tests
# ===========================================================================

class TestSwapProtocol:

    def test_t31_swap_cmd_opcode_and_no_payload(self):
        """T31: swap() sends CMD_SWAP (0x60) with zero payload length."""
        resp    = _make_status_response(active_buf=1)
        client, sock = _client_with_response(resp)
        client.swap()
        hdr = bytes(sock.sent[:4])
        cmd, flags, len_lo, len_hi = struct.unpack('<BBBB', hdr)
        assert cmd == _CMD_SWAP, f"Expected 0x{_CMD_SWAP:02X}, got 0x{cmd:02X}"
        assert flags == 0
        assert (len_hi << 8 | len_lo) == 0, "SWAP must carry zero payload"
        assert len(sock.sent) == 4, "SWAP frame must be exactly 4 bytes"

    def test_t32_swap_returns_status_with_active_buf(self):
        """T32: swap() returns a parsed STATUS dict; active_buf reflects server value."""
        resp    = _make_status_response(active_buf=1, running=1)
        client, _ = _client_with_response(resp)
        st = client.swap()
        assert isinstance(st, dict)
        assert st['active_buf'] == 1
        assert st['running'] is True
        assert st['pl_magic'] == 0xDEA7FACE


class TestDeltaUpdateProtocol:

    def test_t33_delta_update_payload_layout(self):
        """T33: delta_update() encodes ch, idx (2-byte LE), then data bytes."""
        data    = b'\xAB\xCD' * 4     # 8 bytes — one HOLD instruction
        resp    = _make_status_response()
        client, sock = _client_with_response(resp)
        client.delta_update(channel=2, idx=5, data=data)

        # Frame: [cmd=0x30, flags=0, len_lo, len_hi, ch, idx_lo, idx_hi, data...]
        raw   = bytes(sock.sent)
        assert len(raw) >= 4 + 3 + len(data)
        cmd, flags, len_lo, len_hi = struct.unpack('<BBBB', raw[:4])
        assert cmd == _CMD_DELTA_UPDATE, (
            f"Expected 0x{_CMD_DELTA_UPDATE:02X}, got 0x{cmd:02X}")
        plen = len_hi << 8 | len_lo
        assert plen == 3 + len(data), "payload = 1-byte ch + 2-byte idx + data"
        # Payload layout
        ch       = raw[4]
        idx      = struct.unpack_from('<H', raw, 5)[0]
        sent_data = raw[7:]
        assert ch == 2
        assert idx == 5
        assert sent_data == data

    def test_t34_delta_update_rejects_empty_data(self):
        """T34: delta_update() with empty data raises ValueError."""
        client = AWGClient.__new__(AWGClient)
        client.host = '192.168.2.50'
        client.port = 33285
        client.timeout = 5.0
        client.max_error_lsb = 0.5
        client._sock = None
        with pytest.raises(ValueError, match='multiple of 8'):
            client.delta_update(channel=0, idx=0, data=b'')

    def test_t35_delta_update_rejects_non_multiple_of_8(self):
        """T35: delta_update() with data not multiple-of-8 raises ValueError."""
        client = AWGClient.__new__(AWGClient)
        client.host = '192.168.2.50'
        client.port = 33285
        client.timeout = 5.0
        client.max_error_lsb = 0.5
        client._sock = None
        # 7 bytes is not a multiple of 8
        with pytest.raises(ValueError, match='multiple of 8'):
            client.delta_update(channel=0, idx=0, data=b'\x00' * 7)

    def test_t36_100x_swap_stress_offline(self):
        """T36: 100 sequential mock swap requests all succeed and toggle active_buf."""
        active = 0
        errors = 0
        for i in range(100):
            expected_next = 1 - active
            resp    = _make_status_response(active_buf=expected_next)
            client, _ = _client_with_response(resp)
            try:
                st = client.swap()
                if st['active_buf'] != expected_next:
                    errors += 1
                active = st['active_buf']
            except Exception:
                errors += 1
        assert errors == 0, f"{errors}/100 swap mock iterations failed"


# ===========================================================================
# T37–T40  Live board tests
# ===========================================================================

@pytest.mark.live
class TestLiveDoubleBuffer:

    def test_t37_upload_swap_toggles_active_buf(self, live_client):
        """T37: Live: upload waveform then swap — active_buf changes on board."""
        st_before = live_client.get_status()
        buf_before = st_before['active_buf']

        # Upload a simple sine to whichever buffer is inactive
        wfm = np.linspace(0, 65535, 1000).astype(np.float64)
        channels = [0]
        live_client.upload_compressed(wfm, channels, compress='never')

        st_swap = live_client.swap()
        buf_after = st_swap['active_buf']

        assert buf_after != buf_before, (
            f"active_buf did not change after swap: before={buf_before}, "
            f"after={buf_after}")
        assert st_swap['pl_magic'] == 0xDEA7FACE

    def test_t38_delta_update_accepted(self, live_client):
        """T38: Live: delta_update returns STATUS (no error) with valid 8-byte payload."""
        # Build a minimal HOLD instruction word (8 bytes, opcode=0x0 in top nibble of word7)
        # Encoding: big-endian 7-byte value, then opcode nibble in byte[7] top 4 bits
        # HOLD: value at 16-bit DAC code 0x8000 = 32768 mid-scale
        # Instruction format per Phase 8: [7 coeff bytes, opcode nibble]
        hold_instr = bytes([0x00, 0x00, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00])
        st = live_client.delta_update(channel=0, idx=0, data=hold_instr)
        assert st['pl_magic'] == 0xDEA7FACE, "delta_update did not return valid STATUS"
        # Any non-exception response means the server accepted the patch

    def test_t39_100x_swap_stress_live(self, live_client):
        """T39: Live: 100 consecutive swap commands — zero AWGError or connection errors."""
        errors = []
        wfm_a = np.full(64, 16384.0)    # quarter scale
        wfm_b = np.full(64, 49152.0)    # three-quarter scale

        for i in range(100):
            try:
                # Alternate waveform content each iteration
                wfm = wfm_a if (i % 2 == 0) else wfm_b
                live_client.upload_compressed(wfm, [0], compress='never')
                live_client.swap()
            except (AWGError, ConnectionResetError, EOFError, TimeoutError) as exc:
                errors.append(f"Iteration {i}: {exc}")

        assert len(errors) == 0, (
            f"{len(errors)}/100 swap iterations failed:\n" +
            '\n'.join(errors[:5]))

    def test_t40_upload_swap_throughput(self, live_client):
        """T40: Live: upload+swap round-trip completes ≥1 iteration per second."""
        wfm = np.linspace(0, 65535, 200).astype(np.float64)
        n_iters = 10
        t0 = time.monotonic()
        for _ in range(n_iters):
            live_client.upload_compressed(wfm, [0], compress='never')
            live_client.swap()
        elapsed = time.monotonic() - t0
        rate = n_iters / elapsed
        assert rate >= 1.0, (
            f"Upload+swap rate {rate:.2f} iter/s is below 1 iter/s "
            f"(total {elapsed:.3f}s for {n_iters} iterations)")
