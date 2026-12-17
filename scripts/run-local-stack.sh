#!/usr/bin/env bash
# =============================================================================
# run-local-stack.sh -- jalankan Prometheus + Alertmanager + Grafana sebagai
# proses user biasa (TANPA Docker, TANPA root).
#
# MENGAPA script ini ada:
#   - Project harus "berlaku dan berjalan di semua Linux" -> Docker opsional.
#   - Binary diambil dari .local/share (diunduh scripts/install-local-stack.sh).
#   - Semua state (TSDB, data Grafana, log) di .local/run -> mudah dibersihkan.
#   - Idempotent: proses yang sudah listen tidak dijalankan dua kali.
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
    echo "ERROR: $bin tidak ada. Jalankan scripts/install-local-stack.sh dulu." >&2
    exit 1
  fi
done
if [ -z "$GF_HOME" ] || [ ! -x "$GF_HOME/bin/grafana" ]; then
  echo "ERROR: Grafana belum diekstrak di .local/share/grafana-*. Jalankan scripts/install-local-stack.sh." >&2
  exit 1
fi

# --- Muat .env (kredensial tidak pernah di-hardcode di repo) -----------------
if [ -f "$ROOT/.env" ]; then
  set -a
  # shellcheck disable=SC1091
  . "$ROOT/.env"
  set +a
fi
: "${GRAFANA_ADMIN_USER:=admin}"
if [ -z "${GRAFANA_ADMIN_PASSWORD:-}" ]; then
  echo "WARN: GRAFANA_ADMIN_PASSWORD kosong; memakai 'admin' (ubah .env!)" >&2
  GRAFANA_ADMIN_PASSWORD=admin
fi

is_up() { curl -fsS --max-time 2 "http://127.0.0.1:$1$2" >/dev/null 2>&1; }

start_bg() { # name, pidfile, logfile, cmd...
  local name="$1" pidfile="$2" logfile="$3"; shift 3
  if [ -f "$pidfile" ] && kill -0 "$(cat "$pidfile")" 2>/dev/null; then
    echo "  [skip] $name sudah jalan (pid $(cat "$pidfile"))"
    return 0
  fi
  nohup "$@" >>"$logfile" 2>&1 &
  echo $! >"$pidfile"
  echo "  [start] $name (pid $!)"
}

echo "== 1/4 Node Exporter (fleet simulation, jika belum listen) =="
for spec in "fleet-web-01:9100" "fleet-db-01:9101" "fleet-bastion-01:9102"; do
  node="${spec%%:*}"; port="${spec##*:}"
  if is_up "$port" /metrics; then
    echo "  [skip] $node :$port sudah listen"
  else
    mkdir -p "$ROOT/state/$node/textfile"
    start_bg "node_exporter $node" "$RUN/ne-$node.pid" "$LOGS/ne-$node.log" \
      "$NE_BIN" --web.listen-address="127.0.0.1:$port" \
      --collector.textfile.directory="$ROOT/state/$node/textfile"
  fi
done

echo "== 2/4 Render config Alertmanager + provisioning Grafana =="
# Alertmanager: path template harus absolut di host (mode rootless).
# Tanpa URL webhook eksternal, arahkan ke sink lokal (:9095) supaya pengiriman
# notifikasi tetap bisa dibuktikan tanpa kredensial pihak ketiga.
ALERTMANAGER_WEBHOOK_URL="${ALERTMANAGER_WEBHOOK_URL:-http://127.0.0.1:9095/}" \
python3 "$ROOT/scripts/render-alertmanager-config.py" \
  --templates-path "$ROOT/docker-compose/config/alertmanager/templates"

# Grafana provisioning: dashboards.yml memakai path absolut container
# (/var/lib/grafana/dashboards). Render salinan utk host agar dashboard tetap
# ditemukan tanpa Docker.
# Direktori plugins/alerting dibuat kosong agar Grafana tidak mencatat error
# "directory does not exist" saat provisioning.
PROV="$RUN/grafana-provisioning"
mkdir -p "$PROV/dashboards" "$PROV/datasources" "$PROV/plugins" "$PROV/alerting"
cp "$ROOT/docker-compose/config/grafana/provisioning/datasources/prometheus.yml" \
   "$PROV/datasources/prometheus.yml"
sed "s#/var/lib/grafana/dashboards#$ROOT/docker-compose/config/grafana/dashboards#" \
   "$ROOT/docker-compose/config/grafana/provisioning/dashboards/dashboards.yml" \
   > "$PROV/dashboards/dashboards.yml"

# Webhook sink lokal (bukti notifikasi terkirim tanpa kredensial eksternal)
if is_up 9095 /; then
  echo "  [skip] notify-sink sudah listen"
else
  start_bg notify-sink "$RUN/notify-sink.pid" "$LOGS/notify-sink.log" \
    python3 "$ROOT/scripts/notify-sink.py" --port 9095
fi

echo "== 3/4 Prometheus + Alertmanager =="
if is_up 9090 /-/healthy; then
  echo "  [skip] prometheus sudah listen"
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
  echo "  [skip] alertmanager sudah listen"
else
  start_bg alertmanager "$RUN/alertmanager.pid" "$LOGS/alertmanager.log" \
    "$AM_BIN" \
    --config.file="$ROOT/.local/alertmanager.yml" \
    --storage.path="$DATA/alertmanager" \
    --web.listen-address=127.0.0.1:9093
fi

echo "== 4/4 Grafana =="
if is_up 3000 /api/health; then
  echo "  [skip] grafana sudah listen"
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

# --- Tunggu health check -----------------------------------------------------
echo "== Menunggu health check =="
# VM/laptop/WSL lambat bisa butuh 60-180 detik untuk inisialisasi DB/plugin Grafana.
for i in $(seq 1 180); do
  ok=0
  is_up 9090 /-/healthy && ok=$((ok+1))
  is_up 9093 /-/healthy && ok=$((ok+1))
  is_up 3000 /api/health && ok=$((ok+1))
  [ "$ok" -eq 3 ] && break
  sleep 1
done
is_up 9090 /-/healthy && echo "  OK prometheus  http://127.0.0.1:9090" || { echo "  GAGAL prometheus (lihat $LOGS/prometheus.log)"; exit 1; }
is_up 9093 /-/healthy && echo "  OK alertmanager http://127.0.0.1:9093" || { echo "  GAGAL alertmanager (lihat $LOGS/alertmanager.log)"; exit 1; }
is_up 3000 /api/health && echo "  OK grafana     http://127.0.0.1:3000 (user: $GRAFANA_ADMIN_USER)" || { echo "  GAGAL grafana (lihat $LOGS/grafana.log)"; exit 1; }

echo
echo "Stack lokal siap. Hentikan dengan: scripts/stop-stack.sh"
