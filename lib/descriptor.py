#!/usr/bin/env python3
"""Write a private versioned descriptor from managed state, without shell expansion."""
import json
import os
import pathlib
import sys


def read_env(path):
    env = {}
    for line in pathlib.Path(path).read_text().splitlines():
        if line and not line.startswith('#') and '=' in line:
            key, value = line.split('=', 1)
            env[key.strip()] = value.strip()
    return env


def main(argv):
    env_file, output, name, region, kind, host, exit_ip = argv[1:8]
    env = read_env(env_file)
    services = env.get('PROXY_SERVICES', '').split()
    prefix = 'VLESS' if kind == 'std' else 'EGRESS_' + name.upper().replace('-', '_')
    data = {'schema_version': 1, 'name': name, 'region': region, 'kind': kind,
            'host': host, 'exit_ip': exit_ip}
    if 'xray' in services:
        data.update(protocol='vless', port=int(env.get('VLESS_REALITY_PORT', '443')),
                    uuid=env.get(prefix + '_UUID', ''),
                    reality_public_key=env.get('REALITY_PUBLIC_KEY', ''),
                    reality_short_id=env.get('REALITY_SHORT_ID', ''),
                    reality_server_name=env.get('REALITY_SERVER_NAME', ''))
    if kind == 'std':
        if 'hysteria2' in services:
            data['hysteria2'] = {'host': env.get('HYSTERIA2_HOST', host), 'port': int(env['HYSTERIA2_PORT']), 'password': env['HYSTERIA2_PASSWORD']}
        if 'trojan-go' in services:
            data['trojan_go'] = {'host': env.get('TROJAN_GO_HOST', host), 'port': int(env['TROJAN_GO_PORT']), 'password': env['TROJAN_GO_PASSWORD'], 'ws_path': env['TROJAN_GO_WS_PATH']}
        if 'gost-warp' in services:
            data['gost_warp'] = {'host': env.get('GOST_WARP_HOST', host), 'port': int(env['GOST_WARP_PORT']), 'username': env['GOST_WARP_USERNAME'], 'password': env['GOST_WARP_PASSWORD'], 'ws_path': env['GOST_WARP_WS_PATH']}
    else:
        data['upstream'] = {'protocol': env[prefix + '_PROTOCOL'], 'address': env[prefix + '_ADDRESS'],
                            'port': int(env[prefix + '_PORT']), 'tls': env[prefix + '_TLS'] == 'true'}
    tmp = output + '.tmp'
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, 'w') as f:
        json.dump(data, f, indent=2)
        f.write('\n')
    os.chmod(tmp, 0o600)
    os.replace(tmp, output)


if __name__ == '__main__':
    main(sys.argv)
