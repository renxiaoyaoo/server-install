#!/bin/bash
# remove egress: delete one line without touching the others.
# Removing the server-side config does NOT remove the sub node by itself
# (prevents accidents); pass --publish to also withdraw it from sub.
#
#   server-install remove egress --name <name> [--publish]
set -euo pipefail

# shellcheck source=../lib/common.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"

[[ "${1:-}" == egress ]] || die "usage: server-install remove egress --name <name> [--publish]"
shift
NAME="" PUBLISH=false
while [[ $# -gt 0 ]]; do
    case "$1" in
        --name) NAME="$2"; shift 2 ;;
        --publish) PUBLISH=true; shift ;;
        *) die "remove egress: unknown option $1" ;;
    esac
done
[[ -n "$NAME" ]] || die "remove egress: --name is required"
[[ "$NAME" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]] || die "invalid line name"
assert_managed_layout
if [[ ! -f "$XRAY_DIR/outbounds/$NAME.json" ]]; then
    if [[ "$PUBLISH" == true ]]; then
        exec bash "$REPO_ROOT/server-install" publish --remove "$NAME"
    fi
    die "remove egress: no such line '$NAME'"
fi

ENV_KEY="$(env_name "$NAME")"
ensure_runtime_dir

rm -f "$XRAY_DIR/outbounds/$NAME.json" "$XRAY_DIR/routing/$NAME.json"
for key in UUID PROTOCOL ADDRESS PORT USER PASS TLS; do
    env_del "EGRESS_${ENV_KEY}_$key"
done
rm -f "$RUNTIME_DIR/node-$NAME.json"

xray_reassemble
xray_restart

log_info "egress line removed: $NAME (server side only)"

if [[ "$PUBLISH" == true ]]; then
    bash "$REPO_ROOT/server-install" publish --remove "$NAME"
else
    log_info "sub node left in place; re-run with --publish to withdraw it from sub"
fi
