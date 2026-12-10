# server-install

Ubuntu proxy-node installer. The repository contains no certificate, UUID,
password, tunnel token, or ISP credential. Everything secret is generated
on the server into `~/proxy-stack/.env` (600) and never committed.

## Install

Full install (old behavior, kept for rollback):

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/renxiaoyaoo/server-install/dev/bootstrap.sh)"
```

Or install one step at a time, in any order, any subset:

```bash
server-install install docker          # optional, advance; steps self-install Docker when missing
server-install install cert --source origin
server-install install proxy-plain --xray --hysteria2 --trojan-go
server-install install egress-https --name jp-low --address <host> --port 7131
server-install install egress-socks --name jp-high --address <host> --port 1337 --user <u> --pass <p>
server-install publish jp-low jp-high   # from the Pi, after install
```

## Steps

| Command | What it does |
|---|---|
| `install cert` | Checks the certificate layout `$HOME/cert/<domain>/` (`.pem` + `.key`, dir 700, files 600). The cert itself comes from the private `generate-cert.sh` (Origin) or ACME (phase 2). |
| `install docker` | Installs Docker (skips when present). |
| `install proxy-plain` | Ordinary proxy: `--xray` (VLESS Reality, no cert needed), `--hysteria2`, `--trojan-go`, `--gost-warp`. Only selected components get containers and firewall ports. Hysteria2 / Trojan-Go / GOST-WARP need a cert first; GOST-WARP installs warp-cli when missing. |
| `install egress-socks` / `install egress-https` | One residential egress line. Lines coexist by name; each gets its own outbound tag (= the name), VLESS client UUID, and Xray fragments. No ordinary proxy needed first: a lone line brings its own minimal Xray. |
| `install egress-warp` | Installs warp-cli and connects it (SOCKS on 127.0.0.1:40000). Installed means Connected. |
| `install cloudflared` | Optional Cloudflare Tunnel (token only in `.env`). |
| `install all` | New step orchestration (docker, cert, egress-warp, proxy-plain --all; cloudflared only when its token is already set), not the old full install. The old full install is `bootstrap.sh`, kept for rollback. |
| `remove egress --name N [--publish]` | Deletes one line server-side; `--publish` also withdraws it from sub. |
| `publish <name...>` | From the Pi: fetches the node descriptors over SSH, writes the nodes into sub (`nodes.generated.js`), sets their secrets with wrangler, pushes; Cloudflare deploys the Worker. No `deploy` command exists. |
| `verify [--only <a,b>] [--name <line>]` | Checks only installed/selected components. WARP is required only when warp-cli is installed. |
| `status` | What is installed, read-only. |

## Naming

One name runs through the installer, Xray, and sub: `<region>-<kind>[-<protocol>][-<n>]`
(`jp-high`, `jp-low`, `us-low-socks`, `sg-low-https`, `tr-low`, `jp-std`).
Multiple lines in the same region and kind are told apart by protocol
first, by number only when the protocol matches. Changing the provider
changes the parameters, never the name. Ordinary-proxy nodes in sub are
`<std>-vless`, `<std>-hysteria2`, `<std>-trojan`.

## Layout on the server

```text
~/proxy-stack/
├── .env                  # 600, per-step keys only
├── compose.yml           # generated from the installed services
├── server-install/       # installed copy of this CLI (also /usr/local/bin/server-install)
├── xray/
│   ├── config.json       # assembled: base identity + egress fragments
│   ├── outbounds/<name>.json   # one outbound per egress line
│   └── routing/<name>.json     # one routing rule per egress line
├── hysteria/config.yaml
├── trojan-go/config.json
└── node-<name>.json      # node descriptor: the only thing publish reads
```

Verify at any time with `server-install verify`. See the design doc for the
full rationale, acceptance criteria, and the migration plan.
