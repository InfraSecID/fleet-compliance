#!/usr/bin/env bash
# =============================================================================
# setup-host.sh -- doctor prasyarat fleet-compliance (Linux native / VM / WSL)
# =============================================================================
# Pemakaian:
#   scripts/setup-host.sh            # periksa saja (default, tidak mengubah host)
#   scripts/setup-host.sh --install  # pasang paket prasyarat via apt/dnf/pacman
#
# Skrip ini TIDAK membuat VM, tidak mengubah firewall/SSH, dan tidak
# mengonfigurasi kebijakan keamanan host. Untuk WSL gunakan
# scripts/setup-wsl.sh --apply lebih dulu untuk mengaktifkan systemd.
# =============================================================================
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
MODE="check"

usage() {
  cat <<'EOF'
Pemakaian: scripts/setup-host.sh [--check|--install]

  --check   periksa prasyarat dan lingkungan (default, non-destruktif)
  --install pasang paket prasyarat yang dibutuhkan (butuh root/sudo;
            memakai apt-get, dnf, atau pacman bila tersedia)
  -h,--help tampilkan bantuan ini
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --check) MODE="check" ;;
    --install) MODE="install" ;;
    -h|--help) usage; exit 0 ;;
    *) echo "ERROR: argumen tidak dikenal: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

is_wsl() {
  [ -n "${WSL_DISTRO_NAME:-}" ] \
    || [ -n "${WSL_INTEROP:-}" ] \
    || [ -e /proc/sys/fs/binfmt_misc/WSLInterop ] \
    || grep -qiE 'microsoft|wsl' /proc/version 2>/dev/null
}

run_install() {
  local -a sudo_cmd=()
  if [ "$(id -u)" -ne 0 ]; then
    if command -v sudo >/dev/null 2>&1; then
      sudo_cmd=(sudo)
    else
      echo "ERROR: --install membutuhkan root atau sudo." >&2
      exit 1
    fi
  fi

  echo "== Memasang paket prasyarat =="
  if command -v apt-get >/dev/null 2>&1; then
    "${sudo_cmd[@]}" env DEBIAN_FRONTEND=noninteractive apt-get update
    "${sudo_cmd[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y \
      python3 python3-yaml ansible-core curl tar util-linux iproute2 \
      ca-certificates openssh-client
  elif command -v dnf >/dev/null 2>&1; then
    "${sudo_cmd[@]}" dnf install -y \
      python3 python3-pyyaml ansible-core curl tar util-linux iproute \
      ca-certificates openssh-clients
  elif command -v pacman >/dev/null 2>&1; then
    "${sudo_cmd[@]}" pacman -Sy --noconfirm --needed \
      python python-yaml ansible curl tar util-linux iproute2 \
      ca-certificates openssh
  else
    echo "ERROR: package manager tidak dikenali (apt-get/dnf/pacman tidak ada)." >&2
    echo "Pasang manual: python3, ansible, curl, tar, util-linux, iproute2, OpenSSH client." >&2
    exit 1
  fi
  echo "Paket prasyarat selesai dipasang."
  echo
  MODE="check"
}

if [ "$MODE" = "install" ]; then
  run_install
fi

# --- Deteksi lingkungan ------------------------------------------------------
platform="linux-native"
virt=""
if is_wsl; then
  platform="wsl"
elif command -v systemd-detect-virt >/dev/null 2>&1; then
  virt="$(systemd-detect-virt 2>/dev/null || true)"
  case "$virt" in
    ""|none) platform="linux-native" ;;
    docker|podman|lxc|lxc-libvirt|systemd-nspawn|container-other) platform="container ($virt)" ;;
    *) platform="vm ($virt)" ;;
  esac
fi

echo "== Lingkungan =="
distro="$(. /etc/os-release 2>/dev/null && printf '%s' "${PRETTY_NAME:-Linux}")"
echo "  Platform    : $platform"
echo "  Distro      : ${distro:-tidak diketahui}"
echo "  Arsitektur  : $(uname -m)"
echo "  Kernel      : $(uname -r)"
echo "  Repo root   : $ROOT"

# --- Filesystem repo ---------------------------------------------------------
fs_type="$(findmnt -no FSTYPE -T "$ROOT" 2>/dev/null || echo unknown)"
fs_ok=1
case "$ROOT" in
  /mnt/[a-zA-Z]/*) fs_ok=0 ;;
esac
case "$fs_type" in
  ext2|ext3|ext4|xfs|btrfs) ;;
  *) fs_ok=0 ;;
esac
if [ "$fs_ok" -eq 1 ]; then
  printf '  [OK]   filesystem repo: %s\n' "$fs_type"
else
  echo "  [WARN] filesystem repo: $fs_type ($ROOT)"
  echo "         Gunakan filesystem Linux lokal (mis. ~/fleet-compliance di ext4),"
  echo "         bukan /mnt/c (WSL), shared folder VM, atau filesystem network."
fi

# --- systemd -----------------------------------------------------------------
pid1="$(ps -p 1 -o comm= 2>/dev/null || echo unknown)"
echo "  Init/PID 1  : $pid1"
systemd_ready=1
if [ "$pid1" = "systemd" ] && [ -d /run/systemd/system ]; then
  printf '  [OK]   systemd sistem aktif\n'
  user_state="$(systemctl --user is-system-running 2>/dev/null || true)"
  case "$user_state" in
    running|degraded) printf '  [OK]   systemd --user: %s\n' "$user_state" ;;
    *)
      echo "  [WARN] systemd --user belum berjalan (state: ${user_state:-unknown})"
      echo "         Pastikan login sesi user (bukan su) dan XDG_RUNTIME_DIR=/run/user/$(id -u)."
      systemd_ready=0
      ;;
  esac
else
  echo "  [WARN] systemd tidak aktif sebagai PID 1"
  if [ "$platform" = "wsl" ]; then
    echo "         WSL: jalankan 'sudo scripts/setup-wsl.sh --apply', lalu"
    echo "         'wsl --shutdown' dari Windows dan buka WSL lagi."
  else
    echo "         Timer systemd --user dan mode system scope membutuhkan systemd."
  fi
  systemd_ready=0
fi

# --- Linger (opsional untuk timer user) --------------------------------------
if command -v loginctl >/dev/null 2>&1; then
  linger="$(loginctl show-user "${USER:-$(id -un)}" -p Linger --value 2>/dev/null || true)"
  if [ "$linger" = "yes" ]; then
    printf '  [OK]   linger user: yes\n'
  else
    printf '  [INFO] linger user: %s (opsional; aktifkan dengan: loginctl enable-linger %s)\n' "${linger:-unknown}" "${USER:-$(id -un)}"
  fi
fi

# --- Prasyarat perintah ------------------------------------------------------
echo
echo "== Prasyarat =="
missing=0
for command_name in python3 ansible ansible-playbook curl tar systemctl findmnt; do
  if command -v "$command_name" >/dev/null 2>&1; then
    printf 'OK      %-18s %s\n' "$command_name" "$(command -v "$command_name")"
  else
    printf 'MISSING %-18s\n' "$command_name"
    missing=1
  fi
done

python_minor_ok=1
if command -v python3 >/dev/null 2>&1; then
  python_minor_ok="$(python3 - <<'PY'
import sys
print(1 if sys.version_info >= (3, 10) else 0)
PY
)"
  if [ "$python_minor_ok" -eq 1 ]; then
    printf 'OK      %-18s %s\n' "python3 >= 3.10" "$(python3 --version 2>&1)"
  else
    printf 'MISSING %-18s butuh >= 3.10, ada %s\n' "python3 >= 3.10" "$(python3 --version 2>&1)"
    missing=1
  fi
fi

if python3 -c 'import yaml' >/dev/null 2>&1; then
  printf 'OK      %-18s (opsional, fallback parser tersedia)\n' "PyYAML"
else
  printf 'INFO    %-18s belum ada (opsional, fallback parser tersedia)\n' "PyYAML"
fi

if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
  printf 'OK      %-18s %s\n' "docker compose" "$(docker compose version --short)"
else
  echo "INFO    docker compose v2 tidak ada (opsional; mode rootless memakai binary lokal)"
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
if [ "$missing" -eq 1 ]; then
  echo "Ada prasyarat yang belum tersedia. Pasang dengan:"
  echo "  scripts/setup-host.sh --install"
  echo "(atau instal manual: python3 >=3.10, ansible, curl, tar, util-linux, iproute2)"
else
  echo "Semua prasyarat inti tersedia."
fi

if [ "$systemd_ready" -ne 1 ]; then
  echo "systemd belum siap: timer dan stack persisten membutuhkan systemd --user."
fi

echo
echo "Langkah berikut (mode lokal/rootless di host ini):"
echo "  cp .env.example .env && chmod 600 .env   # ganti GRAFANA_ADMIN_PASSWORD"
echo "  scripts/install-local-stack.sh"
echo "  (cd ansible && ANSIBLE_CONFIG=ansible.cfg ansible-playbook -i inventory/hosts.ini playbooks/site.yml)"
echo "  scripts/start-stack.sh"
echo
echo "Untuk fleet VM: isi ansible/inventory/hosts.ssh.ini, lalu jalankan:"
echo "  scripts/prepare-ssh-deploy.sh"
echo
echo "Catatan: skrip ini tidak mengubah firewall/SSH atau kebijakan keamanan host."
