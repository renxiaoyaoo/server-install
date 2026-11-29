#!/bin/bash
set -euo pipefail

if ! docker info >/dev/null 2>&1; then
    echo "❌ docker is not running, please start docker first"
    echo "   sudo systemctl start docker"
    exit 1
fi

# https://developers.cloudflare.com/fundamentals/reference/network-ports/

# ── Cloudflare proxied ─────────────────────────────────────────────
# Trojan-go:  8443 (TCP/WS, via CF, fallback)
# GOST WARP:  2096 (TCP/WS, via CF, fallback)

# ── Direct connection ──────────────────────────────────────────────
# Xray VLESS Reality: 443  (TCP, no CF, primary)
# Hysteria2:          443  (UDP, no CF, primary)

# ══════════════════════════════════════════════════════════════════
# VALUES - generated once, then kept private in .env
# ══════════════════════════════════════════════════════════════════

# ── Cert ──────────────────────────────────────────────────────────
read -rp "enter your domain (e.g. example.com): " DOMAIN </dev/tty
CERT_DIR="$HOME/cert/$DOMAIN"
CERT_FILE="$CERT_DIR/$DOMAIN.pem"
KEY_FILE="$CERT_DIR/$DOMAIN.key"

# xray vless reality
XRAY_CONFIG_PATH='/etc/xray'
VLESS_REALITY_PORT='443'
# Keep this target stable and TLS 1.3-capable. Microsoft's current certificate
# chain can exceed Xray's Reality handshake record limit on recent releases.
REALITY_SERVER_NAME='www.cloudflare.com'
REALITY_TARGET='www.cloudflare.com:443'

# hysteria2
HYSTERIA2_CONFIG_PATH='/etc/hysteria'
HYSTERIA2_PORT='443'
HYSTERIA2_PASSWORD="$(openssl rand -hex 24)"
HYSTERIA2_MASQUERADE_URL='https://motherfuckingwebsite.com/'

# trojan-go
TROJAN_GO_CONFIG_PATH='/etc/trojan-go'
TROJAN_GO_PORT='8443'
TROJAN_GO_PASSWORD="$(openssl rand -hex 24)"
TROJAN_GO_WS_PATH="/$(openssl rand -hex 12)"
TROJAN_GO_FALLBACK_PORT='8080'

# gost warp
GOST_WARP_USERNAME='proxy'
GOST_WARP_PASSWORD="$(openssl rand -hex 24)"
GOST_WARP_PORT='2096'
GOST_WARP_WS_PATH="/$(openssl rand -hex 12)"

# Immutable image references. Update deliberately after testing.
XRAY_IMAGE='ghcr.io/xtls/xray-core@sha256:592ec4d11f656db95598d01e76dbcc6e002d67360b96a5436500a938230f52c7'
HYSTERIA_IMAGE='tobyxdd/hysteria@sha256:f66cda11f8e72e70bbf6f623d51ac6a09be878933850e0425c0253d7d756015e'
GOST_IMAGE='gogost/gost@sha256:8c55dbfc307334fb0d715e10d8cadc7cda342430b416604914dbcf0f72cf4803'
TROJAN_GO_IMAGE='teddysun/trojan-go@sha256:a22c0c7067b85f99c4043ea5d4ce0276eba31db7bf6c005f724c86844fc9d6fa'
CLOUDFLARED_IMAGE='cloudflare/cloudflared@sha256:6b599ca3e974349ead3286d178da61d291961182ec3fe9c505e1dd02c8ac31b0'

# ══════════════════════════════════════════════════════════════════

generate_uuid() {
    if command -v uuidgen >/dev/null 2>&1; then
        uuidgen | tr '[:upper:]' '[:lower:]'
    elif command -v python3 >/dev/null 2>&1; then
        python3 - <<'PY'
import uuid
print(uuid.uuid4())
PY
    else
        echo 'your-vless-uuid'
    fi
}

generate_short_id() {
    if command -v openssl >/dev/null 2>&1; then
        openssl rand -hex 8
    else
        echo '0123456789abcdef'
    fi
}

generate_reality_keys() {
    if command -v docker >/dev/null 2>&1; then
        local output
        output=$(docker run --rm "$XRAY_IMAGE" x25519 2>&1 || true)
        REALITY_PRIVATE_KEY=$(printf '%s\n' "$output" | awk '/PrivateKey:/ {print $2}')
        REALITY_PUBLIC_KEY=$(printf '%s\n' "$output" | awk '/Password \(PublicKey\):/ {print $3}')
        if [[ -n "$REALITY_PRIVATE_KEY" ]]; then
            return 0
        fi
    fi
    REALITY_PRIVATE_KEY='your-reality-private-key'
    REALITY_PUBLIC_KEY='your-reality-public-key'
    echo "⚠️  failed to generate Reality keys, please run manually:"
    echo "    docker run --rm ghcr.io/xtls/xray-core:latest x25519"
    echo "    then fill REALITY_PRIVATE_KEY and REALITY_PUBLIC_KEY in .env"
}

VLESS_UUID=$(generate_uuid)
ISP_EGRESS_CLIENT_UUID=$(generate_uuid)
REALITY_SHORT_ID=$(generate_short_id)
REALITY_PRIVATE_KEY=''
REALITY_PUBLIC_KEY=''
generate_reality_keys

# Optional dedicated SOCKS egress. Leave disabled on ordinary servers.
# The names are intentionally provider- and country-neutral so the provider can
# be replaced without changing the public repository or client UUID.
ISP_EGRESS_ENABLED='false'
ISP_SOCKS_ADDRESS=''
ISP_SOCKS_PORT=''
ISP_SOCKS_USERNAME=''
ISP_SOCKS_PASSWORD=''
CLOUDFLARED_ENABLED='false'
CLOUDFLARED_TOKEN=''

if [[ ! -s "$CERT_FILE" || ! -s "$KEY_FILE" ]]; then
    echo "ERROR: certificate files are missing. Run the private generate-cert.sh first:" >&2
    echo "  $CERT_FILE" >&2
    echo "  $KEY_FILE" >&2
    exit 1
fi

chmod 700 "$CERT_DIR" 2>/dev/null || true
chmod 600 "$CERT_FILE" 2>/dev/null || true
chmod 600 "$KEY_FILE" 2>/dev/null || true

cat > .env <<EOF
# cert
CERT_DIR=$CERT_DIR
CERT_FILE=$CERT_FILE
KEY_FILE=$KEY_FILE

# xray vless reality
XRAY_CONFIG_PATH=$XRAY_CONFIG_PATH
VLESS_REALITY_PORT=$VLESS_REALITY_PORT
VLESS_UUID=$VLESS_UUID
REALITY_PRIVATE_KEY=$REALITY_PRIVATE_KEY
# REALITY_PUBLIC_KEY is for client config only, not used by server
REALITY_PUBLIC_KEY=$REALITY_PUBLIC_KEY
REALITY_SHORT_ID=$REALITY_SHORT_ID
REALITY_SERVER_NAME=$REALITY_SERVER_NAME
REALITY_TARGET=$REALITY_TARGET

# hysteria2
HYSTERIA2_CONFIG_PATH=$HYSTERIA2_CONFIG_PATH
HYSTERIA2_PORT=$HYSTERIA2_PORT
HYSTERIA2_PASSWORD=$HYSTERIA2_PASSWORD
HYSTERIA2_MASQUERADE_URL=$HYSTERIA2_MASQUERADE_URL

# trojan-go
TROJAN_GO_CONFIG_PATH=$TROJAN_GO_CONFIG_PATH
TROJAN_GO_PORT=$TROJAN_GO_PORT
TROJAN_GO_PASSWORD=$TROJAN_GO_PASSWORD
TROJAN_GO_WS_PATH=$TROJAN_GO_WS_PATH
TROJAN_GO_FALLBACK_PORT=$TROJAN_GO_FALLBACK_PORT

# gost warp
GOST_WARP_USERNAME=$GOST_WARP_USERNAME
GOST_WARP_PASSWORD=$GOST_WARP_PASSWORD
GOST_WARP_PORT=$GOST_WARP_PORT
GOST_WARP_WS_PATH=$GOST_WARP_WS_PATH

# optional dedicated SOCKS egress
ISP_EGRESS_ENABLED=$ISP_EGRESS_ENABLED
ISP_EGRESS_CLIENT_UUID=$ISP_EGRESS_CLIENT_UUID
ISP_SOCKS_ADDRESS=$ISP_SOCKS_ADDRESS
ISP_SOCKS_PORT=$ISP_SOCKS_PORT
ISP_SOCKS_USERNAME=$ISP_SOCKS_USERNAME
ISP_SOCKS_PASSWORD=$ISP_SOCKS_PASSWORD

# optional Cloudflare Tunnel
CLOUDFLARED_ENABLED=$CLOUDFLARED_ENABLED
CLOUDFLARED_TOKEN=$CLOUDFLARED_TOKEN

# pinned images
XRAY_IMAGE=$XRAY_IMAGE
HYSTERIA_IMAGE=$HYSTERIA_IMAGE
GOST_IMAGE=$GOST_IMAGE
TROJAN_GO_IMAGE=$TROJAN_GO_IMAGE
CLOUDFLARED_IMAGE=$CLOUDFLARED_IMAGE
EOF

chmod 600 .env

echo "✅ .env generated"
echo "🔒 credentials were generated automatically; keep .env private"
echo "ℹ️  set ISP_EGRESS_ENABLED=true and fill the ISP_SOCKS_* fields only on the dedicated egress server"
echo "📋 REALITY_PUBLIC_KEY: $REALITY_PUBLIC_KEY (save for client config)"
