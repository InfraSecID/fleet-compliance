#!/usr/bin/env bash
# =============================================================================
# prepare-ssh-deploy.sh -- prepare fleet deployment to real VMs via hosts.ssh.ini
# =============================================================================
# WHY this script exists:
#   - The dedicated SSH key (~/.ssh/id_ed25519_fleet) is never committed.
#   - The inventory contains documentation addresses; the script detects
#     placeholders so they are not mistaken for ready VMs.
#   - Syntax checks are always safe; connectivity and sudo are tested only
#     when requested or when actual addresses are configured.
#
# Usage:
#   scripts/prepare-ssh-deploy.sh               # prepare key + full check
#   scripts/prepare-ssh-deploy.sh --syntax-only # validate without connecting
# =============================================================================
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
INVENTORY="${FLEET_INVENTORY:-$ROOT/ansible/inventory/hosts.ssh.ini}"
KEY="${FLEET_SSH_KEY:-$HOME/.ssh/id_ed25519_fleet}"
SYNTAX_ONLY=0
[ "${1:-}" = "--syntax-only" ] && SYNTAX_ONLY=1

echo "== 1/4 Dedicated SSH key =="
mkdir -p "$(dirname "$KEY")"
chmod 700 "$(dirname "$KEY")"
if [ ! -f "$KEY" ]; then
  ssh-keygen -q -t ed25519 -N "" -C "fleet-deploy $(date +%F)" -f "$KEY"
  echo "  Created: $KEY"
else
  echo "  Exists : $KEY"
fi
chmod 600 "$KEY"
echo "  Public : $KEY.pub"
echo "  Copy to each VM (from this host):"
echo "    ssh-copy-id -i $KEY.pub <user>@<ip-vm>"

echo
echo "== 2/4 Validate inventory: $INVENTORY =="
[ -f "$INVENTORY" ] || { echo "ERROR: inventory not found" >&2; exit 1; }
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
[ -n "$HOST_ROWS" ] || { echo "ERROR: no hosts in inventory" >&2; exit 1; }
PLACEHOLDER=0
while IFS=$'\t' read -r host ip user key; do
  printf '  %-18s ip=%-15s user=%-10s\n' "$host" "$ip" "$user"
  case "$ip" in
    192.168.56.10[1-9]) echo "    ! documentation/placeholder address; replace with the actual VM IP" ; PLACEHOLDER=1 ;;
  esac
done <<< "$HOST_ROWS"

echo
echo "== 3/4 Syntax check playbook (system scope) =="
(
  cd "$ROOT/ansible"
  ANSIBLE_CONFIG=ansible.cfg ansible-playbook \
    -i "$INVENTORY" playbooks/site.yml --syntax-check >/dev/null
)
echo "  OK: playbooks/site.yml passed --syntax-check"

echo
echo "== 4/4 SSH connection + passwordless sudo =="
if [ "$SYNTAX_ONLY" -eq 1 ]; then
  echo "  Skipped (--syntax-only)"
  exit 0
fi
if [ "$PLACEHOLDER" -eq 1 ]; then
  echo "  Skipped: replace 192.168.56.10x in $INVENTORY with the actual VM IP,"
  echo "  then rerun this script. (The default inventory uses placeholders.)"
  exit 2
fi
failed=0
while IFS=$'\t' read -r host ip user key; do
  key_expanded="${key/#\~/$HOME}"
  if [ ! -f "$key_expanded" ]; then
    echo "  FAIL $host: key not found: $key_expanded"
    failed=1
    continue
  fi
  if ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new \
       -i "$key_expanded" "$user@$ip" true 2>/dev/null; then
    if ssh -o BatchMode=yes -o ConnectTimeout=5 -i "$key_expanded" \
         "$user@$ip" 'sudo -n true' 2>/dev/null; then
      echo "  OK   $host ($user@$ip) ssh + sudo NOPASSWD"
    else
      echo "  WARN $host ($user@$ip) SSH OK, but sudo requires a password;"
      echo "       system scope requires NOPASSWD or use -K"
    fi
  else
    echo "  FAIL $host ($user@$ip): SSH failed (check IP, public key, known_hosts/firewall)"
    failed=1
  fi
done <<< "$HOST_ROWS"
if [ "$failed" -ne 0 ]; then
  echo
  echo "Fix the connections above and retry. After all checks pass, deploy:"
  echo "  cd $ROOT/ansible && ANSIBLE_CONFIG=ansible.cfg ansible-playbook \\"
  echo "    -i inventory/hosts.ssh.ini playbooks/site.yml -e node_exporter_systemd_scope=system"
  exit 1
fi
echo
echo "All hosts are ready. Deploy with:"
echo "  cd $ROOT/ansible && ANSIBLE_CONFIG=ansible.cfg ansible-playbook \\"
echo "    -i inventory/hosts.ssh.ini playbooks/site.yml -e node_exporter_systemd_scope=system"
