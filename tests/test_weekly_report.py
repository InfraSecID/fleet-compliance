import importlib.util
import json
from pathlib import Path
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("weekly_report", ROOT / "scripts" / "weekly-report.py")
report = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
SPEC.loader.exec_module(report)


class WeeklyReportTests(unittest.TestCase):
    def test_build_report_aggregates_node_scores_and_repeated_failures(self):
        responses = [
            [
                {"metric": {"node": "fleet-web-01"}, "values": [[1, "0.5"], [2, "1"]]},
                {"metric": {"node": "fleet-db-01"}, "values": [[1, "1"]]},
            ],
            [
                {
                    "metric": {"node": "fleet-web-01", "check": "ssh_root_login"},
                    "values": [[1, "0"], [2, "0"]],
                }
            ],
        ]
        with patch.object(report, "query_range", side_effect=responses):
            html = report.build_report("http://prometheus.local", now=report.dt.datetime.now(report.dt.timezone.utc))

        self.assertIn("fleet-web-01", html)
        self.assertIn("75.0%", html)
        self.assertIn("ssh_root_login", html)
        self.assertIn("2</td>", html)

    def test_rejects_unreasonable_time_range(self):
        with self.assertRaises(ValueError):
            report.build_report("http://prometheus.local", days=0)


if __name__ == "__main__":
    unittest.main()
