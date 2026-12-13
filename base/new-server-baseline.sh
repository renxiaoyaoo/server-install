#!/bin/bash
# 新服务器主机基线脚本（在新机上以 ubuntu 身份运行）
# 用法：bash new-server-baseline.sh <主机名>   例如 bash new-server-baseline.sh host-1
# 依据：docs/new-server-sop.md 第 4 节。
# 内容：主机名、UTC 时区、1G swap、BBR+fq、UFW、fail2ban、chrony、vnstat、
#       unattended-upgrades（不自动重启）、journald 上限、Docker（含 buildx/compose
#       插件与日志轮转）、sshd 基线、本机身份密钥。
# 不建额外运维用户：云端只用 ubuntu，经家庭枢纽以 ubuntu 进。
# 前置：开实例时已注入运维公钥到 ubuntu。
set -x
HN="${1:?需要主机名参数}"
sudo hostnamectl set-hostname "$HN"
grep -q "$HN" /etc/hosts || echo "127.0.1.1 $HN" | sudo tee -a /etc/hosts
# 时区显式写死 UTC，不依赖镜像默认值
sudo timedatectl set-timezone UTC
# 1G swap + fstab
if ! swapon --show | grep -q swapfile; then
  sudo fallocate -l 1G /swapfile && sudo chmod 600 /swapfile && sudo mkswap /swapfile && sudo swapon /swapfile
  grep -q "/swapfile" /etc/fstab || echo "/swapfile none swap sw 0 0" | sudo tee -a /etc/fstab
fi
export DEBIAN_FRONTEND=noninteractive
sudo apt-get update -qq
sudo apt-get install -y -qq ufw fail2ban chrony vnstat unattended-upgrades curl ca-certificates gnupg
# BBR + fq（新机默认带上）
printf "net.core.default_qdisc=fq\nnet.ipv4.tcp_congestion_control=bbr\n" | sudo tee /etc/sysctl.d/99-bbr.conf
sudo sysctl --system
# unattended-upgrades：只装更新，不自动重启（重启时机由人决定）
printf 'Unattended-Upgrade::Automatic-Reboot "false";\n' | sudo tee /etc/apt/apt.conf.d/52unattended-upgrades-baseline
# journald 日志上限 200M，避免小盘被日志吃满
sudo install -m 0755 -d /etc/systemd/journald.conf.d
printf "[Journal]\nSystemMaxUse=200M\n" | sudo tee /etc/systemd/journald.conf.d/99-baseline.conf
sudo systemctl restart systemd-journald
# Docker CE（官方源，架构与发行代号自动识别；含 buildx/compose 插件）
if ! docker --version >/dev/null 2>&1; then
  sudo install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg | sudo gpg --dearmor -o /etc/apt/keyrings/docker.gpg
  sudo chmod a+r /etc/apt/keyrings/docker.gpg
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" | sudo tee /etc/apt/sources.list.d/docker.list
  sudo apt-get update -qq
  sudo apt-get install -y -qq docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
elif [ -f /etc/apt/sources.list.d/docker.list ]; then
  # Docker 已装但可能缺插件时补齐（与旧版包清单对齐）
  sudo apt-get install -y -qq docker-buildx-plugin docker-compose-plugin
fi
# Docker 日志轮转：json-file 单文件 10m、保留 3 个；合并进已有 daemon.json，不覆盖其他设置
DAEMON_CHANGED=$(sudo python3 - <<'PY'
# BEGIN docker-daemon-merge (tests extract and run this block)
import json, os
path = os.environ.get("DOCKER_DAEMON_JSON", "/etc/docker/daemon.json")
cfg = {}
if os.path.exists(path):
    with open(path) as f:
        cfg = json.load(f)
before = json.dumps(cfg, sort_keys=True)
# Switching log drivers must drop the old driver's log-opts: options such as
# syslog-address are invalid for json-file and Docker refuses to start.
# Only keep json-file-compatible options when already on json-file.
JSON_FILE_OPTS = {"max-size", "max-file", "compress", "labels", "env",
                  "env-regex", "tag", "mode", "max-buffer-size"}
old_opts = cfg.get("log-opts") or {}
if cfg.get("log-driver") == "json-file":
    opts = {k: v for k, v in old_opts.items() if k in JSON_FILE_OPTS}
else:
    opts = {}
opts["max-size"] = "10m"
opts["max-file"] = "3"
cfg["log-driver"] = "json-file"
cfg["log-opts"] = opts
os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
with open(path, "w") as f:
    json.dump(cfg, f, indent=2)
    f.write("\n")
print("changed" if json.dumps(cfg, sort_keys=True) != before else "unchanged")
# END docker-daemon-merge
PY
)
sudo usermod -aG docker ubuntu
sudo systemctl enable --now docker chrony vnstat unattended-upgrades 2>/dev/null
# daemon.json 有变化且 Docker 已在跑时重启使日志轮转生效
if [ "$DAEMON_CHANGED" = "changed" ]; then sudo systemctl restart docker; fi
# 密钥-only 账号密码字段必须 *，! 会锁死 SSH 密钥登录。
# 只在当前是锁定状态（! 开头）时改，已设过密码的不动。
PW_FIELD=$(sudo getent shadow ubuntu | cut -d: -f2)
case "$PW_FIELD" in
  '!'*) sudo usermod -p '*' ubuntu ;;
esac
# sshd 基线：只许密钥登录（PasswordAuthentication no、KbdInteractiveAuthentication no），
# MaxStartups 30:30:200。只写本机基线文件，不顺带改其他认证范围。
printf "PermitRootLogin prohibit-password\nPasswordAuthentication no\nKbdInteractiveAuthentication no\nMaxStartups 30:30:200\nMaxAuthTries 6\nPubkeyAuthentication yes\n" | sudo tee /etc/ssh/sshd_config.d/99-baseline.conf
# sshd_config.d 谁先读到谁生效：60-cloudimg-settings.conf 若写了 yes 必须改回 no，
# 否则会盖掉上面的基线口径
sudo sed -i "s/^PasswordAuthentication yes/PasswordAuthentication no/" /etc/ssh/sshd_config.d/60-cloudimg-settings.conf 2>/dev/null
sudo sshd -t && sudo systemctl restart ssh
# IPv6 临时地址关掉（地址固定）
printf "net.ipv6.conf.all.use_tempaddr = 0\nnet.ipv6.conf.default.use_tempaddr = 0\n" | sudo tee /etc/sysctl.d/99-ipv6-tempaddr.conf
sudo sysctl -p /etc/sysctl.d/99-ipv6-tempaddr.conf
# fail2ban
printf "[sshd]\nenabled = true\nport = ssh\nmaxretry = 5\nbantime = 3600\nfindtime = 600\n" | sudo tee /etc/fail2ban/jail.d/sshd.local
sudo systemctl enable --now fail2ban; sudo systemctl restart fail2ban
# 清 Oracle 镜像自带的 REJECT 规则，再启用 UFW（端口与 SOP 第 2 节一致）
sudo iptables -D INPUT -j REJECT --reject-with icmp-host-prohibited 2>/dev/null
sudo ip6tables -D INPUT -j REJECT --reject-with icmp6-adm-prohibited 2>/dev/null
sudo ufw default deny incoming; sudo ufw default allow outgoing; sudo ufw default deny routed
sudo ufw allow 22/tcp; sudo ufw allow 443/tcp; sudo ufw allow 443/udp; sudo ufw allow 8443/tcp; sudo ufw allow 2096/tcp
sudo ufw --force enable
if [ -d /etc/iptables ]; then sudo sh -c "iptables-save > /etc/iptables/rules.v4"; sudo sh -c "ip6tables-save > /etc/iptables/rules.v6" 2>/dev/null; fi
# 本机身份密钥（机群互访用）
if [ ! -f ~/.ssh/id_ed25519 ]; then ssh-keygen -t ed25519 -N "" -C "ubuntu@$HN" -f ~/.ssh/id_ed25519 -q; fi
echo "=== 基线完成，重启后按 SOP 第 6 节逐项验证 ==="
echo "自查：sysctl net.ipv4.tcp_congestion_control net.core.default_qdisc / systemctl is-active vnstat fail2ban chrony docker / sshd -T | grep -Ei 'passwordauthentication|kbdinteractiveauthentication|maxstartups' / timedatectl"
echo "本机公钥（要发回并入机群清单）："; cat ~/.ssh/id_ed25519.pub
