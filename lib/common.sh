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
ensure_runtime_dir() {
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

# --- REALITY fallback protection (design doc §1) ------------------------
# A REALITY target that is a large public CDN (or another hot site) lets
# anyone burn the server's bandwidth through the unauthenticated fallback,
# and that traffic never shows up in the Xray panel. Two rules:
#   1. never default to a banned domain; the installer picks a cold target
#      at random (verified 2026-12-10: TLS 1.3, no Cloudflare / Akamai /
#      Fastly / CloudFront / Google fronting) and logs the choice;
#   2. always rate-limit the fallback (see gen_fallback_limits below).
# An explicitly passed --reality-target is still checked against the ban.
REALITY_BANNED_DOMAINS="cloudflare.com akamai.com akamaihd.net akamaized.net fastly.net cloudfront.net amazonaws.com microsoft.com apple.com nvidia.com google.com gstatic.com"
# Cold candidates, verified 2026-12-10 (TLS 1.3, self-hosted, no big-CDN
# headers). Do not extend this list without re-verifying the same way.
REALITY_COLD_TARGETS="www.gnu.org www.debian.org www.openbsd.org"

# reality_target_banned <domain> -> 0 if the domain is (a subdomain of) a
# banned domain, 1 otherwise. "www.cloudflare.com" and "cloudflare.com"
# both match; "notcloudflare.com" does not.
reality_target_banned() {
    local domain="${1%%:*}" banned
    domain="$(printf '%s' "$domain" | tr '[:upper:]' '[:lower:]')"
    for banned in $REALITY_BANNED_DOMAINS; do
        [[ "$domain" == "$banned" || "$domain" == *".$banned" ]] && return 0
    done
    return 1
}

# Randomized REALITY fallback limits, anchored to the 0号 live values
# (2026-12-10, verified: upload 7689 B/s, download 11337 B/s, burst = 2x
# base, afterBytes 0; at 11 KB/s download, stealing 500 GB takes ~520 days).
# Prints "UP_BPS UP_BURST DOWN_BPS DOWN_BURST". Fixed values are a
# detectable fingerprint (upstream warns), so every install rolls its own
# values in a narrow band around the 0号 anchor; never 0.
gen_fallback_limits() {
    python3 -c 'import random; r = random.SystemRandom(); up = r.randint(7168, 8192); down = r.randint(10240, 12288); print(up, up * 2, down, down * 2)'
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
    if [[ -z "$(env_get VLESS_UUID)" ]]; then env_set VLESS_UUID "$(gen_uuid)"; fi
    if [[ -z "$(env_get REALITY_SHORT_ID)" ]]; then env_set REALITY_SHORT_ID "$(gen_short_id)"; fi
    if [[ -z "$(env_get REALITY_PRIVATE_KEY)" || -z "$(env_get REALITY_PUBLIC_KEY)" ]]; then
        keys="$(gen_reality_keys)"
        private="${keys%% *}"; public="${keys##* }"
        env_set REALITY_PRIVATE_KEY "$private"
        env_set REALITY_PUBLIC_KEY "$public"
    fi
    # Target / SNI: never default to a banned domain. If neither is set,
    # pick a cold candidate at random and log it; a pre-set value is kept
    # as-is (generate-once-reuse) and is caught by verify instead.
    if [[ -z "$(env_get REALITY_SERVER_NAME)" && -z "$(env_get REALITY_TARGET)" ]]; then
        local pick
        pick="$(printf '%s\n' $REALITY_COLD_TARGETS | shuf -n 1)"
        env_set REALITY_SERVER_NAME "$pick"
        env_set REALITY_TARGET "$pick:443"
        log_info "Reality target picked (cold, randomized): $pick"
    elif [[ -z "$(env_get REALITY_SERVER_NAME)" ]]; then
        env_set REALITY_SERVER_NAME "$(env_get REALITY_TARGET | sed 's/:[0-9]*$//')"
    elif [[ -z "$(env_get REALITY_TARGET)" ]]; then
        env_set REALITY_TARGET "$(env_get REALITY_SERVER_NAME):443"
    fi
    # Fallback limits: generate once per install, reuse afterwards.
    if [[ -z "$(env_get REALITY_LIMIT_FALLBACK_UPLOAD_BPS)" || -z "$(env_get REALITY_LIMIT_FALLBACK_UPLOAD_BURST)" || -z "$(env_get REALITY_LIMIT_FALLBACK_DOWNLOAD_BPS)" || -z "$(env_get REALITY_LIMIT_FALLBACK_DOWNLOAD_BURST)" ]]; then
        local up up_burst down down_burst
        read -r up up_burst down down_burst <<< "$(gen_fallback_limits)"
        env_set REALITY_LIMIT_FALLBACK_UPLOAD_BPS "$up"
        env_set REALITY_LIMIT_FALLBACK_UPLOAD_BURST "$up_burst"
        env_set REALITY_LIMIT_FALLBACK_DOWNLOAD_BPS "$down"
        env_set REALITY_LIMIT_FALLBACK_DOWNLOAD_BURST "$down_burst"
        log_info "Reality fallback limits set: upload ${up} B/s (burst ${up_burst}), download ${down} B/s (burst ${down_burst})"
    fi
    if [[ -z "$(env_get VLESS_REALITY_PORT)" ]]; then env_set VLESS_REALITY_PORT "443"; fi
}

# --- traffic monitoring (REALITY fallback protection, design doc §1) -----
# Install vnstat on the host (sudo apt, the fifth sudo use) and record the
# current cumulative totals as the baseline in $RUNTIME_DIR. The Xray panel
# never sees fallback traffic, so without this there is no way to tell the
# vendor's numbers from the panel's. Idempotent: a second run only refreshes
# the baseline file.
ensure_vnstat() {
    if ! command -v vnstat >/dev/null 2>&1; then
        log_info "vnstat not found, installing it (sudo)..."
        sudo apt-get update && sudo apt-get install -y vnstat
    fi
    if command -v systemctl >/dev/null 2>&1; then
        sudo systemctl enable --now vnstat 2>/dev/null || true
    fi
    local iface
    iface="$(ip route 2>/dev/null | awk '/^default/ {print $5; exit}')"
    [[ -n "$iface" ]] || die "cannot determine the main network interface (no default route)"
    sudo vnstat -u -i "$iface" 2>/dev/null || true
    {
        printf '# vnstat baseline, recorded %s (interface %s)\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$iface"
        ip -s link show "$iface" 2>/dev/null || true
        vnstat -i "$iface" 2>/dev/null || true
    } > "$RUNTIME_DIR/vnstat-baseline.txt"
    chmod 600 "$RUNTIME_DIR/vnstat-baseline.txt"
    log_info "vnstat monitoring $iface; baseline in $RUNTIME_DIR/vnstat-baseline.txt"
}

# --- docker ---------------------------------------------------------------
# Ensure Docker is usable. Installs it (sudo) only when missing.
ensure_docker() {
    if docker info >/dev/null 2>&1; then return 0; fi
    if ! command -v docker >/dev/null 2>&1; then
        log_info "Docker not found, installing it (sudo)..."
        bash "$REPO_ROOT/base/docker-install.sh"
    fi
    if docker info >/dev/null 2>&1; then return 0; fi
    # Installed but the current shell has no access (group membership).
    if getent group docker | grep -qw "$USER"; then
        log_info "Docker installed; re-running under the docker group..."
        exec sg docker -c "$0 $*"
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
    python3 "$REPO_ROOT/lib/xray-assemble.py" "$ENV_FILE" "$XRAY_DIR"
    sudo chown 0:65532 "$XRAY_DIR" "$XRAY_DIR/config.json"
    sudo chmod 750 "$XRAY_DIR"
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
    compose config >/dev/null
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

# Default public host for this server, e.g. jp-1.111184.xyz.
server_host() {
    if [[ -n "${SERVER_HOST:-}" ]]; then echo "$SERVER_HOST"; return 0; fi
    echo "$(hostname).111184.xyz"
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
    mkdir -p "$dest"
    cp -a "$REPO_ROOT/server-install" "$REPO_ROOT/lib" "$REPO_ROOT/steps" \
        "$REPO_ROOT/config" "$REPO_ROOT/compose" "$REPO_ROOT/base" "$dest/"
    chmod 755 "$dest/server-install" "$dest"/lib/*.sh "$dest"/steps/*.sh \
        "$dest"/config/*.sh "$dest"/base/*.sh 2>/dev/null || true
    if command -v sudo >/dev/null 2>&1; then
        sudo ln -sfn "$dest/server-install" /usr/local/bin/server-install 2>/dev/null || true
    fi
}
