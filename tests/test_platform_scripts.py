import os
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


class PlatformScriptTests(unittest.TestCase):
    def test_setup_scripts_expose_help(self):
        for script in ("setup-host.sh", "setup-wsl.sh"):
            proc = subprocess.run(
                [str(ROOT / "scripts" / script), "--help"],
                capture_output=True,
                text=True,
                timeout=10,
            )
            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertIn("Usage", proc.stdout)

    def test_setup_host_check_reports_platform_and_fs(self):
        proc = subprocess.run(
            [str(ROOT / "scripts" / "setup-host.sh"), "--check"],
            capture_output=True,
            text=True,
            timeout=30,
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("Platform", proc.stdout)
        self.assertIn("repository filesystem", proc.stdout)
        self.assertIn("Prerequisites", proc.stdout)

    def test_setup_wsl_apply_preserves_existing_conf_and_is_idempotent(self):
        with tempfile.TemporaryDirectory() as tmp:
            conf = Path(tmp) / "wsl.conf"
            original = (
                "[network]\n"
                "generateResolvConf = false\n"
                "\n"
                "[boot]\n"
                "# komentar lama\n"
                "systemd=false\n"
            )
            conf.write_text(original, encoding="utf-8")
            env = os.environ.copy()
            env.update(
                {
                    "WSL_DISTRO_NAME": "Ubuntu",
                    "WSL_INTEROP": "/run/WSL/1_interop",
                    "FLEET_WSL_CONF": str(conf),
                    "SUDO_USER": "root",
                }
            )
            for _ in range(2):
                proc = subprocess.run(
                    [str(ROOT / "scripts" / "setup-wsl.sh"), "--apply"],
                    env=env,
                    capture_output=True,
                    text=True,
                    timeout=30,
                )
                self.assertEqual(proc.returncode, 0, proc.stderr)
            text = conf.read_text(encoding="utf-8")
            self.assertIn("[network]", text)
            self.assertIn("generateResolvConf = false", text)
            self.assertIn("# komentar lama", text)
            self.assertEqual(text.count("[boot]"), 1)
            self.assertEqual(text.count("systemd=true"), 1)
            self.assertNotIn("systemd=false", text)
            backup = Path(str(conf) + ".fleet-bak")
            self.assertEqual(backup.read_text(encoding="utf-8"), original)


if __name__ == "__main__":
    unittest.main()
