#!/usr/bin/env bash
# =============================================================================
# prepare-ssh-deploy.sh -- siapkan deploy fleet ke VM nyata via hosts.ssh.ini
# =============================================================================
# MENGAPA skrip ini ada:
#   - Kunci SSH dedicated (~/.ssh/id_ed25519_fleet) tidak pernah di-commit.
#   - Inventory berisi alamat dokumentasi; skrip mendeteksi placeholder agar
#     tidak salah mengira VM sudah siap.
#   - Syntax check selalu aman; konektivitas & sudo hanya diuji bila diminta
#     atau alamat sudah nyata.
#
# Pemakaian:
#   scripts/prepare-ssh-deploy.sh               # siapkan key + cek penuh
#   scripts/prepare-ssh-deploy.sh --syntax-only # hanya validasi tanpa koneksi
# =============================================================================
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
INVENTORY="${FLEET_INVENTORY:-$ROOT/ansible/inventory/hosts.ssh.ini}"
KEY="${FLEET_SSH_KEY:-$HOME/.ssh/id_ed25519_fleet}"
SYNTAX_ONLY=0
[ "${1:-}" = "--syntax-only" ] && SYNTAX_ONLY=1

echo "== 1/4 Kunci SSH dedicated =="
mkdir -p "$(dirname "$KEY")"
chmod 700 "$(dirname "$KEY")"
if [ ! -f "$KEY" ]; then
  ssh-keygen -q -t ed25519 -N "" -C "fleet-deploy $(date +%F)" -f "$KEY"
  echo "  Dibuat: $KEY"
else
  echo "  Ada   : $KEY"
fi
chmod 600 "$KEY"
echo "  Publik: $KEY.pub"
echo "  Salin ke setiap VM (dari host ini):"
echo "    ssh-copy-id -i $KEY.pub <user>@<ip-vm>"

echo
echo "== 2/4 Validasi inventory: $INVENTORY =="
[ -f "$INVENTORY" ] || { echo "ERROR: inventory tidak ditemukan" >&2; exit 1; }
HOST_ROWS="$(cd "$ROOT/ansible" && ANSIBLE_CONFIG=ansible.cfg \
  ansible-inventory -i "$INVENTORY" --list | python3 -c '
import json, sys
data = json.load(sys.stdin)
hostvars = data.get("_meta", {}).get("hostvars", {})
for host in sorted(hostvars):
    hv = hostvars[host]
    if host == "localhost":
        continue
    print("\t".join([
        host,
        str(hv.get("ansible_host", "")),
        str(hv.get("ansible_user", "ansible")),
        str(hv.get("ansible_ssh_private_key_file", "~/.ssh/id_ed25519_fleet")),
    ]))
')"
[ -n "$HOST_ROWS" ] || { echo "ERROR: tidak ada host di inventory" >&2; exit 1; }
PLACEHOLDER=0
while IFS=$'\t' read -r host ip user key; do
  printf '  %-18s ip=%-15s user=%-10s\n' "$host" "$ip" "$user"
  case "$ip" in
    192.168.56.10[1-9]) echo "    ! alamat dokumentasi/placeholder; ganti dengan IP VM nyata" ; PLACEHOLDER=1 ;;
  esac
done <<< "$HOST_ROWS"

echo
echo "== 3/4 Syntax check playbook (system scope) =="
(
  cd "$ROOT/ansible"
  ANSIBLE_CONFIG=ansible.cfg ansible-playbook \
    -i "$INVENTORY" playbooks/site.yml --syntax-check >/dev/null
)
echo "  OK: playbooks/site.yml lolos --syntax-check"

echo
echo "== 4/4 Koneksi SSH + sudo tanpa password =="
if [ "$SYNTAX_ONLY" -eq 1 ]; then
  echo "  Dilewati (--syntax-only)"
  exit 0
fi
if [ "$PLACEHOLDER" -eq 1 ]; then
  echo "  Dilewati: ganti 192.168.56.10x di $INVENTORY dengan IP VM nyata,"
  echo "  lalu jalankan ulang skrip ini. (Inventory default memang placeholder.)"
  exit 2
fi
failed=0
while IFS=$'\t' read -r host ip user key; do
  key_expanded="${key/#\~/$HOME}"
  if [ ! -f "$key_expanded" ]; then
    echo "  FAIL $host: kunci tidak ditemukan: $key_expanded"
    failed=1
    continue
  fi
  if ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new \
       -i "$key_expanded" "$user@$ip" true 2>/dev/null; then
    if ssh -o BatchMode=yes -o ConnectTimeout=5 -i "$key_expanded" \
         "$user@$ip" 'sudo -n true' 2>/dev/null; then
      echo "  OK   $host ($user@$ip) ssh + sudo NOPASSWD"
    else
      echo "  WARN $host ($user@$ip) ssh OK, tetapi sudo butuh password;"
      echo "       system scope butuh NOPASSWD atau jalankan dengan -K"
    fi
  else
    echo "  FAIL $host ($user@$ip): SSH gagal (cek IP, kunci publik, known_hosts/firewall)"
    failed=1
  fi
done <<< "$HOST_ROWS"
if [ "$failed" -ne 0 ]; then
  echo
  echo "Perbaiki koneksi di atas lalu ulangi. Setelah semua OK, deploy:"
  echo "  cd $ROOT/ansible && ANSIBLE_CONFIG=ansible.cfg ansible-playbook \\"
  echo "    -i inventory/hosts.ssh.ini playbooks/site.yml -e node_exporter_systemd_scope=system"
  exit 1
fi
echo
echo "Semua host siap. Deploy dengan:"
echo "  cd $ROOT/ansible && ANSIBLE_CONFIG=ansible.cfg ansible-playbook \\"
echo "    -i inventory/hosts.ssh.ini playbooks/site.yml -e node_exporter_systemd_scope=system"
