#!/usr/bin/env python3
# ufis_reg.py - Low-level direct register access tool for AI-agent hardware testing
# Re-execs itself under sudo if /dev/mem is not accessible (lab: NOPASSWD configured).
import sys
import os
import struct
import mmap

def _reexec_sudo():
    """Re-exec this script under sudo when /dev/mem is not accessible."""
    if os.geteuid() != 0:
        args = ["sudo", sys.executable] + sys.argv
        os.execvp("sudo", args)

def read_mem(addr):
    try:
        page_size = os.sysconf('SC_PAGESIZE')
        page_addr = addr & ~(page_size - 1)
        offset = addr - page_addr
        with open('/dev/mem', 'r+b') as f:
            mm = mmap.mmap(f.fileno(), page_size, offset=page_addr)
        val = struct.unpack('<I', mm[offset:offset+4])[0]
        mm.close()
        return val
    except PermissionError:
        _reexec_sudo()
    except Exception as e:
        print(f"Error reading address 0x{addr:08X}: {e}")
        return None

def write_mem(addr, val):
    try:
        page_size = os.sysconf('SC_PAGESIZE')
        page_addr = addr & ~(page_size - 1)
        offset = addr - page_addr
        with open('/dev/mem', 'r+b') as f:
            mm = mmap.mmap(f.fileno(), page_size, offset=page_addr)
        mm[offset:offset+4] = struct.pack('<I', val)
        mm.close()
        return True
    except PermissionError:
        _reexec_sudo()
    except Exception as e:
        print(f"Error writing to address 0x{addr:08X}: {e}")
        return False

if __name__ == "__main__":
    if len(sys.argv) < 2:
        print("Usage: ufis_reg <addr> [val]")
        print("Example: ufis_reg 0x43C00000        (read)")
        print("Example: ufis_reg 0x43C00000 0x1    (write)")
        sys.exit(1)
    try:
        addr = int(sys.argv[1], 16)
        if len(sys.argv) == 3:
            val = int(sys.argv[2], 16)
            if write_mem(addr, val):
                print(f"Wrote 0x{val:08X} to 0x{addr:08X}")
        else:
            val = read_mem(addr)
            if val is not None:
                print(f"0x{addr:08X}: 0x{val:08X}")
    except ValueError:
        print("Invalid address or value. Use hex, e.g. 0x43C00000")
        sys.exit(1)
