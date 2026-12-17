#!/usr/bin/env bash
# =============================================================================
# setup-host.sh -- fleet-compliance prerequisite checker (native Linux / VM / WSL)
# =============================================================================
# Usage:
#   scripts/setup-host.sh            # check only (default; does not change the host)
#   scripts/setup-host.sh --install  # install prerequisites via apt/dnf/pacman
#
# This script does NOT create VMs, change the firewall/SSH, or configure host
# security policies. For WSL, first run scripts/setup-wsl.sh --apply to enable systemd.
# =============================================================================
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
MODE="check"

usage() {
  cat <<'EOF'
Usage: scripts/setup-host.sh [--check|--install]

  --check   check prerequisites and environment (default, non-destructive)
  --install install required prerequisite packages (requires root/sudo;
            uses apt-get, dnf, or pacman if available)
  -h,--help show this help
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --check) MODE="check" ;;
    --install) MODE="install" ;;
    -h|--help) usage; exit 0 ;;
    *) echo "ERROR: unknown argument: $1" >&2; usage >&2; exit 2 ;;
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
      echo "ERROR: --install requires root or sudo." >&2
      exit 1
    fi
  fi

  echo "== Installing prerequisite packages =="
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
    echo "ERROR: package manager not recognized (apt-get/dnf/pacman not found)." >&2
    echo "Install manually: python3, ansible, curl, tar, util-linux, iproute2, OpenSSH client." >&2
    exit 1
  fi
  echo "Prerequisite packages installed."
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

echo "== Environment =="
distro="$(. /etc/os-release 2>/dev/null && printf '%s' "${PRETTY_NAME:-Linux}")"
echo "  Platform    : $platform"
echo "  Distribution: ${distro:-unknown}"
echo "  Architecture: $(uname -m)"
echo "  Kernel      : $(uname -r)"
echo "  Repository  : $ROOT"

# --- Repository filesystem --------------------------------------------------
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
  printf '  [OK]   repository filesystem: %s\n' "$fs_type"
else
  echo "  [WARN] repository filesystem: $fs_type ($ROOT)"
  echo "         Use a local Linux filesystem (e.g. ~/fleet-compliance on ext4),"
  echo "         not /mnt/c (WSL), a VM shared folder, or a network filesystem."
fi

# --- systemd -----------------------------------------------------------------
pid1="$(ps -p 1 -o comm= 2>/dev/null || echo unknown)"
echo "  Init/PID 1  : $pid1"
systemd_ready=1
if [ "$pid1" = "systemd" ] && [ -d /run/systemd/system ]; then
  printf '  [OK]   system systemd is active\n'
  user_state="$(systemctl --user is-system-running 2>/dev/null || true)"
  case "$user_state" in
    running|degraded) printf '  [OK]   systemd --user: %s\n' "$user_state" ;;
    *)
      echo "  [WARN] systemd --user is not running (state: ${user_state:-unknown})"
      echo "         Ensure you logged in as the user (not via su) and XDG_RUNTIME_DIR=/run/user/$(id -u)."
      systemd_ready=0
      ;;
  esac
else
  echo "  [WARN] systemd is not active as PID 1"
  if [ "$platform" = "wsl" ]; then
    echo "         WSL: run 'sudo scripts/setup-wsl.sh --apply', then"
    echo "         run 'wsl --shutdown' from Windows and reopen WSL."
  else
    echo "         The systemd --user timer and system-scope mode require systemd."
  fi
  systemd_ready=0
fi

# --- Linger (optional for user timers) --------------------------------------
if command -v loginctl >/dev/null 2>&1; then
  linger="$(loginctl show-user "${USER:-$(id -un)}" -p Linger --value 2>/dev/null || true)"
  if [ "$linger" = "yes" ]; then
    printf '  [OK]   linger user: yes\n'
  else
    printf '  [INFO] user lingering: %s (optional; enable with: loginctl enable-linger %s)\n' "${linger:-unknown}" "${USER:-$(id -un)}"
  fi
fi

# --- Command prerequisites --------------------------------------------------
echo
echo "== Prerequisites =="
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
    printf 'MISSING %-18s requires >= 3.10, found %s\n' "python3 >= 3.10" "$(python3 --version 2>&1)"
    missing=1
  fi
fi

if python3 -c 'import yaml' >/dev/null 2>&1; then
  printf 'OK      %-18s (optional; fallback parser available)\n' "PyYAML"
else
  printf 'INFO    %-18s not installed (optional; fallback parser is available)\n' "PyYAML"
fi

if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
  printf 'OK      %-18s %s\n' "docker compose" "$(docker compose version --short)"
else
  echo "INFO    docker compose v2 not found (optional; rootless mode uses local binaries)"
fi

echo
echo "Binary stack lokal di .local/bin:"
for binary in prometheus promtool alertmanager amtool grafana node_exporter; do
  if [ -x "$ROOT/.local/bin/$binary" ]; then
    printf 'OK      %-18s %s\n' "$binary" "$ROOT/.local/bin/$binary"
  else
    printf 'MISSING %-18s (run scripts/install-local-stack.sh)\n' "$binary"
  fi
done

echo
if [ "$missing" -eq 1 ]; then
  echo "Some prerequisites are missing. Install them with:"
  echo "  scripts/setup-host.sh --install"
  echo "(or install manually: python3 >=3.10, ansible, curl, tar, util-linux, iproute2)"
else
  echo "All core prerequisites are available."
fi

if [ "$systemd_ready" -ne 1 ]; then
  echo "systemd is not ready: timers and a persistent stack require systemd --user."
fi

echo
echo "Next steps (local/rootless mode on this host):"
echo "  cp .env.example .env && chmod 600 .env   # replace GRAFANA_ADMIN_PASSWORD"
echo "  scripts/install-local-stack.sh"
echo "  (cd ansible && ANSIBLE_CONFIG=ansible.cfg ansible-playbook -i inventory/hosts.ini playbooks/site.yml)"
echo "  scripts/start-stack.sh"
echo
echo "For a VM fleet: edit ansible/inventory/hosts.ssh.ini, then run:"
echo "  scripts/prepare-ssh-deploy.sh"
echo
echo "Note: this script does not change the firewall/SSH or host security policies."
