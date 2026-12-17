import importlib.util
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
from pathlib import Path
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location(
    "fleet_checker", ROOT / "compliance-checker" / "main.py"
)
checker = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
SPEC.loader.exec_module(checker)


class ComplianceCheckerTests(unittest.TestCase):
    def test_loads_twelve_unique_checks_with_fallback_yaml_parser(self):
        checks_path = ROOT / "compliance-checker" / "checks.yaml"
        config = checker._MiniYAML(checks_path.read_text(encoding="utf-8")).parse()
        checks = config["checks"]
        self.assertEqual(len(checks), 12)
        self.assertEqual(len({check["id"] for check in checks}), 12)
        self.assertEqual(checks[0]["cmd"].splitlines()[0], "if command -v sshd >/dev/null 2>&1; then")
        # YAML 1.1 membaca `no` tanpa kutip sebagai boolean False; nilai
        # pembanding harus tetap string "no" agar check SSH bisa pass.
        by_id = {check["id"]: check for check in checks}
        self.assertEqual(by_id["ssh_root_login"]["expect_equals"], "no")
        self.assertEqual(by_id["ssh_password_auth"]["expect_equals"], "no")

    def test_check_drift_marks_unverifiable_package_inventory(self):
        with patch.object(checker, "_installed_packages", return_value=None):
            with patch.object(checker, "_service_state", return_value=(True, True)):
                with patch.object(checker, "_run", return_value=(0, "2")):
                    drift = checker.check_drift(
                        {
                            "required_packages": ["curl"],
                            "required_services": ["ssh"],
                            "required_sysctl": {"kernel.randomize_va_space": "2"},
                        },
                        "node-a",
                    )

        self.assertEqual(drift[0]["item"], "pkg:inventory")
        self.assertIn("tidak dapat diverifikasi", drift[0]["detail"])

    def test_check_drift_detects_active_but_disabled_service(self):
        with patch.object(checker, "_installed_packages", return_value={"curl"}):
            with patch.object(checker, "_service_state", return_value=(True, False)):
                with patch.object(checker, "_run", return_value=(0, "2")):
                    drift = checker.check_drift(
                        {
                            "required_packages": ["curl"],
                            "required_services": ["ssh"],
                            "required_sysctl": {"kernel.randomize_va_space": "2"},
                        },
                        "node-a",
                    )

        self.assertEqual(drift, [
            {"item": "svc:ssh", "detail": "service aktif tetapi tidak enabled"}
        ])

    def test_render_metrics_escapes_labels_and_reports_clean_baseline_items(self):
        checker.render_metrics._all_items = ["pkg:curl", "sysctl:kernel.x"]
        rendered = checker.render_metrics(
            'node"a',
            [{"id": "ssh\nroot", "status": "pass", "severity": "high", "duration_ms": 3}],
            [{"item": "pkg:curl"}],
            1.0,
            123,
        )
        self.assertIn('node="node\\"a"', rendered)
        self.assertIn('check="ssh\\nroot"', rendered)
        self.assertIn('config_drift{node="node\\"a",item="pkg:curl"} 1', rendered)
        self.assertIn('config_drift{node="node\\"a",item="sysctl:kernel.x"} 0', rendered)

    def test_shadow_permissions_use_octal_subset_not_decimal_order(self):
        check = {
            "id": "shadow_perm",
            "type": "file_mode",
            "path": "/etc/shadow",
            "mode_max": 640,
        }
        with patch.object(checker, "_run", return_value=(0, "444")):
            world_readable = checker.run_check(check, "node-a")
        with patch.object(checker, "_run", return_value=(0, "600")):
            owner_only = checker.run_check(check, "node-a")
        with patch.object(checker, "_run", return_value=(0, "640")):
            owner_group_read = checker.run_check(check, "node-a")

        self.assertEqual(world_readable["status"], "fail")
        self.assertEqual(owner_only["status"], "pass")
        self.assertEqual(owner_group_read["status"], "pass")

    def test_state_dir_is_used_as_default_atomic_output_location(self):
        with tempfile.TemporaryDirectory() as tmp:
            checks = Path(tmp) / "checks.yml"
            checks.write_text(
                'checks:\n  - id: test_check\n    type: shell\n    cmd: "true"\n',
                encoding="utf-8",
            )
            state_dir = Path(tmp) / "node-state"
            with patch.object(checker, "_run", return_value=(0, "ok")):
                status = checker.main([
                    "--node", "node-a",
                    "--checks", str(checks),
                    "--state-dir", str(state_dir),
                ])
            metrics_file = state_dir / "textfile" / "compliance.prom"

            self.assertEqual(status, 0)
            self.assertTrue(metrics_file.is_file())
            self.assertIn('compliance_score{node="node-a"} 1.0000', metrics_file.read_text())
            # node_exporter (user non-root) harus bisa membaca metrics pada
            # mode system-scope di mana checker berjalan sebagai root.
            self.assertEqual(metrics_file.stat().st_mode & 0o777, 0o644)

    def test_missing_explicit_baseline_is_an_error_not_a_no_drift_result(self):
        with tempfile.TemporaryDirectory() as tmp:
            checks = Path(tmp) / "checks.yml"
            checks.write_text(
                'checks:\n  - id: test_check\n    type: shell\n    cmd: "true"\n',
                encoding="utf-8",
            )
            with self.assertRaises(FileNotFoundError):
                checker.main([
                    "--checks", str(checks),
                    "--baseline", str(Path(tmp) / "missing.yml"),
                    "--dry-run",
                ])

    def test_dry_run_stdout_contains_metrics_only(self):
        with tempfile.TemporaryDirectory() as tmp:
            checks = Path(tmp) / "checks.yml"
            checks.write_text(
                'checks:\n  - id: test_check\n    type: shell\n    cmd: "true"\n',
                encoding="utf-8",
            )
            stdout = StringIO()
            stderr = StringIO()
            with patch.object(checker, "_run", return_value=(0, "ok")):
                with redirect_stdout(stdout), redirect_stderr(stderr):
                    self.assertEqual(checker.main(["--checks", str(checks), "--dry-run"]), 0)

        self.assertIn("# HELP compliance_check", stdout.getvalue())
        self.assertNotIn("score=", stdout.getvalue())
        self.assertIn("score=", stderr.getvalue())


if __name__ == "__main__":
    unittest.main()
