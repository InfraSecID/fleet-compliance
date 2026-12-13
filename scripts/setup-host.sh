#!/usr/bin/env bash
set -euo pipefail

echo "Pemeriksaan prasyarat (skrip ini tidak mengubah host atau memasang paket)."
for command_name in python3 ansible ansible-playbook curl; do
  if command -v "$command_name" >/dev/null 2>&1; then
    printf 'OK      %-18s %s\n' "$command_name" "$(command -v "$command_name")"
  else
    printf 'MISSING %-18s\n' "$command_name"
  fi
done

if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
  printf 'OK      %-18s %s\n' "docker compose" "$(docker compose version --short)"
else
  echo "MISSING docker compose v2"
fi

echo
echo "Python checker hanya membutuhkan Python 3.10+; PyYAML opsional."
echo "Docker Engine/Compose diperlukan untuk Grafana dan stack observability."
echo "VM, SSH, dan privilege sudo tidak diprovision oleh skrip pemeriksaan ini."
