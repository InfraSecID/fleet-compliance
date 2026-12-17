#!/usr/bin/env bash
# =============================================================================
# install-local-stack.sh -- download pinned Prometheus/Alertmanager/Grafana/Node
# Exporter binaries to .local/share, then create symlinks in .local/bin.
#
# WHY this script exists:
#   - The rootless runner (without Docker) needs binaries in .local/.
#   - .local/ is not committed (binaries are large), so a fresh clone must be
#     able to set itself up reproducibly.
#   - Versions are pinned below; upgrades are reviewable Git changes.
#   - Idempotent: existing binaries are not downloaded again.
#
# Usage:
#   scripts/install-local-stack.sh            # all components
#   scripts/install-local-stack.sh prometheus # one component only
# =============================================================================
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
SHARE="$ROOT/.local/share"
BINDIR="$ROOT/.local/bin"
TMP="$ROOT/.local/tmp"
mkdir -p "$SHARE" "$BINDIR" "$TMP"

PROM_VERSION="${PROM_VERSION:-3.17.0}"
AM_VERSION="${AM_VERSION:-0.35.1}"
NE_VERSION="${NE_VERSION:-1.13.1}"
GRAFANA_VERSION="${GRAFANA_VERSION:-13.4.0}"

case "$(uname -m)" in
  x86_64|amd64) ARCH="amd64" ;;
  aarch64|arm64) ARCH="arm64" ;;
  armv7l) ARCH="armv7" ;;
  i386|i686) ARCH="386" ;;
  *) echo "ERROR: architecture $(uname -m) is not supported" >&2; exit 1 ;;
esac

# URLs only support architectures that are actually released upstream.
arch_or_die() { # $1=component $2=list of supported architectures
  case " $2 " in
    *" $ARCH "*) ;;
    *) echo "ERROR: $1 is not available for architecture $ARCH" >&2; exit 1 ;;
  esac
}

fetch() { # url dest
  local url="$1" dest="$2"
  if [ -s "$dest" ]; then
    echo "  [cache] $(basename "$dest")"
    return 0
  fi
  echo "  [download] $url"
  # Download to a temporary file and rename it to avoid a corrupt archive if interrupted.
  curl -fL --retry 3 --retry-delay 2 --connect-timeout 20 -o "$dest.part" "$url"
  mv "$dest.part" "$dest"
}

link() { # target name
  ln -sfn "$1" "$BINDIR/$2"
  echo "  [link] $BINDIR/$2 -> $1"
}

install_prometheus() {
  arch_or_die prometheus "amd64 arm64 armv7 386"
  local name="prometheus-${PROM_VERSION}.linux-${ARCH}"
  local tgz="$SHARE/$name.tar.gz"
  if [ -x "$SHARE/$name/prometheus" ]; then
    echo "  [skip] prometheus ${PROM_VERSION}"
  else
    fetch "https://github.com/prometheus/prometheus/releases/download/v${PROM_VERSION}/${name}.tar.gz" "$tgz"
    tar -xzf "$tgz" -C "$SHARE"
  fi
  link "../share/$name/prometheus" prometheus
  link "../share/$name/promtool" promtool
}

install_alertmanager() {
  arch_or_die alertmanager "amd64 arm64 armv7"
  local name="alertmanager-${AM_VERSION}.linux-${ARCH}"
  local tgz="$SHARE/$name.tar.gz"
  if [ -x "$SHARE/$name/alertmanager" ]; then
    echo "  [skip] alertmanager ${AM_VERSION}"
  else
    fetch "https://github.com/prometheus/alertmanager/releases/download/v${AM_VERSION}/${name}.tar.gz" "$tgz"
    tar -xzf "$tgz" -C "$SHARE"
  fi
  link "../share/$name/alertmanager" alertmanager
  link "../share/$name/amtool" amtool
}

install_node_exporter() {
  arch_or_die node_exporter "amd64 arm64 armv7 386"
  local name="node_exporter-${NE_VERSION}.linux-${ARCH}"
  local ne_root="$SHARE/node_exporter"
  mkdir -p "$ne_root"
  local tgz="$ne_root/$name.tar.gz"
  if [ -x "$ne_root/$name/node_exporter" ]; then
    echo "  [skip] node_exporter ${NE_VERSION}"
  else
    fetch "https://github.com/prometheus/node_exporter/releases/download/v${NE_VERSION}/${name}.tar.gz" "$tgz"
    tar -xzf "$tgz" -C "$ne_root"
  fi
  # This path matches the Ansible role -> no duplication.
  link "$ne_root/$name/node_exporter" node_exporter
  rm -f "$BINDIR/LICENSE" "$BINDIR/NOTICE" 2>/dev/null || true
}

install_grafana() {
  arch_or_die grafana "amd64 arm64"
  local name="grafana-${GRAFANA_VERSION}"
  local tgz="$SHARE/$name.linux-${ARCH}.tar.gz"
  if [ -x "$SHARE/$name/bin/grafana" ]; then
    echo "  [skip] grafana ${GRAFANA_VERSION}"
  else
    fetch "https://dl.grafana.com/oss/release/${name}.linux-${ARCH}.tar.gz" "$tgz"
    tar -xzf "$tgz" -C "$SHARE"
    # Large archives do not need to be kept after successful extraction.
    rm -f "$tgz"
  fi
  link "../share/$name/bin/grafana" grafana
}

COMPONENTS=("$@")
[ "${#COMPONENTS[@]}" -eq 0 ] && COMPONENTS=(prometheus alertmanager node_exporter grafana)

echo "== install-local-stack (${ARCH}) =="
for c in "${COMPONENTS[@]}"; do
  case "$c" in
    prometheus) install_prometheus ;;
    alertmanager) install_alertmanager ;;
    node_exporter) install_node_exporter ;;
    grafana) install_grafana ;;
    *) echo "ERROR: unknown component: $c" >&2; exit 1 ;;
  esac
done
echo "Done. Binaries are in $BINDIR"
