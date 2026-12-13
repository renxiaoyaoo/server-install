import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "base" / "new-server-baseline.sh"


def merge_block() -> str:
    text = SCRIPT.read_text(encoding="utf-8")
    start = text.index("# BEGIN docker-daemon-merge")
    end = text.index("# END docker-daemon-merge")
    return text[start:end]


def run_merge(initial: dict | None) -> dict:
    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory) / "daemon.json"
        if initial is not None:
            path.write_text(json.dumps(initial), encoding="utf-8")
        env = dict(os.environ, DOCKER_DAEMON_JSON=str(path))
        result = subprocess.run(
            [sys.executable, "-c", merge_block()],
            env=env, capture_output=True, text=True, check=True,
        )
        assert result.stdout.strip() in {"changed", "unchanged"}
        return json.loads(path.read_text(encoding="utf-8"))


class DockerDaemonMergeTest(unittest.TestCase):
    def test_syslog_opts_are_dropped_when_switching_driver(self) -> None:
        cfg = run_merge({
            "log-driver": "syslog",
            "log-opts": {"syslog-address": "udp://127.0.0.1:514", "tag": "app"},
            "dns": ["1.1.1.1"],
        })
        self.assertEqual(cfg["log-driver"], "json-file")
        self.assertEqual(cfg["log-opts"], {"max-size": "10m", "max-file": "3"})
        self.assertEqual(cfg["dns"], ["1.1.1.1"])

    def test_json_file_compatible_opts_are_kept(self) -> None:
        cfg = run_merge({
            "log-driver": "json-file",
            "log-opts": {"compress": "true", "max-size": "50m", "syslog-address": "udp://x"},
        })
        self.assertEqual(
            cfg["log-opts"],
            {"compress": "true", "max-size": "10m", "max-file": "3"},
        )

    def test_missing_file_creates_baseline(self) -> None:
        cfg = run_merge(None)
        self.assertEqual(cfg["log-driver"], "json-file")
        self.assertEqual(cfg["log-opts"], {"max-size": "10m", "max-file": "3"})


if __name__ == "__main__":
    unittest.main()
