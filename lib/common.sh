#!/bin/bash
# Shared helpers for the server-install steps.
# Sourced by every step script. No side effects on source.
# shellcheck disable=SC2034
set -euo pipefail

# --- paths ---------------------------------------------------------------
# REPO_ROOT: the checked-out server-install tree (this file lives in lib/).
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# RUNTIME_DIR: live state on the server (compose file, .env, descriptors).
RUNTIME_DIR="${PROXY_STACK_DIR:-$HOME/proxy-stack}"
ENV_FILE="$RUNTIME_DIR/.env"
XRAY_DIR="$RUNTIME_DIR/xray"

# --- logging -------------------------------------------------------------
log_info()  { printf '%s\n' "INFO: $*"; }
log_warn()  { printf '%s\n' "WARN: $*" >&2; }
log_error() { printf '%s\n' "ERROR: $*" >&2; }
die()       { log_error "$*"; exit 1; }

# --- .env ----------------------------------------------------------------
# .env lives at $RUNTIME_DIR/.env, mode 600. Each step writes only its own
# keys via env_set; existing values are reused, never regenerated.
assert_managed_layout() {
    local key expected value
    # Legacy stacks have a compose file with real services but no managed
    # service record. A managed stack emptied by removal leaves at most an
    # empty "services:" file, which must not block reinstall.
    if [[ -f "$RUNTIME_DIR/compose.yml" && -z "$(env_get PROXY_SERVICES)" &&
          -n "$(grep -E '^  [a-z0-9_-]+:' "$RUNTIME_DIR/compose.yml" 2>/dev/null)" ]] ||
       [[ "$(env_get ISP_EGRESS_ENABLED)" == true ]]; then
        die "legacy stack detected; leave it running and follow docs/migration.md on a new server"
    fi
    for key in XRAY_CONFIG_PATH HYSTERIA2_CONFIG_PATH TROJAN_GO_CONFIG_PATH; do
        case "$key" in
            XRAY_CONFIG_PATH) expected="$XRAY_DIR" ;;
            HYSTERIA2_CONFIG_PATH) expected="$RUNTIME_DIR/hysteria" ;;
            TROJAN_GO_CONFIG_PATH) expected="$RUNTIME_DIR/trojan-go" ;;
        esac
        value="$(env_get "$key")"
        [[ -z "$value" || "$value" == "$expected" ]] ||
            die "$key points outside the managed layout; follow docs/migration.md before changing this stack"
    done
}

ensure_runtime_dir() {
    assert_managed_layout
    mkdir -p "$RUNTIME_DIR" "$XRAY_DIR/outbounds" "$XRAY_DIR/routing"
    if [[ ! -f "$ENV_FILE" ]]; then
        : > "$ENV_FILE"
    fi
    chmod 600 "$ENV_FILE"
}

# env_get KEY -> prints value (empty if unset). Never fails.
env_get() {
    python3 "$REPO_ROOT/lib/envfile.py" get "$1" "$ENV_FILE" 2>/dev/null || true
}

# env_set KEY VALUE -> upserts one key, keeps the rest of the file intact.
env_set() {
    ensure_runtime_dir
    python3 "$REPO_ROOT/lib/envfile.py" set "$1" "$2" "$ENV_FILE"
    chmod 600 "$ENV_FILE"
}

# env_del KEY -> removes one key if present.
env_del() {
    python3 "$REPO_ROOT/lib/envfile.py" del "$1" "$ENV_FILE" 2>/dev/null || true
}

# --- credential generation -----------------------------------------------
gen_uuid() {
    if command -v uuidgen >/dev/null 2>&1; then
        uuidgen | tr '[:upper:]' '[:lower:]'
    elif command -v python3 >/dev/null 2>&1; then
        python3 -c 'import uuid; print(uuid.uuid4())'
    else
        die "cannot generate a UUID: install uuidgen or python3"
    fi
}

gen_password() { openssl rand -hex 24; }
gen_hex()      { openssl rand -hex "${1:-12}"; }
gen_short_id() { openssl rand -hex 8; }

# --- REALITY policy ------------------------------------------------------
# Require an operator-selected target. Network suitability is site-specific.
REALITY_BANNED_DOMAINS="cloudflare.com akamai.com akamaihd.net akamaized.net fastly.net cloudfront.net amazonaws.com microsoft.com apple.com nvidia.com google.com gstatic.com"
reality_target_banned() {
    local domain="${1%%:*}" banned
    domain="$(printf '%s' "$domain" | tr '[:upper:]' '[:lower:]')"
    for banned in $REALITY_BANNED_DOMAINS; do
        [[ "$domain" == "$banned" || "$domain" == *".$banned" ]] && return 0
    done
    return 1
}

# Generate a Reality keypair with the Xray image. Prints "PRIVATE PUBLIC".
gen_reality_keys() {
    local output private public
    output="$(docker run --rm ghcr.io/xtls/xray-core:26.3.27 x25519 2>&1 || true)"
    private="$(printf '%s\n' "$output" | awk '/PrivateKey:/ {print $2}')"
    public="$(printf '%s\n' "$output" | awk '/Password \(PublicKey\):/ {print $3}')"
    if [[ -z "$private" || -z "$public" ]]; then
        die "failed to generate Reality keys (docker run xray x25519 produced no keys)"
    fi
    printf '%s %s\n' "$private" "$public"
}

# Ensure the VLESS Reality identity exists in .env (generate once, reuse).
ensure_reality_identity() {
    local private public keys
    if [[ -z "$(env_get REALITY_TARGET)" && -n "${REALITY_TARGET_HOST:-}" ]]; then
        reality_target_banned "$REALITY_TARGET_HOST" && die "choose a non-CDN Reality target"
        env_set REALITY_SERVER_NAME "$REALITY_TARGET_HOST"
        env_set REALITY_TARGET "$REALITY_TARGET_HOST:443"
    fi
    if [[ -z "$(env_get VLESS_UUID)" ]]; then env_set VLESS_UUID "$(gen_uuid)"; fi
    if [[ -z "$(env_get REALITY_SHORT_ID)" ]]; then env_set REALITY_SHORT_ID "$(gen_short_id)"; fi
    if [[ -z "$(env_get REALITY_PRIVATE_KEY)" || -z "$(env_get REALITY_PUBLIC_KEY)" ]]; then
        keys="$(gen_reality_keys)"
        private="${keys%% *}"; public="${keys##* }"
        env_set REALITY_PRIVATE_KEY "$private"
        env_set REALITY_PUBLIC_KEY "$public"
    fi
    if [[ -z "$(env_get REALITY_SERVER_NAME)" && -z "$(env_get REALITY_TARGET)" ]]; then
        die "set --reality-target to a suitable TLS 1.3 hostname before installing Xray"
    elif [[ -z "$(env_get REALITY_SERVER_NAME)" ]]; then
        env_set REALITY_SERVER_NAME "$(env_get REALITY_TARGET | sed 's/:[0-9]*$//')"
    elif [[ -z "$(env_get REALITY_TARGET)" ]]; then
        env_set REALITY_TARGET "$(env_get REALITY_SERVER_NAME):443"
    fi
    if [[ -z "$(env_get VLESS_REALITY_PORT)" ]]; then env_set VLESS_REALITY_PORT "443"; fi
    # Randomize once per server, retain on repeats. Values are bytes/second.
    local direction value
    for direction in UPLOAD DOWNLOAD; do
        if [[ -z "$(env_get "REALITY_FALLBACK_${direction}_BPS")" ]]; then
            value="$(python3 -c 'import secrets; print(6144 + secrets.randbelow(8193))')"
            env_set "REALITY_FALLBACK_${direction}_BPS" "$value"
        fi
    done
}

# --- docker ---------------------------------------------------------------
# Ensure Docker is usable. Installs it (sudo) only when missing.
ensure_docker() {
    if docker info >/dev/null 2>&1; then return 0; fi
    if ! command -v docker >/dev/null 2>&1; then
        log_info "Docker not found, installing it (sudo)..."
        bash "$REPO_ROOT/steps/install-docker.sh"
    fi
    if docker info >/dev/null 2>&1; then return 0; fi
    # Installed but the current shell has no access (group membership).
    if getent group docker | grep -qw "$USER"; then
        die "Docker group membership changed; log in again and retry the same command"
    fi
    die "Docker is installed but not usable from this shell; log in again and retry"
}

# docker compose base command for the runtime compose file.
compose() {
    docker compose --project-name proxy-stack --env-file "$ENV_FILE" \
        -f "$RUNTIME_DIR/compose.yml" "$@"
}

# --- ufw ------------------------------------------------------------------
# Install ufw and set the base policy once (idempotent), then allow one port.
# Each step only opens its own ports.
ufw_ensure_base() {
    if ! command -v ufw >/dev/null 2>&1; then
        sudo apt-get update
        sudo apt-get install -y ufw
    fi
    if ! sudo ufw status | grep -q "Status: active"; then
        sudo ufw default deny incoming
        sudo ufw default allow outgoing
        sudo ufw allow OpenSSH
        sudo ufw --force enable
    fi
}
ufw_allow() {  # ufw_allow 443/tcp
    ufw_ensure_base
    sudo ufw allow "$1"
}
ufw_delete() {  # ufw_delete 443/tcp; no-op when ufw is absent or inactive
    if command -v ufw >/dev/null 2>&1 && sudo ufw status 2>/dev/null | grep -q "Status: active"; then
        sudo ufw delete allow "$1" >/dev/null 2>&1 || true
    fi
}

# --- sysctl ---------------------------------------------------------------
# Allow binding to 443 without root (needed by host-network containers).
ensure_sysctl_port() {
    bash "$REPO_ROOT/base/sysctl-setup.sh"
}

# --- xray ------------------------------------------------------------------
# Rebuild the Xray config from the base identity + egress fragments.
# Writes $XRAY_DIR/config.json (600) and fixes the 65532 group so the
# pinned Xray image (uid/gid 65532) can read it through the bind mount.
xray_reassemble() {
    ensure_runtime_dir
    python3 "$REPO_ROOT/lib/xray-assemble.py" "$ENV_FILE" "$XRAY_DIR" --candidate
    # Test the candidate before atomically replacing the live config.
    sudo chown 0:65532 "$XRAY_DIR/config.json.candidate"
    sudo chmod 640 "$XRAY_DIR/config.json.candidate"
    docker run --rm -v "$XRAY_DIR:$XRAY_DIR:ro" ghcr.io/xtls/xray-core:26.3.27 \
        run -test -config "$XRAY_DIR/config.json.candidate" -format json >/dev/null
    mv -f "$XRAY_DIR/config.json.candidate" "$XRAY_DIR/config.json"
    # Keep the deploy user able to replace config while the image can read it.
    sudo chown 0:65532 "$XRAY_DIR/config.json"
    sudo chmod 640 "$XRAY_DIR/config.json"
    chmod 600 "$XRAY_DIR"/outbounds/*.json "$XRAY_DIR"/routing/*.json 2>/dev/null || true
}

# Restart the xray container so a new config takes effect (no-op if absent).
xray_restart() {
    if docker ps --format '{{.Names}}' | grep -qx xray; then
        compose restart xray
    fi
}

# --- compose ---------------------------------------------------------------
# Regenerate $RUNTIME_DIR/compose.yml from the installed services recorded
# in .env (PROXY_SERVICES, space-separated) and validate it.
compose_regen() {
    local services
    services="$(env_get PROXY_SERVICES)"
    python3 "$REPO_ROOT/lib/compose-gen.py" "$REPO_ROOT/compose" \
        "$RUNTIME_DIR/compose.yml" $services
    # An empty service set (last component removed) has nothing to validate.
    if [[ -n "$services" ]]; then
        compose config >/dev/null
    fi
}

# Record a service as installed (union, no duplicates) and regen compose.
service_add() {  # service_add xray
    local services=" $(env_get PROXY_SERVICES) "
    if [[ "$services" != *" $1 "* ]]; then
        env_set PROXY_SERVICES "$(echo "$services $1" | xargs)"
    fi
    compose_regen
}

# Remove a service from the installed set and regen compose.
service_del() {  # service_del xray
    local out="" s
    for s in $(env_get PROXY_SERVICES); do
        [[ "$s" != "$1" ]] && out="$out $s"
    done
    env_set PROXY_SERVICES "$(echo "$out" | xargs)"
    compose_regen
}

# --- naming ---------------------------------------------------------------
# Region code from the server hostname (jp-1 -> jp, sj-2 -> us, ...).
server_region() {
    local prefix="${HOSTNAME:-$(hostname)}"
    prefix="${prefix%%-*}"
    case "$prefix" in
        sj) echo us ;;
        jp|sg|fra|tr) echo "$prefix" ;;
        *) echo "$prefix" ;;
    esac
}

# Default std proxy name for this server, e.g. jp-std.
server_std_name() { echo "$(server_region)-std"; }

# Public endpoint is instance configuration, never inferred from a domain.
server_host() {
    local host="${SERVER_HOST:-$(env_get SERVER_HOST)}"
    [[ "$host" =~ ^[a-zA-Z0-9][a-zA-Z0-9.:-]*$ ]] || die "set --host or SERVER_HOST to a public DNS name/address"
    printf '%s\n' "$host"
}

# Sanitize a line name for .env keys: jp-low -> JP_LOW.
env_name() { printf '%s' "$1" | tr '[:lower:]-' '[:upper:]_'; }

# Split a line name into region and kind: jp-low -> "jp low".
name_region_kind() {
    local region="${1%%-*}" rest="${1#*-}"
    printf '%s %s\n' "$region" "${rest%%-*}"
}

# --- node descriptor -------------------------------------------------------
# Write ~/proxy-stack/node-<name>.json. The descriptor is data, not code:
# it is the only thing passed from the installer to `publish` / sub.
write_descriptor() {  # write_descriptor <path> <json>
    printf '%s\n' "$2" > "$1"
    chmod 600 "$1"
}

# --- server-install self-install -------------------------------------------
# Copy the CLI tree to ~/proxy-stack/server-install so `server-install`
# keeps working on the server after the checkout is gone, and link it into
# /usr/local/bin when sudo allows. Best effort: failure is not fatal.
self_install() {
    local dest="$RUNTIME_DIR/server-install"
    [[ "$REPO_ROOT" != "$dest" ]] || return 0
    mkdir -p "$dest"
    cp -a "$REPO_ROOT/server-install" "$REPO_ROOT/lib" "$REPO_ROOT/steps" \
        "$REPO_ROOT/config" "$REPO_ROOT/compose" "$REPO_ROOT/base" "$dest/"
    chmod 755 "$dest/server-install" "$dest"/lib/*.sh "$dest"/steps/*.sh \
        "$dest"/config/*.sh "$dest"/base/*.sh 2>/dev/null || true
    if command -v sudo >/dev/null 2>&1; then
        sudo ln -sfn "$dest/server-install" /usr/local/bin/server-install 2>/dev/null || true
    fi
}
