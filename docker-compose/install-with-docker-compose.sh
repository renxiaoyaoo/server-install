#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
RUNTIME_DIR="${PROXY_STACK_DIR:-$HOME/proxy-stack}"
mkdir -p "$RUNTIME_DIR"

if [[ -f "$RUNTIME_DIR/.env" ]]; then
    cp "$RUNTIME_DIR/.env" .env
elif [[ ! -f .env ]]; then
    ./generate-env.sh
fi
install -m 600 .env "$RUNTIME_DIR/.env"
install -m 644 docker-compose/docker-compose.yml "$RUNTIME_DIR/compose.yml"
install -m 644 cloudflared/docker-compose.yml "$RUNTIME_DIR/cloudflared-compose.yml"
install -m 755 verify.sh "$RUNTIME_DIR/verify.sh"
set -a
. "$RUNTIME_DIR/.env"
set +a

# create configuration
./config/xray-config.sh
./config/hysteria2-config.sh
./config/trojan-go-config.sh

# yaml
compose=(docker compose --project-name proxy-stack --env-file "$RUNTIME_DIR/.env" -f "$RUNTIME_DIR/compose.yml")
"${compose[@]}" config >/dev/null
"${compose[@]}" pull
"${compose[@]}" up -d --force-recreate

if [[ "${CLOUDFLARED_ENABLED:-false}" == true ]]; then
    cloudflared=(docker compose --project-name cloudflared --env-file "$RUNTIME_DIR/.env" -f "$RUNTIME_DIR/cloudflared-compose.yml")
    "${cloudflared[@]}" config >/dev/null
    "${cloudflared[@]}" pull
    "${cloudflared[@]}" up -d --force-recreate
fi

PROXY_STACK_DIR="$RUNTIME_DIR" ./verify.sh
