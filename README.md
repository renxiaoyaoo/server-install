# server-install

Reproducible Ubuntu proxy-node installer. The public repository contains no
real certificate, UUID, password, tunnel token, or ISP credential.

## Fresh server

1. From the private dotfiles repository, copy and run `generate-cert.sh` on the
   new server. The server does not need access to that repository.
2. Run the public bootstrap command:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/renxiaoyaoo/server-install/dev/bootstrap.sh)"
```

The installer clones this repository into a temporary directory, installs the
runtime files under `~/proxy-stack`, verifies the services, enables the narrow
firewall policy, and deletes the temporary Git checkout.

Runtime state:

```text
~/proxy-stack/compose.yml
~/proxy-stack/cloudflared-compose.yml
~/proxy-stack/.env
/etc/xray/config.json
/etc/hysteria/config.yaml
/etc/trojan-go/config.json
```

The first install generates random UUIDs, Reality keys, passwords, and
WebSocket paths. Later installs reuse `~/proxy-stack/.env` and do not rotate
credentials unexpectedly.

## Optional dedicated ISP egress

Keep `ISP_EGRESS_ENABLED=false` on ordinary nodes. On the one dedicated node,
set it to `true` and fill `ISP_SOCKS_ADDRESS`, `ISP_SOCKS_PORT`,
`ISP_SOCKS_USERNAME`, and `ISP_SOCKS_PASSWORD`. The implementation uses the
provider-neutral internal name `isp-egress`, so replacing the provider does not
require a repository or client-UUID change.

Run `~/proxy-stack/verify.sh` after manual changes. The installed verification
script is copied by the installer.
