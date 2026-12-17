#!/usr/bin/env bash
# =============================================================================
# stop-stack.sh -- stop the observability stack.
# Supports:
#   - Docker Compose (when FLEET_STACK_MODE=docker/auto and Docker is available)
#   - local rootless: user unit `fleet-stack.service` + remaining pidfiles/processes
# Node Exporter systemd --user units are NOT stopped here.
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
    echo "ERROR: FLEET_STACK_MODE must be auto|local|docker (current value: $MODE)" >&2
    exit 2
    ;;
esac

if [ "$MODE" != "local" ] && docker_available; then
  echo "== Stopping stack via Docker Compose =="
  docker compose -f docker-compose/docker-compose.yml down
fi

if [ "$MODE" != "docker" ]; then
  echo "== Stopping local stack (rootless) =="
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
  # Grafana child processes (server + plugins) may remain with the nohup fallback.
  pkill -f "$ROOT/.local/share/grafana-" 2>/dev/null || true
fi
echo "Done."
