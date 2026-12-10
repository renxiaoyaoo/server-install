#!/bin/bash
# install cert: satisfy the certificate layout contract, nothing more.
# The certificate itself comes from elsewhere (the owner's private
# generate-cert.sh, or ACME in phase 2). This step only verifies the files
# exist, match each other, and have the right modes, then records them.
#
#   server-install install cert [--domain example.com] [--source origin|acme]
#
# Layout: $HOME/cert/<domain>/<domain>.pem (cert + chain) and
#         $HOME/cert/<domain>/<domain>.key (unencrypted private key).
# Directory 700, files 600.
set -euo pipefail

# shellcheck source=../lib/common.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"

DOMAIN="${CERT_DOMAIN:-}"
SOURCE="origin"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --domain) DOMAIN="$2"; shift 2 ;;
        --source) SOURCE="$2"; shift 2 ;;
        *) die "install cert: unknown option $1" ;;
    esac
done

[[ "$SOURCE" == origin ]] || die "install cert --source acme is phase 2; use --source origin (private generate-cert.sh)"

[[ -n "$DOMAIN" ]] || die "pass --domain or set CERT_DOMAIN"
assert_managed_layout
CERT_DIR="$HOME/cert/$DOMAIN"
CERT_FILE="$CERT_DIR/$DOMAIN.pem"
KEY_FILE="$CERT_DIR/$DOMAIN.key"

[[ -s "$CERT_FILE" ]] || die "certificate missing: $CERT_FILE (run the private generate-cert.sh first)"
[[ -s "$KEY_FILE" ]] || die "private key missing: $KEY_FILE (run the private generate-cert.sh first)"

# The two public keys must match (cert and key belong together).
cert_pub="$(openssl x509 -in "$CERT_FILE" -pubkey -noout | openssl pkey -pubin -outform DER | sha256sum | awk '{print $1}')"
key_pub="$(openssl pkey -in "$KEY_FILE" -pubout -outform DER | sha256sum | awk '{print $1}')"
[[ "$cert_pub" == "$key_pub" ]] || die "certificate and key do not match: $CERT_FILE vs $KEY_FILE"

chmod 700 "$CERT_DIR"
chmod 600 "$CERT_FILE" "$KEY_FILE"

ensure_runtime_dir
env_set CERT_DIR "$CERT_DIR"
env_set CERT_FILE "$CERT_FILE"
env_set KEY_FILE "$KEY_FILE"

log_info "Certificate OK: $DOMAIN (expiry below)"
openssl x509 -in "$CERT_FILE" -noout -dates
