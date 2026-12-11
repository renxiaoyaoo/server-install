#!/bin/bash
# Xray host traffic accounting; preserve the first successful baseline.
set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"
ensure_runtime_dir
if ! command -v vnstat >/dev/null 2>&1; then
    sudo apt-get update
    sudo apt-get install -y vnstat
fi
iface="${TRAFFIC_INTERFACE:-$(env_get TRAFFIC_INTERFACE)}"
if [[ -z "$iface" ]]; then
    iface="$(ip -j route show default | python3 -c 'import json,sys; routes=json.load(sys.stdin); print(routes[0]["dev"] if routes else "")')"
fi
[[ "$iface" =~ ^[a-zA-Z0-9_.:-]+$ && -d "/sys/class/net/$iface" ]] || die "set TRAFFIC_INTERFACE to the uplink interface"
sudo systemctl enable --now vnstat
if ! vnstat -i "$iface" --json >/dev/null 2>&1; then
    sudo vnstat --add -i "$iface"
    sudo systemctl restart vnstat
fi
vnstat -i "$iface" -d >/dev/null
vnstat -i "$iface" -m >/dev/null
env_set TRAFFIC_INTERFACE "$iface"
python3 - "$RUNTIME_DIR/traffic-baseline.json" "$iface" <<'PY'
import datetime, json, os, pathlib, sys
path, iface = pathlib.Path(sys.argv[1]), sys.argv[2]
if not path.exists():
    base = pathlib.Path('/sys/class/net') / iface / 'statistics'
    data = {'interface': iface, 'recorded_at': datetime.datetime.now(datetime.timezone.utc).isoformat(),
            'rx_bytes': int((base / 'rx_bytes').read_text()), 'tx_bytes': int((base / 'tx_bytes').read_text())}
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, 'w') as f:
        json.dump(data, f)
        f.write('\n')
PY
log_info "Host traffic monitoring ready"
