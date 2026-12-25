# 新服务器上线 SOP（云机群）

> 通用流程：开实例、云侧网络、域名、主机基线、登录关系与验证清单。具体机群清单、域名、公钥与凭证属于私有 instance，不写进本文。

## 0. 命名与总原则

- 主机名用简短的 `<区域码>-<序号>`（如 `host-1`）；序号可约定架构（1 = ARM、2 = AMD）。域名与主机名一致：`<主机名>.<机群域名>`。
- 镜像统一 Canonical Ubuntu LTS（ARM 选 aarch64 版，AMD 选 x86 版；个别区域 AMD 只有 Minimal 版，可用）。
- 磁盘注意云厂商免费额度与启动卷下限：启动卷通常只能扩不能缩，开机前算好总盘。
- 开实例时注入运维公钥到 `ubuntu`。注入清单与第 5 节登录关系对齐：家庭枢纽上实际执行运维的每个账号的公钥都要注入（枢纽常有多个账号，只注入其中一把会让其他账号登不进、只能借道 sudo 换钥匙）；机群互通钥匙在装机时交换，不必预注入。只注入一把不是安全问题，但它是单点：那把钥匙或枢纽出事，新机就没有入口。

## 1. 开实例（OCI 侧）

- 按账号/区域配比开 ARM 与 AMD。
- 容量紧缺区域不要多台同时高频抢（同租户 API 会限流），先保主力机型；可用区额度以云厂商实际报错为准。
- 用抢机脚本时保持低频间隔、限流自动退避、成功即退出。抢到后先核对规格与公网 IP，再往下走。
- 抢机成功必须有主动通知（脚本只写成功标记文件不够，要有巡逻检查标记并报警）；通知后是否装机由人拍板，不默认自动装机。容器 restart 策略注意：成功退出后若被策略反复拉起，会刷日志并掩盖真实状态，成功后应停掉抢机容器。

## 2. 云侧网络（VCN / IPv6 / 安全列表）

新区域没有 VCN 时先建：VCN → IGW → 默认路由 `0.0.0.0/0` → IGW → 公共子网。

已有 VCN 也要预检，不要假设它符合本节：老 VCN 可能根本没开 IPv6、安全列表可能只有 22 端口。装机前用云 API 只读核查 VCN/子网 IPv6 前缀、路由表、安全列表入站与出站，缺的按下面四步补齐；改动前确认该 VCN/子网下没有其他在用实例会被波及。

IPv6 四步（缺一不可，法兰克福实测）：
1. VCN 分配 GUA 前缀；
2. 子网划一个 /64；
3. 路由表加 `::/0 → IGW`；
4. 给实例 VNIC 分配 IPv6。
5. **安全列表出站必须单独加 `all → ::/0`**（默认只有 IPv4 出站，漏了会表现为“能被连、连不出去”）。

安全列表入站（v4、v6 各一份，与 UFW 端口一致）：22/tcp、443/tcp、443/udp、8443/tcp、2096/tcp。


## 3. 域名

- DNS 凭证只放在家庭枢纽上（权限 600），在枢纽上调 DNS API 加记录，不把令牌拷出枢纽。
- 每台新机加两条直连记录：`A <主机名> → 公网 IPv4`、`AAAA <主机名> → 公网 IPv6`，不开代理（SSH 直连需要）。
- 需要走 CDN 代理的服务名另配，与直连名分开。
- DNS 若已纳入 IaC（如 OpenTofu 管理），走改配置 → plan → 人确认 → apply，不在网页或 API 上手改出漂移；plan 应只有新增两条记录。
- 加完用 `dig +short A/AAAA <主机名>.<机群域名> @1.1.1.1` 验证，再用域名 SSH 登录一次。枢纽本地解析可能走 fake-ip 或内网缓存，dig 结果与公网不一致时用 DoH（如 `cloudflare-dns.com/dns-query`）核对公网答案，不要据此误判记录没生效。

## 4. 主机基线

在新机上以 `ubuntu` 跑 `base/new-server-baseline.sh <主机名>`，内容为现行基线：

- 主机名、时区显式 `timedatectl set-timezone UTC`（不依赖镜像默认值）；
- 1G `/swapfile` 并写入 fstab；
- BBR + fq：写 `/etc/sysctl.d/99-bbr.conf`（`net.core.default_qdisc=fq`、`net.ipv4.tcp_congestion_control=bbr`）后 `sysctl --system`；
- chrony 校时（证书与令牌都依赖时钟）；
- vnstat 必装并 enable（流量统计，新机从上线起记）；
- fail2ban（sshd jail：5 次失败封 1 小时）、unattended-upgrades（写死 `Automatic-Reboot "false"`，只装更新不自动重启）；
- journald 上限：drop-in 写 `SystemMaxUse=200M`；
- Docker CE（官方源；注意架构 amd64/arm64 与发行代号要用机器自己的，26.04 是 resolute），包清单含 `docker-buildx-plugin`、`docker-compose-plugin`；`daemon.json` 日志轮转 json-file `max-size 10m` / `max-file 3`，合并进已有配置不覆盖其他设置。**切换日志驱动时必须丢弃旧驱动的 log-opts**（如 syslog 的 `syslog-address` 对 json-file 非法，留着 Docker 重启会起不来）；已是 json-file 时只保留兼容项；
- 用户：只用 `ubuntu`（sudo+docker，运维公钥），不建额外运维用户；
- sshd：禁 root 密码直登，只许密钥登录——`PasswordAuthentication no`、`KbdInteractiveAuthentication no`、`MaxStartups 30:30:200`。注意 Minimal 镜像的 `60-cloudimg-settings.conf` 在 sshd_config.d 里先读先生效，脚本会把其中若有的 `PasswordAuthentication yes` 改回 no，避免盖掉基线口径；
- IPv6 临时地址关闭（`use_tempaddr=0`，保证地址固定）；
- 防火墙：先删 Oracle 镜像自带 iptables 的 `REJECT` 兜底规则，再启用 UFW（默认拒绝入站，端口同第 2 节）。

业务栈（代理、隧道、Web 服务等）**不在基线内**：有明确用途时再装，且每台的密钥/凭证必须新生成，不许从旧机拷贝。

## 5. 登录关系（家庭枢纽为界，方向不可反）

设计：**云服务器不许访问家里**。家里是受保护的一侧，跨界连接都由家里一侧主动发起；如需跳板隧道，只许专用钥匙、只转发一个端口、只服务单一用途。

- **连接路径**：运维端 → 家庭枢纽 → 云服务器 `ubuntu`。
- **枢纽 → 云服务器**：枢纽 config 有各云机别名，以 `ubuntu` 登录。
- **云服务器 ↔ 云服务器**：可互通。每台生成自己的 ed25519 密钥（注释 `ubuntu@<主机名>`）；机群公钥合并成一份 `authorized_keys` 发到每台（旧文件先备份）。分发后逐台实测登录，不要只看分发命令退出码：经 stdin 传公钥时注意 `ssh -n` 会把 stdin 接到 /dev/null，文件会静默变空、命令却报成功；传文件用 scp，追加后数行数、再真登一次。枢纽与各云机的 `known_hosts` 也要预置新机条目，否则后续自动化（发布脚本等）会卡在 host key 验证。
- **家庭侧 `authorized_keys` 不放云服务器的钥匙**（专用跳板钥匙除外）。
- 个人电脑不配云服务器别名，先到枢纽再跳。
- 红线：不要给云服务器建任何进家里的通道（反向隧道、WG peer、端口转发都不行），除非明确批准那一条。

## 6. 验证清单（逐项打勾才算上线）

1. 重启一次，确认自动恢复；
2. IPv4、IPv6 各 SSH 登录一次成功（密钥登录，`ubuntu`）；
3. `curl -6 https://ifconfig.co/ip` 返回本机 IPv6（出站 v6 通）；
4. `swapon --show` 有 1G swap；`ufw status` active 且端口齐；
5. fail2ban、chrony、docker、vnstat 均为 active；
6. BBR 生效：`sysctl net.ipv4.tcp_congestion_control` 为 `bbr`、`net.core.default_qdisc` 为 `fq`；
7. journal 上限生效：`systemd-analyze cat-config systemd/journald.conf | grep SystemMaxUse` 为 `200M`；Docker 日志轮转：`daemon.json` 为 json-file `max-size 10m` / `max-file 3`，且无旧驱动残留 log-opts，`docker buildx version`、`docker compose version` 可用；
8. `timedatectl` 时区为 UTC；`apt-config dump | grep Automatic-Reboot` 为 `"false"`；
9. sshd 口径：`sshd -T | grep -Ei 'passwordauthentication|kbdinteractiveauthentication|maxstartups'` 分别为 `no`、`no`、`30:30:200`；
10. 域名 dig 解析正确且能用域名登录；
11. 登录抽测：枢纽 → 本机、本机 → 另一台云服务器各成功一次；确认本机没有通往家庭内网的配置（已批准的专用跳板除外）；
12. 核对 CPU/内存/启动卷大小与计划一致，并记入 instance 清单。

## 7. 已知坑速查

- 安全列表漏加 v6 出站规则 → IPv6 只进不出。
- Minimal 镜像 `60-cloudimg-settings.conf` 在 sshd_config.d 里先读先生效：若其中写了 `PasswordAuthentication yes` 会盖掉基线的 no（见第 4 节），基线脚本已处理，手工改 sshd 时别漏。
- 云镜像自带 iptables REJECT 规则不清掉，UFW 放行了也不通。
- Docker 切换日志驱动不丢旧 log-opts → 重启起不来（见第 4 节），基线脚本已处理。
- 同租户抢机 + 开机并发会触发限流：错峰、退避。
- `install proxy-plain --all` 包含 gost-warp：WARP 首次注册要接受服务条款，脚本已给所有 `warp-cli` 调用带 `--accept-tos`；不需要 WARP 出口时逐个装 `--xray` / `--hysteria2` / `--trojan-go`，不要用 `--all`。装机命令不要接管道吞退出码（如 `| tail`），失败会被看成成功；要看尾部输出就先落日志再 tail，并检查 `${PIPESTATUS[0]}`。
- `verify --name <名>` 的 `--name` 指 egress 出口线，不是 proxy-plain 节点名；验普通节点跑不带 `--name` 的 `verify`。
- 发布节点前预检发布端：git 远程的 SSH 身份（专用 bot 钥匙要在 remote 或 `GIT_SSH_COMMAND` 里指明）、发布机到新机的 known_hosts、描述符可读；先 `--dry-run` 再正式发布。
- 描述符 `exit_ip` 是装机时查到的公网 IPv4，但双栈机器真实出口可能是 IPv6；验收以真实客户端握手后的出口为准，不要只对描述符字段。
