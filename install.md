# Install

## 1. Install the private certificate

Open the private dotfiles repository in an authenticated browser, copy
`generate-cert.sh`, and run it on the new server. The server itself does not
receive private-repository access.

## 2. Bootstrap the public stack

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/renxiaoyaoo/server-install/dev/bootstrap.sh)"
```

The command installs missing Docker/WARP dependencies, generates a private
`.env`, deploys the proxy containers, enables the firewall, verifies expected
listeners, and removes its temporary Git checkout.

## 3. Optional features

Edit `~/proxy-stack/.env` to enable Cloudflare Tunnel or the dedicated SOCKS
egress. Re-run the same bootstrap command; existing credentials are reused.

Manual verification:

```bash
~/proxy-stack/verify.sh
```
