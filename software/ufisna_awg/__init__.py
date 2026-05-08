#!/usr/bin/env python3
"""
==========================================================================
Project:  UFIS_NA AWG System
File:     ufisna_awg/__init__.py
Author:   Nils_Achermann
Date:     2026-04-20
Version:  1.0

Description:
    Python library and CLI for the UFIS_NA AWG board.  Combines the
    AWGCompiler (Phase 25) with the binary TCP protocol (Phase 24) into
    a user-facing API and ufis-na command-line tool.

License:  Proprietary — All rights reserved
==========================================================================
"""

from .client import AWGClient, AWGError, AWGProtocolError
from .compiler import AWGCompiler, CompilerStats

__version__ = '1.0.0'
__author__  = 'Nils_Achermann'

__all__ = [
    'AWGClient',
    'AWGError',
    'AWGProtocolError',
    'AWGCompiler',
    'CompilerStats',
]
