#!/usr/bin/env python3
"""Generate a small weekly HTML compliance report from the Prometheus API."""

from __future__ import annotations

import argparse
import datetime as dt
import html
import json
import os
from pathlib import Path
import sys
from urllib.error import HTTPError, URLError
from urllib.parse import urlencode
from urllib.request import urlopen


ROOT = Path(__file__).resolve().parents[1]


def query_range(base_url: str, query: str, start: int, end: int, step: str) -> list:
    endpoint = base_url.rstrip("/") + "/api/v1/query_range?" + urlencode(
        {"query": query, "start": start, "end": end, "step": step}
    )
    try:
        with urlopen(endpoint, timeout=20) as response:
            payload = json.loads(response.read().decode("utf-8"))
    except (HTTPError, URLError, TimeoutError, json.JSONDecodeError) as exc:
        raise RuntimeError("Prometheus query failed: %s" % exc) from exc
    if payload.get("status") != "success":
        raise RuntimeError("Prometheus menolak query: %s" % payload.get("error", "unknown error"))
    return payload.get("data", {}).get("result", [])


def _sample_values(result: dict) -> list[float]:
    values = result.get("values", [])
    output = []
    for sample in values:
        try:
            output.append(float(sample[1]))
        except (IndexError, TypeError, ValueError):
            continue
    return output


def build_report(base_url: str, days: int = 7, now: dt.datetime | None = None) -> str:
    if not 1 <= days <= 90:
        raise ValueError("days must be between 1 and 90")
    now = now or dt.datetime.now(dt.timezone.utc)
    end = int(now.timestamp())
    start = end - days * 24 * 60 * 60
    scores = query_range(base_url, "compliance_score", start, end, "5m")
    failures = query_range(
        base_url, 'compliance_check{status="fail"}', start, end, "5m"
    )

    averages = []
    for result in scores:
        values = _sample_values(result)
        if values:
            averages.append((result.get("metric", {}).get("node", "unknown"), sum(values) / len(values)))
    averages.sort(key=lambda item: item[0])

    fail_counts: dict[tuple[str, str], int] = {}
    for result in failures:
        labels = result.get("metric", {})
        check = labels.get("check", "unknown")
        for value in _sample_values(result):
            if value == 0:
                key = (check, labels.get("node", "unknown"))
                fail_counts[key] = fail_counts.get(key, 0) + 1
    frequent = sorted(fail_counts.items(), key=lambda item: (-item[1], item[0]))[:10]

    rows = "".join(
        "<tr><td>%s</td><td>%.1f%%</td></tr>" % (html.escape(node), score * 100)
        for node, score in averages
    ) or '<tr><td colspan="2">No compliance_score data available.</td></tr>'
    fail_rows = "".join(
        "<tr><td>%s</td><td>%s</td><td>%d</td></tr>"
        % (html.escape(check), html.escape(node), count)
        for (check, node), count in frequent
    ) or '<tr><td colspan="3">No failed checks in this period.</td></tr>'
    generated = now.astimezone(dt.timezone.utc).strftime("%Y-%m-%d %H:%M UTC")
    return """<!doctype html>
<html lang="en">
<head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>Fleet Compliance Report</title>
<style>
body{font:16px/1.5 system-ui,sans-serif;max-width:960px;margin:2rem auto;padding:0 1rem;color:#17202a}
table{border-collapse:collapse;width:100%%;margin:1rem 0 2rem}th,td{border:1px solid #ccd1d1;padding:.55rem;text-align:left}
th{background:#eaf2f8}small{color:#566573}
</style></head>
<body><h1>Weekly Fleet Compliance Report</h1>
<p>Range: last %d days. Generated: %s</p>
<h2>Average score per node</h2><table><thead><tr><th>Node</th><th>Average score</th></tr></thead>
<tbody>%s</tbody></table>
<h2>Most frequently failed checks</h2><table><thead><tr><th>Check</th><th>Node</th><th>Failed samples</th></tr></thead>
<tbody>%s</tbody></table>
<small>Data source: Prometheus (%s). Values are calculated from available samples; periods without data are not considered passing.</small>
</body></html>
""" % (days, html.escape(generated), rows, fail_rows, html.escape(base_url))


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prometheus-url", default=os.environ.get("PROMETHEUS_URL", "http://127.0.0.1:9090"))
    parser.add_argument("--days", type=int, default=7)
    parser.add_argument("--output", default="")
    args = parser.parse_args(argv)
    output = Path(args.output) if args.output else ROOT / "reports" / (
        "weekly-%s.html" % dt.datetime.now().strftime("%Y-%m-%d")
    )
    try:
        report = build_report(args.prometheus_url, args.days)
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(report, encoding="utf-8")
    except (OSError, RuntimeError, ValueError) as exc:
        print("weekly-report: %s" % exc, file=sys.stderr)
        return 1
    print(output)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
