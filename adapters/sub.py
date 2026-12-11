#!/usr/bin/env python3
"""Optional adapter for subscriptions exposing constant.js buildProxies.

Run explicitly with --sub-repo and local descriptors or --server. By default
prepare files only; --push permits secret updates and a Git push. This adapter
is not installed by the core CLI and never changes proxy-group policy.
"""
import json
import os
import re
import subprocess
import sys
import tempfile
import urllib.request

GENERATED_FILE = "nodes.generated.js"
MARK_BEGIN = "// BEGIN generated-nodes (server-install publish)"
MARK_END = "// END generated-nodes (server-install publish)"

IMPORT_BLOCK = """%s
// Nodes installed by server-install live in nodes.generated.js and are
// merged into buildProxies() below. `publish` rewrites that file; do not
// edit it by hand.
import generatedNodes from './nodes.generated.js';
%s
""" % (MARK_BEGIN, MARK_END)

MERGE_FUNCTION = """
%s
// One generated entry -> one proxy, using the existing builders. Secret
// values (UUIDs, passwords, ws paths) are referenced by env-var name and
// resolved with pickEnv; public values (host, public key) are in the entry.
function buildGeneratedProxy(node, env) {
  const pick = (name) => (name ? pickEnv(env, name) : undefined);
  if (node.kind === 'reality') {
    const proxy = buildRealityProxy({
      title: node.title, host: node.host, uuid: pick(node.uuidEnv),
      publicKey: node.publicKey, shortId: pick(node.shortIdEnv),
      serverName: node.serverName || pickEnv(env, 'REALITY_SERVER_NAME'),
      flow: REALITY_FLOW, fingerprint: REALITY_FINGERPRINT,
    });
    return { ...proxy, port: String(node.port) };
  }
  if (node.kind === 'hysteria2') {
    return buildHysteria2Proxy({
      title: node.title, host: node.host, port: node.port,
      password: pick(node.passwordEnv),
    });
  }
  if (node.kind === 'trojan') {
    return buildTrojanGoProxy({
      title: node.title, host: node.host, port: node.port,
      password: pick(node.passwordEnv), path: pick(node.pathEnv),
    });
  }
  if (node.kind === 'gost') {
    return buildGostWarpProxy({
      title: node.title, host: node.host, port: node.port,
      username: pick(node.usernameEnv), password: pick(node.passwordEnv),
      path: pick(node.pathEnv),
    });
  }
  throw new Error(`unknown generated node kind: ${node.kind}`);
}
%s
""" % (MARK_BEGIN, MARK_END)

SPREAD_LINE = "    ...generatedNodes.map((node) => buildGeneratedProxy(node, env)),"


def snake(name):
    return name.upper().replace("-", "_")


def run(cmd, cwd=None, input_text=None, check=True):
    result = subprocess.run(
        cmd, cwd=cwd, input=input_text, capture_output=True, text=True)
    if check and result.returncode != 0:
        raise RuntimeError(
            f"command failed ({result.returncode}): {' '.join(cmd)}\n"
            f"{result.stdout}{result.stderr}")
    return result


def fetch_descriptor(name, server, local_dir):
    if not re.fullmatch(r"[a-z0-9]+(?:-[a-z0-9]+)*", name):
        raise SystemExit("invalid descriptor name")
    local = os.path.join(local_dir, f"node-{name}.json")
    if not server and os.path.exists(local):
        with open(local, encoding="utf-8") as f:
            return json.load(f)
    if not server:
        raise SystemExit(
            f"no local descriptor {local} and no --server given; "
            f"publish needs the server SSH target (e.g. --server jp-1)")
    tmp = tempfile.NamedTemporaryFile(
        prefix=f"node-{name}-", suffix=".json", delete=False)
    tmp.close()
    try:
        run(["scp", f"{server}:~/proxy-stack/node-{name}.json", tmp.name])
        with open(tmp.name, encoding="utf-8") as f:
            return json.load(f)
    finally:
        os.unlink(tmp.name)


def entries_for(descriptor):
    """Descriptor -> (node entries, {secret_name: value})."""
    name = descriptor["name"]
    region = descriptor.get("region", "")
    kind = descriptor.get("kind", "")
    host = descriptor["host"]
    server_name = descriptor.get("reality_server_name", "")
    if descriptor.get("uuid") and not server_name:
        raise SystemExit(
            f"descriptor for '{name}' has no reality_server_name; "
            f"re-run the install step so it records the Reality target "
            f"(never defaulted to a banned domain)")
    entries, secrets = [], {}
    if kind == "std":
        std = snake(name)
        if descriptor.get("uuid"):
            entries.append({
                "title": f"{name}-vless", "kind": "reality", "host": host,
                "port": str(descriptor["port"]), "uuidEnv": f"{std}_UUID",
                "publicKey": descriptor.get("reality_public_key", ""),
                "shortIdEnv": f"{std}_SHORT_ID", "serverName": server_name,
            })
        if descriptor.get("uuid"):
            secrets[f"{std}_UUID"] = descriptor["uuid"]
            secrets[f"{std}_SHORT_ID"] = descriptor.get("reality_short_id", "")
        if descriptor.get("hysteria2"):
            h = descriptor["hysteria2"]
            entries.append({
                "title": f"{name}-hysteria2", "kind": "hysteria2",
                "host": h.get("host", host), "port": str(h["port"]),
                "passwordEnv": f"{std}_HYSTERIA2_PASSWORD",
            })
            secrets[f"{std}_HYSTERIA2_PASSWORD"] = h["password"]
        if descriptor.get("trojan_go"):
            t = descriptor["trojan_go"]
            entries.append({
                "title": f"{name}-trojan", "kind": "trojan", "host": t.get("host", host),
                "port": str(t["port"]),
                "passwordEnv": f"{std}_TROJAN_PASSWORD",
                "pathEnv": f"{std}_TROJAN_WS_PATH",
            })
            secrets[f"{std}_TROJAN_PASSWORD"] = t["password"]
            secrets[f"{std}_TROJAN_WS_PATH"] = t["ws_path"]
        if descriptor.get("gost_warp"):
            g = descriptor["gost_warp"]
            entries.append({
                "title": f"{name}-gost-warp", "kind": "gost", "host": g.get("host", host),
                "port": str(g["port"]),
                "usernameEnv": f"{std}_GOST_USERNAME",
                "passwordEnv": f"{std}_GOST_PASSWORD",
                "pathEnv": f"{std}_GOST_WS_PATH",
            })
            secrets[f"{std}_GOST_USERNAME"] = g["username"]
            secrets[f"{std}_GOST_PASSWORD"] = g["password"]
            secrets[f"{std}_GOST_WS_PATH"] = g["ws_path"]
    else:
        line = snake(name)
        std_short = f"{line}_SHORT_ID"
        entries.append({
            "title": name, "kind": "reality", "host": host, "port": str(descriptor["port"]),
            "uuidEnv": f"{line}_UUID",
            "publicKey": descriptor.get("reality_public_key", ""),
            "shortIdEnv": std_short, "serverName": server_name,
        })
        secrets[f"{line}_UUID"] = descriptor.get("uuid", "")
        secrets[std_short] = descriptor.get("reality_short_id", "")
    for secret, value in secrets.items():
        if not value:
            raise SystemExit(
                f"descriptor {name} is missing a value for secret {secret}")
    return entries, secrets


def load_generated(path):
    if not os.path.exists(path):
        return []
    with open(path, encoding="utf-8") as f:
        text = f.read()
    start, end = text.index("["), text.rindex("]")
    return json.loads(text[start:end + 1])


def save_generated(path, entries):
    body = json.dumps(entries, indent=2)
    text = (
        "// GENERATED by server-install publish. Do not edit by hand.\n"
        "// Source of truth: the node descriptors on the servers "
        "(~/proxy-stack/node-<name>.json).\n"
        f"export default {body};\n"
    )
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)


def ensure_constant_patch(constant_path):
    with open(constant_path, encoding="utf-8") as f:
        text = f.read()
    if MARK_BEGIN in text:
        return False
    if "export function buildProxies" not in text:
        raise SystemExit(
            "constant.js does not look like the expected file "
            "(no buildProxies); refusing to patch it by hand")
    # 1. import at the top.
    text = IMPORT_BLOCK + text
    # 2. merge function before buildProxies.
    text = text.replace(
        "export function buildProxies", MERGE_FUNCTION + "\nexport function buildProxies", 1)
    # 3. spread inside buildProxies' return array (the only `  ];` line).
    closes = [m.start() for m in re.finditer(r"^  \];$", text, re.M)]
    if len(closes) != 1:
        raise SystemExit(
            f"constant.js has {len(closes)} array closes; expected exactly 1, "
            "patch it by hand")
    pos = closes[0]
    text = text[:pos] + SPREAD_LINE + "\n" + text[pos:]
    with open(constant_path, "w", encoding="utf-8") as f:
        f.write(text)
    return True


def set_secrets(sub_repo, secrets):
    # The sub Worker resolves each env reference KEY from the Cloudflare
    # secret KEY_SECRET (see withSecretBindings in the sub repo), so
    # publish under the _SECRET name; the generated nodes keep the bare
    # KEY as their env reference.
    missing = []
    for name, value in sorted(secrets.items()):
        secret_name = f"{name}_SECRET"
        result = run(
            ["wrangler", "secret", "put", secret_name],
            cwd=sub_repo, input_text=value, check=False)
        if result.returncode != 0:
            missing.append(secret_name)
            print(f"wrangler secret put {secret_name} failed (exit {result.returncode})", file=sys.stderr)
    if missing:
        print("Set the failed secrets by hand, then re-run publish:",
              file=sys.stderr)
        for name in missing:
            print(f"  wrangler secret put {name}   # value from the descriptor",
                  file=sys.stderr)
        raise SystemExit("secret setup incomplete; publish stopped before push")


def git_push(sub_repo, message):
    run(["git", "-C", sub_repo, "add", GENERATED_FILE, "constant.js"])
    status = run(["git", "-C", sub_repo, "status", "--porcelain"])
    if status.stdout.strip():
        run(["git", "-C", sub_repo, "commit", "-m", message])
    run(["git", "-C", sub_repo, "push"])
    return True


def verify_subscription(titles, verify_url):
    url = verify_url or os.environ.get("SUBSCRIPTION_URL")
    if not url:
        print("WARN: no subscription URL (set SUBSCRIPTION_URL); "
              "check the nodes appear in the subscription by hand")
        return
    import time
    for attempt in range(1, 4):
        try:
            with urllib.request.urlopen(url, timeout=15) as resp:
                body = resp.read().decode("utf-8", "replace")
            missing = [t for t in titles if t not in body]
            if not missing:
                print(f"OK: subscription contains {', '.join(titles)}")
                return
            print(f"subscription check {attempt}/3: missing {', '.join(missing)}")
        except Exception as exc:  # noqa: BLE001 - report and retry
            print(f"subscription check {attempt}/3 failed: {type(exc).__name__}")
        time.sleep(20)
    raise SystemExit("subscription verification failed after push; deployment needs inspection before switching clients")


def main(argv):
    import argparse
    parser = argparse.ArgumentParser(prog="server-install publish")
    parser.add_argument("names", nargs="*")
    parser.add_argument("--server", default="")
    parser.add_argument("--sub-repo", required=True)
    parser.add_argument("--push", action="store_true", help="update secrets and push the prepared change")
    parser.add_argument("--remove", default=None)
    parser.add_argument("--verify-url", default="")
    parsed = parser.parse_args(argv[1:])
    args = parsed.names
    opts = {"server": parsed.server, "sub-repo": parsed.sub_repo,
            "verify-url": parsed.verify_url}
    if parsed.remove is not None:
        opts["remove"] = parsed.remove
    sub_repo = opts["sub-repo"]
    server = opts.get("server", "")
    local_dir = os.environ.get(
        "PROXY_STACK_DIR", os.path.expanduser("~/proxy-stack"))
    if not os.path.isdir(os.path.join(sub_repo, ".git")):
        raise SystemExit(f"sub repo not found: {sub_repo} (pass --sub-repo)")

    if run(["git", "-C", sub_repo, "status", "--porcelain"]).stdout.strip():
        raise SystemExit("sub working tree must be clean; preserve existing work first")
    run(["git", "-C", sub_repo, "fetch", "--prune"])
    run(["git", "-C", sub_repo, "pull", "--ff-only"])

    if "remove" in opts:
        name = opts["remove"]
        gen_path = os.path.join(sub_repo, GENERATED_FILE)
        entries = load_generated(gen_path)
        region = name.split("-")[0]
        keep = []
        dropped = []
        for entry in entries:
            title = entry["title"]
            if title == name or (name.endswith("-std") and title.startswith(name + "-")):
                dropped.append(title)
            else:
                keep.append(entry)
        if not dropped:
            print(f"no generated node named {name} in sub; nothing to remove")
            return 0
        save_generated(gen_path, keep)
        if parsed.push:
            run(["node", "scripts/build-all.mjs"], cwd=sub_repo)
            run(["node", "--test"], cwd=sub_repo)
            git_push(sub_repo, f"publish: remove {name}")
        print(f"removed from sub: {', '.join(dropped)} "
              "(their secrets were left in place)")
        return 0

    if not args:
        raise SystemExit("usage: server-install publish <name...> [--server <ssh-target>]")
    all_entries, all_secrets, titles = [], {}, []
    for name in args:
        descriptor = fetch_descriptor(name, server, local_dir)
        entries, secrets = entries_for(descriptor)
        all_entries.extend(entries)
        all_secrets.update(secrets)
        titles.extend(e["title"] for e in entries)
    if parsed.push and not shutil_which("wrangler"):
        print("wrangler is not installed; set these secrets by hand, then re-run:",
              file=sys.stderr)
        for secret in sorted(all_secrets):
            print(f"  wrangler secret put {secret}_SECRET   # value from the descriptor",
                  file=sys.stderr)
        raise SystemExit("wrangler missing; publish stopped before push")
    gen_path = os.path.join(sub_repo, GENERATED_FILE)
    existing = load_generated(gen_path)
    by_title = {e["title"]: e for e in existing}
    for entry in all_entries:
        by_title[entry["title"]] = entry
    save_generated(gen_path, [by_title[t] for t in sorted(by_title)])
    patched = ensure_constant_patch(os.path.join(sub_repo, "constant.js"))
    if patched:
        print("constant.js: added the generated-nodes merge (one-time patch)")
    if not parsed.push:
        print("Prepared subscription files. No secrets changed or Git push performed.")
        return 0
    run(["node", "scripts/build-all.mjs"], cwd=sub_repo)
    run(["node", "--test"], cwd=sub_repo)
    set_secrets(sub_repo, all_secrets)
    pushed = git_push(sub_repo, f"publish: {' '.join(args)}")
    if pushed:
        verify_subscription(titles, opts.get("verify-url", ""))
    return 0


def shutil_which(cmd):
    import shutil
    return shutil.which(cmd)


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
