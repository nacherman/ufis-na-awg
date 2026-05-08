#!/bin/sh
# build_on_board.sh — build awg-server with LZ4 directly on the MicroZed.
#
# The PetaLinux image ships gcc + liblz4 + lz4frame.h, so we can avoid setting
# up a host cross-toolchain. Copy this directory to /tmp/firmware-core0/ on the
# board and run:
#
#   ssh petalinux@192.168.2.50
#   cd /tmp/firmware-core0
#   sh build_on_board.sh
#
# Output: ./awg-server  (with HAVE_LZ4=1)
# Then deploy with:
#   scp awg-server petalinux@192.168.2.50:/tmp/awg-server.lz4
#   ssh root@192.168.2.50 'systemctl stop awg-server; cp /tmp/awg-server.lz4 /usr/bin/awg-server; systemctl start awg-server; journalctl -u awg-server -n 5 -f'
#
# Confirm log shows: "LZ4 compression: ENABLED"
set -eu

CC=${CC:-gcc}
CFLAGS=${CFLAGS:--Wall -Wextra -O2 -std=c99 -g -DHAVE_LZ4}
LDFLAGS=${LDFLAGS:--llz4}

# Sanity: lz4 headers + lib must be present
if ! echo '#include <lz4frame.h>' | "$CC" -E -x c - >/dev/null 2>&1; then
    echo "ERROR: lz4frame.h missing — install liblz4-dev or rebuild PetaLinux with lz4."
    exit 1
fi

echo "Compiling awg-server with HAVE_LZ4..."
"$CC" $CFLAGS -o awg-server awg_server.c $LDFLAGS
echo "Built: $(file awg-server | head -1)"
echo "Linked libs:"
ldd awg-server 2>/dev/null | grep -E 'lz4|libc' || true
