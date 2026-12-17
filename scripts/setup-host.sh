#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"

echo "Pemeriksaan prasyarat (skrip ini tidak mengubah host atau memasang paket)."
for command_name in python3 ansible ansible-playbook curl tar systemctl; do
  if command -v "$command_name" >/dev/null 2>&1; then
    printf 'OK      %-18s %s\n' "$command_name" "$(command -v "$command_name")"
  else
    printf 'MISSING %-18s\n' "$command_name"
  fi
done

if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
  printf 'OK      %-18s %s\n' "docker compose" "$(docker compose version --short)"
else
  echo "MISSING docker compose v2 (opsional; mode rootless memakai binary lokal)"
fi

echo
echo "Binary stack lokal di .local/bin:"
for binary in prometheus promtool alertmanager amtool grafana node_exporter; do
  if [ -x "$ROOT/.local/bin/$binary" ]; then
    printf 'OK      %-18s %s\n' "$binary" "$ROOT/.local/bin/$binary"
  else
    printf 'MISSING %-18s (jalankan scripts/install-local-stack.sh)\n' "$binary"
  fi
done

echo
echo "Python checker hanya membutuhkan Python 3.10+; PyYAML opsional."
echo "Docker Engine/Compose opsional; tanpa Docker gunakan scripts/start-stack.sh"
echo "yang otomatis menjalankan Prometheus/Alertmanager/Grafana sebagai user."
echo "VM, SSH, dan privilege sudo tidak diprovision oleh skrip pemeriksaan ini."
