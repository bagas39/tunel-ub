#!/usr/bin/env bash
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "Run as root: sudo bash vm-linux/setup.sh" >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${SCRIPT_DIR}/.env"

if [ ! -f "$ENV_FILE" ]; then
  echo "Missing ${ENV_FILE}. Copy ${SCRIPT_DIR}/.env.example and set RENDER_DOMAIN, RELAY_USER, and RELAY_PASS." >&2
  exit 1
fi

# Strip CRLF in case .env was edited on Windows.
set -a
# shellcheck disable=SC1090
source <(sed 's/\r$//' "$ENV_FILE")
set +a

RENDER_DOMAIN="${RENDER_DOMAIN:-}"
RELAY_USER="${RELAY_USER:-}"
RELAY_PASS="${RELAY_PASS:-}"
RELAY_PATH="${RELAY_PATH:-/sync}"
HEARTBEAT_MIN_MIN="${HEARTBEAT_MIN_MIN:-${HEARTBEAT_INTERVAL_MIN:-5}}"
HEARTBEAT_MAX_MIN="${HEARTBEAT_MAX_MIN:-${HEARTBEAT_INTERVAL_MIN:-10}}"
RECONNECT_MIN_MIN="${RECONNECT_MIN_MIN:-30}"
RECONNECT_MAX_MIN="${RECONNECT_MAX_MIN:-60}"
LOG_LEVEL="${LOG_LEVEL:-warn}"

RENDER_DOMAIN="${RENDER_DOMAIN#https://}"
RENDER_DOMAIN="${RENDER_DOMAIN#http://}"
RENDER_DOMAIN="${RENDER_DOMAIN%%/*}"

if [ -z "$RENDER_DOMAIN" ] || [ "$RENDER_DOMAIN" = "[your-domain]" ] || ! [[ "$RENDER_DOMAIN" =~ ^[a-zA-Z0-9.-]+$ ]]; then
  echo "Invalid RENDER_DOMAIN ('${RENDER_DOMAIN}'). Expected a hostname such as your-service.onrender.com" >&2
  exit 1
fi

if [ -z "$RELAY_USER" ] || [ "$RELAY_USER" = "[relay-user]" ] || ! [[ "$RELAY_USER" =~ ^[a-zA-Z0-9._-]{4,128}$ ]]; then
  echo "RELAY_USER must be 4-128 chars ([a-zA-Z0-9._-]) and not the placeholder" >&2
  exit 1
fi

if [ -z "$RELAY_PASS" ] || [ "$RELAY_PASS" = "[relay-pass]" ] || ! [[ "$RELAY_PASS" =~ ^[a-zA-Z0-9._-]{4,128}$ ]]; then
  echo "RELAY_PASS must be 4-128 chars ([a-zA-Z0-9._-]) and not the placeholder" >&2
  exit 1
fi

if ! [[ "$RELAY_PATH" =~ ^/[a-zA-Z0-9/_-]+$ ]]; then
  echo "RELAY_PATH must match ^/[a-zA-Z0-9/_-]+$" >&2
  exit 1
fi

if ! [[ "$HEARTBEAT_MIN_MIN" =~ ^[0-9]+$ ]] || ! [[ "$HEARTBEAT_MAX_MIN" =~ ^[0-9]+$ ]] \
  || [ "$HEARTBEAT_MIN_MIN" -lt 1 ] || [ "$HEARTBEAT_MAX_MIN" -gt 14 ] \
  || [ "$HEARTBEAT_MIN_MIN" -gt "$HEARTBEAT_MAX_MIN" ]; then
  echo "HEARTBEAT_MIN_MIN and HEARTBEAT_MAX_MIN must be integers 1..14 with MIN <= MAX" >&2
  exit 1
fi

if ! [[ "$RECONNECT_MIN_MIN" =~ ^[0-9]+$ ]] || ! [[ "$RECONNECT_MAX_MIN" =~ ^[0-9]+$ ]] \
  || [ "$RECONNECT_MIN_MIN" -lt 5 ] || [ "$RECONNECT_MAX_MIN" -gt 1440 ] \
  || [ "$RECONNECT_MIN_MIN" -gt "$RECONNECT_MAX_MIN" ]; then
  echo "RECONNECT_MIN_MIN and RECONNECT_MAX_MIN must be integers 5..1440 with MIN <= MAX" >&2
  exit 1
fi

HEARTBEAT_RANDOM_SPAN=$((HEARTBEAT_MAX_MIN - HEARTBEAT_MIN_MIN))
RECONNECT_RANDOM_SPAN=$((RECONNECT_MAX_MIN - RECONNECT_MIN_MIN))

case "$LOG_LEVEL" in
  trace|debug|info|warn|error|fatal) ;;
  *)
    echo "LOG_LEVEL must be one of trace|debug|info|warn|error|fatal" >&2
    exit 1
    ;;
esac

missing_pkgs=()
command -v curl >/dev/null 2>&1 || missing_pkgs+=(curl)
command -v tar >/dev/null 2>&1 || missing_pkgs+=(tar)
if [ ! -d /etc/ssl/certs ] || [ -z "$(ls -A /etc/ssl/certs 2>/dev/null || true)" ]; then
  missing_pkgs+=(ca-certificates)
fi

if [ "${#missing_pkgs[@]}" -gt 0 ]; then
  if command -v apt-get >/dev/null 2>&1; then
    echo "Installing dependencies: ${missing_pkgs[*]}"
    apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${missing_pkgs[@]}"
  else
    echo "Missing required tools and apt-get is unavailable: ${missing_pkgs[*]}" >&2
    exit 1
  fi
fi

if [ ! -x /usr/local/bin/gost ]; then
  ARCH="$(uname -m)"
  case "$ARCH" in
    x86_64|amd64)
      GOST_ARCH="linux_amd64"
      ;;
    aarch64|arm64)
      GOST_ARCH="linux_arm64"
      ;;
    *)
      echo "Unsupported CPU architecture: ${ARCH}" >&2
      exit 1
      ;;
  esac

  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "$TMP_DIR"' EXIT

  echo "Fetching latest go-gost/gost release (${GOST_ARCH})..."
  DOWNLOAD_URL="$(curl -fsSL "https://api.github.com/repos/go-gost/gost/releases/latest" \
    | grep -Eo "https://github\.com/go-gost/gost/releases/download/[^\"]+${GOST_ARCH}\.tar\.gz" \
    | head -n 1 || true)"

  if [ -z "$DOWNLOAD_URL" ]; then
    echo "Failed to resolve gost download URL for ${GOST_ARCH}" >&2
    exit 1
  fi

  echo "Downloading ${DOWNLOAD_URL}..."
  curl -fsSL "$DOWNLOAD_URL" -o "${TMP_DIR}/gost.tar.gz"
  tar -xzf "${TMP_DIR}/gost.tar.gz" -C "${TMP_DIR}"

  GOST_BIN_FOUND="$(find "${TMP_DIR}" -maxdepth 2 -type f -name gost | head -n 1 || true)"
  if [ -z "$GOST_BIN_FOUND" ]; then
    echo "gost binary not found in archive" >&2
    exit 1
  fi

  install -m 755 "$GOST_BIN_FOUND" /usr/local/bin/gost
  rm -rf "$TMP_DIR"
  trap - EXIT
  echo "Installed gost to /usr/local/bin/gost"
else
  echo "gost already installed at /usr/local/bin/gost"
fi

if ! id -u relay-agent >/dev/null 2>&1; then
  useradd --system --no-create-home --shell /usr/sbin/nologin relay-agent
  echo "Created system user 'relay-agent'"
fi

mkdir -p /etc/relay-agent
chown root:relay-agent /etc/relay-agent
chmod 750 /etc/relay-agent

cat > /etc/relay-agent/gost.yaml <<EOF
log:
  level: ${LOG_LEVEL}
  format: text
  output: stderr

resolvers:
  - name: doh-resolver
    nameservers:
      - addr: https://1.1.1.1/dns-query
        hostname: cloudflare-dns.com
        prefer: ipv4
        timeout: 3s
        ttl: 60s
      - addr: https://8.8.8.8/dns-query
        hostname: dns.google
        prefer: ipv4
        timeout: 3s
        ttl: 60s

services:
  - name: local-gateway
    addr: "127.0.0.1:1080"
    resolver: doh-resolver
    handler:
      type: socks5
    listener:
      type: tcp

  - name: reverse-link
    addr: "127.0.0.1:19080"
    handler:
      type: rtcp
    listener:
      type: rtcp
      chain: "render-relay"
    forwarder:
      nodes:
        - name: local-gateway
          addr: "127.0.0.1:1080"

chains:
  - name: "render-relay"
    hops:
      - name: "hop-0"
        resolver: doh-resolver
        nodes:
          - name: "render-node"
            addr: "${RENDER_DOMAIN}:443"
            connector:
              type: relay
              auth:
                username: "${RELAY_USER}"
                password: "${RELAY_PASS}"
            dialer:
              type: wss
              metadata:
                path: "${RELAY_PATH}"
                host: "${RENDER_DOMAIN}"
                keepalive: true
                ttl: 25s
EOF

chown relay-agent:relay-agent /etc/relay-agent/gost.yaml
chmod 600 /etc/relay-agent/gost.yaml

CURL_BIN="$(command -v curl)"
SYSTEMCTL_BIN="$(command -v systemctl)"
SLEEP_BIN="$(command -v sleep)"

cat > /etc/systemd/system/relay-agent.service <<EOF
[Unit]
Description=GOST Reverse Relay Agent
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=relay-agent
Group=relay-agent
# gost writes cert cache under \$HOME; redirect to /tmp for the no-home service user.
Environment=HOME=/tmp
ExecStart=/usr/local/bin/gost -C /etc/relay-agent/gost.yaml
Restart=always
RestartSec=5
NoNewPrivileges=true

[Install]
WantedBy=multi-user.target
EOF

cat > /etc/systemd/system/relay-heartbeat.service <<EOF
[Unit]
Description=Relay HTTP Health Heartbeat
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
User=relay-agent
Group=relay-agent
ExecStart=${CURL_BIN} -fsS --max-time 15 https://${RENDER_DOMAIN}/health
NoNewPrivileges=true
EOF

cat > /etc/systemd/system/relay-heartbeat.timer <<EOF
[Unit]
Description=Periodic Relay Heartbeat Timer (${HEARTBEAT_MIN_MIN}-${HEARTBEAT_MAX_MIN} min)

[Timer]
OnActiveSec=1min
OnUnitActiveSec=${HEARTBEAT_MIN_MIN}min
RandomizedDelaySec=${HEARTBEAT_RANDOM_SPAN}min
FixedRandomDelay=false
AccuracySec=15s
Persistent=true

[Install]
WantedBy=timers.target
EOF

# Pause 3s after stop so the remote relay releases 127.0.0.1:19080 before rebinding.
cat > /etc/systemd/system/relay-reconnect.service <<EOF
[Unit]
Description=Periodic Graceful Reconnect for Relay Agent
After=network-online.target

[Service]
Type=oneshot
ExecStart=/bin/sh -c '${SYSTEMCTL_BIN} stop relay-agent.service && ${SLEEP_BIN} 3 && ${SYSTEMCTL_BIN} start relay-agent.service'
EOF

cat > /etc/systemd/system/relay-reconnect.timer <<EOF
[Unit]
Description=Periodic Relay Reconnect Timer (${RECONNECT_MIN_MIN}-${RECONNECT_MAX_MIN} min)

[Timer]
# OnActiveSec prevents firing immediately on hosts booted >30m ago.
OnActiveSec=${RECONNECT_MIN_MIN}min
OnUnitActiveSec=${RECONNECT_MIN_MIN}min
RandomizedDelaySec=${RECONNECT_RANDOM_SPAN}min
FixedRandomDelay=false
AccuracySec=30s
Persistent=false

[Install]
WantedBy=timers.target
EOF

systemctl daemon-reload
systemctl enable relay-agent.service relay-heartbeat.timer relay-reconnect.timer
systemctl stop relay-agent.service 2>/dev/null || true
"${SLEEP_BIN}" 3
systemctl start relay-agent.service
systemctl restart relay-heartbeat.timer relay-reconnect.timer

echo ""
echo "Checking https://${RENDER_DOMAIN}/health"
if "$CURL_BIN" -fsS --max-time 15 "https://${RENDER_DOMAIN}/health"; then
  echo ""
  echo "Health check ok."
else
  echo ""
  echo "health check failed: https://${RENDER_DOMAIN}/health (service may still be starting)" >&2
fi

echo ""
echo "Setup complete. Verify with:"
echo "  sudo systemctl status relay-agent.service"
echo "  sudo systemctl list-timers 'relay-*'"
echo "  sudo journalctl -u relay-agent -n 30 --no-pager"
