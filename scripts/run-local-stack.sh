#!/usr/bin/env bash
# =============================================================================
# run-local-stack.sh -- run Prometheus + Alertmanager + Grafana as
# regular user processes (WITHOUT Docker or root).
#
# WHY this script exists:
#   - The project should "work on any Linux" -> Docker is optional.
#   - Binaries are taken from .local/share (downloaded by scripts/install-local-stack.sh).
#   - All state (TSDB, Grafana data, logs) is in .local/run -> easy to clean up.
#   - Idempotent: processes that are already listening are not started twice.
# =============================================================================
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
RUN="$ROOT/.local/run"
LOGS="$RUN/logs"
DATA="$RUN/data"
mkdir -p "$RUN" "$LOGS" "$DATA/prometheus" "$DATA/alertmanager" "$DATA/grafana" "$DATA/plugins"

PROM_BIN="$ROOT/.local/bin/prometheus"
AM_BIN="$ROOT/.local/bin/alertmanager"
NE_BIN="$ROOT/.local/bin/node_exporter"
GF_HOME="$(ls -d "$ROOT"/.local/share/grafana-* 2>/dev/null | head -1 || true)"

for bin in "$PROM_BIN" "$AM_BIN" "$NE_BIN"; do
  if [ ! -x "$bin" ]; then
    echo "ERROR: $bin not found. Run scripts/install-local-stack.sh first." >&2
    exit 1
  fi
done
if [ -z "$GF_HOME" ] || [ ! -x "$GF_HOME/bin/grafana" ]; then
  echo "ERROR: Grafana has not been extracted to .local/share/grafana-*. Run scripts/install-local-stack.sh." >&2
  exit 1
fi

# --- Load .env (credentials are never hardcoded in the repository) ----------
if [ -f "$ROOT/.env" ]; then
  set -a
  # shellcheck disable=SC1091
  . "$ROOT/.env"
  set +a
fi
: "${GRAFANA_ADMIN_USER:=admin}"
if [ -z "${GRAFANA_ADMIN_PASSWORD:-}" ]; then
  echo "WARN: GRAFANA_ADMIN_PASSWORD is empty; using 'admin' (change .env!)" >&2
  GRAFANA_ADMIN_PASSWORD=admin
fi

is_up() { curl -fsS --max-time 2 "http://127.0.0.1:$1$2" >/dev/null 2>&1; }

start_bg() { # name, pidfile, logfile, cmd...
  local name="$1" pidfile="$2" logfile="$3"; shift 3
  if [ -f "$pidfile" ] && kill -0 "$(cat "$pidfile")" 2>/dev/null; then
    echo "  [skip] $name is already running (pid $(cat "$pidfile"))"
    return 0
  fi
  nohup "$@" >>"$logfile" 2>&1 &
  echo $! >"$pidfile"
  echo "  [start] $name (pid $!)"
}

echo "== 1/4 Node Exporter (fleet simulation, if not already listening) =="
for spec in "fleet-web-01:9100" "fleet-db-01:9101" "fleet-bastion-01:9102"; do
  node="${spec%%:*}"; port="${spec##*:}"
  if is_up "$port" /metrics; then
    echo "  [skip] $node :$port is already listening"
  else
    mkdir -p "$ROOT/state/$node/textfile"
    start_bg "node_exporter $node" "$RUN/ne-$node.pid" "$LOGS/ne-$node.log" \
      "$NE_BIN" --web.listen-address="127.0.0.1:$port" \
      --collector.textfile.directory="$ROOT/state/$node/textfile"
  fi
done

echo "== 2/4 Render Alertmanager config + Grafana provisioning =="
# Alertmanager: the template path must be absolute on the host (rootless mode).
# Without an external webhook URL, use the local sink (:9095) to demonstrate
# notification delivery without third-party credentials.
ALERTMANAGER_WEBHOOK_URL="${ALERTMANAGER_WEBHOOK_URL:-http://127.0.0.1:9095/}" \
python3 "$ROOT/scripts/render-alertmanager-config.py" \
  --templates-path "$ROOT/docker-compose/config/alertmanager/templates"

# Grafana provisioning: dashboards.yml uses the absolute container path
# (/var/lib/grafana/dashboards). Render a host copy so the dashboard is found
# without Docker.
# Create an empty plugins/alerting directory so Grafana does not log a
# "directory does not exist" error during provisioning.
PROV="$RUN/grafana-provisioning"
mkdir -p "$PROV/dashboards" "$PROV/datasources" "$PROV/plugins" "$PROV/alerting"
cp "$ROOT/docker-compose/config/grafana/provisioning/datasources/prometheus.yml" \
   "$PROV/datasources/prometheus.yml"
sed "s#/var/lib/grafana/dashboards#$ROOT/docker-compose/config/grafana/dashboards#" \
   "$ROOT/docker-compose/config/grafana/provisioning/dashboards/dashboards.yml" \
   > "$PROV/dashboards/dashboards.yml"

# Local webhook sink (demonstrates notification delivery without external credentials)
if is_up 9095 /; then
  echo "  [skip] notify-sink is already listening"
else
  start_bg notify-sink "$RUN/notify-sink.pid" "$LOGS/notify-sink.log" \
    python3 "$ROOT/scripts/notify-sink.py" --port 9095
fi

echo "== 3/4 Prometheus + Alertmanager =="
if is_up 9090 /-/healthy; then
  echo "  [skip] Prometheus is already listening"
else
  start_bg prometheus "$RUN/prometheus.pid" "$LOGS/prometheus.log" \
    "$PROM_BIN" \
    --config.file="$ROOT/docker-compose/config/prometheus/prometheus.yml" \
    --storage.tsdb.path="$DATA/prometheus" \
    --storage.tsdb.retention.time=15d \
    --web.listen-address=127.0.0.1:9090 \
    --web.enable-lifecycle
fi

if is_up 9093 /-/healthy; then
  echo "  [skip] Alertmanager is already listening"
else
  start_bg alertmanager "$RUN/alertmanager.pid" "$LOGS/alertmanager.log" \
    "$AM_BIN" \
    --config.file="$ROOT/.local/alertmanager.yml" \
    --storage.path="$DATA/alertmanager" \
    --web.listen-address=127.0.0.1:9093
fi

echo "== 4/4 Grafana =="
if is_up 3000 /api/health; then
  echo "  [skip] Grafana is already listening"
else
  start_bg grafana "$RUN/grafana.pid" "$LOGS/grafana.log" \
    env GF_PATHS_DATA="$DATA/grafana" \
        GF_PATHS_LOGS="$LOGS" \
        GF_PATHS_PLUGINS="$DATA/plugins" \
        GF_PATHS_PROVISIONING="$PROV" \
        GF_SERVER_HTTP_ADDR=127.0.0.1 \
        GF_SERVER_HTTP_PORT=3000 \
        GF_SECURITY_ADMIN_USER="$GRAFANA_ADMIN_USER" \
        GF_SECURITY_ADMIN_PASSWORD="$GRAFANA_ADMIN_PASSWORD" \
        GF_USERS_ALLOW_SIGN_UP=false \
        "$GF_HOME/bin/grafana" server --homepath "$GF_HOME"
fi

# --- Wait for health checks --------------------------------------------------
echo "== Waiting for health checks =="
# A slow VM/laptop/WSL may need 60-180 seconds to initialize the Grafana DB/plugins.
for i in $(seq 1 180); do
  ok=0
  is_up 9090 /-/healthy && ok=$((ok+1))
  is_up 9093 /-/healthy && ok=$((ok+1))
  is_up 3000 /api/health && ok=$((ok+1))
  [ "$ok" -eq 3 ] && break
  sleep 1
done
is_up 9090 /-/healthy && echo "  OK prometheus  http://127.0.0.1:9090" || { echo "  FAILED prometheus (see $LOGS/prometheus.log)"; exit 1; }
is_up 9093 /-/healthy && echo "  OK alertmanager http://127.0.0.1:9093" || { echo "  FAILED alertmanager (see $LOGS/alertmanager.log)"; exit 1; }
is_up 3000 /api/health && echo "  OK grafana     http://127.0.0.1:3000 (user: $GRAFANA_ADMIN_USER)" || { echo "  FAILED grafana (see $LOGS/grafana.log)"; exit 1; }

echo
echo "Local stack is ready. Stop it with: scripts/stop-stack.sh"
