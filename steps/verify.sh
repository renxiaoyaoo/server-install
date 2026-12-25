#!/bin/bash
# verify: per-component checks. Only installed/selected components are
# checked; a component that was never installed is skipped, never failed.
# In particular WARP is only required when warp-cli is installed.
#
#   server-install verify [--only <a,b,c>] [--name <line>]
#   --only values: xray, hysteria2, trojan-go, gost-warp, warp, cloudflared, egress
set -euo pipefail

# shellcheck source=../lib/common.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"

ONLY="" NAME=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --only) ONLY="$2"; shift 2 ;;
        --name) NAME="$2"; shift 2 ;;
        *) die "verify: unknown option $1" ;;
    esac
done

eval "$(python3 "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/envfile.py" export "$ENV_FILE")"

want() {  # want xray -> 0 if xray is in the requested set
    local item
    [[ -z "$ONLY" ]] && return 0
    IFS=',' read -ra items <<< "$ONLY"
    for item in "${items[@]}"; do [[ "$item" == "$1" ]] && return 0; done
    return 1
}

check_container() {  # check_container xray
    local state health i
    state="$(docker inspect --format '{{.State.Status}}' "$1" 2>/dev/null || echo missing)"
    [[ "$state" == running ]] || die "$1 is $state (expected running)"
    for i in $(seq 1 12); do
        health="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$1")"
        [[ "$health" == healthy || "$health" == none ]] && break
        [[ "$health" == unhealthy ]] && die "$1 health is unhealthy"
        sleep 5
    done
    [[ "$health" == healthy || "$health" == none ]] \
        || die "$1 health did not become healthy"
    log_info "OK: $1 running ($health)"
}

check_listener() {  # check_listener tcp 443
    local proto="$1" port="$2"
    if [[ "$proto" == tcp ]]; then
        ss -lnt | grep -q ":${port} " || die "nothing listening on TCP :$port"
    else
        ss -lnu | grep -q ":${port} " || die "nothing listening on UDP :$port"
    fi
    log_info "OK: listening on $proto :$port"
}

INSTALLED=" $(env_get PROXY_SERVICES) "
if [[ -n "$ONLY" ]]; then
    IFS=',' read -ra requested <<< "$ONLY"
    for component in "${requested[@]}"; do
        case "$component" in
            egress|warp) ;;
            xray|hysteria2|trojan-go|gost-warp|cloudflared)
                [[ "$INSTALLED" == *" $component "* ]] || die "$component is not installed" ;;
            *) die "unknown verification component: $component" ;;
        esac
    done
fi

if want xray && [[ "$INSTALLED" == *" xray "* ]]; then
    check_container xray
    check_listener tcp "${VLESS_REALITY_PORT:-443}"
    # REALITY fallback protection (design doc §1/§5): nonzero limits, Target/SNI not a banned domain.
    # config.json is root:65532 640 (xray_reassemble locks it down for
    # the container user), so the installer cannot open it on the host;
    # do NOT weaken it to 644 -- it holds the Reality private key. Read
    # it with sudo (the installer already uses sudo for chown/sysctl):
    # this is the same bind-mounted file the container consumes.
    # (docker exec cat does NOT work: the xray-core image is minimal and
    # has no cat binary.)
    REALITY_BANNED_DOMAINS="$REALITY_BANNED_DOMAINS" python3 - \
        <(sudo cat "${XRAY_CONFIG_PATH:-$XRAY_DIR}/config.json") <<'PY'
import json, os, sys
cfg = json.load(open(sys.argv[1]))
rs = cfg["inbounds"][0]["streamSettings"]["realitySettings"]
for side in ("limitFallbackUpload", "limitFallbackDownload"):
    lim = rs.get(side, {})
    bps = lim.get("bytesPerSec", 0)
    if not isinstance(bps, int) or not 1 <= bps <= 65536:
        raise SystemExit(f"REALITY {side} must have a nonzero conservative limit")
    if lim.get("burstBytesPerSec") != bps * 2 or lim.get("afterBytes", 0) != 0:
        raise SystemExit(f"REALITY {side} has invalid burst/threshold")
banned = os.environ.get("REALITY_BANNED_DOMAINS", "").split()
def is_banned(host):
    host = host.split(":")[0].lower()
    return any(host == b or host.endswith("." + b) for b in banned)
names = [rs.get("target", "")] + list(rs.get("serverNames", []))
bad = [n for n in names if n and is_banned(n)]
if bad:
    raise SystemExit(f"banned Reality target/serverName: {bad}")
print("OK: Reality fallback limits set, target not banned")
PY
    iface="$(env_get TRAFFIC_INTERFACE)"
    [[ -n "$iface" && -s "$RUNTIME_DIR/traffic-baseline.json" ]] || die "traffic monitoring baseline missing"
    [[ "$(sysctl -n net.ipv4.tcp_congestion_control)" == bbr ]] || die "tcp_congestion_control is not bbr"
    [[ "$(sysctl -n net.core.default_qdisc)" == fq ]] || die "default_qdisc is not fq"
    systemctl is-active --quiet vnstat || die "vnstat is not active"
    vnstat -i "$iface" -d >/dev/null
    vnstat -i "$iface" -m >/dev/null
fi
if want hysteria2 && [[ "$INSTALLED" == *" hysteria2 "* ]]; then
    check_container hysteria2
    check_listener udp "${HYSTERIA2_PORT:-443}"
fi
if want trojan-go && [[ "$INSTALLED" == *" trojan-go "* ]]; then
    check_container trojan-go
    check_listener tcp "${TROJAN_GO_PORT:-8443}"
fi
if want gost-warp && [[ "$INSTALLED" == *" gost-warp "* ]]; then
    check_container gost-warp
    check_listener tcp "${GOST_WARP_PORT:-2096}"
    curl --socks5-hostname 127.0.0.1:40000 --max-time 10 -s -o /dev/null https://ipinfo.io/ip \
        || die "gost-warp outlet unreachable: WARP SOCKS 127.0.0.1:40000 does not answer"
    log_info "OK: WARP SOCKS outlet answers"
fi
if want warp; then
    if command -v warp-cli >/dev/null 2>&1; then
        timeout 15 warp-cli --accept-tos status | grep -q 'Connected' \
            || die "warp-cli is installed but not Connected"
        log_info "OK: warp-cli Connected"
    else
        log_info "SKIP: warp-cli not installed (nothing to check)"
    fi
fi
if want cloudflared && [[ "${CLOUDFLARED_ENABLED:-false}" == true ]]; then
    check_container cloudflared
    timeout 15 docker exec cloudflared cloudflared tunnel --metrics 127.0.0.1:20241 ready \
        || die "cloudflared tunnel is not ready"
    log_info "OK: cloudflared tunnel ready"
fi
if want egress && [[ -z "$NAME" ]]; then
    shopt -s nullglob
    lines=("$XRAY_DIR"/outbounds/*.json)
    if [[ "$ONLY" == egress && ${#lines[@]} -eq 0 ]]; then
        die "no egress lines installed"
    fi
    for line in "${lines[@]}"; do
        bash "$0" --only egress --name "$(basename "$line" .json)"
    done
fi
if want egress && [[ -n "$NAME" ]]; then
    [[ -f "$XRAY_DIR/outbounds/$NAME.json" && -f "$XRAY_DIR/routing/$NAME.json" ]] \
        || die "egress line '$NAME' has no fragments in $XRAY_DIR"
    python3 -c 'import json, sys; json.load(open(sys.argv[1])); json.load(open(sys.argv[2]))' \
        "$XRAY_DIR/outbounds/$NAME.json" "$XRAY_DIR/routing/$NAME.json" \
        || die "egress line '$NAME' has an invalid fragment"
    docker exec xray /usr/local/bin/xray run -test \
        -config "${XRAY_CONFIG_PATH:-$XRAY_DIR}/config.json" >/dev/null \
        || die "assembled Xray config fails its test"
    ENV_KEY="$(env_name "$NAME")"
    PROTO="$(env_get "EGRESS_${ENV_KEY}_PROTOCOL")"
    ADDR="$(env_get "EGRESS_${ENV_KEY}_ADDRESS")"
    PORT="$(env_get "EGRESS_${ENV_KEY}_PORT")"
    USER="$(env_get "EGRESS_${ENV_KEY}_USER")"
    PASS="$(env_get "EGRESS_${ENV_KEY}_PASS")"
    TLS="$(env_get "EGRESS_${ENV_KEY}_TLS")"
    [[ -n "$ADDR" && -n "$PORT" ]] || die "egress line '$NAME' has no upstream in .env"
    CURL_ARGS=()
    if [[ "$PROTO" == socks ]]; then
        CURL_ARGS=(--socks5-hostname "$ADDR:$PORT")
    elif [[ "$TLS" == true ]]; then
        CURL_ARGS=(-x "https://$ADDR:$PORT")
    else
        CURL_ARGS=(-x "http://$ADDR:$PORT")
    fi
    [[ -n "$USER" ]] && CURL_ARGS+=(--proxy-user "$USER:$PASS")
    EXIT_IP="$(curl "${CURL_ARGS[@]}" --max-time 15 -fsS https://ipinfo.io/ip || true)"
    [[ -n "$EXIT_IP" ]] || die "egress line '$NAME' upstream did not answer"
    log_info "OK: egress $NAME upstream answers"
fi

echo 'OK: all requested checks passed'
