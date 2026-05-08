from __future__ import annotations

import csv
from pathlib import Path
from typing import Tuple

import numpy as np

from .constants import (
    CHANNELS,
    DAC_MAX,
    DAC_MIN,
    DEFAULT_SAMPLES,
    OUTPUT_MAX_V,
    OUTPUT_MIN_V,
    SAMPLE_RATE_HZ,
)
from .model import WaveformData, clamp


def _is_float(value: str) -> bool:
    try:
        float(value)
        return True
    except ValueError:
        return False


def _tile_channels(data: np.ndarray, channels: int = CHANNELS) -> np.ndarray:
    if data.ndim == 1:
        data = data[np.newaxis, :]
    if data.shape[0] == channels:
        return data
    if data.shape[0] > channels:
        return data[:channels]
    repeats = channels // data.shape[0] + (1 if channels % data.shape[0] else 0)
    tiled = np.tile(data, (repeats, 1))
    return tiled[:channels]


def load_csv(path: Path | str) -> WaveformData:
    path = Path(path)
    meta = {}
    raw_rows: list[list[float]] = []

    with path.open("r", newline="") as fh:
        reader = csv.reader(fh)
        for row in reader:
            if not row:
                continue
            first = row[0].strip()
            if first.endswith(":") and len(row) >= 2 and _is_float(row[1]):
                meta[first[:-1]] = float(row[1])
                continue
            numeric_row = []
            convertible = True
            for cell in row:
                cell = cell.strip()
                if not cell:
                    continue
                if not _is_float(cell):
                    convertible = False
                    break
                numeric_row.append(float(cell))
            if convertible and numeric_row:
                raw_rows.append(numeric_row)

    if not raw_rows:
        data = np.zeros((CHANNELS, DEFAULT_SAMPLES), dtype=float)
    else:
        arr = np.array(raw_rows, dtype=float).T  # channels x samples
        data = _tile_channels(arr, CHANNELS)

    waveform = WaveformData(
        name=path.stem,
        samples=clamp(data),
        sample_rate=SAMPLE_RATE_HZ,
        source=str(path),
    )
    return waveform


def voltage_to_code(values: np.ndarray) -> np.ndarray:
    normalized = (values - OUTPUT_MIN_V) / (OUTPUT_MAX_V - OUTPUT_MIN_V)
    codes = np.round(normalized * (DAC_MAX - DAC_MIN) + DAC_MIN)
    return np.clip(codes, DAC_MIN, DAC_MAX).astype(int)


def code_to_voltage(codes: np.ndarray) -> np.ndarray:
    codes = np.clip(codes, DAC_MIN, DAC_MAX)
    normalized = (codes - DAC_MIN) / (DAC_MAX - DAC_MIN)
    voltages = OUTPUT_MIN_V + normalized * (OUTPUT_MAX_V - OUTPUT_MIN_V)
    return voltages.astype(float)


def save_csv(path: Path | str, waveform: WaveformData, *, as_dac_codes: bool = True):
    path = Path(path)
    with path.open("w", newline="") as fh:
        writer = csv.writer(fh)
        writer.writerow(["Start:", 0])
        writer.writerow(["Length:", waveform.num_samples])
        writer.writerow(["Sample Rate:", SAMPLE_RATE_HZ])
        writer.writerow(["Channels:", waveform.samples.shape[0]])
        writer.writerow([])
        headers = [f"CH{idx}" for idx in range(waveform.samples.shape[0])]
        writer.writerow(headers)

        data = waveform.samples
        if as_dac_codes:
            data = voltage_to_code(data)
        for sample_idx in range(waveform.num_samples):
            writer.writerow([str(data[ch, sample_idx]) for ch in range(data.shape[0])])


def read_csv_with_codes(path: Path | str) -> Tuple[WaveformData, bool]:
    waveform = load_csv(path)
    max_abs = np.max(np.abs(waveform.samples))
    interpreted_as_voltage = max_abs <= OUTPUT_MAX_V + 0.5
    return waveform, interpreted_as_voltage


