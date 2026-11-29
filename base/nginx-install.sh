#!/bin/bash
set -euo pipefail

sudo apt-get update
sudo apt-get install -y nginx
sudo install -m 644 "$(dirname "$0")/nginx-loopback.conf" /etc/nginx/sites-available/proxy-fallback
sudo ln -sfn /etc/nginx/sites-available/proxy-fallback /etc/nginx/sites-enabled/proxy-fallback
sudo rm -f /etc/nginx/sites-enabled/default
sudo nginx -t
sudo systemctl enable --now nginx
sudo systemctl reload nginx
