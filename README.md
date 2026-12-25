# server-install

Install independent Ubuntu proxy components with Docker. Each step keeps its
own state in `~/proxy-stack` and reuses existing credentials. Server addresses,
certificate domains and subscription policy belong to your private instance.

## Install selected components

Clone the `dev` branch (the maintained line; `master` is a legacy reference) and run the CLI as the deploy user with sudo available.
Python 3, Bash, OpenSSL, curl and Git are required. Docker is installed on demand.

```bash
./server-install install proxy-plain --xray --name jp-std \
  --host proxy.example.com --reality-target your-tls13-target.example.net
./server-install install cert --domain example.com
./server-install install proxy-plain --hysteria2 --name jp-std
./server-install install egress-socks --name jp-high \
  --address socks.example.net --port 1080 --user example --pass example
./server-install verify
./server-install status
```

Supply a real TLS 1.3 target suitable for your server; the example target is a
placeholder. Its hostname, the public server host, and generated identity are
saved locally. On a fresh egress-only server, pass `--host` and
`--reality-target` to the egress command too. Keep real credentials out of shell
history and shared logs.

| Command | Behavior |
|---|---|
| `install docker` | Optional advance installation. |
| `install cert --domain DOMAIN` | Validates an existing PEM certificate and matching key at `$HOME/cert/DOMAIN/DOMAIN.pem` and `.key`; does not issue certificates. |
| `install proxy-plain` | Select `--xray`, `--hysteria2`, `--trojan-go`, `--gost-warp` or `--all` (all four, including the WARP outlet). Xray needs no certificate; TLS components do. |
| `install egress-socks` / `install egress-https` | One named upstream, its own VLESS identity and routing fragments. An egress-only install supplies Xray itself. HTTPS defaults to TLS. |
| `install egress-warp` | Optional host WARP SOCKS service. Existing registration is retained. |
| `install cloudflared` | Optional tunnel; token supplied privately. |
| `remove egress --name NAME` | Removes only that line; subscription removal is separate. |
| `verify [--only COMPONENTS] [--name NAME]` | Checks installed services and each installed egress; selected missing services fail. Upstream probes are not end-to-end client acceptance. |
| `publish ARGS...` | Runs the executable explicitly selected by `SERVER_INSTALL_PUBLISH_ADAPTER`. See [adapters](adapters/README.md). |
| `status` | Reads installed state without changing it. |

Xray includes persisted per-server fallback limits and host traffic accounting
with vnStat. These are per-connection fallback limits, not a host-wide bandwidth
cap. Target suitability and real client handshakes still require verification.
Hysteria2 and Trojan-Go use ordinary datacenter egress; named SOCKS/HTTPS exits
are selected by dedicated VLESS identities.

Names are stable instance identifiers such as `jp-high`, `jp-low-socks-1` and
`jp-std`. Use distinct names for different servers in one subscription. Changing
an upstream provider does not require changing its name. Descriptors contain
credentials, use mode 600, and must stay private.

`PROXY_STACK_DIR` overrides the runtime directory. Managed configurations live
under its `xray/`, `hysteria/` and `trojan-go/` subdirectories. Custom listener
ports in `.env` are reflected in firewall rules and descriptors. Optional
`HYSTERIA2_HOST`, `TROJAN_GO_HOST` and `GOST_WARP_HOST` override each protocol
endpoint in descriptors, for deployments with distinct direct and CDN names.

`install all` and `bootstrap.sh` run the **new** orchestration. Set `SERVER_HOST`,
`CERT_DOMAIN` and `REALITY_TARGET_HOST` first. They are not legacy rollback
commands. Existing legacy stacks are rejected before modification: use the
[parallel migration procedure](docs/migration.md).

## New server baseline

Fresh cloud servers follow [docs/new-server-sop.md](docs/new-server-sop.md):
run `base/new-server-baseline.sh <hostname>` as `ubuntu` for the host
baseline (BBR+fq, vnstat, journal/Docker log caps, key-only sshd, UFW),
then install components with the CLI above. Fleet lists, domains, public
keys and credentials belong to the private instance, not this repo.

## Development

```bash
for f in server-install bootstrap.sh lib/*.sh steps/*.sh base/*.sh config/*.sh; do bash -n "$f" || exit; done
python3 -m unittest discover -s tests -v
python3 -m py_compile lib/*.py adapters/*.py
```

CI also validates generated Compose and tests the assembled configuration with
the pinned Xray binary. Verify actual client traffic on a disposable server
before promoting a change to an existing deployment.

## License

MIT. See [LICENSE](LICENSE).
