import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch


spec = importlib.util.spec_from_file_location("diagnostic_agent", Path(__file__).resolve().parents[1] / "sbagent.py")
agent = importlib.util.module_from_spec(spec)
spec.loader.exec_module(agent)


class LocalDiagnostics(unittest.TestCase):
    def test_evidence_and_redaction(self):
        conf = {"port": 18080, "token": "private-test-token", "perms": []}
        probes = {
            "systemctl": (0, "active"),
            "ss": (0, "LISTEN 0 128 127.0.0.1:18080 0.0.0.0:*"),
            "timedatectl": (0, "yes"),
        }
        entries = [{"time": agent.fmt_ts(time.time()), "ip": "192.0.2.50", "action": "-", "ok": False,
                    "error": "认证失败过多，封禁60分钟"}]
        with patch.object(agent, "load_json", return_value=conf), \
                patch.object(agent, "has", side_effect=lambda name: name in probes), \
                patch.object(agent, "runs", side_effect=lambda cmd, **kw: probes[cmd[0]]) as run, \
                patch.object(agent, "api_log_read", return_value={"entries": entries}):
            result = agent.api_diagnose()
        self.assertEqual([s["state"] for s in result["stages"]], ["pass", "warn", "pass", "pass", "pass", "warn"])
        self.assertIn("未授予read", result["summary"])
        self.assertIn("1次认证封禁", result["summary"])
        for private in (conf["token"], "192.0.2.50", "127.0.0.1", "18080"):
            self.assertNotIn(private, json.dumps(result))
        self.assertEqual([call.args[0] for call in run.call_args_list], [
            ["systemctl", "is-active", "sbagent"], ["ss", "-H", "-ltn"],
            ["timedatectl", "show", "--property=NTPSynchronized", "--value"]])

    def test_missing_evidence_is_unknown(self):
        with patch.object(agent, "load_json", return_value=None), patch.object(agent, "has", return_value=False), \
                patch.object(agent, "api_log_read", return_value={"entries": []}):
            result = agent.api_diagnose()
        self.assertEqual(result["stages"][0]["state"], "warn")
        self.assertTrue(all(s["state"] == "unknown" for s in result["stages"][1:]))
        self.assertIn("未取得可靠的时间同步证据", result["summary"])

    def test_cli_is_read_only_and_local_only(self):
        with tempfile.TemporaryDirectory() as directory:
            conf = Path(directory) / "sbapi.json"
            conf.write_text(json.dumps({"port": 18080, "token": "private-cli-token", "perms": ["read"]}))
            before = conf.read_bytes()
            env = dict(os.environ, SB_DIR=directory, PATH="", PYTHONIOENCODING="utf-8")
            result = subprocess.run([sys.executable, str(Path(agent.__file__)), "apidiagnose"],
                                    env=env, capture_output=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("VPS本机接入自检", result.stdout.decode("utf-8"))
            self.assertNotIn(b"private-cli-token", result.stdout)
            self.assertEqual(conf.read_bytes(), before)
            self.assertEqual(sorted(os.listdir(directory)), ["sbapi.json"])
        self.assertNotIn("apidiagnose", agent.ACTIONS)


if __name__ == "__main__":
    unittest.main()
