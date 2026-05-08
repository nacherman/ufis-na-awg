#!/usr/bin/env python3
"""
==========================================================================
Project:  UFIS_NA AWG System
File:     ufisna_awg/compiler.py
Author:   Nils_Achermann
Date:     2026-04-20
Version:  1.0

Description:
    Re-exports AWGCompiler and CompilerStats from the awg_compiler package
    so that ufisna_awg consumers can import them from one location.

License:  Proprietary — All rights reserved
==========================================================================
"""

import sys
import os

# Ensure the sibling awg_compiler package is importable regardless of how
# the user has configured their PYTHONPATH.
_PARENT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..')
if _PARENT not in sys.path:
    sys.path.insert(0, _PARENT)

from awg_compiler import AWGCompiler, CompilerStats, PRIMITIVE_TEMPLATES  # noqa: F401

__all__ = ['AWGCompiler', 'CompilerStats', 'PRIMITIVE_TEMPLATES']
