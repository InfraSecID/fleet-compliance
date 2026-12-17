import importlib.util
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location(
    "alertmanager_config", ROOT / "scripts" / "render-alertmanager-config.py"
)
renderer = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
SPEC.loader.exec_module(renderer)


class AlertmanagerConfigTests(unittest.TestCase):
    def test_renders_webhook_only_from_valid_http_url(self):
        source = (ROOT / "docker-compose/config/alertmanager/alertmanager.yml").read_text()
        rendered = renderer.render(source, "https://hooks.example.test/secret?token=a&b=c")
        self.assertIn('url: "https://hooks.example.test/secret?token=a&b=c"', rendered)
        self.assertNotIn("__WEBHOOK_CONFIG__", rendered)

    def test_disables_webhook_when_url_is_empty(self):
        source = (ROOT / "docker-compose/config/alertmanager/alertmanager.yml").read_text()
        rendered = renderer.render(source, "")
        self.assertIn("Webhook disabled", rendered)
        self.assertNotIn("webhook_configs:", rendered)

    def test_rejects_non_http_or_credential_bearing_url(self):
        source = (ROOT / "docker-compose/config/alertmanager/alertmanager.yml").read_text()
        for value in ("file:///etc/passwd", "https://user:pass@example.test/hook", "https://example.test/a\nbad"):
            with self.subTest(value=value), self.assertRaises(ValueError):
                renderer.render(source, value)

    def test_rewrites_container_template_path_for_host_mode(self):
        source = (ROOT / "docker-compose/config/alertmanager/alertmanager.yml").read_text()
        rendered = renderer.render(source, "", "/srv/fleet/templates")
        self.assertIn("/srv/fleet/templates/*.tmpl", rendered)
        self.assertNotIn("/etc/alertmanager/templates", rendered)


if __name__ == "__main__":
    unittest.main()
