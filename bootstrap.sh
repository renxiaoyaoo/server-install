#!/bin/bash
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

if ! command -v docker >/dev/null 2>&1; then
    ./base/docker-install.sh
fi
if ! command -v warp-cli >/dev/null 2>&1; then
    ./base/warp-cli-install.sh
fi

deploy='./base/sysctl-setup.sh && ./base/nginx-install.sh && ./docker-compose/install-with-docker-compose.sh'
if docker info >/dev/null 2>&1; then
    bash -c "$deploy"
else
    sg docker -c "$deploy"
fi
./base/firewall-setup.sh

echo "Installed from commit $(git rev-parse HEAD)"
echo 'Temporary Git checkout removed.'
