#!/usr/bin/env bash
# =============================================================================
# stop-stack.sh -- hentikan stack observability.
# Otomatis: Docker Compose bila Docker tersedia, jika tidak -> proses lokal
# (pidfile di .local/run). Node Exporter yang dikelola systemd TIDAK dimatikan
# di sini (itu tugas ansible/stop unit), agar monitoring node tetap jalan.
# =============================================================================
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
  echo "== Menghentikan stack via Docker Compose =="
  docker compose -f docker-compose/docker-compose.yml down
  exit 0
fi

echo "== Menghentikan stack lokal (pidfile) =="
for pidfile in "$ROOT"/.local/run/*.pid; do
  [ -e "$pidfile" ] || continue
  pid="$(cat "$pidfile" 2>/dev/null || true)"
  name="$(basename "$pidfile" .pid)"
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    kill "$pid" 2>/dev/null || true
    echo "  [stop] $name (pid $pid)"
  fi
  rm -f "$pidfile"
done
# Grafana child processes (server + plugins) bisa tersisa
pkill -f "$ROOT/.local/share/grafana-" 2>/dev/null || true
echo "Selesai."
