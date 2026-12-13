#!/usr/bin/env python3
"""Render the ignored Alertmanager config using an optional webhook URL."""

from __future__ import annotations

import json
import os
from pathlib import Path
import re
import sys
from urllib.parse import urlparse


ROOT = Path(__file__).resolve().parents[1]
TEMPLATE = ROOT / "docker-compose" / "config" / "alertmanager" / "alertmanager.yml"
ENV_FILE = ROOT / ".env"
OUTPUT = ROOT / ".local" / "alertmanager.yml"
KEY_PATTERN = re.compile(r"^[A-Z][A-Z0-9_]*$")


def read_env_file(path: Path) -> dict[str, str]:
    values: dict[str, str] = {}
    if not path.exists():
        return values
    for line_number, raw in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        key, separator, value = line.partition("=")
        if not separator or not KEY_PATTERN.fullmatch(key.strip()):
            raise ValueError("format .env tidak valid pada baris %d" % line_number)
        value = value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in ("'", '"'):
            value = value[1:-1]
        values[key.strip()] = value
    return values


def render(template: str, webhook_url: str) -> str:
    if webhook_url:
        parsed = urlparse(webhook_url)
        if parsed.scheme not in ("http", "https") or not parsed.hostname:
            raise ValueError("ALERTMANAGER_WEBHOOK_URL harus URL http(s) absolut")
        if parsed.username or parsed.password or any(ch in webhook_url for ch in "\r\n"):
            raise ValueError("URL webhook tidak boleh berisi user/password atau newline")
        config = "    webhook_configs:\n      - url: %s\n        send_resolved: true" % json.dumps(webhook_url)
    else:
        config = "    # Webhook nonaktif; isi ALERTMANAGER_WEBHOOK_URL di .env"
    marker = "    #__WEBHOOK_CONFIG__"
    if marker not in template:
        raise ValueError("placeholder webhook tidak ditemukan")
    return template.replace(marker, config)


def main() -> int:
    try:
        env = read_env_file(ENV_FILE)
        webhook = os.environ.get("ALERTMANAGER_WEBHOOK_URL", env.get("ALERTMANAGER_WEBHOOK_URL", ""))
        rendered = render(TEMPLATE.read_text(encoding="utf-8"), webhook)
        OUTPUT.parent.mkdir(parents=True, exist_ok=True)
        OUTPUT.write_text(rendered, encoding="utf-8")
        OUTPUT.chmod(0o600)
    except (OSError, ValueError) as exc:
        print("render-alertmanager-config: %s" % exc, file=sys.stderr)
        return 1
    print("Rendered %s" % OUTPUT.relative_to(ROOT))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
