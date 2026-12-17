#!/usr/bin/env python3
"""notify-sink.py -- webhook receiver lokal untuk MEMBUKTIKAN notifikasi.

Kenapa ada:
  Demo tidak memakai Telegram/email (butuh token/kredensial). Alertmanager
  tetap harus membuktikan bahwa alert DIKIRIM keluar. Sink ini menerima
  POST webhook Alertmanager, menulis satu baris JSON per notifikasi ke
  .local/run/notifications.log, dan mengembalikan 200.

Jalankan:  python3 scripts/notify-sink.py --port 9095
"""

from __future__ import annotations

import argparse
import json
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LOG = ROOT / ".local" / "run" / "notifications.log"


class Handler(BaseHTTPRequestHandler):
    def do_GET(self) -> None:  # noqa: N802
        # Health check sederhana untuk runner.
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b"ok")

    def do_POST(self) -> None:  # noqa: N802
        length = int(self.headers.get("Content-Length", "0"))
        body = self.rfile.read(length) if length else b"{}"
        try:
            payload = json.loads(body.decode("utf-8"))
            alerts = payload.get("alerts", [])
            summary = [
                {
                    "status": a.get("status"),
                    "alertname": a.get("labels", {}).get("alertname"),
                    "node": a.get("labels", {}).get("node"),
                    "severity": a.get("labels", {}).get("severity"),
                    "summary": a.get("annotations", {}).get("summary"),
                    "startsAt": a.get("startsAt"),
                }
                for a in alerts
            ]
            record = {
                "received_at": datetime.now(timezone.utc).isoformat(),
                "receiver": payload.get("receiver"),
                "status": payload.get("status"),
                "alerts": summary,
            }
            LOG.parent.mkdir(parents=True, exist_ok=True)
            with LOG.open("a", encoding="utf-8") as fh:
                fh.write(json.dumps(record, ensure_ascii=False) + "\n")
            print(json.dumps(record, ensure_ascii=False), flush=True)
        except (ValueError, UnicodeDecodeError) as exc:
            print("payload tidak valid: %s" % exc, flush=True)
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b"ok")

    def log_message(self, *args) -> None:  # silence default access log
        return


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=9095)
    parser.add_argument("--bind", default="127.0.0.1")
    args = parser.parse_args()
    server = ThreadingHTTPServer((args.bind, args.port), Handler)
    print("notify-sink listening on http://%s:%d -> %s" % (args.bind, args.port, LOG), flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
