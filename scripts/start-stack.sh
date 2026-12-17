#!/usr/bin/env bash
# =============================================================================
# start-stack.sh -- start Prometheus + Grafana + Alertmanager.
# Otomatis memilih backend:
#   - Docker Engine + Compose v2 -> docker compose (mode container)
#   - Docker unavailable / forced -> local user processes (rootless, no root)
#
# Mode lokal memakai systemd --user transient unit `fleet-stack.service`
# when available, so processes stay alive after the terminal closes (native
# Linux, VMs, and WSL with systemd enabled). Without systemd, fall back to nohup.
# In WSL, Docker Desktop can be bypassed with:
#   FLEET_STACK_MODE=local scripts/start-stack.sh
# =============================================================================
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
MODE="${FLEET_STACK_MODE:-auto}"
UNIT_NAME="fleet-stack.service"

docker_available() {
  command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1
}

local_health_ok() {
  curl -fsS --max-time 2 http://127.0.0.1:9090/-/healthy >/dev/null 2>&1 \
    && curl -fsS --max-time 2 http://127.0.0.1:9093/-/healthy >/dev/null 2>&1 \
    && curl -fsS --max-time 2 http://127.0.0.1:3000/api/health >/dev/null 2>&1
}

print_urls() {
  cat <<'EOF'
  Prometheus    http://127.0.0.1:9090
  Alertmanager  http://127.0.0.1:9093
  Grafana       http://127.0.0.1:3000
  Node exporter :9100 (web), :9101 (db), :9102 (bastion)
EOF
}

# Called by an active systemd unit: do not create a new unit (prevents
# recursion) and do not fall back to systemd-run again.
if [ -n "${FLEET_STACK_DIRECT:-}" ] || [ -n "${INVOCATION_ID:-}" ]; then
  exec "$ROOT/scripts/run-local-stack.sh"
fi

case "$MODE" in
  auto)
    if docker_available; then MODE="docker"; else MODE="local"; fi
    ;;
  docker)
    if ! docker_available; then
      echo "ERROR: FLEET_STACK_MODE=docker, but Docker Engine + Compose v2 are unavailable." >&2
      exit 1
    fi
    ;;
  local) ;;
  *)
    echo "ERROR: FLEET_STACK_MODE must be auto|local|docker (current value: $MODE)" >&2
    exit 2
    ;;
esac

if [ "$MODE" = "docker" ]; then
  echo "== Mode Docker Compose =="
  python3 scripts/render-alertmanager-config.py
  docker compose -f docker-compose/docker-compose.yml up -d
  exit 0
fi

echo "== Rootless mode (local processes) =="
if command -v systemd-run >/dev/null 2>&1 \
  && command -v systemctl >/dev/null 2>&1 \
  && systemctl --user show-environment >/dev/null 2>&1; then
  if systemctl --user is-active --quiet "$UNIT_NAME" 2>/dev/null; then
    if local_health_ok; then
      echo "  [skip] $UNIT_NAME is already active and healthy"
      print_urls
      exit 0
    fi
    echo "  [restart] $UNIT_NAME is active but the health check failed"
    systemctl --user stop "$UNIT_NAME" 2>/dev/null || true
  fi
  systemctl --user reset-failed "$UNIT_NAME" 2>/dev/null || true
  systemd-run --user --no-block --unit="${UNIT_NAME%.service}" --collect \
    --property=Type=oneshot \
    --property=RemainAfterExit=yes \
    --property=WorkingDirectory="$ROOT" \
    --setenv=FLEET_STACK_DIRECT=1 \
    /bin/bash "$ROOT/scripts/run-local-stack.sh"

  echo "  Waiting for health checks (Grafana may need 60-180 seconds on a slow VM/WSL)..."
  state="activating"
  for _ in $(seq 1 240); do
    state="$(systemctl --user show -p ActiveState --value "$UNIT_NAME" 2>/dev/null || echo unknown)"
    case "$state" in
      active) break ;;
      failed|inactive|unknown)
        echo "ERROR: $UNIT_NAME failed to start (state=$state). Recent logs:" >&2
        journalctl --user -u "$UNIT_NAME" -n 30 --no-pager >&2 || true
        exit 1
        ;;
    esac
    sleep 1
  done
  if [ "$state" != "active" ]; then
    echo "ERROR: $UNIT_NAME did not finish starting within 240 seconds (state=$state)." >&2
    journalctl --user -u "$UNIT_NAME" -n 30 --no-pager >&2 || true
    exit 1
  fi
  echo "  [ok] $UNIT_NAME is active; logs: journalctl --user -u $UNIT_NAME"
else
  echo "  systemd --user is unavailable -> falling back to nohup processes (pidfile)"
  "$ROOT/scripts/run-local-stack.sh"
fi

if ! local_health_ok; then
  echo "ERROR: health check failed. Check .local/run/logs/ or journalctl --user -u $UNIT_NAME." >&2
  exit 1
fi
echo "  Rootless stack is ready. Stop it with: scripts/stop-stack.sh"
print_urls
