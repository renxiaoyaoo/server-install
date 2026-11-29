#!/bin/bash
set -euo pipefail

: "${XRAY_CONFIG_PATH:?}" "${VLESS_UUID:?}" "${REALITY_PRIVATE_KEY:?}"
sudo mkdir -p "$XRAY_CONFIG_PATH"

tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
python3 - "$tmp" <<'PY'
import json, os, sys

def required(name):
    value = os.environ.get(name, "")
    if not value:
        raise SystemExit(f"missing required variable: {name}")
    return value

clients = [{"id": required("VLESS_UUID"), "flow": "xtls-rprx-vision"}]
outbounds = [
    {"protocol": "freedom", "tag": "direct"},
    {"protocol": "blackhole", "tag": "block"},
]
routing = None

if os.environ.get("ISP_EGRESS_ENABLED", "false").lower() == "true":
    clients.append({
        "id": required("ISP_EGRESS_CLIENT_UUID"),
        "email": "isp-egress",
        "flow": "xtls-rprx-vision",
    })
    outbounds.append({
        "protocol": "socks",
        "tag": "isp-egress",
        "settings": {
            "address": required("ISP_SOCKS_ADDRESS"),
            "port": int(required("ISP_SOCKS_PORT")),
            "user": required("ISP_SOCKS_USERNAME"),
            "pass": required("ISP_SOCKS_PASSWORD"),
        },
    })
    routing = {"rules": [{
        "type": "field",
        "user": ["isp-egress"],
        "outboundTag": "isp-egress",
        "ruleTag": "dedicated-isp-egress",
    }]}

config = {
    "log": {"loglevel": "warning"},
    "inbounds": [{
        "listen": "0.0.0.0",
        "port": int(required("VLESS_REALITY_PORT")),
        "protocol": "vless",
        "settings": {"clients": clients, "decryption": "none"},
        "streamSettings": {
            "network": "raw",
            "security": "reality",
            "realitySettings": {
                "show": False,
                "target": required("REALITY_TARGET"),
                "xver": 0,
                "serverNames": [required("REALITY_SERVER_NAME")],
                "privateKey": required("REALITY_PRIVATE_KEY"),
                "shortIds": [required("REALITY_SHORT_ID")],
            },
        },
        "sniffing": {"enabled": True, "destOverride": ["http", "tls", "quic"]},
    }],
    "outbounds": outbounds,
}
if routing:
    config["routing"] = routing

with open(sys.argv[1], "w") as f:
    json.dump(config, f, indent=2)
    f.write("\n")
PY
sudo install -m 600 "$tmp" "$XRAY_CONFIG_PATH/config.json"
# The pinned Xray image runs as uid/gid 65532. Keep the private key hidden from
# ordinary host users while allowing the read-only bind mount to be consumed.
sudo chown 0:65532 "$XRAY_CONFIG_PATH" "$XRAY_CONFIG_PATH/config.json"
sudo chmod 750 "$XRAY_CONFIG_PATH"
sudo chmod 640 "$XRAY_CONFIG_PATH/config.json"
