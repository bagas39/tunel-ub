#!/bin/sh
set -eu

PORT="${PORT:-10000}"
RELAY_PATH="${RELAY_PATH:-/sync}"
WS_PATH="${WS_PATH:-/ws}"
LOG_LEVEL="${LOG_LEVEL:-warn}"
RELAY_USER="${RELAY_USER:-}"
RELAY_PASS="${RELAY_PASS:-}"
CLIENT_USER="${CLIENT_USER:-}"
CLIENT_PASS="${CLIENT_PASS:-}"

is_token() {
  printf '%s\n' "$1" | grep -Eq '^[a-zA-Z0-9._-]{4,128}$'
}

if [ -z "$RELAY_USER" ] || ! is_token "$RELAY_USER"; then
  echo "RELAY_USER must be 4-128 chars ([a-zA-Z0-9._-])" >&2
  exit 1
fi

if [ -z "$RELAY_PASS" ] || ! is_token "$RELAY_PASS"; then
  echo "RELAY_PASS must be 4-128 chars ([a-zA-Z0-9._-])" >&2
  exit 1
fi

if [ -z "$CLIENT_USER" ] || ! is_token "$CLIENT_USER"; then
  echo "CLIENT_USER must be 4-128 chars ([a-zA-Z0-9._-])" >&2
  exit 1
fi

if [ -z "$CLIENT_PASS" ] || ! is_token "$CLIENT_PASS"; then
  echo "CLIENT_PASS must be 4-128 chars ([a-zA-Z0-9._-])" >&2
  exit 1
fi

if [ "$RELAY_USER" = "$CLIENT_USER" ]; then
  echo "RELAY_USER and CLIENT_USER must differ" >&2
  exit 1
fi

if ! printf '%s\n' "$RELAY_PATH" | grep -Eq '^/[a-zA-Z0-9/_-]+$'; then
  echo "RELAY_PATH must match ^/[a-zA-Z0-9/_-]+$" >&2
  exit 1
fi

if ! printf '%s\n' "$WS_PATH" | grep -Eq '^/[a-zA-Z0-9/_-]+$'; then
  echo "WS_PATH must match ^/[a-zA-Z0-9/_-]+$" >&2
  exit 1
fi

if [ "$RELAY_PATH" = "$WS_PATH" ] || [ "$RELAY_PATH" = "/health" ] || [ "$WS_PATH" = "/health" ]; then
  echo "RELAY_PATH, WS_PATH, and /health must be distinct" >&2
  exit 1
fi

if ! printf '%s\n' "$PORT" | grep -Eq '^[0-9]+$'; then
  echo "PORT must be numeric" >&2
  exit 1
fi

case "$LOG_LEVEL" in
  trace|debug|info|warn|error|fatal) ;;
  *)
    echo "LOG_LEVEL must be one of trace|debug|info|warn|error|fatal" >&2
    exit 1
    ;;
esac

mkdir -p /tmp/caddy/data /tmp/caddy/config

# Render terminates TLS at the edge and forwards plain HTTP/WS to $PORT.
cat > /tmp/Caddyfile <<EOF
{
	auto_https off
	admin off
}

:${PORT} {
	handle /health {
		respond "ok" 200
	}
	handle ${RELAY_PATH} {
		reverse_proxy 127.0.0.1:10001
	}
	handle ${WS_PATH} {
		reverse_proxy 127.0.0.1:10002
	}
	handle {
		respond "Not Found" 404
	}
}
EOF

cat > /tmp/gost.yaml <<EOF
log:
  level: ${LOG_LEVEL}
  format: text
  output: stderr

services:
  - name: sync-relay
    addr: "127.0.0.1:10001"
    handler:
      type: relay
      auth:
        username: "${RELAY_USER}"
        password: "${RELAY_PASS}"
      metadata:
        bind: true
    listener:
      type: ws
      metadata:
        path: "${RELAY_PATH}"

  - name: ws-gateway
    addr: "127.0.0.1:10002"
    handler:
      type: socks5
      auth:
        username: "${CLIENT_USER}"
        password: "${CLIENT_PASS}"
      chain: "agent-link"
      metadata:
        # rtcp only forwards TCP streams, so UDP associate stays disabled.
        udp: false
    listener:
      type: ws
      metadata:
        path: "${WS_PATH}"

chains:
  - name: "agent-link"
    hops:
      - name: "hop-0"
        nodes:
          - name: "vm-agent"
            addr: "127.0.0.1:19080"
            connector:
              type: socks5
            dialer:
              type: tcp
EOF

caddy validate --config /tmp/Caddyfile --adapter caddyfile

GOST_PID=""
CADDY_PID=""

cleanup() {
  trap - TERM INT
  if [ -n "$CADDY_PID" ]; then
    kill "$CADDY_PID" 2>/dev/null || true
  fi
  if [ -n "$GOST_PID" ]; then
    kill "$GOST_PID" 2>/dev/null || true
  fi
  wait 2>/dev/null || true
}

trap 'cleanup; exit 0' TERM INT

/usr/local/bin/gost -C /tmp/gost.yaml &
GOST_PID=$!

caddy run --config /tmp/Caddyfile --adapter caddyfile &
CADDY_PID=$!

# Exit if either process dies so the platform restarts the container.
while kill -0 "$GOST_PID" 2>/dev/null && kill -0 "$CADDY_PID" 2>/dev/null; do
  sleep 2
done

echo "gost or caddy exited unexpectedly" >&2
cleanup
exit 1
