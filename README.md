# server-install

Ubuntu proxy-node installer. The repository contains no certificate, UUID,
password, tunnel token, or ISP credential.

## Install

### 1. Prepare a certificate

Use ACME, a private script, or any other certificate tool. Before running this
installer, it must produce this layout:

```text
~/cert/example.com/
├── example.com.pem    # PEM certificate followed by its intermediate chain
└── example.com.key    # matching unencrypted PEM private key
```

The directory must be mode `700`; both files must be mode `600`. Replace
`example.com` with the domain entered during installation. A wildcard
certificate is fine, but the directory and filenames still use that domain.

Example verification:

```bash
DOMAIN=example.com
CERT_DIR="$HOME/cert/$DOMAIN"

test -s "$CERT_DIR/$DOMAIN.pem" && test -s "$CERT_DIR/$DOMAIN.key"
openssl x509 -in "$CERT_DIR/$DOMAIN.pem" -noout -subject -issuer -dates
openssl pkey -in "$CERT_DIR/$DOMAIN.key" -noout -check

# These two hashes must match.
openssl x509 -in "$CERT_DIR/$DOMAIN.pem" -pubkey -noout \
  | openssl pkey -pubin -outform DER | sha256sum
openssl pkey -in "$CERT_DIR/$DOMAIN.key" -pubout -outform DER | sha256sum
```

The private `generate-cert.sh` used by the repository owner is one
implementation of this contract; it is not required by the installer.

### 2. Run the installer

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/renxiaoyaoo/server-install/dev/bootstrap.sh)"
```

The temporary Git checkout is deleted after installation. Runtime files are:

```text
~/proxy-stack/compose.yml
~/proxy-stack/cloudflared-compose.yml
~/proxy-stack/.env
/etc/xray/config.json
/etc/hysteria/config.yaml
/etc/trojan-go/config.json
```

The first install generates `.env` with random credentials. Re-running the
command reuses it.

### 3. Optional settings

Edit `~/proxy-stack/.env` to enable Cloudflare Tunnel or a dedicated SOCKS
egress. For the latter, set `ISP_EGRESS_ENABLED=true` and fill the four
`ISP_SOCKS_*` fields. Re-run the installer after editing.

Verify at any time with:

```bash
~/proxy-stack/verify.sh
```
