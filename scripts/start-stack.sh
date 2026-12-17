#!/usr/bin/env bash
# =============================================================================
# start-stack.sh -- nyalakan Prometheus + Grafana + Alertmanager.
# Otomatis memilih backend:
#   - Docker Engine + Compose v2 -> docker compose (mode container)
#   - Tidak ada Docker / dipaksa -> proses user lokal (rootless, tanpa root)
#
# Mode lokal memakai systemd --user transient unit `fleet-stack.service`
# bila tersedia, supaya proses tetap hidup setelah terminal ditutup (Linux
# native, VM, dan WSL dengan systemd aktif). Tanpa systemd, fallback nohup.
# Di dalam WSL, Docker Desktop bisa di-bypass dengan:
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

# Dipanggil oleh unit systemd yang sudah berjalan: jangan buat unit baru
# (mencegah rekursi) dan jangan kembali ke fallback systemd-run.
if [ -n "${FLEET_STACK_DIRECT:-}" ] || [ -n "${INVOCATION_ID:-}" ]; then
  exec "$ROOT/scripts/run-local-stack.sh"
fi

case "$MODE" in
  auto)
    if docker_available; then MODE="docker"; else MODE="local"; fi
    ;;
  docker)
    if ! docker_available; then
      echo "ERROR: FLEET_STACK_MODE=docker tetapi Docker Engine + Compose v2 tidak tersedia." >&2
      exit 1
    fi
    ;;
  local) ;;
  *)
    echo "ERROR: FLEET_STACK_MODE harus auto|local|docker (sekarang: $MODE)" >&2
    exit 2
    ;;
esac

if [ "$MODE" = "docker" ]; then
  echo "== Mode Docker Compose =="
  python3 scripts/render-alertmanager-config.py
  docker compose -f docker-compose/docker-compose.yml up -d
  exit 0
fi

echo "== Mode rootless (proses lokal) =="
if command -v systemd-run >/dev/null 2>&1 \
  && command -v systemctl >/dev/null 2>&1 \
  && systemctl --user show-environment >/dev/null 2>&1; then
  if systemctl --user is-active --quiet "$UNIT_NAME" 2>/dev/null; then
    if local_health_ok; then
      echo "  [skip] $UNIT_NAME sudah aktif dan sehat"
      print_urls
      exit 0
    fi
    echo "  [restart] $UNIT_NAME aktif tetapi health check gagal"
    systemctl --user stop "$UNIT_NAME" 2>/dev/null || true
  fi
  systemctl --user reset-failed "$UNIT_NAME" 2>/dev/null || true
  systemd-run --user --no-block --unit="${UNIT_NAME%.service}" --collect \
    --property=Type=oneshot \
    --property=RemainAfterExit=yes \
    --property=WorkingDirectory="$ROOT" \
    --setenv=FLEET_STACK_DIRECT=1 \
    /bin/bash "$ROOT/scripts/run-local-stack.sh"

  echo "  Menunggu health check (Grafana bisa perlu 60-180 detik di VM/WSL lambat)..."
  state="activating"
  for _ in $(seq 1 240); do
    state="$(systemctl --user show -p ActiveState --value "$UNIT_NAME" 2>/dev/null || echo unknown)"
    case "$state" in
      active) break ;;
      failed|inactive|unknown)
        echo "ERROR: $UNIT_NAME gagal start (state=$state). Log terakhir:" >&2
        journalctl --user -u "$UNIT_NAME" -n 30 --no-pager >&2 || true
        exit 1
        ;;
    esac
    sleep 1
  done
  if [ "$state" != "active" ]; then
    echo "ERROR: $UNIT_NAME tidak selesai start dalam 240 detik (state=$state)." >&2
    journalctl --user -u "$UNIT_NAME" -n 30 --no-pager >&2 || true
    exit 1
  fi
  echo "  [ok] $UNIT_NAME aktif; log: journalctl --user -u $UNIT_NAME"
else
  echo "  systemd --user tidak tersedia -> fallback proses nohup (pidfile)"
  "$ROOT/scripts/run-local-stack.sh"
fi

if ! local_health_ok; then
  echo "ERROR: health check gagal. Periksa .local/run/logs/ atau journalctl --user -u $UNIT_NAME." >&2
  exit 1
fi
echo "  Stack rootless siap. Hentikan dengan: scripts/stop-stack.sh"
print_urls
