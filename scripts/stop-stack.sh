#!/usr/bin/env bash
# =============================================================================
# stop-stack.sh -- hentikan stack observability.
# Mendukung:
#   - Docker Compose (bila FLEET_STACK_MODE=docker/auto dan Docker tersedia)
#   - rootless lokal: unit user `fleet-stack.service` + pidfile/proses sisa
# Node Exporter milik systemd --user TIDAK dimatikan di sini.
# =============================================================================
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
MODE="${FLEET_STACK_MODE:-auto}"

docker_available() {
  command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1
}

case "$MODE" in
  auto|local|docker) ;;
  *)
    echo "ERROR: FLEET_STACK_MODE harus auto|local|docker (sekarang: $MODE)" >&2
    exit 2
    ;;
esac

if [ "$MODE" != "local" ] && docker_available; then
  echo "== Menghentikan stack via Docker Compose =="
  docker compose -f docker-compose/docker-compose.yml down
fi

if [ "$MODE" != "docker" ]; then
  echo "== Menghentikan stack lokal (rootless) =="
  if command -v systemctl >/dev/null 2>&1 \
    && systemctl --user is-active --quiet fleet-stack.service 2>/dev/null; then
    systemctl --user stop fleet-stack.service
    echo "  [stop] fleet-stack.service"
  fi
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
  # Grafana child processes (server + plugins) bisa tersisa pada fallback nohup.
  pkill -f "$ROOT/.local/share/grafana-" 2>/dev/null || true
fi
echo "Selesai."
