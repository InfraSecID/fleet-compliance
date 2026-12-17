#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf -- "$TMP_DIR"' EXIT

cat >"$TMP_DIR/baseline.yml" <<'YAML'
version: 1
node: local-drift-demo
required_packages:
  - fleet-demo-package-that-must-not-exist
required_services: []
required_sysctl: {}
file_hashes: {}
YAML

python3 "$ROOT/compliance-checker/main.py" \
  --node local-drift-demo \
  --checks "$ROOT/compliance-checker/checks.yaml" \
  --baseline "$TMP_DIR/baseline.yml" \
  --output "$TMP_DIR/compliance.prom"

if ! grep -Fq 'config_drift{node="local-drift-demo",item="pkg:fleet-demo-package-that-must-not-exist"} 1' "$TMP_DIR/compliance.prom"; then
  echo "Drift did not appear in the checker output." >&2
  exit 1
fi

echo "PASS: checker detected drift without changing the host configuration."
