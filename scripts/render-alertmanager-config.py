#!/usr/bin/env python3
"""Render the ignored Alertmanager config using an optional webhook URL.

Kenapa render (bukan config statis):
  - URL webhook = rahasia -> hanya boleh ada di .env (gitignored).
  - Alertmanager tidak mendukung ekspansi env var, jadi config dirender.
  - Mode Docker memakai path template di dalam container; mode rootless
    memakai path absolut di repo -> parameter --templates-path.
"""

from __future__ import annotations

import argparse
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
DEFAULT_TEMPLATES_PATH = "/etc/alertmanager/templates"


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


def render(template: str, webhook_url: str, templates_path: str = DEFAULT_TEMPLATES_PATH) -> str:
    if webhook_url:
        parsed = urlparse(webhook_url)
        if parsed.scheme not in ("http", "https") or not parsed.hostname:
            raise ValueError("ALERTMANAGER_WEBHOOK_URL harus URL http(s) absolut")
        if parsed.username or parsed.password or any(ch in webhook_url for ch in "\r\n"):
            raise ValueError("URL webhook tidak boleh berisi user/password atau newline")
        config = (
            "    webhook_configs:\n"
            "      - url: %s\n"
            "        send_resolved: true\n"
            "        max_alerts: 0\n"
            "    # Template dipakai receiver yang mendukung text/html (email/slack).\n"
            "    # Webhook mengirim JSON mentah; template di bawah tetap dimuat agar\n"
            "    # mudah ditambah receiver lain.\n"
            % json.dumps(webhook_url)
        )
    else:
        config = "    # Webhook nonaktif; isi ALERTMANAGER_WEBHOOK_URL di .env"
    marker = "    #__WEBHOOK_CONFIG__"
    if marker not in template:
        raise ValueError("placeholder webhook tidak ditemukan")
    rendered = template.replace(marker, config)
    # Path template harus menunjuk direktori nyata (container vs host rootless).
    rendered = rendered.replace(DEFAULT_TEMPLATES_PATH, templates_path)
    return rendered


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--templates-path",
        default=os.environ.get("ALERTMANAGER_TEMPLATES_PATH", DEFAULT_TEMPLATES_PATH),
        help="path direktori templates (default: %(default)s)",
    )
    parser.add_argument("--output", default=str(OUTPUT))
    args = parser.parse_args(argv)
    output = Path(args.output)
    try:
        env = read_env_file(ENV_FILE)
        webhook = os.environ.get("ALERTMANAGER_WEBHOOK_URL", env.get("ALERTMANAGER_WEBHOOK_URL", ""))
        rendered = render(
            TEMPLATE.read_text(encoding="utf-8"), webhook, args.templates_path
        )
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(rendered, encoding="utf-8")
        output.chmod(0o600)
    except (OSError, ValueError) as exc:
        print("render-alertmanager-config: %s" % exc, file=sys.stderr)
        return 1
    print("Rendered %s" % output.relative_to(ROOT) if output.is_relative_to(ROOT) else "Rendered %s" % output)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
