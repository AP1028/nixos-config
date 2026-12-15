#!/usr/bin/env bash
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  exec sudo "$0" "$@"
fi

GW="${1:-192.168.3.2}"
STATE_FILE="/tmp/route-gateway-state"

# Use default interface (the one with the current default route, or the first active one)
IFACE=$(ip route show default 2>/dev/null | awk '{print $5; exit}')
if [ -z "$IFACE" ]; then
  IFACE=$(ip -o link show up | grep -v lo | head -1 | awk -F': ' '{print $2}')
fi

if [ -z "$IFACE" ]; then
  echo "No active interface found." >&2
  exit 1
fi

# On hosts using systemd-resolved, writing /etc/resolv.conf is ineffective:
# NSS resolves through the resolved stub, which keeps its own per-link DNS.
RESOLVED=0
if command -v resolvectl >/dev/null 2>&1 && systemctl is-active --quiet systemd-resolved; then
  RESOLVED=1
fi

# Save current DNS
if [ "$RESOLVED" -eq 1 ]; then
  printf '%s\n' "$IFACE" > "$STATE_FILE.resolved"
else
  cp /etc/resolv.conf "$STATE_FILE.dns"
  rm -f "$STATE_FILE.resolved"
fi

# Save current default route
ip route show default > "$STATE_FILE.route" 2>/dev/null || true

# Apply overrides
if [ "$RESOLVED" -eq 1 ]; then
  resolvectl dns "$IFACE" "$GW"
  resolvectl flush-caches
else
  echo "nameserver $GW" > /etc/resolv.conf
fi
if ip route show default &>/dev/null; then
  ip route replace default via "$GW" dev "$IFACE"
else
  ip route add default via "$GW" dev "$IFACE"
fi

echo "Gateway → $GW (interface: $IFACE), DNS → $GW"
