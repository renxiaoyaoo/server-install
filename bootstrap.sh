#!/bin/bash
# One-line entry: fetch this repo and run the full install.
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/renxiaoyaoo/server-install/dev/bootstrap.sh)"
# For a single step instead, run ./server-install after cloning.
set -euo pipefail

REPO_URL="${SERVER_INSTALL_REPO:-https://github.com/renxiaoyaoo/server-install.git}"
REPO_REF="${SERVER_INSTALL_REF:-dev}"
tmp="$(mktemp -d)"
cleanup() { rm -rf -- "$tmp"; }
trap cleanup EXIT

if ! command -v git >/dev/null 2>&1; then
    sudo apt-get update
    sudo apt-get install -y git
fi
git clone --depth 1 --branch "$REPO_REF" "$REPO_URL" "$tmp/server-install"
cd "$tmp/server-install"

./server-install install all

echo "Installed from commit $(git rev-parse HEAD)"
echo 'Temporary Git checkout removed.'
