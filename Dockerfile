# Altare SG chain test image: New API + Caddy + Xray in one container.
# No credentials in this image. UUID / Tokyo SOCKS credentials are injected
# via environment variables at deploy time (see README.md).
#
# Layout:
#   Caddy  listens on $APP_PORT (default 3000, the port Altare exposes)
#     /jpws*  -> Xray VLESS+WS inbound (127.0.0.1:10000)
#     /*      -> New API (127.0.0.1:3001)
#   Xray outbound -> Tokyo home SOCKS5 (env-injected)

# ---- Xray binary from official image ----
FROM ghcr.io/xtls/xray-core:latest AS xray

# ---- Caddy binary (static, single file) ----
FROM caddy:2-alpine AS caddy

# ---- Base: current production image ----
FROM calciumion/new-api:latest

# jq is used by entrypoint.sh to generate the Xray JSON config safely
# (correct escaping for passwords with special characters).
RUN apt-get update \
 && apt-get install -y --no-install-recommends jq ca-certificates \
 && rm -rf /var/lib/apt/lists/*

COPY --from=xray /usr/local/bin/xray /usr/local/bin/xray
COPY --from=caddy /usr/bin/caddy /usr/bin/caddy

COPY Caddyfile /etc/caddy/Caddyfile
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh /usr/local/bin/xray /usr/bin/caddy

# Altare exposes this port; Caddy binds it. New API moves to 3001 internally.
EXPOSE 3000

ENTRYPOINT ["/entrypoint.sh"]
