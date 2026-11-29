#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUNTIME_DIR="${PROXY_STACK_DIR:-$HOME/proxy-stack}"
cd "$RUNTIME_DIR"
set -a
. "$RUNTIME_DIR/.env"
set +a

compose=(docker compose --project-name proxy-stack --env-file .env -f compose.yml)
"${compose[@]}" config >/dev/null
"${compose[@]}" ps

for name in xray hysteria2 gost-warp trojan-go; do
    state="$(docker inspect --format '{{.State.Status}}' "$name")"
    [[ "$state" == running ]] || { echo "ERROR: $name is $state"; exit 1; }
done

for name in xray hysteria2 gost-warp trojan-go; do
    for _ in $(seq 1 12); do
        health="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$name")"
        [[ "$health" == healthy ]] && break
        [[ "$health" == unhealthy ]] && { echo "ERROR: $name health is unhealthy"; exit 1; }
        sleep 5
    done
    [[ "$health" == healthy ]] || { echo "ERROR: $name health did not become healthy"; exit 1; }
done

timeout 15 warp-cli status | grep -q 'Connected'
ss -lnt | grep -q ":${VLESS_REALITY_PORT} "
ss -lnu | grep -q ":${HYSTERIA2_PORT} "
ss -lnt | grep -q ":${TROJAN_GO_PORT} "
ss -lnt | grep -q ":${GOST_WARP_PORT} "

if [[ "${CLOUDFLARED_ENABLED:-false}" == true ]]; then
    [[ "$(docker inspect --format '{{.State.Status}}' cloudflared)" == running ]]
    timeout 15 docker exec cloudflared cloudflared tunnel --metrics 127.0.0.1:20241 ready
fi

echo 'OK: containers, WARP and expected listeners are present'
