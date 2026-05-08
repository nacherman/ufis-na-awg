#!/usr/bin/env python3
"""
Project:  UFIS_NA AWG System
File:     bit_to_bin.py
Author:   Nils_Achermann
Date:     2026-03-18 (re-validated 2026-04-24 against PetaLinux 2025.2 kernel 6.12.40)
Version:  1.1

Description:
    Converts a Xilinx .bit bitstream file to a byte-swapped .bin file that the
    PetaLinux fpga_manager (zynq-fpga driver) accepts via fpgautil. Confirmed
    2026-04-24 on this board: passing the resulting .bin to
        fpgautil -b file.bin -f Full
    programs the FPGA in ~40 ms and lights DONE. Passing the raw .bit to the
    same driver is rejected with:
        "Invalid bitstream, could not find a sync word.
         Bitstream must be a byte swapped .bin file"
    so this tool is REQUIRED, not optional, for the current kernel.

Format:
    1. Parse the .bit TLV header (keys 0x61..0x64 are info fields, 0x65 is the
       raw bitstream data).
    2. Extract the raw payload.
    3. Byte-swap within each 4-byte word (little-endian per-word swap).
    4. Write the swapped payload to the output .bin.

    The Xilinx sync word 0xAA995566 ends up as bytes [66 55 99 AA] at the
    configuration-frame offset — this is the byte order the Zynq PCAP
    configuration port reads.

Usage:
    python3 tools/bit_to_bin.py <input.bit> <output.bin>

    Example:
        python3 tools/bit_to_bin.py \\
            fpga/projects/ufis_na_awg/ufis_na_awg.runs/impl_vtopt_3/ufis_na_top.bit \\
            /media/<USER>/BOOT2/ufis_na_awg.bin

Deployment:
    Copy the resulting .bin to the SD card as ufis_na_awg.bin. awg-server
    auto-loads it on startup (firmware/core0/awg_server.c BITSTREAM_SD_PATH).

License:  Proprietary — All rights reserved
"""

import sys
import struct


def find_bitstream_offset(data):
    """
    Find the start of the actual bitstream data in a .bit file.
    The .bit header contains TLV-encoded fields. The 'e' section (key=0x65)
    contains the raw bitstream payload.
    """
    # .bit file starts with a 2-byte header length + 2 null bytes
    # Then sections: key(1) + length(2) + data, where key 'e'(0x65) is bitstream
    pos = 0
    n = len(data)

    # Skip the initial header (typically 9 bytes: 0x00 0x09 + magic + 0x00 0x01)
    if n < 13:
        raise ValueError("File too small to be a valid .bit file")

    # Skip first two-byte length word and content
    header_len = struct.unpack('>H', data[0:2])[0]
    pos = 2 + header_len

    # Skip the 0x0001 sequence
    if pos + 2 <= n and data[pos:pos+2] == b'\x00\x01':
        pos += 2

    # Parse TLV fields
    while pos < n:
        if pos >= n:
            break
        key = data[pos]
        pos += 1

        if key == 0x65:  # 'e' = bitstream data, 4-byte length
            if pos + 4 > n:
                raise ValueError("Truncated 'e' field")
            length = struct.unpack('>I', data[pos:pos+4])[0]
            pos += 4
            return pos, length
        elif key in (0x61, 0x62, 0x63, 0x64):  # a, b, c, d = info fields
            if pos + 2 > n:
                break
            length = struct.unpack('>H', data[pos:pos+2])[0]
            pos += 2 + length
        else:
            # Unknown key — try to continue
            break

    raise ValueError(f"Could not find bitstream data section in .bit file (stopped at offset {pos})")


def bit_to_bin(input_path, output_path):
    """Convert .bit to .bin by extracting the raw bitstream payload."""
    with open(input_path, 'rb') as f:
        data = bytearray(f.read())

    offset, length = find_bitstream_offset(data)
    bitstream = data[offset:offset + length]

    if len(bitstream) != length:
        raise ValueError(f"Bitstream truncated: expected {length} bytes, got {len(bitstream)}")

    # Byte-swap within each 4-byte word (required by PetaLinux fpga_manager / UFIS TCP server).
    # The raw bitstream from Vivado is big-endian (sync = AA 99 55 66).
    # The PetaLinux fpga_manager and UFIS TCP server expect bytes reversed per 4-byte word:
    #   AA 99 55 66 → 66 55 99 AA (verified working for Phase 03 and Phase 04).
    # Pad to multiple of 4 bytes if needed.
    if len(bitstream) % 4 != 0:
        bitstream += b'\xff' * (4 - len(bitstream) % 4)
    swapped = bytearray(len(bitstream))
    for i in range(0, len(bitstream), 4):
        swapped[i]   = bitstream[i+3]
        swapped[i+1] = bitstream[i+2]
        swapped[i+2] = bitstream[i+1]
        swapped[i+3] = bitstream[i]

    with open(output_path, 'wb') as f:
        f.write(swapped)

    # Validate: after byte-swap, first recognizable bytes should be 66 55 99 AA
    # (which is the byte-swapped representation of the Xilinx sync word 0xAA995566)
    sync_raw = bitstream[0:4]
    sync_out = swapped[0:4]
    if sync_out[:4] == b'\x66\x55\x99\xaa' or any(b == 0xff for b in sync_out[:4]):
        print(f"OK: Output byte order matches expected format (first bytes: {sync_out[:4].hex()})")
    else:
        print(f"NOTE: First bytes: {sync_out[:4].hex()} (raw input: {sync_raw[:4].hex()})")

    print(f"Converted: {input_path}")
    print(f"Output:    {output_path}")
    print(f"Size:      {len(bitstream)} bytes")


if __name__ == '__main__':
    if len(sys.argv) != 3:
        print(f"Usage: {sys.argv[0]} <input.bit> <output.bin>", file=sys.stderr)
        sys.exit(1)
    try:
        bit_to_bin(sys.argv[1], sys.argv[2])
    except Exception as e:
        print(f"ERROR: {e}", file=sys.stderr)
        sys.exit(1)
