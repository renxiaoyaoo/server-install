#!/bin/bash
# install cloudflared: optional Cloudflare Tunnel, independent of every
# other step. The token lives only in the private runtime .env.
#
#   server-install install cloudflared [--token <token>]
set -euo pipefail

# shellcheck source=../lib/common.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"

TOKEN="${CLOUDFLARED_TOKEN:-$(env_get CLOUDFLARED_TOKEN)}"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --token) TOKEN="$2"; shift 2 ;;
        *) die "install cloudflared: unknown option $1" ;;
    esac
done
[[ -n "$TOKEN" ]] || die "install cloudflared: pass --token or set CLOUDFLARED_TOKEN"

ensure_runtime_dir
ensure_docker
env_set CLOUDFLARED_ENABLED "true"
env_set CLOUDFLARED_TOKEN "$TOKEN"

service_add cloudflared
compose pull cloudflared
compose up -d cloudflared

self_install
log_info "cloudflared installed"
bash "$REPO_ROOT/steps/verify.sh" --only cloudflared
