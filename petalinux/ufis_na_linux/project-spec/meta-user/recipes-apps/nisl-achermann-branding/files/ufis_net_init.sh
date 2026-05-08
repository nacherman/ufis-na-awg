#!/bin/sh
# ufis_net_init.sh — force static lab IP on first Ethernet interface
# Lab environment: no DHCP server, always 192.168.2.50/24

STATIC_IP="192.168.2.50/24"

# Find first non-loopback Ethernet interface
NET_IF=$(ip -o link show | awk -F': ' '{print $2}' | cut -d@ -f1 \
         | grep -Ev '^(lo|sit0)$' | grep -v '^$' | head -n 1)

if [ -z "$NET_IF" ]; then
    echo "ufis_net_init: no Ethernet interface found" >&2
    exit 0
fi

ip link set "$NET_IF" up
ip addr flush dev "$NET_IF"
ip addr add "$STATIC_IP" dev "$NET_IF"
echo "ufis_net_init: $NET_IF set to $STATIC_IP"
