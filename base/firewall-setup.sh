#!/bin/bash
set -euo pipefail

if [[ -f .env ]]; then
    set -a; . ./.env; set +a
fi
: "${VLESS_REALITY_PORT:=443}" "${HYSTERIA2_PORT:=443}"
: "${TROJAN_GO_PORT:=8443}" "${GOST_WARP_PORT:=2096}"

sudo apt-get update
sudo apt-get install -y ufw
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow OpenSSH
sudo ufw allow "${VLESS_REALITY_PORT}/tcp"
sudo ufw allow "${HYSTERIA2_PORT}/udp"
sudo ufw allow "${TROJAN_GO_PORT}/tcp"
sudo ufw allow "${GOST_WARP_PORT}/tcp"
sudo ufw --force enable
sudo ufw status verbose
