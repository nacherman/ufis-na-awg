from __future__ import annotations

from dataclasses import dataclass
from typing import Optional

import numpy as np
from PySide6 import QtCore

from .constants import (
    CHANNELS,
    DEFAULT_SAMPLES,
    MAX_SAMPLES,
    MIN_SAMPLES,
    OUTPUT_MAX_V,
    OUTPUT_MIN_V,
    SAMPLE_RATE_HZ,
    VOLTAGE_RANGE,
)


def clamp(values: np.ndarray | float, vmin: float = OUTPUT_MIN_V, vmax: float = OUTPUT_MAX_V):
    return np.clip(values, vmin, vmax)


def resample_channel(samples: np.ndarray, target_len: int) -> np.ndarray:
    if samples.size == 0:
        return np.zeros(target_len, dtype=float)
    if samples.size == target_len:
        return samples.astype(float, copy=True)
    source = np.linspace(0.0, 1.0, samples.size)
    target = np.linspace(0.0, 1.0, target_len)
    return np.interp(target, source, samples)


@dataclass
class WaveformData:
    name: str
    samples: np.ndarray  # shape: (channels, N)
    sample_rate: float = SAMPLE_RATE_HZ
    source: Optional[str] = None

    @property
    def num_samples(self) -> int:
        return self.samples.shape[-1]


class WaveformModel(QtCore.QObject):
    """Editable waveform state with undo-friendly mutation helpers."""

    changed = QtCore.Signal()
    metadata_changed = QtCore.Signal()

    def __init__(self, channels: int = CHANNELS, samples: int = DEFAULT_SAMPLES):
        super().__init__()
        self._channels = channels
        self._data = np.zeros((channels, samples), dtype=float)
        self._sample_rate = SAMPLE_RATE_HZ
        self._name = "untitled_waveform"

    # ------------------------------------------------------------------
    # Properties
    # ------------------------------------------------------------------
    @property
    def name(self) -> str:
        return self._name

    @name.setter
    def name(self, value: str):
        if value and value != self._name:
            self._name = value
            self.metadata_changed.emit()

    @property
    def channels(self) -> int:
        return self._channels

    @property
    def sample_rate(self) -> float:
        return self._sample_rate

    @property
    def num_samples(self) -> int:
        return self._data.shape[-1]

    @property
    def samples(self) -> np.ndarray:
        return self._data

    # ------------------------------------------------------------------
    def set_sample_count(self, count: int):
        count = int(np.clip(count, MIN_SAMPLES, MAX_SAMPLES))
        if count == self.num_samples:
            return
        resized = np.zeros((self.channels, count), dtype=float)
        for ch in range(self.channels):
            resized[ch] = resample_channel(self._data[ch], count)
        self._data = resized
        self.changed.emit()

    def set_all_samples(self, samples: np.ndarray):
        if samples.ndim == 1:
            samples = np.tile(samples, (self.channels, 1))
        if samples.shape[0] != self.channels:
            raise ValueError("Channel count mismatch")
        self._data = clamp(samples.astype(float))
        self.changed.emit()

    def clear(self, value: float = 0.0):
        self._data.fill(float(np.clip(value, OUTPUT_MIN_V, OUTPUT_MAX_V)))
        self.changed.emit()

    def clear_channel(self, channel: int, value: float = 0.0):
        if not (0 <= channel < self.channels):
            return
        self._data[channel].fill(float(np.clip(value, OUTPUT_MIN_V, OUTPUT_MAX_V)))
        self.changed.emit()

    def set_point(self, channel: int, index: int, value: float):
        if not (0 <= channel < self.channels):
            return
        index = int(np.clip(index, 0, self.num_samples - 1))
        self._data[channel, index] = float(np.clip(value, OUTPUT_MIN_V, OUTPUT_MAX_V))
        self.changed.emit()

    def draw_line(self, channel: int, start_index: int, end_index: int, start_value: float, end_value: float):
        if not (0 <= channel < self.channels):
            return
        start = int(np.clip(start_index, 0, self.num_samples - 1))
        end = int(np.clip(end_index, 0, self.num_samples - 1))
        if start == end:
            self.set_point(channel, start, end_value)
            return
        if start > end:
            start, end = end, start
            start_value, end_value = end_value, start_value
        span = end - start + 1
        line = np.linspace(start_value, end_value, span)
        self._data[channel, start : end + 1] = clamp(line)
        self.changed.emit()

    def to_waveform(self) -> WaveformData:
        return WaveformData(name=self._name, samples=self._data.copy(), sample_rate=self._sample_rate)

    def load_waveform(self, waveform: WaveformData):
        data = waveform.samples
        if data.shape[0] != self.channels:
            if data.ndim == 1:
                data = np.tile(data, (self.channels, 1))
            else:
                tiled = np.zeros((self.channels, data.shape[-1]), dtype=float)
                for ch in range(self.channels):
                    tiled[ch] = data[ch % data.shape[0]]
                data = tiled
        self._data = clamp(data.astype(float))
        self._name = waveform.name
        self._sample_rate = SAMPLE_RATE_HZ  # enforce fixed sample rate
        self.changed.emit()
        self.metadata_changed.emit()

    def estimate_memory_kb(self) -> float:
        return self.channels * self.num_samples * 2 / 1024  # 16-bit × samples


