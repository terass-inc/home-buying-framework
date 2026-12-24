"""WAF の手順（scripts/hbf_mcp/waf.sh）のテスト。既定では表示だけで、gcloud を一度も呼ばないこと。

課金が発生する操作を、うっかり実行しないための確認。実行: python3 -m unittest discover -s scripts/tests
"""
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "hbf_mcp" / "waf.sh"


@unittest.skipUnless(shutil.which("bash"), "bash が無い")
class TestWafScript(unittest.TestCase):
    def _run(self, *args, env=None):
        with tempfile.TemporaryDirectory() as d:
            marker = Path(d) / "called"
            fake = Path(d) / "gcloud"  # 呼ばれたら印を残す偽の gcloud
            fake.write_text(f"#!/bin/sh\ntouch {marker}\n")
            fake.chmod(0o755)
            e = {**os.environ, "PATH": f"{d}:{os.environ['PATH']}", **(env or {})}
            e.pop("APPLY", None)
            p = subprocess.run(["bash", str(SCRIPT), *args], capture_output=True, text=True, env=e)
            return p, marker.exists()

    def test_dry_run_by_default(self):
        p, called = self._run()
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertFalse(called, "既定（表示だけ）で gcloud が呼ばれた")
        self.assertIn("security-policies create hbf-mcp-waf", p.stdout)
        self.assertIn("rate-based-ban", p.stdout)
        self.assertIn("表示だけ", p.stdout)

    def test_sqli_xss_start_in_preview(self):
        p, _ = self._run("policy")
        for line in p.stdout.splitlines():
            if "sqli-v33" in line or "xss-v33" in line:
                self.assertIn("--preview", line)

    def test_only_public_paths_reach_cloud_run(self):
        p, _ = self._run("lb")
        rules = next(l for l in p.stdout.splitlines() if "backend-service-path-rules" in l)
        for path in ("/mcp/home-buying", "/ai/home-buying", "/go/home-buying/\\*"):
            self.assertIn(path, rules)

    def test_unknown_step_fails(self):
        p, called = self._run("delete")
        self.assertEqual(p.returncode, 2)
        self.assertFalse(called)


if __name__ == "__main__":
    unittest.main()
