#!/bin/bash
# Write the Hysteria2 server config. Called by install-proxy --hysteria2.
# Runs as the deploy user; the config lives under ~/proxy-stack (600).
set -euo pipefail

: "${HYSTERIA2_CONFIG_PATH:?}" "${HYSTERIA2_PORT:?}" "${HYSTERIA2_PASSWORD:?}"
: "${CERT_FILE:?}" "${KEY_FILE:?}" "${HYSTERIA2_MASQUERADE_URL:?}"

mkdir -p "$HYSTERIA2_CONFIG_PATH"

cat > "$HYSTERIA2_CONFIG_PATH/config.yaml" <<EOF2
listen: :$HYSTERIA2_PORT

tls:
  cert: $CERT_FILE
  key: $KEY_FILE
  sniGuard: strict

auth:
  type: password
  password: $HYSTERIA2_PASSWORD

masquerade:
  type: proxy
  proxy:
    url: $HYSTERIA2_MASQUERADE_URL
    rewriteHost: true
EOF2
chmod 600 "$HYSTERIA2_CONFIG_PATH/config.yaml"
