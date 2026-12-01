#!/usr/bin/env bash
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "Run as root: sudo bash vm-linux/uninstall.sh" >&2
  exit 1
fi

PURGE_GOST=false
if [ "${1:-}" = "--purge-gost" ]; then
  PURGE_GOST=true
fi

systemctl stop relay-agent.service relay-heartbeat.timer relay-heartbeat.service relay-reconnect.timer relay-reconnect.service 2>/dev/null || true
systemctl disable relay-agent.service relay-heartbeat.timer relay-reconnect.timer 2>/dev/null || true

rm -f /etc/systemd/system/relay-agent.service
rm -f /etc/systemd/system/relay-heartbeat.service
rm -f /etc/systemd/system/relay-heartbeat.timer
rm -f /etc/systemd/system/relay-reconnect.service
rm -f /etc/systemd/system/relay-reconnect.timer
rm -rf /etc/relay-agent

systemctl daemon-reload

if [ "$PURGE_GOST" = true ]; then
  rm -f /usr/local/bin/gost
  echo "Removed /usr/local/bin/gost."
fi

echo "Removed relay-agent units and configuration."
