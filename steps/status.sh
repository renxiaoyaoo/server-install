#!/bin/bash
# status: what is installed on this server, read-only.
#   server-install status
set -euo pipefail

# shellcheck source=../lib/common.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"

eval "$(python3 "$REPO_ROOT/lib/envfile.py" export "$ENV_FILE")"

echo "runtime: $RUNTIME_DIR"
echo "env:     $([[ -f "$ENV_FILE" ]] && echo present || echo missing)"
echo "services: $(env_get PROXY_SERVICES || echo none)"
echo "cloudflared: $(env_get CLOUDFLARED_ENABLED || echo false)"
if [[ -s "${CERT_FILE:-}" ]]; then
    echo "cert:    ${CERT_FILE} ($(openssl x509 -in "$CERT_FILE" -noout -enddate 2>/dev/null | cut -d= -f2 || echo unreadable))"
else
    echo "cert:    not installed"
fi
if command -v warp-cli >/dev/null 2>&1; then
    echo "warp:    installed ($(timeout 10 warp-cli --accept-tos status 2>/dev/null | grep -o 'Connected\|Disconnected\|Connecting' | head -1 || echo unknown))"
else
    echo "warp:    not installed"
fi
echo "egress lines:"
shopt -s nullglob
found=false
for f in "$XRAY_DIR"/outbounds/*.json; do
    echo "  - $(basename "$f" .json)"
    found=true
done
$found || echo "  (none)"
echo "descriptors:"
found=false
for f in "$RUNTIME_DIR"/node-*.json; do
    echo "  - $(basename "$f")"
    found=true
done
$found || echo "  (none)"
