#!/usr/bin/env python3
"""Assemble the Xray config from the base identity + egress fragments.

Usage: xray-assemble.py ENV_FILE XRAY_DIR

Reads the VLESS Reality identity from ENV_FILE and merges it with every
fragment in XRAY_DIR/outbounds/*.json (one outbound per egress line) and
XRAY_DIR/routing/*.json (one routing rule per line). Writes
XRAY_DIR/config.json (mode 600). Exits non-zero on any invalid fragment so
a bad line can never produce a broken config.

Base (always present):
  - log level warning
  - one VLESS Reality inbound on VLESS_REALITY_PORT, clients = the main
    VLESS_UUID plus one client per EGRESS_<NAME>_UUID in the .env
    (email = the line name, flow xtls-rprx-vision)
  - outbounds direct + block
  - sniffing on, Reality target/serverNames/shortIds from the .env, plus
    the fixed fallback rate limits (limitFallbackUpload/Download,
    FALLBACK_LIMIT_* below)

Fragments (one file per line, added by install-egress, removed by
remove-egress):
  - outbounds/<name>.json: a complete outbound object, tag == <name>
  - routing/<name>.json: a field rule routing that line's client to it
"""
import json
import os
import sys


def load_env(path):
    env = {}
    if not os.path.exists(path):
        return env
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, value = line.split("=", 1)
            env[key.strip()] = value.strip()
    return env


def required(env, name):
    value = env.get(name, "")
    if not value:
        raise SystemExit(f"missing required variable: {name}")
    return value


# REALITY fallback rate limits (design doc §1): one fixed conservative
# set, anchored to the 0号 live values (2026-12-10, verified: upload
# 7689 B/s, download 11337 B/s, burst = 2x base, afterBytes 0; at
# 11 KB/s download, stealing 500 GB takes ~520 days). No randomization,
# no per-install values, no .env keys.
FALLBACK_LIMIT_UPLOAD_BPS = 7689
FALLBACK_LIMIT_UPLOAD_BURST = 15378
FALLBACK_LIMIT_DOWNLOAD_BPS = 11337
FALLBACK_LIMIT_DOWNLOAD_BURST = 22674


def main(argv):
    if len(argv) < 3:
        print(__doc__, file=sys.stderr)
        return 2
    env_file, xray_dir = argv[1], argv[2]
    env = load_env(env_file)

    clients = [{
        "id": required(env, "VLESS_UUID"),
        "flow": "xtls-rprx-vision",
    }]
    for key in sorted(env):
        if key.startswith("EGRESS_") and key.endswith("_UUID"):
            name = key[len("EGRESS_"):-len("_UUID")].lower().replace("_", "-")
            clients.append({
                "id": env[key],
                "email": name,
                "flow": "xtls-rprx-vision",
            })

    outbounds = [
        {"protocol": "freedom", "tag": "direct"},
        {"protocol": "blackhole", "tag": "block"},
    ]
    rules = []
    out_dir = os.path.join(xray_dir, "outbounds")
    route_dir = os.path.join(xray_dir, "routing")
    if os.path.isdir(out_dir):
        for fname in sorted(os.listdir(out_dir)):
            if not fname.endswith(".json"):
                continue
            with open(os.path.join(out_dir, fname), encoding="utf-8") as f:
                fragment = json.load(f)
            if "tag" not in fragment or "protocol" not in fragment:
                raise SystemExit(f"fragment {fname} needs protocol and tag")
            outbounds.append(fragment)
    if os.path.isdir(route_dir):
        for fname in sorted(os.listdir(route_dir)):
            if not fname.endswith(".json"):
                continue
            with open(os.path.join(route_dir, fname), encoding="utf-8") as f:
                rules.append(json.load(f))

    config = {
        "log": {"loglevel": "warning"},
        "inbounds": [{
            "listen": "0.0.0.0",
            "port": int(required(env, "VLESS_REALITY_PORT")),
            "protocol": "vless",
            "settings": {"clients": clients, "decryption": "none"},
            "streamSettings": {
                "network": "raw",
                "security": "reality",
                "realitySettings": {
                    "show": False,
                    "target": required(env, "REALITY_TARGET"),
                    "xver": 0,
                    "serverNames": [required(env, "REALITY_SERVER_NAME")],
                    "privateKey": required(env, "REALITY_PRIVATE_KEY"),
                    "shortIds": [required(env, "REALITY_SHORT_ID")],
                    # Fallback rate limits (design doc §1): fixed
                    # conservative defaults (FALLBACK_LIMIT_* above).
                    "limitFallbackUpload": {
                        "afterBytes": 0,
                        "bytesPerSec": FALLBACK_LIMIT_UPLOAD_BPS,
                        "burstBytesPerSec": FALLBACK_LIMIT_UPLOAD_BURST,
                    },
                    "limitFallbackDownload": {
                        "afterBytes": 0,
                        "bytesPerSec": FALLBACK_LIMIT_DOWNLOAD_BPS,
                        "burstBytesPerSec": FALLBACK_LIMIT_DOWNLOAD_BURST,
                    },
                },
            },
            "sniffing": {
                "enabled": True,
                "destOverride": ["http", "tls", "quic"],
            },
        }],
        "outbounds": outbounds,
    }
    if rules:
        config["routing"] = {"rules": rules}

    out_path = os.path.join(xray_dir, "config.json")
    tmp_path = out_path + ".tmp"
    with open(tmp_path, "w", encoding="utf-8") as f:
        json.dump(config, f, indent=2)
        f.write("\n")
    os.chmod(tmp_path, 0o600)
    os.replace(tmp_path, out_path)
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
