#!/bin/bash
# board_ssh.sh — Run a command on the UFIS-NA board over SSH.
# Usage: ./tools/board_ssh.sh <command>
# Used by the AI agent to verify hardware state without user intervention.
#
# Key auth is tried first (id_ed25519 / ufis_na_debug).
# Falls back to sshpass with default password if key is not yet installed
# (e.g. first boot before postinst runs).
#
# Author: Nils_Achermann
# Phase:  22

BOARD_IP=192.168.2.50
BOARD_USER=petalinux
BOARD_PASS=petalinux
SSH_KEY=~/.ssh/id_ed25519

if [ $# -eq 0 ]; then
    echo "Usage: $0 <remote-command>"
    exit 1
fi

CMD="$*"

# Try key-based auth first (quiet, no password prompt)
if ssh -i "$SSH_KEY" \
       -o StrictHostKeyChecking=no \
       -o BatchMode=yes \
       -o ConnectTimeout=5 \
       "${BOARD_USER}@${BOARD_IP}" "$CMD" 2>/dev/null; then
    exit 0
fi

# Fall back to password auth via sshpass
exec sshpass -p "$BOARD_PASS" \
    ssh -i "$SSH_KEY" \
        -o StrictHostKeyChecking=no \
        -o ConnectTimeout=5 \
        "${BOARD_USER}@${BOARD_IP}" "$CMD"
