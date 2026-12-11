#!/bin/bash
# Entrypoint: Caddy (front) + New API (relay) + Xray (chain node).
#
# Required env for the chain node (relay still starts without them):
#   CHAIN_UUID          VLESS UUID for the test node
#   TOKYO_SOCKS_USER    Tokyo home SOCKS5 username
#   TOKYO_SOCKS_PASS    Tokyo home SOCKS5 password
# Optional env:
#   CHAIN_WS_PATH       WS path, default /jpws (must match client config)
#   TOKYO_SOCKS_HOST    default 43.251.184.116
#   TOKYO_SOCKS_PORT    default 7085
#   XRAY_CONFIG_OUT     config output path, default /tmp/xray.json
#   GEN_ONLY=1          only generate Xray config, then exit (for CI/tests)
#
# Existing New API env (SESSION_SECRET, TZ, SQL_DSN, ...) passes through
# untouched, except PORT: Caddy takes the Altare-facing port, New API is
# moved to 3001 internally.
set -u

APP_PORT="${PORT:-3000}"
export APP_PORT
CHAIN_WS_PATH="${CHAIN_WS_PATH:-/jpws}"
export CHAIN_WS_PATH
TOKYO_SOCKS_HOST="${TOKYO_SOCKS_HOST:-43.251.184.116}"
TOKYO_SOCKS_PORT="${TOKYO_SOCKS_PORT:-7085}"
XRAY_CONFIG_OUT="${XRAY_CONFIG_OUT:-/tmp/xray.json}"

log() { echo "[entrypoint] $*"; }

gen_xray_config() {
  jq -n \
    --arg uuid "${CHAIN_UUID:-}" \
    --arg path "$CHAIN_WS_PATH" \
    --arg socks_host "$TOKYO_SOCKS_HOST" \
    --argjson socks_port "$TOKYO_SOCKS_PORT" \
    --arg socks_user "${TOKYO_SOCKS_USER:-}" \
    --arg socks_pass "${TOKYO_SOCKS_PASS:-}" \
    '{
      log: { loglevel: "warning" },
      inbounds: [
        {
          tag: "vless-ws-in",
          listen: "127.0.0.1",
          port: 10000,
          protocol: "vless",
          settings: {
            clients: [ { id: $uuid } ],
            decryption: "none"
          },
          streamSettings: {
            network: "ws",
            wsSettings: { path: $path }
          },
          sniffing: { enabled: true, destOverride: ["http", "tls"] }
        }
      ],
      outbounds: [
        {
          tag: "tokyo-home",
          protocol: "socks",
          settings: {
            servers: [
              {
                address: $socks_host,
                port: $socks_port,
                users: [ { user: $socks_user, pass: $socks_pass } ]
              }
            ]
          }
        },
        { tag: "block", protocol: "blackhole" }
      ],
      routing: {
        domainStrategy: "AsIs",
        rules: [
          { type: "field", inboundTag: ["vless-ws-in"], outboundTag: "tokyo-home" }
        ]
      }
    }' > "$XRAY_CONFIG_OUT"
  chmod 600 "$XRAY_CONFIG_OUT"
}

if [ "${GEN_ONLY:-0}" = "1" ]; then
  gen_xray_config
  log "GEN_ONLY: wrote $XRAY_CONFIG_OUT"
  exit 0
fi

# --- Xray (optional, self-restarting; failure must not kill the relay) ---
if [ -n "${CHAIN_UUID:-}" ] && [ -n "${TOKYO_SOCKS_USER:-}" ] && [ -n "${TOKYO_SOCKS_PASS:-}" ]; then
  gen_xray_config
  log "chain node enabled: ws path=$CHAIN_WS_PATH socks=$TOKYO_SOCKS_HOST:$TOKYO_SOCKS_PORT"
  (
    while true; do
      /usr/local/bin/xray run -config "$XRAY_CONFIG_OUT"
      log "xray exited ($?), restarting in 5s"
      sleep 5
    done
  ) &
  XRAY_LOOP_PID=$!
else
  log "WARNING: CHAIN_UUID / TOKYO_SOCKS_USER / TOKYO_SOCKS_PASS not all set;"
  log "WARNING: chain node disabled, New API relay only."
  XRAY_LOOP_PID=""
fi

# --- New API on internal port 3001 ---
log "starting New API on 127.0.0.1:3001 (data dir unchanged: /data)"
PORT=3001 /new-api &
NEWAPI_PID=$!

# --- Caddy front door ---
log "starting Caddy on :$APP_PORT"
caddy run --config /etc/caddy/Caddyfile --adapter caddyfile &
CADDY_PID=$!

cleanup() {
  log "shutting down"
  kill "$CADDY_PID" "$NEWAPI_PID" 2>/dev/null
  [ -n "$XRAY_LOOP_PID" ] && kill "$XRAY_LOOP_PID" 2>/dev/null
  wait 2>/dev/null
  exit 0
}
trap cleanup TERM INT

# If Caddy or New API dies, exit so Altare restarts the whole app.
wait -n "$CADDY_PID" "$NEWAPI_PID"
EXIT_CODE=$?
log "a core process exited ($EXIT_CODE), stopping container"
kill "$CADDY_PID" "$NEWAPI_PID" 2>/dev/null
[ -n "$XRAY_LOOP_PID" ] && kill "$XRAY_LOOP_PID" 2>/dev/null
exit "$EXIT_CODE"
