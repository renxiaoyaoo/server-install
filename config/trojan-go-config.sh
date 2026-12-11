#!/bin/bash
# Write the Trojan-Go server config. Called by install-proxy --trojan-go.
# Runs as the deploy user; the config lives under ~/proxy-stack (600).
set -euo pipefail

: "${TROJAN_GO_CONFIG_PATH:?}" "${TROJAN_GO_PORT:?}" "${TROJAN_GO_PASSWORD:?}"
: "${CERT_FILE:?}" "${KEY_FILE:?}" "${TROJAN_GO_WS_PATH:?}"
: "${TROJAN_GO_FALLBACK_PORT:=8080}"

mkdir -p "$TROJAN_GO_CONFIG_PATH"

cat > "$TROJAN_GO_CONFIG_PATH/config.json" <<EOF2
{
    "run_type": "server",
    "local_addr": "0.0.0.0",
    "local_port": $TROJAN_GO_PORT,
    "remote_addr": "127.0.0.1",
    "remote_port": $TROJAN_GO_FALLBACK_PORT,
    "password": [
        "$TROJAN_GO_PASSWORD"
    ],
    "ssl": {
        "cert": "$CERT_FILE",
        "key": "$KEY_FILE",
        "cipher": "ECDHE-ECDSA-AES128-GCM-SHA256:ECDHE-RSA-AES128-GCM-SHA256:ECDHE-ECDSA-AES256-GCM-SHA384:ECDHE-RSA-AES256-GCM-SHA384:ECDHE-ECDSA-CHACHA20-POLY1305:ECDHE-RSA-CHACHA20-POLY1305:DHE-RSA-AES128-GCM-SHA256:DHE-RSA-AES256-GCM-SHA384",
        "cipher_tls13": "TLS_AES_128_GCM_SHA256:TLS_CHACHA20_POLY1305_SHA256:TLS_AES_256_GCM_SHA384",
        "prefer_server_cipher": true
    },
    "websocket": {
        "enabled": true,
        "path": "$TROJAN_GO_WS_PATH"
    }
}
EOF2
chmod 600 "$TROJAN_GO_CONFIG_PATH/config.json"
