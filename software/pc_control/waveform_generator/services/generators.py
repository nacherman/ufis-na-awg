from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any, Dict, List

import numpy as np


@dataclass
class GeneratorParam:
    key: str
    label: str
    default: float
    minimum: float = None
    maximum: float = None
    widget: str = "float"   # "float" | "int" | "multiline"


@dataclass
class GeneratorSpec:
    name: str
    parameters: List[GeneratorParam] = field(default_factory=list)


def _sine(params: Dict[str, Any], sample_rate: float, num_samples: int, channels: int) -> np.ndarray:
    freq = float(params.get("frequency", 1e6))
    amp  = float(params.get("amplitude", 5.0))
    phase_deg = float(params.get("phase_deg", 0.0))
    offset = float(params.get("offset", 0.0))
    t = np.arange(num_samples) / sample_rate
    wave = amp * np.sin(2 * np.pi * freq * t + np.deg2rad(phase_deg)) + offset
    return np.tile(np.clip(wave, -10.0, 10.0), (channels, 1))


def _square(params: Dict[str, Any], sample_rate: float, num_samples: int, channels: int) -> np.ndarray:
    freq = float(params.get("frequency", 1e6))
    amp  = float(params.get("amplitude", 5.0))
    duty = float(params.get("duty_cycle", 50.0)) / 100.0
    offset = float(params.get("offset", 0.0))
    t = np.arange(num_samples) / sample_rate
    phase = (freq * t) % 1.0
    wave = amp * np.where(phase < duty, 1.0, -1.0) + offset
    return np.tile(np.clip(wave, -10.0, 10.0), (channels, 1))


def _triangle(params: Dict[str, Any], sample_rate: float, num_samples: int, channels: int) -> np.ndarray:
    freq = float(params.get("frequency", 1e6))
    amp  = float(params.get("amplitude", 5.0))
    offset = float(params.get("offset", 0.0))
    t = np.arange(num_samples) / sample_rate
    phase = (freq * t) % 1.0
    wave = amp * (4 * np.abs(phase - 0.5) - 1.0) + offset
    return np.tile(np.clip(wave, -10.0, 10.0), (channels, 1))


def _ramp(params: Dict[str, Any], sample_rate: float, num_samples: int, channels: int) -> np.ndarray:
    freq = float(params.get("frequency", 1e6))
    amp  = float(params.get("amplitude", 5.0))
    offset = float(params.get("offset", 0.0))
    t = np.arange(num_samples) / sample_rate
    wave = amp * (2 * ((freq * t) % 1.0) - 1.0) + offset
    return np.tile(np.clip(wave, -10.0, 10.0), (channels, 1))


def _chirp(params: Dict[str, Any], sample_rate: float, num_samples: int, channels: int) -> np.ndarray:
    f0   = float(params.get("f_start", 1e6))
    f1   = float(params.get("f_end",  10e6))
    amp  = float(params.get("amplitude", 5.0))
    offset = float(params.get("offset", 0.0))
    t = np.arange(num_samples) / sample_rate
    duration = num_samples / sample_rate
    k = (f1 - f0) / duration
    wave = amp * np.sin(2 * np.pi * (f0 * t + 0.5 * k * t ** 2)) + offset
    return np.tile(np.clip(wave, -10.0, 10.0), (channels, 1))


def _gaussian(params: Dict[str, Any], sample_rate: float, num_samples: int, channels: int) -> np.ndarray:
    amp   = float(params.get("amplitude", 9.0))
    width = float(params.get("width_sigma", 3.0))
    offset = float(params.get("offset", 0.0))
    x = np.linspace(-width, width, num_samples)
    wave = amp * np.exp(-0.5 * x ** 2) + offset
    return np.tile(np.clip(wave, -10.0, 10.0), (channels, 1))


def _dc(params: Dict[str, Any], sample_rate: float, num_samples: int, channels: int) -> np.ndarray:
    value = float(params.get("voltage", 0.0))
    wave = np.full(num_samples, np.clip(value, -10.0, 10.0))
    return np.tile(wave, (channels, 1))


def _noise(params: Dict[str, Any], sample_rate: float, num_samples: int, channels: int) -> np.ndarray:
    amp = float(params.get("amplitude", 1.0))
    rng = np.random.default_rng()
    wave = np.clip(amp * rng.standard_normal(num_samples), -10.0, 10.0)
    return np.tile(wave, (channels, 1))


GENERATORS: Dict[str, GeneratorSpec] = {
    "Sine": GeneratorSpec("Sine", [
        GeneratorParam("frequency",  "Frequency (Hz)",  1e6,  1e3, 50e6),
        GeneratorParam("amplitude",  "Amplitude (V)",   5.0,  0.01, 10.0),
        GeneratorParam("phase_deg",  "Phase (°)",       0.0,  -360.0, 360.0),
        GeneratorParam("offset",     "DC offset (V)",   0.0,  -10.0, 10.0),
    ]),
    "Square": GeneratorSpec("Square", [
        GeneratorParam("frequency",  "Frequency (Hz)",  1e6,  1e3, 50e6),
        GeneratorParam("amplitude",  "Amplitude (V)",   5.0,  0.01, 10.0),
        GeneratorParam("duty_cycle", "Duty cycle (%)", 50.0,  1.0, 99.0),
        GeneratorParam("offset",     "DC offset (V)",   0.0, -10.0, 10.0),
    ]),
    "Triangle": GeneratorSpec("Triangle", [
        GeneratorParam("frequency",  "Frequency (Hz)",  1e6,  1e3, 50e6),
        GeneratorParam("amplitude",  "Amplitude (V)",   5.0,  0.01, 10.0),
        GeneratorParam("offset",     "DC offset (V)",   0.0, -10.0, 10.0),
    ]),
    "Ramp": GeneratorSpec("Ramp", [
        GeneratorParam("frequency",  "Frequency (Hz)",  1e6,  1e3, 50e6),
        GeneratorParam("amplitude",  "Amplitude (V)",   5.0,  0.01, 10.0),
        GeneratorParam("offset",     "DC offset (V)",   0.0, -10.0, 10.0),
    ]),
    "Chirp": GeneratorSpec("Chirp", [
        GeneratorParam("f_start",    "Start freq (Hz)",  1e6,  1e3, 50e6),
        GeneratorParam("f_end",      "End freq (Hz)",   10e6,  1e3, 50e6),
        GeneratorParam("amplitude",  "Amplitude (V)",    5.0,  0.01, 10.0),
        GeneratorParam("offset",     "DC offset (V)",    0.0, -10.0, 10.0),
    ]),
    "Gaussian Pulse": GeneratorSpec("Gaussian Pulse", [
        GeneratorParam("amplitude",    "Amplitude (V)", 9.0, 0.01, 10.0),
        GeneratorParam("width_sigma",  "Width (sigma)", 3.0, 0.5, 10.0),
        GeneratorParam("offset",       "DC offset (V)", 0.0, -10.0, 10.0),
    ]),
    "DC": GeneratorSpec("DC", [
        GeneratorParam("voltage", "Voltage (V)", 0.0, -10.0, 10.0),
    ]),
    "Noise": GeneratorSpec("Noise", [
        GeneratorParam("amplitude", "Amplitude (V)", 1.0, 0.001, 10.0),
    ]),
}

_DISPATCH = {
    "Sine":           _sine,
    "Square":         _square,
    "Triangle":       _triangle,
    "Ramp":           _ramp,
    "Chirp":          _chirp,
    "Gaussian Pulse": _gaussian,
    "DC":             _dc,
    "Noise":          _noise,
}


def generate_waveform(
    generator_key: str,
    params: Dict[str, Any],
    *,
    sample_rate: float,
    num_samples: int,
    channels: int = 1,
) -> np.ndarray:
    fn = _DISPATCH.get(generator_key)
    if fn is None:
        return np.zeros((channels, num_samples))
    return fn(params, sample_rate, num_samples, channels)
