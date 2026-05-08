#!/bin/bash
# Host-side cross-build for awg-server with optional LZ4.
#
# Prerequisite (one-time, on the host):
#   sudo dpkg --add-architecture armhf
#   sudo apt update
#   sudo apt install gcc-arm-linux-gnueabihf liblz4-dev:armhf
#
# Usage (from the project root):
#   tools/cross_build_awg_server.sh                # builds with LZ4 enabled
#   tools/cross_build_awg_server.sh --no-lz4       # plain build, no LZ4
#
# Outputs:
#   firmware/core0/awg-server.armhf                # newly built ARM ELF
#   firmware/core0/awg-server.armhf.md5            # checksum
#
# Then deploy to the board (separately):
#   scp firmware/core0/awg-server.armhf petalinux@192.168.2.50:/tmp/awg-server.new
#   ssh root@192.168.2.50 'systemctl stop awg-server && \
#                          install -m 755 /tmp/awg-server.new /usr/bin/awg-server && \
#                          systemctl start awg-server && \
#                          journalctl -u awg-server -n 5'

set -euo pipefail

# Resolve project root from script location
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJ_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

CC=arm-linux-gnueabihf-gcc
SRC="$PROJ_ROOT/firmware/core0/awg_server.c"
OUT="$PROJ_ROOT/firmware/core0/awg-server.armhf"

CFLAGS=(-Wall -Wextra -O2 -std=c99 -g
        -mcpu=cortex-a9 -mfpu=neon -mfloat-abi=hard -mthumb)
LDFLAGS=()

WITH_LZ4=1
for arg in "$@"; do
    case "$arg" in
        --no-lz4) WITH_LZ4=0 ;;
        *) echo "unknown arg: $arg"; exit 2 ;;
    esac
done

if ! command -v "$CC" >/dev/null 2>&1; then
    echo "ERROR: $CC not in PATH."
    echo "Install with: sudo apt install gcc-arm-linux-gnueabihf"
    exit 1
fi

if [[ "$WITH_LZ4" == "1" ]]; then
    if ! dpkg-query -W -f='${Status}' liblz4-dev:armhf 2>/dev/null \
         | grep -q 'install ok installed'; then
        echo "ERROR: liblz4-dev:armhf not installed."
        echo "Install with: sudo dpkg --add-architecture armhf && sudo apt update && sudo apt install liblz4-dev:armhf"
        exit 1
    fi
    CFLAGS+=(-DHAVE_LZ4)
    LDFLAGS+=(-llz4)
fi

[[ -f "$SRC" ]] || { echo "ERROR: missing $SRC"; exit 1; }

echo "Compiling $SRC → $OUT (LZ4=$WITH_LZ4)"
"$CC" "${CFLAGS[@]}" -o "$OUT" "$SRC" "${LDFLAGS[@]}"
md5sum "$OUT" | tee "$OUT.md5"
file "$OUT"
echo
echo "Sanity-check linked libs:"
arm-linux-gnueabihf-readelf -d "$OUT" | grep -E 'NEEDED|RUNPATH' || true
echo
echo "OK. Deploy with:"
echo "  scp '$OUT' petalinux@192.168.2.50:/tmp/awg-server.new"
echo "  ssh root@192.168.2.50 'systemctl stop awg-server && install -m 755 /tmp/awg-server.new /usr/bin/awg-server && systemctl start awg-server && journalctl -u awg-server -n 5'"
