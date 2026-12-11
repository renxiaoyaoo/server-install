#!/bin/bash
# remove proxy-plain: inverse of install proxy-plain. Each selected
# component's container is stopped and removed, its firewall port is
# closed, its config directory and identity keys are deleted, and it is
# dropped from the installed-services set. Unselected components and
# egress lines are untouched.
#
#   server-install remove proxy-plain [--xray] [--hysteria2]
#       [--trojan-go] [--gost-warp] [--all] [--name <std-name>]
#
# Removing Xray while egress lines exist is refused: the lines live in
# Xray fragments, so remove them first (remove egress --name <line>).
# When no proxy component remains, the std node descriptor is removed.
# Docker, the certificate, and the runtime directory stay: they are
# shared infrastructure, not part of this step. Removing the server-side
# components does not withdraw sub nodes; publish after removal.
set -euo pipefail

# shellcheck source=../lib/common.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"

WANT_XRAY=false WANT_HYSTERIA2=false WANT_TROJAN=false WANT_GOST=false
NAME=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --xray) WANT_XRAY=true; shift ;;
        --hysteria2) WANT_HYSTERIA2=true; shift ;;
        --trojan-go) WANT_TROJAN=true; shift ;;
        --gost-warp) WANT_GOST=true; shift ;;
        --all) WANT_XRAY=true; WANT_HYSTERIA2=true; WANT_TROJAN=true; WANT_GOST=true; shift ;;
        --name) NAME="$2"; shift 2 ;;
        *) die "remove proxy-plain: unknown option $1" ;;
    esac
done
[[ "$WANT_XRAY" == true || "$WANT_HYSTERIA2" == true || "$WANT_TROJAN" == true || "$WANT_GOST" == true ]] \
    || die "remove proxy-plain: select at least one of --xray --hysteria2 --trojan-go --gost-warp --all"
[[ -n "$NAME" ]] || NAME="$(server_std_name)"
[[ "$NAME" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]] || die "invalid node name"

assert_managed_layout

if [[ "$WANT_XRAY" == true ]]; then
    shopt -s nullglob
    egress_fragments=("$XRAY_DIR"/outbounds/*.json)
    if [[ ${#egress_fragments[@]} -gt 0 ]]; then
        lines=""
        for f in "${egress_fragments[@]}"; do lines="$lines $(basename "$f" .json)"; done
        die "remove proxy-plain: egress lines still installed ($lines ); remove them first: server-install remove egress --name <line>"
    fi
fi

# remove_component <service> <port/proto or ""> <config-dir or ""> <env-key...>
remove_component() {
    local service="$1" port_proto="$2" config_dir="$3"
    shift 3
    if [[ -f "$RUNTIME_DIR/compose.yml" ]]; then
        compose rm -sf "$service" >/dev/null 2>&1 || true
    fi
    service_del "$service"
    [[ -n "$port_proto" ]] && ufw_delete "$port_proto"
    if [[ -n "$config_dir" && -d "$config_dir" ]]; then
        rm -rf "$config_dir"
    fi
    local key
    for key in "$@"; do
        env_del "$key"
    done
    log_info "proxy-plain component removed: $service"
}

if [[ "$WANT_XRAY" == true ]]; then
    port="$(env_get VLESS_REALITY_PORT)"
    remove_component xray "${port:-443}/tcp" "$XRAY_DIR" \
        VLESS_UUID VLESS_REALITY_PORT XRAY_CONFIG_PATH \
        REALITY_PRIVATE_KEY REALITY_PUBLIC_KEY REALITY_SHORT_ID \
        REALITY_SERVER_NAME REALITY_TARGET \
        REALITY_FALLBACK_UPLOAD_BPS REALITY_FALLBACK_DOWNLOAD_BPS
fi
if [[ "$WANT_HYSTERIA2" == true ]]; then
    port="$(env_get HYSTERIA2_PORT)"
    config_dir="$(env_get HYSTERIA2_CONFIG_PATH)"
    remove_component hysteria2 "${port:-443}/udp" "$config_dir" \
        HYSTERIA2_CONFIG_PATH HYSTERIA2_PORT HYSTERIA2_PASSWORD \
        HYSTERIA2_MASQUERADE_URL
fi
if [[ "$WANT_TROJAN" == true ]]; then
    port="$(env_get TROJAN_GO_PORT)"
    config_dir="$(env_get TROJAN_GO_CONFIG_PATH)"
    remove_component trojan-go "${port:-8443}/tcp" "$config_dir" \
        TROJAN_GO_CONFIG_PATH TROJAN_GO_PORT TROJAN_GO_PASSWORD \
        TROJAN_GO_WS_PATH TROJAN_GO_FALLBACK_PORT
fi
if [[ "$WANT_GOST" == true ]]; then
    port="$(env_get GOST_WARP_PORT)"
    remove_component gost-warp "${port:-2096}/tcp" "" \
        GOST_WARP_USERNAME GOST_WARP_PASSWORD GOST_WARP_PORT \
        GOST_WARP_WS_PATH
fi

if [[ -z "$(env_get PROXY_SERVICES)" ]]; then
    rm -f "$RUNTIME_DIR/node-$NAME.json" "$RUNTIME_DIR/compose.yml"
    # ensure_runtime_dir recreates empty xray fragment dirs during removal;
    # with no services and no egress lines they are pure residue.
    if [[ "$WANT_XRAY" == true ]]; then
        rm -rf "$XRAY_DIR"
    fi
    log_info "no proxy components remain; std descriptor removed: node-$NAME.json"
fi
log_info "proxy-plain removal complete (server side only; publish to withdraw sub nodes)"
