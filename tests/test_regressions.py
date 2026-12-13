import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]

def module(name, path):
    spec = importlib.util.spec_from_file_location(name, ROOT / path)
    result = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(result)
    return result

publish = module('publish', 'adapters/sub.py')
assemble = module('assemble', 'lib/xray-assemble.py')
descriptor = module('descriptor', 'lib/descriptor.py')

class Regressions(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.runtime = Path(self.tmp.name) / 'runtime'
        self.runtime.mkdir()
        self.env = {**os.environ, 'PROXY_STACK_DIR': str(self.runtime)}

    def shell(self, script):
        return subprocess.run(['bash', '-c', '. "$1/lib/common.sh"; ' + script, '_', str(ROOT)],
                              env=self.env, text=True, capture_output=True)

    def write_env(self, values):
        (self.runtime / '.env').write_text(''.join(f'{k}={v}\n' for k, v in values.items()))

    def identity(self):
        return {'VLESS_UUID': '00000000-0000-4000-8000-000000000000',
                'REALITY_PRIVATE_KEY': 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
                'REALITY_PUBLIC_KEY': 'BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB',
                'REALITY_SHORT_ID': '0123456789abcdef', 'REALITY_TARGET': 'example.com:443',
                'REALITY_SERVER_NAME': 'example.com', 'VLESS_REALITY_PORT': '1443',
                'REALITY_FALLBACK_UPLOAD_BPS': '8000', 'REALITY_FALLBACK_DOWNLOAD_BPS': '12000'}

    def test_legacy_rejected_without_touching_files(self):
        self.write_env({'XRAY_CONFIG_PATH': '/etc/xray', 'ISP_EGRESS_ENABLED': 'true'})
        (self.runtime / 'compose.yml').write_text('legacy-compose')
        before = {p.name: p.read_bytes() for p in self.runtime.iterdir()}
        result = self.shell('ensure_runtime_dir')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(before, {p.name: p.read_bytes() for p in self.runtime.iterdir()})

    def test_mismatched_config_path_rejected(self):
        self.write_env({'PROXY_SERVICES': 'xray', 'XRAY_CONFIG_PATH': '/etc/xray'})
        self.assertNotEqual(self.shell('ensure_runtime_dir').returncode, 0)

    def test_default_verify_empty_is_read_only(self):
        result = subprocess.run(['bash', str(ROOT / 'steps/verify.sh')], env=self.env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(list(self.runtime.iterdir()), [])

    def test_unknown_or_absent_verify_fails(self):
        for item in ['typo', 'xray', 'egress']:
            result = subprocess.run(['bash', str(ROOT / 'steps/verify.sh'), '--only', item], env=self.env, capture_output=True)
            self.assertNotEqual(result.returncode, 0)

    def test_generated_identity_and_limits_survive_repeat(self):
        self.write_env(self.identity())
        a = self.shell('ensure_reality_identity')
        before = (self.runtime / '.env').read_bytes()
        b = self.shell('ensure_reality_identity')
        self.assertEqual((a.returncode, b.returncode), (0, 0), a.stderr + b.stderr)
        self.assertEqual(before, (self.runtime / '.env').read_bytes())

    def test_new_limits_persist(self):
        values = self.identity()
        del values['REALITY_FALLBACK_UPLOAD_BPS']; del values['REALITY_FALLBACK_DOWNLOAD_BPS']
        self.write_env(values)
        self.assertEqual(self.shell('ensure_reality_identity').returncode, 0)
        first = descriptor.read_env(self.runtime / '.env')
        self.assertEqual(self.shell('ensure_reality_identity').returncode, 0)
        self.assertEqual(first, descriptor.read_env(self.runtime / '.env'))
        self.assertTrue(6144 <= int(first['REALITY_FALLBACK_UPLOAD_BPS']) <= 14336)

    def test_candidate_does_not_overwrite_live(self):
        self.write_env(self.identity())
        xray = self.runtime / 'xray'; xray.mkdir()
        (xray / 'config.json').write_text('old config')
        assemble.main(['assemble', str(self.runtime / '.env'), str(xray), '--candidate'])
        self.assertEqual((xray / 'config.json').read_text(), 'old config')
        new = json.loads((xray / 'config.json.candidate').read_text())
        self.assertEqual(new['inbounds'][0]['port'], 1443)
        self.assertEqual(new['inbounds'][0]['streamSettings']['realitySettings']['limitFallbackUpload']['bytesPerSec'], 8000)

    def test_missing_egress_route_fails_closed(self):
        values = self.identity(); values['EGRESS_JP_HIGH_UUID'] = '11111111-1111-4111-8111-111111111111'
        self.write_env(values)
        xray = self.runtime / 'xray'; xray.mkdir()
        with self.assertRaisesRegex(SystemExit, 'refusing direct fallback'):
            assemble.main(['assemble', str(self.runtime / '.env'), str(xray)])
        self.assertFalse((xray / 'config.json').exists())

    def test_hysteria_only_descriptor_and_publish(self):
        self.write_env({'PROXY_SERVICES': 'hysteria2', 'HYSTERIA2_PORT': '2443', 'HYSTERIA2_PASSWORD': 'dummy-"-password', 'HYSTERIA2_HOST': 'direct.example.com'})
        output = self.runtime / 'node-jp-std.json'
        descriptor.main(['descriptor', str(self.runtime / '.env'), str(output), 'jp-std', 'jp', 'std', 'proxy.example.com', '192.0.2.1'])
        data = json.loads(output.read_text())
        entries, secrets = publish.entries_for(data)
        self.assertEqual([e['kind'] for e in entries], ['hysteria2'])
        self.assertEqual(entries[0]['port'], '2443')
        self.assertEqual(entries[0]['host'], 'direct.example.com')
        self.assertEqual(secrets['JP_STD_HYSTERIA2_PASSWORD'], 'dummy-"-password')
        self.assertEqual(output.stat().st_mode & 0o777, 0o600)

    def test_region_does_not_share_short_id(self):
        data = {'name': 'jp-high', 'region': 'jp', 'kind': 'high', 'host': 'one.example.com', 'port': 1443,
                'uuid': 'dummy-a', 'reality_short_id': 'aaaaaaaaaaaaaaaa', 'reality_public_key': 'dummy', 'reality_server_name': 'example.com'}
        a, sa = publish.entries_for(data)
        b, sb = publish.entries_for({**data, 'name': 'jp-low', 'host': 'two.example.com', 'reality_short_id': 'bbbbbbbbbbbbbbbb'})
        self.assertFalse(set(sa) & set(sb))
        self.assertEqual(a[0]['port'], '1443')

    def test_explicit_server_does_not_read_stale_local_descriptor(self):
        (self.runtime / 'node-jp-high.json').write_text('{"name":"stale"}')
        def fake_scp(cmd):
            Path(cmd[-1]).write_text('{"name":"remote"}')
        with patch.object(publish, 'run', side_effect=fake_scp):
            self.assertEqual(publish.fetch_descriptor('jp-high', 'test-server', str(self.runtime))['name'], 'remote')

    def test_install_repeat_and_egress_lifecycle_with_fake_host_tools(self):
        values = self.identity()
        values.update(SERVER_HOST='proxy.example.com', XRAY_CONFIG_PATH=str(self.runtime / 'xray'))
        self.write_env(values)
        bin_dir = Path(self.tmp.name) / 'fake-bin'; bin_dir.mkdir()
        log = Path(self.tmp.name) / 'host-actions.log'
        scripts = {
            'sudo': 'case "$1" in cat) shift; exec /bin/cat "$@";; chmod) shift; exec /bin/chmod "$@";; esac\nexit 0',
            'docker': 'echo "docker $*" >> "$ACTION_LOG"\ncase "$1" in inspect) case "$3" in *Health*) echo healthy;; *) echo running;; esac;; ps) echo xray;; esac\nexit 0',
            'curl': 'echo 192.0.2.1', 'vnstat': 'exit 0', 'systemctl': 'exit 0',
            'sysctl': 'case "$*" in *tcp_congestion_control*) echo bbr;; *default_qdisc*) echo fq;; esac',
            'ufw': 'exit 0', 'ss': 'echo "LISTEN 0 0 0.0.0.0:1443 *:*"',
        }
        for name, script in scripts.items():
            file = bin_dir / name; file.write_text('#!/bin/sh\n' + script + '\n'); file.chmod(0o755)
        env = {**self.env, 'PATH': str(bin_dir) + ':' + os.environ['PATH'],
               'TRAFFIC_INTERFACE': 'lo', 'ACTION_LOG': str(log)}
        def command(*args, installed=False):
            cli = self.runtime / 'server-install/server-install' if installed else ROOT / 'server-install'
            result = subprocess.run(['bash', str(cli), *args], env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        command('install', 'proxy-plain', '--xray', '--name', 'jp-std')
        before = descriptor.read_env(self.runtime / '.env')
        command('install', 'proxy-plain', '--xray', '--name', 'jp-std', installed=True)
        self.assertEqual(before, descriptor.read_env(self.runtime / '.env'))
        command('install', 'egress-socks', '--name', 'jp-high', '--address', '127.0.0.1', '--port', '1080', installed=True)
        self.assertTrue((self.runtime / 'node-jp-high.json').exists())
        command('remove', 'egress', '--name', 'jp-high', installed=True)
        self.assertFalse((self.runtime / 'node-jp-high.json').exists())
        cfg = json.loads((self.runtime / 'xray/config.json').read_text())
        self.assertEqual(len(cfg['inbounds'][0]['settings']['clients']), 1)
        self.assertEqual([o['tag'] for o in cfg['outbounds']], ['direct', 'block'])
        actions = log.read_text()
        self.assertIn('up -d --force-recreate xray', actions)
        self.assertNotIn('pull hysteria2', actions)

    def test_remove_proxy_plain_lifecycle_with_fake_host_tools(self):
        values = self.identity()
        values.update(SERVER_HOST='proxy.example.com', XRAY_CONFIG_PATH=str(self.runtime / 'xray'))
        self.write_env(values)
        bin_dir = Path(self.tmp.name) / 'fake-bin'; bin_dir.mkdir()
        log = Path(self.tmp.name) / 'host-actions.log'
        scripts = {
            'sudo': 'case "$1" in cat) shift; exec /bin/cat "$@";; chmod) shift; exec /bin/chmod "$@";; esac\nexit 0',
            'docker': 'echo "docker $*" >> "$ACTION_LOG"\ncase "$*" in *x25519*) echo "PrivateKey: AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"; echo "Password (PublicKey): BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB"; exit 0;; esac\ncase "$1" in inspect) case "$3" in *Health*) echo healthy;; *) echo running;; esac;; ps) echo xray;; esac\nexit 0',
            'curl': 'echo 192.0.2.1', 'vnstat': 'exit 0', 'systemctl': 'exit 0',
            'sysctl': 'case "$*" in *tcp_congestion_control*) echo bbr;; *default_qdisc*) echo fq;; esac',
            'ufw': 'exit 0', 'ss': 'echo "LISTEN 0 0 0.0.0.0:1443 *:*"; echo "LISTEN 0 0 0.0.0.0:443 *:*"',
        }
        for name, script in scripts.items():
            file = bin_dir / name; file.write_text('#!/bin/sh\n' + script + '\n'); file.chmod(0o755)
        env = {**self.env, 'PATH': str(bin_dir) + ':' + os.environ['PATH'],
               'TRAFFIC_INTERFACE': 'lo', 'ACTION_LOG': str(log)}
        def command(*args, expect=0):
            result = subprocess.run(['bash', str(ROOT / 'server-install'), *args],
                                    env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, expect, result.stdout + result.stderr)
            return result
        command('install', 'proxy-plain', '--xray', '--name', 'jp-std')
        self.assertTrue((self.runtime / 'node-jp-std.json').exists())
        command('install', 'egress-socks', '--name', 'jp-high', '--address', '127.0.0.1', '--port', '1080')
        refused = command('remove', 'proxy-plain', '--xray', '--name', 'jp-std', expect=1)
        self.assertIn('egress lines still installed', refused.stderr)
        command('remove', 'egress', '--name', 'jp-high')
        command('remove', 'proxy-plain', '--xray', '--name', 'jp-std')
        self.assertFalse((self.runtime / 'node-jp-std.json').exists())
        self.assertFalse((self.runtime / 'xray').exists())
        after = descriptor.read_env(self.runtime / '.env')
        for key in ['VLESS_UUID', 'REALITY_PRIVATE_KEY', 'REALITY_PUBLIC_KEY',
                    'REALITY_SHORT_ID', 'XRAY_CONFIG_PATH']:
            self.assertNotIn(key, after)
        self.assertEqual(after.get('PROXY_SERVICES', ''), '')
        self.assertIn('rm -sf xray', log.read_text())
        self.assertFalse((self.runtime / 'compose.yml').exists())
        # Reinstall after full removal must not trip the legacy guard.
        # Identity keys were deleted, so a fresh Reality target is required.
        command('install', 'proxy-plain', '--xray', '--name', 'jp-std',
                '--reality-target', 'example.org')
        self.assertTrue((self.runtime / 'node-jp-std.json').exists())

    def test_default_verify_enumerates_lines(self):
        self.write_env({'PROXY_SERVICES': '', 'EGRESS_JP_HIGH_PROTOCOL': 'socks',
                        'EGRESS_JP_HIGH_ADDRESS': '127.0.0.1', 'EGRESS_JP_HIGH_PORT': '1080',
                        'EGRESS_JP_LOW_PROTOCOL': 'https', 'EGRESS_JP_LOW_ADDRESS': '127.0.0.1',
                        'EGRESS_JP_LOW_PORT': '1081'})
        for sub in ['outbounds', 'routing']:
            folder = self.runtime / 'xray' / sub; folder.mkdir(parents=True)
            for name in ['jp-high', 'jp-low']: (folder / (name + '.json')).write_text('{}')
        bin_dir = Path(self.tmp.name) / 'bin'; bin_dir.mkdir()
        for name, script in {'docker': 'exit 0', 'curl': 'echo 192.0.2.1',
                             'warp-cli': 'echo Connected'}.items():
            file = bin_dir / name; file.write_text('#!/bin/sh\n' + script + '\n'); file.chmod(0o755)
        env = {**self.env, 'PATH': str(bin_dir) + ':' + os.environ['PATH']}
        result = subprocess.run(['bash', str(ROOT / 'steps/verify.sh')], env=env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('OK: egress jp-high', result.stdout)
        self.assertIn('OK: egress jp-low', result.stdout)

    def test_publish_requires_explicit_adapter(self):
        env = {**self.env}; env.pop('SERVER_INSTALL_PUBLISH_ADAPTER', None)
        r = subprocess.run(['bash', str(ROOT / 'server-install'), 'publish', 'jp-high'], env=env, capture_output=True, text=True)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn('SERVER_INSTALL_PUBLISH_ADAPTER', r.stderr)

    def test_self_install_from_installed_tree_is_noop(self):
        result = self.shell('RUNTIME_DIR="$(dirname "$REPO_ROOT")"; REPO_ROOT="$RUNTIME_DIR/server-install"; self_install')
        self.assertEqual(result.returncode, 0, result.stderr)

if __name__ == '__main__':
    unittest.main()
