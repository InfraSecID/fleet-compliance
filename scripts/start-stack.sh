#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if ! command -v docker >/dev/null 2>&1 || ! docker compose version >/dev/null 2>&1; then
  echo "Docker Engine dan Docker Compose v2 wajib tersedia untuk menjalankan stack." >&2
  exit 1
fi

python3 scripts/render-alertmanager-config.py
docker compose -f docker-compose/docker-compose.yml up -d
