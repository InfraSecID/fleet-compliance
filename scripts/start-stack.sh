#!/usr/bin/env bash
# =============================================================================
# start-stack.sh -- nyalakan Prometheus + Grafana + Alertmanager.
# Otomatis memilih backend:
#   - Docker tersedia  -> docker compose (mode container)
#   - Tidak ada Docker -> proses user biasa (mode rootless, tanpa root)
# Dengan begitu project berjalan di Linux mana pun.
# =============================================================================
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
  echo "== Mode Docker Compose =="
  python3 scripts/render-alertmanager-config.py
  docker compose -f docker-compose/docker-compose.yml up -d
  exit 0
fi

echo "Docker tidak tersedia -> memakai mode rootless (proses lokal)."
exec "$ROOT/scripts/run-local-stack.sh"
