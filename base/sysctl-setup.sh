#!/bin/bash
set -euo pipefail

# allow binding to privileged ports (443) without root
echo 'net.ipv4.ip_unprivileged_port_start=443' | sudo tee /etc/sysctl.d/99-unprivileged-port.conf
sudo sysctl -w net.ipv4.ip_unprivileged_port_start=443

# BBR congestion control with the fq qdisc (host baseline for proxy nodes)
printf 'net.core.default_qdisc=fq\nnet.ipv4.tcp_congestion_control=bbr\n' | sudo tee /etc/sysctl.d/99-bbr.conf
sudo sysctl --system

echo "✅ sysctl configured"
