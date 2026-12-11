#!/usr/bin/env python3
"""Per-key .env editing: get / set / del one key, keep the rest intact.

Usage: envfile.py get KEY FILE
       envfile.py set KEY VALUE FILE
       envfile.py del KEY FILE
       envfile.py export FILE

Values are written verbatim (no quoting, no shell expansion). A missing file
is created with mode 600 on set. Existing keys keep their position; a new key
is appended. Comments and blank lines are preserved.

`export` prints `export KEY='value'` lines with shell-safe quoting, so a
caller can `eval` them instead of sourcing the raw .env file (a sourced
value containing $(...), backticks, or ; would be executed).
"""
import os
import sys


def read_lines(path):
    if not os.path.exists(path):
        return []
    with open(path, encoding="utf-8") as f:
        return f.read().splitlines()


def write_lines(path, lines):
    with open(path, "w", encoding="utf-8") as f:
        f.write("\n".join(lines))
        if lines:
            f.write("\n")
    os.chmod(path, 0o600)


def find_key(lines, key):
    prefix = key + "="
    for i, line in enumerate(lines):
        if line.startswith(prefix):
            return i
    return -1


def main(argv):
    if len(argv) < 3:
        print(__doc__, file=sys.stderr)
        return 2
    if argv[1] == "export":
        if len(argv) != 3:
            print("export needs exactly one file", file=sys.stderr)
            return 2
        import shlex
        out = []
        for line in read_lines(argv[2]):
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, value = line.split("=", 1)
            key = key.strip()
            if not key:
                continue
            out.append(f"export {key}={shlex.quote(value.strip())}")
        print("\n".join(out))
        return 0
    if len(argv) < 4:
        print(__doc__, file=sys.stderr)
        return 2
    cmd, key = argv[1], argv[2]
    if cmd in ("get", "del"):
        path = argv[3]
    elif cmd == "set":
        if len(argv) < 5:
            print("set needs a value and a file", file=sys.stderr)
            return 2
        value, path = argv[3], argv[4]
    else:
        print(f"unknown command: {cmd}", file=sys.stderr)
        return 2
    if cmd == "get":
        lines = read_lines(path)
        idx = find_key(lines, key)
        if idx < 0:
            return 0
        print(lines[idx][len(key) + 1:], end="")
        return 0
    if cmd == "set":
        if "\n" in value or "\r" in value:
            print("value must not contain a newline", file=sys.stderr)
            return 2
        lines = read_lines(path)
        idx = find_key(lines, key)
        if idx < 0:
            lines.append(f"{key}={value}")
        else:
            lines[idx] = f"{key}={value}"
        write_lines(path, lines)
        return 0
    if cmd == "del":
        lines = read_lines(path)
        idx = find_key(lines, key)
        if idx >= 0:
            del lines[idx]
            write_lines(path, lines)
        return 0
    return 2


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
