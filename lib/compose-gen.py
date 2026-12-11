#!/usr/bin/env python3
"""Generate the runtime compose file from per-service templates.

Usage: compose-gen.py TEMPLATE_DIR OUTPUT_FILE [SERVICE ...]

Each TEMPLATE_DIR/<service>.yml holds one service block exactly as it
appears under `services:` (two-space indent). The output is a single
compose file with only the requested services, so a step installs only
what it selected. No YAML library needed: templates are concatenated as
text, and the caller validates with `docker compose config`.
"""
import os
import sys


def main(argv):
    if len(argv) < 3:
        print(__doc__, file=sys.stderr)
        return 2
    template_dir, output = argv[1], argv[2]
    services = argv[3:]
    blocks = []
    for service in services:
        path = os.path.join(template_dir, service + ".yml")
        if not os.path.exists(path):
            print(f"unknown service template: {service}", file=sys.stderr)
            return 2
        with open(path, encoding="utf-8") as f:
            blocks.append(f.read().rstrip("\n"))
    with open(output, "w", encoding="utf-8") as f:
        f.write("services:\n")
        for block in blocks:
            f.write(block)
            f.write("\n")
    os.chmod(output, 0o644)
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
