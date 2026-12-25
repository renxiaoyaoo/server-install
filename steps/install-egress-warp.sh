#!/bin/bash
# install egress-warp: install warp-cli (host binary) and connect it, so it
# serves a local SOCKS outlet on 127.0.0.1:40000 for GOST-WARP or as a
# standalone egress. Only runs when selected; nothing else depends on it.
# https://pkg.cloudflareclient.com/
set -euo pipefail

# shellcheck source=../lib/common.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"

assert_managed_layout

if ! command -v warp-cli >/dev/null 2>&1; then
    [[ -f /etc/os-release ]] || die "Unsupported system: /etc/os-release not found"
    . /etc/os-release
    [[ "${ID:-}" == "ubuntu" ]] || die "Unsupported OS: only Ubuntu is supported"
    case "${VERSION_ID:-}" in
        "22.04") REPO_CODENAME="jammy" ;;
        "24.04") REPO_CODENAME="noble" ;;
        "26.04") REPO_CODENAME="resolute" ;;
        *) die "Unsupported Ubuntu version: ${VERSION_ID:-unknown} (22.04, 24.04, 26.04 supported)" ;;
    esac
    ARCH="$(dpkg --print-architecture)"
    curl https://pkg.cloudflareclient.com/pubkey.gpg | sudo gpg --yes --dearmor --output /usr/share/keyrings/cloudflare-warp-archive-keyring.gpg
    echo "deb [arch=${ARCH} signed-by=/usr/share/keyrings/cloudflare-warp-archive-keyring.gpg] https://pkg.cloudflareclient.com/ ${REPO_CODENAME} main" | sudo tee /etc/apt/sources.list.d/cloudflare-client.list
    sudo apt-get update && sudo apt-get install cloudflare-warp -y
fi

# Every warp-cli call carries --accept-tos: on a fresh host the first
# invocation otherwise stops at the interactive Terms-of-Service prompt,
# and under `set -e` that aborts the whole install (including unrelated
# components selected in the same run) before any container starts.
if ! warp-cli --accept-tos registration show >/dev/null 2>&1; then
    warp-cli --accept-tos registration new
fi
warp-cli --accept-tos mode proxy
warp-cli --accept-tos proxy port 40000
warp-cli --accept-tos connect
sleep 3

# Installed means Connected: a warp outlet that is not connected is a
# failed install, not a partial success.
timeout 15 warp-cli --accept-tos status | grep -q 'Connected' \
    || die "warp-cli is installed but not Connected; check 'warp-cli status'"

ensure_runtime_dir
env_set WARP_INSTALLED "true"

log_info "WARP connected; SOCKS outlet on 127.0.0.1:40000"
curl --socks5-hostname 127.0.0.1:40000 --max-time 15 -s https://ipinfo.io/ip || true
echo
