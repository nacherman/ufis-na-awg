#!/usr/bin/env python3
"""
Project:  UFIS_NA AWG System
File:     __init__.py
Author:   Nils_Achermann
Date:     2026-04-20
Version:  1.0

Description:
    Package init for the UFIS_NA AWG spline fitting compiler.

License:  Proprietary — All rights reserved
"""

from .awg_compiler import (
    AWGCompiler, CompilerStats, CompilerError, PRIMITIVE_TEMPLATES,
    OP_HOLD, OP_RAMP, OP_SPLINE, OP_QUINTIC, OP_SINE, OP_CHIRP,
    OP_LOOP, OP_END,
    DAC_MIN, DAC_MAX,
    SCALE_CUBIC, SCALE_QUINTIC,
    FRAC_CUBIC, FRAC_QUINTIC,
    MAX_SEGMENT_LENGTH,
)

__all__ = [
    'AWGCompiler', 'CompilerStats', 'CompilerError', 'PRIMITIVE_TEMPLATES',
    'OP_HOLD', 'OP_RAMP', 'OP_SPLINE', 'OP_QUINTIC', 'OP_SINE', 'OP_CHIRP',
    'OP_LOOP', 'OP_END',
    'DAC_MIN', 'DAC_MAX',
    'SCALE_CUBIC', 'SCALE_QUINTIC',
    'FRAC_CUBIC', 'FRAC_QUINTIC',
    'MAX_SEGMENT_LENGTH',
]
__version__ = '1.0.0'
