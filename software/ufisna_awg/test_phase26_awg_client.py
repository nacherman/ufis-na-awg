#!/usr/bin/env python3
"""
==========================================================================
Project:  UFIS_NA AWG System
File:     ufisna_awg/test_phase26_awg_client.py
Author:   Nils_Achermann
Date:     2026-04-20
Version:  1.0

Description:
    Phase 26 test suite for the ufisna_awg Python library and CLI.

    Offline tests use unittest.mock to simulate the TCP socket; they run
    without a board connection.

    Live tests (marked pytest.mark.live) require the AWG board at
    192.168.2.50:33285 with awg-server running.  Run them with:
        pytest test_phase26_awg_client.py -m live --live-host 192.168.2.50

Test organisation:
  T01–T05  Protocol encoding (header, status parse, error parse)
  T06–T09  Waveform generators (sine, square, ramp, const)
  T10–T12  CSV file import
  T13–T17  AWGClient command encoding (upload, gain, trigger, delta, preload)
  T18–T21  LZ4 Enhancement I (auto/always/never modes, fallback)
  T22–T25  CLI argument parsing
  T26–T30  Live board tests (pytest.mark.live)

License:  Proprietary — All rights reserved
==========================================================================
"""

import io
import os
import struct
import tempfile
import textwrap
import warnings
from unittest.mock import MagicMock, patch, call

import numpy as np
import pytest

# ---------------------------------------------------------------------------
# Allow running from either software/ or software/ufisna_awg/
# ---------------------------------------------------------------------------
import sys
_HERE = os.path.dirname(os.path.abspath(__file__))
_SOFTWARE = os.path.join(_HERE, '..')
if _SOFTWARE not in sys.path:
    sys.path.insert(0, _SOFTWARE)

from ufisna_awg.client import (AWGClient, AWGError, AWGProtocolError,
                                _CMD_UPLOAD, _CMD_START, _CMD_STOP,
                                _CMD_SET_GAIN, _CMD_SET_TRIGGER,
                                _CMD_GET_STATUS, _CMD_STATUS, _CMD_ERROR,
                                _CMD_UPLOAD_LZ4, _CMD_SWAP,
                                _CMD_DELTA_UPDATE, _CMD_PRELOAD,
                                _CMD_PLAY_SLOT, _CMD_DELETE_SLOT,
                                _GAIN_SCALE, _STATUS_FMT)
from ufisna_awg.cli import (_gen_sine, _gen_square, _gen_ramp, _gen_const,
                             _load_csv, _build_parser)

# ---------------------------------------------------------------------------
# Fixtures and helpers
# ---------------------------------------------------------------------------

def _make_status_payload(**overrides) -> bytes:
    """Build a valid 32-byte STATUS payload."""
    defaults = dict(
        core1_status=0xA5000001,
        pl_ctrl=0x00000001,
        pl_magic=0xDEA7FACE,
        active_buf=0,
        running=0,
        core1_ready=1,
        _reserved=0,
        buf_a_size=4096,
        buf_b_size=0,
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
    """Build a full STATUS response frame."""
    payload = _make_status_payload(**overrides)
    plen    = len(payload)
    hdr     = struct.pack('<BBBB', _CMD_STATUS, 0,
                          plen & 0xFF, (plen >> 8) & 0xFF)
    return hdr + payload


def _make_error_response(code: int, msg: str) -> bytes:
    """Build an ERROR response frame."""
    msg_b   = msg.encode('utf-8')
    payload = struct.pack('<I', code) + msg_b
    plen    = len(payload)
    hdr     = struct.pack('<BBBB', _CMD_ERROR, 0,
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


def _client_with_response(response_bytes: bytes) -> tuple:
    """Return (AWGClient, _MockSocket) with a canned response."""
    mock_sock = _MockSocket(response_bytes)
    client    = AWGClient.__new__(AWGClient)
    client.host          = '192.168.2.50'
    client.port          = 33285
    client.timeout       = 5.0
    client.max_error_lsb = 0.5
    client._sock         = mock_sock
    return client, mock_sock


# ===========================================================================
# T01–T05  Protocol encoding
# ===========================================================================

class TestProtocolEncoding:

    def test_t01_header_format(self):
        """T01: Command header is 4 bytes [cmd, flags, len_lo, len_hi]."""
        status_resp = _make_status_response()
        client, sock = _client_with_response(status_resp)
        client._send_cmd(0x10, b'\x01' + b'\xAB' * 8)
        # Verify first 4 bytes of sent data
        hdr = bytes(sock.sent[:4])
        cmd, flags, len_lo, len_hi = struct.unpack('<BBBB', hdr)
        assert cmd    == 0x10
        assert flags  == 0
        assert (len_hi << 8 | len_lo) == 9   # 1 + 8 bytes payload

    def test_t02_status_parse_magic(self):
        """T02: STATUS response is parsed and pl_magic is verified."""
        resp   = _make_status_response(pl_magic=0xDEA7FACE)
        client, _ = _client_with_response(resp)
        st = client._recv_status()
        assert st['pl_magic'] == 0xDEA7FACE

    def test_t03_status_parse_running_field(self):
        """T03: STATUS 'running' field is correctly decoded."""
        resp   = _make_status_response(running=1)
        client, _ = _client_with_response(resp)
        st = client._recv_status()
        assert st['running'] is True

    def test_t04_error_response_raises(self):
        """T04: ERROR (0xFF) response raises AWGError with correct code."""
        resp   = _make_error_response(0x0002, 'payload too short')
        client, _ = _client_with_response(resp)
        with pytest.raises(AWGError) as exc_info:
            client._recv_status()
        assert exc_info.value.code == 0x0002
        assert 'payload too short' in str(exc_info.value)

    def test_t05_unexpected_cmd_raises(self):
        """T05: Unexpected response command raises AWGProtocolError."""
        # Build a response with cmd=0x42 (not STATUS or ERROR)
        hdr  = struct.pack('<BBBB', 0x42, 0, 0, 0)
        client, _ = _client_with_response(hdr)
        with pytest.raises(AWGProtocolError):
            client._recv_status()


# ===========================================================================
# T06–T09  Waveform generators
# ===========================================================================

class TestWaveformGenerators:

    def test_t06_sine_shape_and_range(self):
        """T06: Sine generator output is in [0, 65535] and has correct shape."""
        wfm = _gen_sine(freq=1e6, amp=30000, offset=32768, n_periods=5)
        assert wfm.ndim == 1
        assert len(wfm) > 0
        assert float(wfm.min()) >= 0.0
        assert float(wfm.max()) <= 65535.0

    def test_t07_sine_frequency_content(self):
        """T07: Sine generator produces a signal with the correct frequency."""
        freq    = 1e6
        wfm     = _gen_sine(freq=freq, amp=30000, offset=32768, n_periods=10)
        n       = len(wfm)
        freqs   = np.fft.rfftfreq(n, d=1.0 / 200e6)
        mag     = np.abs(np.fft.rfft(wfm - wfm.mean()))
        peak_f  = freqs[np.argmax(mag)]
        assert abs(peak_f - freq) / freq < 0.05   # within 5%

    def test_t08_square_duty_cycle(self):
        """T08: Square wave duty cycle is respected (50% duty, 100 kHz)."""
        # 100 kHz: 2000 samples/period at 200 MSps → 20000 samples = 10 periods
        wfm  = _gen_square(freq=100e3, amp=10000, offset=32768, duty=0.5)
        mid  = 32768.0
        high = (wfm > mid).mean()
        assert abs(high - 0.5) < 0.02   # within 2%

    def test_t09_ramp_monotone(self):
        """T09: Ramp generator produces a monotonically increasing sequence."""
        wfm = _gen_ramp(n_samples=200)
        assert len(wfm) == 200
        assert float(wfm[0]) < float(wfm[-1])
        assert bool(np.all(np.diff(wfm) >= 0))

    def test_t09b_const_value(self):
        """T09b: Const generator fills array with the requested value."""
        wfm = _gen_const(value=40000.0, n_samples=64)
        assert len(wfm) == 64
        assert bool(np.all(wfm == 40000.0))


# ===========================================================================
# T10–T12  CSV file import
# ===========================================================================

class TestCsvImport:

    def test_t10_csv_single_column(self):
        """T10: CSV with one column is loaded correctly."""
        data = '\n'.join(str(i * 100) for i in range(50))
        with tempfile.NamedTemporaryFile(mode='w', suffix='.csv',
                                        delete=False) as f:
            f.write(data)
            fname = f.name
        try:
            wfm = _load_csv(fname)
            assert len(wfm) == 50
            assert float(wfm[0]) == 0.0
            assert float(wfm[10]) == 1000.0
        finally:
            os.unlink(fname)

    def test_t11_csv_clamps_out_of_range(self):
        """T11: Out-of-range values are clamped to [0, 65535]."""
        data = '-1000\n70000\n32768\n'
        with tempfile.NamedTemporaryFile(mode='w', suffix='.csv',
                                        delete=False) as f:
            f.write(data)
            fname = f.name
        try:
            wfm = _load_csv(fname)
            assert float(wfm[0]) == 0.0
            assert float(wfm[1]) == 65535.0
            assert float(wfm[2]) == 32768.0
        finally:
            os.unlink(fname)

    def test_t12_csv_missing_file_raises(self):
        """T12: Missing CSV file raises FileNotFoundError."""
        with pytest.raises(FileNotFoundError):
            _load_csv('/nonexistent/path/to/waveform.csv')


# ===========================================================================
# T13–T17  AWGClient command encoding
# ===========================================================================

class TestCommandEncoding:

    def test_t13_upload_payload_starts_with_ch_mask(self):
        """T13: UPLOAD payload first byte is the channel bitmask."""
        status_resp = _make_status_response()
        client, sock = _client_with_response(status_resp)

        # Patch _compile to return a trivial binary
        client._compile = lambda wfm, ch, err: (b'\x00' * 8, MagicMock(
            segments=1, compression_ratio=1.0, max_error_lsb=0.0))
        client.upload(np.zeros(8), channels=[0, 1])

        # Bytes after the 4-byte header
        payload = bytes(sock.sent[4:])
        # ch_mask for channels [0,1] = 0x03
        assert payload[0] == 0x03

    def test_t14_set_gain_payload_format(self):
        """T14: SET_GAIN payload is ch(1)+gain(4LE)+offset(4LE) = 9 bytes."""
        status_resp = _make_status_response()
        client, sock = _client_with_response(status_resp)
        client.set_gain(channel=2, gain=0.5, offset=0)

        # Sent: 4-byte header + 9-byte payload
        assert len(sock.sent) == 13
        cmd = sock.sent[0]
        assert cmd == _CMD_SET_GAIN

        payload = bytes(sock.sent[4:])
        ch       = payload[0]
        gain_raw = struct.unpack_from('<I', payload, 1)[0]
        assert ch       == 2
        assert gain_raw == int(0.5 * _GAIN_SCALE)

    def test_t15_set_trigger_payload_length(self):
        """T15: SET_TRIGGER payload is config(4)+4×delay(4) = 20 bytes."""
        status_resp = _make_status_response()
        client, sock = _client_with_response(status_resp)
        client.set_trigger(config=0x01, delays=(100, 200, 300, 400))

        assert len(sock.sent) == 24  # 4 hdr + 20 payload
        cmd = sock.sent[0]
        assert cmd == _CMD_SET_TRIGGER
        config = struct.unpack_from('<I', sock.sent, 4)[0]
        assert config == 0x01

    def test_t16_delta_update_payload_format(self):
        """T16: DELTA_UPDATE payload is ch(1)+idx(2LE)+data."""
        status_resp = _make_status_response()
        client, sock = _client_with_response(status_resp)
        patch_data = b'\xDE\xAD\xBE\xEF\xCA\xFE\xBA\xBE'
        client.delta_update(channel=0, idx=7, data=patch_data)

        payload = bytes(sock.sent[4:])
        ch  = payload[0]
        idx = struct.unpack_from('<H', payload, 1)[0]
        assert ch  == 0
        assert idx == 7
        assert payload[3:] == patch_data

    def test_t17_preload_payload_format(self):
        """T17: PRELOAD payload encodes name_len(2LE)+filename+slot_id."""
        status_resp = _make_status_response()
        client, sock = _client_with_response(status_resp)
        client.preload('test_wave.bin', slot_id=3)

        payload    = bytes(sock.sent[4:])
        name_len   = struct.unpack_from('<H', payload, 0)[0]
        filename   = payload[2:2 + name_len].decode()
        slot_id    = payload[2 + name_len]
        assert name_len == len('test_wave.bin')
        assert filename == 'test_wave.bin'
        assert slot_id  == 3


# ===========================================================================
# T18–T21  LZ4 Enhancement I
# ===========================================================================

class TestLZ4Enhancement:

    def test_t18_lz4_auto_compresses_large_payload(self):
        """T18: Auto mode sends UPLOAD_LZ4 when payload > 1 KB."""
        try:
            import lz4.frame  # noqa: F401
        except ImportError:
            pytest.skip("lz4 not installed")

        # Build enough binary to exceed 1 KB
        big_binary = bytes(range(256)) * 8  # 2048 bytes

        # Two responses: one for UPLOAD_LZ4
        status_resp = _make_status_response()
        client, sock = _client_with_response(status_resp)
        client._compile = lambda wfm, ch, err: (big_binary, MagicMock(
            segments=10, compression_ratio=5.0, max_error_lsb=0.1))

        stats = client.upload_compressed(
            np.zeros(100), channels=[0], compress='auto')

        cmd_sent = sock.sent[0]
        assert cmd_sent == _CMD_UPLOAD_LZ4
        assert hasattr(stats, 'lz4_ratio')

    def test_t19_lz4_never_sends_plain_upload(self):
        """T19: compress='never' always uses CMD_UPLOAD (0x10)."""
        status_resp = _make_status_response()
        client, sock = _client_with_response(status_resp)
        binary = b'\x00' * 2048
        client._compile = lambda wfm, ch, err: (binary, MagicMock(
            segments=1, compression_ratio=1.0, max_error_lsb=0.0))

        client.upload_compressed(np.zeros(100), compress='never')
        assert sock.sent[0] == _CMD_UPLOAD

    def test_t20_lz4_always_with_small_payload(self):
        """T20: compress='always' uses LZ4 even for payloads < 1 KB."""
        try:
            import lz4.frame  # noqa: F401
        except ImportError:
            pytest.skip("lz4 not installed")

        status_resp = _make_status_response()
        client, sock = _client_with_response(status_resp)
        small_binary = b'\x00' * 64
        client._compile = lambda wfm, ch, err: (small_binary, MagicMock(
            segments=1, compression_ratio=1.0, max_error_lsb=0.0))

        client.upload_compressed(np.zeros(16), compress='always')
        assert sock.sent[0] == _CMD_UPLOAD_LZ4

    def test_t21_lz4_fallback_when_not_installed(self):
        """T21: compress='always' emits RuntimeWarning when lz4 unavailable."""
        status_resp = _make_status_response()
        client, sock = _client_with_response(status_resp)
        binary = b'\x00' * 64
        client._compile = lambda wfm, ch, err: (binary, MagicMock(
            segments=1, compression_ratio=1.0, max_error_lsb=0.0))

        import ufisna_awg.client as _mod
        orig = _mod._HAVE_LZ4
        try:
            _mod._HAVE_LZ4 = False
            with warnings.catch_warnings(record=True) as w:
                warnings.simplefilter('always')
                client.upload_compressed(np.zeros(16), compress='always')
            has_warning = any(issubclass(x.category, RuntimeWarning)
                              for x in w)
            assert has_warning
            assert sock.sent[0] == _CMD_UPLOAD   # fell back to plain upload
        finally:
            _mod._HAVE_LZ4 = orig


# ===========================================================================
# T22–T25  CLI argument parsing
# ===========================================================================

class TestCLIParsing:

    def _parse(self, argv_str: str) -> object:
        return _build_parser().parse_args(argv_str.split())

    def test_t22_parse_upload_sine(self):
        """T22: CLI parses 'upload sine --freq 1e6 --ch 0,1' correctly."""
        args = self._parse('upload sine --freq 1e6 --amp 20000 --ch 0,1')
        assert args.command  == 'upload'
        assert args.type     == 'sine'
        assert args.freq     == 1e6
        assert args.amp      == 20000.0
        assert args.ch       == '0,1'

    def test_t23_parse_gain(self):
        """T23: CLI parses 'gain --ch 2 --gain 0.75' correctly."""
        args = self._parse('gain --ch 2 --gain 0.75 --offset 100')
        assert args.command == 'gain'
        assert args.ch      == 2
        assert abs(args.gain - 0.75) < 1e-9
        assert args.offset  == 100

    def test_t24_parse_trigger_hex_config(self):
        """T24: CLI trigger --config accepts hex literals (0x prefix)."""
        args = self._parse('trigger --config 0x81 --delays 100,200,300,400')
        assert args.command == 'trigger'
        assert args.config  == 0x81
        assert args.delays  == '100,200,300,400'

    def test_t25_parse_sequence(self):
        """T25: CLI parses 'sequence --slots 0,1,2' correctly."""
        args = self._parse('sequence --slots 0,1,2')
        assert args.command == 'sequence'
        assert args.slots   == '0,1,2'


# ===========================================================================
# T26–T30  Live board tests (require --live-host option)
# ===========================================================================

def pytest_addoption(parser):
    """Add --live-host option to pytest."""
    try:
        parser.addoption('--live-host', default='192.168.2.50',
                         help='AWG board IP for live tests')
    except ValueError:
        pass   # option already registered in a conftest


def pytest_configure(config):
    config.addinivalue_line('markers',
                            'live: tests requiring live AWG board')


@pytest.fixture(scope='session')
def live_host(request):
    return request.config.getoption('--live-host', default='192.168.2.50')


@pytest.fixture(scope='session')
def live_client(live_host):
    """Shared AWGClient for live tests."""
    client = AWGClient(host=live_host, port=33285, timeout=10.0)
    client.connect()
    yield client
    client.disconnect()


@pytest.mark.live
class TestLiveBoard:

    def test_t26_status_magic(self, live_client):
        """T26 [LIVE]: GET_STATUS returns PL_MAGIC = 0xDEA7FACE."""
        st = live_client.get_status()
        assert st['pl_magic'] == 0xDEA7FACE, \
            f"PL magic mismatch: 0x{st['pl_magic']:08X}"

    def test_t27_upload_and_start_stop(self, live_client):
        """T27 [LIVE]: Compile + upload a 200-sample sine, then start/stop."""
        wfm   = _gen_sine(freq=1e6, amp=20000, offset=32768, n_periods=5)
        stats = live_client.upload(wfm, channels=[0])
        assert stats.segments > 0
        assert stats.max_error_lsb < 1.0

        st = live_client.start()
        assert st['running'] is True

        st = live_client.stop()
        assert st['running'] is False

    def test_t28_set_gain_round_trip(self, live_client):
        """T28 [LIVE]: SET_GAIN succeeds for all four channels."""
        for ch in range(4):
            st = live_client.set_gain(ch, gain=1.0, offset=0)
            assert isinstance(st, dict)
            assert 'upload_count' in st

    def test_t29_lz4_upload(self, live_client):
        """T29 [LIVE]: LZ4 compressed upload succeeds (or skips if unavailable)."""
        try:
            import lz4.frame  # noqa: F401
        except ImportError:
            pytest.skip("lz4 not installed")

        wfm   = _gen_sine(freq=500e3, amp=25000, offset=32768, n_periods=10)
        stats = live_client.upload_compressed(wfm, channels=[0],
                                              compress='auto')
        assert stats.segments > 0

    def test_t30_delete_slot_idempotent(self, live_client):
        """T30 [LIVE]: DELETE_SLOT on an empty slot returns STATUS (idempotent)."""
        st = live_client.delete_slot(0)
        assert isinstance(st, dict)
        assert 'upload_count' in st
