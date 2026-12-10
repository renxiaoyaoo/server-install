#!/bin/bash
# install egress-socks / egress-https: one residential egress line.
# Lines coexist: each has its own name, outbound tag (= the name), VLESS
# client UUID, and Xray fragments. Adding a line never touches the others.
# A line does not need the ordinary proxy first: if no Xray is installed,
# this step provides the minimal one (VLESS inbound + this outbound).
#
#   server-install install egress-socks --name <name> --address <host> --port <n>
#       [--user <u> --pass <p>] [--tls|--no-tls]
#   server-install install egress-https --name <name> --address <host> --port <n>
#       [--user <u> --pass <p>] [--tls|--no-tls]
#
# Names follow <region>-<kind>[-<protocol>][-<n>] (see the design doc).
# The upstream fields are generic: no vendor branches, no vendor fields.
set -euo pipefail

# shellcheck source=../lib/common.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"

PROTOCOL="${1:-}"; shift || true
[[ "$PROTOCOL" == socks || "$PROTOCOL" == https ]] \
    || die "install egress: protocol must be socks or https"

NAME="" ADDRESS="" PORT="" USERNAME="" PASSWORD="" TLS=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --name) NAME="$2"; shift 2 ;;
        --address) ADDRESS="$2"; shift 2 ;;
        --port) PORT="$2"; shift 2 ;;
        --user) USERNAME="$2"; shift 2 ;;
        --pass) PASSWORD="$2"; shift 2 ;;
        --tls) TLS=true; shift ;;
        --no-tls) TLS=false; shift ;;
        *) die "install egress-$PROTOCOL: unknown option $1" ;;
    esac
done
[[ -n "$NAME" && -n "$ADDRESS" && -n "$PORT" ]] \
    || die "install egress-$PROTOCOL: --name, --address and --port are required"
[[ "$NAME" =~ ^[a-z]+-[a-z]+(-[a-z]+)?(-[0-9]+)?$ ]] \
    || die "install egress-$PROTOCOL: bad name '$NAME' (expected <region>-<kind>[-<protocol>][-<n>])"
[[ "$PORT" =~ ^[0-9]+$ ]] && (( PORT >= 1 && PORT <= 65535 )) \
    || die "install egress-$PROTOCOL: bad port '$PORT'"
[[ -z "$TLS" ]] && { [[ "$PROTOCOL" == https ]] && TLS=true || TLS=false; }

ENV_KEY="$(env_name "$NAME")"
read -r REGION KIND <<< "$(name_region_kind "$NAME")"

ensure_docker
ensure_runtime_dir

# --- line identity (generate once, reuse) ----------------------------------
if [[ -z "$(env_get "EGRESS_${ENV_KEY}_UUID")" ]]; then
    env_set "EGRESS_${ENV_KEY}_UUID" "$(gen_uuid)"
fi
env_set "EGRESS_${ENV_KEY}_PROTOCOL" "$PROTOCOL"
env_set "EGRESS_${ENV_KEY}_ADDRESS" "$ADDRESS"
env_set "EGRESS_${ENV_KEY}_PORT" "$PORT"
env_set "EGRESS_${ENV_KEY}_USER" "$USERNAME"
env_set "EGRESS_${ENV_KEY}_PASS" "$PASSWORD"
env_set "EGRESS_${ENV_KEY}_TLS" "$TLS"

# --- Xray fragments (one outbound + one routing rule per line) -------------
python3 - "$NAME" "$PROTOCOL" "$ADDRESS" "$PORT" "$USERNAME" "$PASSWORD" "$TLS" "$XRAY_DIR" <<'PY'
import json, os, sys
name, protocol, address, port, user, password, tls, xray_dir = sys.argv[1:9]
settings = {"servers": [{"address": address, "port": int(port),
                         "users": [{"user": user, "pass": password}] if user else []}]}
outbound = {"protocol": "socks" if protocol == "socks" else "http",
            "tag": name, "settings": settings}
if tls == "true":
    outbound["streamSettings"] = {
        "network": "tcp", "security": "tls",
        "tlsSettings": {"serverName": address},
    }
rule = {"type": "field", "user": [name], "outboundTag": name, "ruleTag": name}
for sub, obj in (("outbounds", outbound), ("routing", rule)):
    path = os.path.join(xray_dir, sub, name + ".json")
    with open(path, "w") as f:
        json.dump(obj, f, indent=2)
        f.write("\n")
    os.chmod(path, 0o600)
PY

# --- minimal Xray when none is installed ------------------------------------
XRAY_WAS_MISSING=false
if ! echo " $(env_get PROXY_SERVICES) " | grep -qw xray; then
    XRAY_WAS_MISSING=true
    ensure_reality_identity
    [[ -z "$(env_get XRAY_CONFIG_PATH)" ]] && env_set XRAY_CONFIG_PATH "$RUNTIME_DIR/xray"
    ensure_sysctl_port
fi

# Fill in any missing Reality identity keys (fallback limits included) so
# a legacy Xray without them still assembles, then monitor traffic.
ensure_reality_identity
ensure_vnstat
xray_reassemble
if [[ "$XRAY_WAS_MISSING" == true ]]; then
    service_add xray
    ufw_allow "443/tcp"  # the minimal Xray serves VLESS Reality on 443
    compose pull
    compose up -d xray
else
    xray_restart
fi

# --- verify the upstream and record its exit IP ----------------------------
CURL_PROXY=()
if [[ "$PROTOCOL" == socks ]]; then
    CURL_PROXY=(--socks5-hostname "$ADDRESS:$PORT")
else
    [[ "$TLS" == true ]] && CURL_PROXY=(-x "https://$ADDRESS:$PORT") || CURL_PROXY=(-x "http://$ADDRESS:$PORT")
fi
[[ -n "$USERNAME" ]] && CURL_PROXY+=(--proxy-user "$USERNAME:$PASSWORD")
EXIT_IP="$(curl "${CURL_PROXY[@]}" --max-time 15 -s https://ipinfo.io/ip || true)"
[[ -n "$EXIT_IP" ]] || log_warn "upstream $ADDRESS:$PORT did not answer the exit-IP check; descriptor exit_ip left empty"

# --- node descriptor -------------------------------------------------------
HOST="$(server_host)"
python3 - "$RUNTIME_DIR/node-$NAME.json" <<PY
import json, os, sys
env = {}
with open("$ENV_FILE") as f:
    for line in f:
        line = line.strip()
        if line and not line.startswith("#") and "=" in line:
            k, v = line.split("=", 1)
            env[k.strip()] = v.strip()
d = {
    "name": "$NAME", "region": "$REGION", "kind": "$KIND",
    "protocol": "$PROTOCOL", "host": "$HOST", "port": 443,
    "uuid": env.get("EGRESS_${ENV_KEY}_UUID", ""),
    "reality_public_key": env.get("REALITY_PUBLIC_KEY", ""),
    "reality_short_id": env.get("REALITY_SHORT_ID", ""),
    "reality_server_name": env.get("REALITY_SERVER_NAME", ""),
    "exit_ip": "$EXIT_IP",
    "upstream": {"protocol": "$PROTOCOL", "address": "$ADDRESS",
                 "port": int("$PORT"), "tls": "$TLS" == "true"},
}
with open(sys.argv[1], "w") as f:
    json.dump(d, f, indent=2)
    f.write("\n")
os.chmod(sys.argv[1], 0o600)
PY

self_install
log_info "egress-$PROTOCOL installed: $NAME ($ADDRESS:$PORT, exit ${EXIT_IP:-unknown}). Descriptor: $RUNTIME_DIR/node-$NAME.json"

bash "$REPO_ROOT/steps/verify.sh" --only egress --name "$NAME"
