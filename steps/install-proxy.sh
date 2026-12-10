#!/bin/bash
# install proxy-plain: the ordinary (datacenter) proxy. Each component is
# independently selectable; only selected components are installed, have
# their ports opened, and get containers.
#
#   server-install install proxy-plain [--xray] [--hysteria2] [--trojan-go] [--gost-warp]
#       [--name <std-name>] [--host <public-host>] [--region <code>]
#       [--reality-target <domain>]
#
# Xray (VLESS Reality) needs no certificate. Hysteria2 / Trojan-Go /
# GOST-WARP need one: run `install cert` first. GOST-WARP also needs the
# WARP outlet: warp-cli is installed automatically when it is missing.
# Hysteria2 / Trojan-Go run as datacenter exit in this phase; they have no
# residential-egress selection (see the design doc).
#
# REALITY fallback protection (design doc §1): --xray always writes the
# randomized fallback limits into realitySettings, never defaults the
# Target to a large public CDN (a cold target is picked at random and
# logged), and installs vnstat with a baseline. --reality-target lets the
# operator pick the cold domain explicitly; a banned domain is refused.
set -euo pipefail

# shellcheck source=../lib/common.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"

WANT_XRAY=false WANT_HYSTERIA2=false WANT_TROJAN=false WANT_GOST=false
NAME="" HOST="" REGION="" REALITY_TARGET_OPT=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --xray) WANT_XRAY=true; shift ;;
        --hysteria2) WANT_HYSTERIA2=true; shift ;;
        --trojan-go) WANT_TROJAN=true; shift ;;
        --gost-warp) WANT_GOST=true; shift ;;
        --all) WANT_XRAY=true; WANT_HYSTERIA2=true; WANT_TROJAN=true; WANT_GOST=true; shift ;;
        --name) NAME="$2"; shift 2 ;;
        --host) HOST="$2"; shift 2 ;;
        --region) REGION="$2"; shift 2 ;;
        --reality-target) REALITY_TARGET_OPT="$2"; shift 2 ;;
        *) die "install proxy-plain: unknown option $1" ;;
    esac
done
[[ "$WANT_XRAY" == true || "$WANT_HYSTERIA2" == true || "$WANT_TROJAN" == true || "$WANT_GOST" == true ]] \
    || die "install proxy-plain: select at least one of --xray --hysteria2 --trojan-go --gost-warp"

[[ -n "$NAME" ]] || NAME="$(server_std_name)"
[[ -n "$REGION" ]] || REGION="$(server_region)"
[[ -n "$HOST" ]] || HOST="$(server_host)"
SERVER_HOST="$HOST"  # for server_host() in later steps of this run

ensure_docker
ensure_runtime_dir
eval "$(python3 "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/envfile.py" export "$ENV_FILE")"

# --- certificate (only the components that terminate TLS need it) --------
if [[ "$WANT_HYSTERIA2" == true || "$WANT_TROJAN" == true || "$WANT_GOST" == true ]]; then
    [[ -s "${CERT_FILE:-}" && -s "${KEY_FILE:-}" ]] \
        || die "certificate not installed: run 'server-install install cert' first"
fi

# --- per-component keys (generate once, reuse) ---------------------------
if [[ "$WANT_XRAY" == true ]]; then
    if [[ -n "$REALITY_TARGET_OPT" ]]; then
        reality_target_banned "$REALITY_TARGET_OPT" \
            && die "reality target '$REALITY_TARGET_OPT' is a banned domain (large public CDN or hot site); pick a cold domain"
        env_set REALITY_SERVER_NAME "$REALITY_TARGET_OPT"
        env_set REALITY_TARGET "$REALITY_TARGET_OPT:443"
        log_info "Reality target set explicitly: $REALITY_TARGET_OPT"
    fi
    ensure_reality_identity
    [[ -z "$(env_get XRAY_CONFIG_PATH)" ]] && env_set XRAY_CONFIG_PATH "$RUNTIME_DIR/xray"
fi
if [[ "$WANT_HYSTERIA2" == true ]]; then
    [[ -z "$(env_get HYSTERIA2_CONFIG_PATH)" ]] && env_set HYSTERIA2_CONFIG_PATH "$RUNTIME_DIR/hysteria"
    [[ -z "$(env_get HYSTERIA2_PORT)" ]] && env_set HYSTERIA2_PORT "443"
    [[ -z "$(env_get HYSTERIA2_PASSWORD)" ]] && env_set HYSTERIA2_PASSWORD "$(gen_password)"
    [[ -z "$(env_get HYSTERIA2_MASQUERADE_URL)" ]] && env_set HYSTERIA2_MASQUERADE_URL "https://motherfuckingwebsite.com/"
fi
if [[ "$WANT_TROJAN" == true ]]; then
    [[ -z "$(env_get TROJAN_GO_CONFIG_PATH)" ]] && env_set TROJAN_GO_CONFIG_PATH "$RUNTIME_DIR/trojan-go"
    [[ -z "$(env_get TROJAN_GO_PORT)" ]] && env_set TROJAN_GO_PORT "8443"
    [[ -z "$(env_get TROJAN_GO_PASSWORD)" ]] && env_set TROJAN_GO_PASSWORD "$(gen_password)"
    [[ -z "$(env_get TROJAN_GO_WS_PATH)" ]] && env_set TROJAN_GO_WS_PATH "/$(gen_hex 12)"
    [[ -z "$(env_get TROJAN_GO_FALLBACK_PORT)" ]] && env_set TROJAN_GO_FALLBACK_PORT "8080"
fi
if [[ "$WANT_GOST" == true ]]; then
    [[ -z "$(env_get GOST_WARP_USERNAME)" ]] && env_set GOST_WARP_USERNAME "proxy"
    [[ -z "$(env_get GOST_WARP_PASSWORD)" ]] && env_set GOST_WARP_PASSWORD "$(gen_password)"
    [[ -z "$(env_get GOST_WARP_PORT)" ]] && env_set GOST_WARP_PORT "2096"
    [[ -z "$(env_get GOST_WARP_WS_PATH)" ]] && env_set GOST_WARP_WS_PATH "/$(gen_hex 12)"
fi
eval "$(python3 "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/envfile.py" export "$ENV_FILE")"

# --- base infra this step needs -------------------------------------------
if [[ "$WANT_XRAY" == true || "$WANT_HYSTERIA2" == true ]]; then
    ensure_sysctl_port  # bind 443 without root
fi
if [[ "$WANT_XRAY" == true ]]; then
    ensure_vnstat  # traffic monitoring for the REALITY fallback protection
fi
if [[ "$WANT_TROJAN" == true ]]; then
    bash "$REPO_ROOT/base/nginx-install.sh"  # loopback fallback only for Trojan-Go
fi
if [[ "$WANT_GOST" == true ]] && ! command -v warp-cli >/dev/null 2>&1; then
    log_info "GOST-WARP needs the WARP outlet; installing warp-cli first..."
    bash "$REPO_ROOT/steps/install-egress-warp.sh"
fi

# --- configs ---------------------------------------------------------------
if [[ "$WANT_XRAY" == true ]]; then
    xray_reassemble
fi
if [[ "$WANT_HYSTERIA2" == true ]]; then
    bash "$REPO_ROOT/config/hysteria2-config.sh"
fi
if [[ "$WANT_TROJAN" == true ]]; then
    bash "$REPO_ROOT/config/trojan-go-config.sh"
fi

# --- firewall: only the ports this step's components use -------------------
[[ "$WANT_XRAY" == true ]] && ufw_allow "443/tcp"
[[ "$WANT_HYSTERIA2" == true ]] && ufw_allow "443/udp"
[[ "$WANT_TROJAN" == true ]] && ufw_allow "8443/tcp"
[[ "$WANT_GOST" == true ]] && ufw_allow "2096/tcp"

# --- containers ------------------------------------------------------------
[[ "$WANT_XRAY" == true ]] && service_add xray
[[ "$WANT_HYSTERIA2" == true ]] && service_add hysteria2
[[ "$WANT_TROJAN" == true ]] && service_add trojan-go
[[ "$WANT_GOST" == true ]] && service_add gost-warp
compose pull
compose up -d

# --- node descriptor -------------------------------------------------------
EXIT_IP="$(curl -s --max-time 10 https://ipinfo.io/ip || true)"
[[ -n "$EXIT_IP" ]] || log_warn "could not determine the server public IP; descriptor exit_ip left empty"
python3 - "$RUNTIME_DIR/node-$NAME.json" <<PY
import json, os, sys
env = {}
with open("$ENV_FILE") as f:
    for line in f:
        line = line.strip()
        if line and not line.startswith("#") and "=" in line:
            k, v = line.split("=", 1)
            env[k.strip()] = v.strip()
want = {"xray": "$WANT_XRAY" == "true", "hysteria2": "$WANT_HYSTERIA2" == "true", "trojan": "$WANT_TROJAN" == "true", "gost": "$WANT_GOST" == "true"}
d = {
    "name": "$NAME", "region": "$REGION", "kind": "std",
    "protocol": "vless", "host": "$HOST", "port": 443,
    "uuid": env.get("VLESS_UUID", ""),
    "reality_public_key": env.get("REALITY_PUBLIC_KEY", ""),
    "reality_short_id": env.get("REALITY_SHORT_ID", ""),
    "reality_server_name": env.get("REALITY_SERVER_NAME", ""),
    "exit_ip": "$EXIT_IP",
}
if want["hysteria2"]:
    d["hysteria2"] = {"port": int(env.get("HYSTERIA2_PORT", "443")), "password": env.get("HYSTERIA2_PASSWORD", "")}
if want["trojan"]:
    d["trojan_go"] = {"port": int(env.get("TROJAN_GO_PORT", "8443")), "password": env.get("TROJAN_GO_PASSWORD", ""), "ws_path": env.get("TROJAN_GO_WS_PATH", "")}
if want["gost"]:
    d["gost_warp"] = {"username": env.get("GOST_WARP_USERNAME", ""), "port": int(env.get("GOST_WARP_PORT", "2096")), "password": env.get("GOST_WARP_PASSWORD", ""), "ws_path": env.get("GOST_WARP_WS_PATH", "")}
# Merge, don't clobber: a re-run with only some --flags selected must keep
# the sections installed by earlier runs (they are not in this run's `want`).
if os.path.exists(sys.argv[1]):
    try:
        with open(sys.argv[1]) as f:
            old = json.load(f)
    except (OSError, ValueError):
        old = {}
    for key in ("hysteria2", "trojan_go", "gost_warp"):
        if key not in d and key in old:
            d[key] = old[key]
with open(sys.argv[1], "w") as f:
    json.dump(d, f, indent=2)
    f.write("\n")
os.chmod(sys.argv[1], 0o600)
PY

self_install
log_info "proxy-plain installed: $NAME ($HOST). Descriptor: $RUNTIME_DIR/node-$NAME.json"

# --- verify only what was just installed -----------------------------------
VERIFY_ONLY=()
[[ "$WANT_XRAY" == true ]] && VERIFY_ONLY+=(xray)
[[ "$WANT_HYSTERIA2" == true ]] && VERIFY_ONLY+=(hysteria2)
[[ "$WANT_TROJAN" == true ]] && VERIFY_ONLY+=(trojan-go)
[[ "$WANT_GOST" == true ]] && VERIFY_ONLY+=(gost-warp)
bash "$REPO_ROOT/steps/verify.sh" --only "$(IFS=,; echo "${VERIFY_ONLY[*]}")"
