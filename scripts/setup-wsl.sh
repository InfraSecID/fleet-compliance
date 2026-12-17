#!/usr/bin/env bash
# =============================================================================
# setup-wsl.sh -- check and prepare WSL2 for fleet-compliance
# =============================================================================
# WHY this script exists:
#   - Rootless mode/timers require systemd --user inside WSL.
#   - WSL often does not have systemd enabled in /etc/wsl.conf by default.
#   - A repository on /mnt/c (DrvFs/9p) can have permission, symlink, and
#     performance issues; clone it to the Linux filesystem (e.g. ~/fleet-compliance).
#   - Lingering is needed to keep systemd --user/timers running after the WSL
#     terminal closes (optional, but recommended for a stable demo).
#
# Usage:
#   scripts/setup-wsl.sh              # check readiness (non-destructive)
#   sudo scripts/setup-wsl.sh --apply # write [boot] systemd=true + enable lingering
#
# After --apply: run `wsl --shutdown` from Windows PowerShell/CMD, reopen WSL,
# then run scripts/setup-host.sh.
# =============================================================================
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
MODE="check"
WSL_CONF="${FLEET_WSL_CONF:-/etc/wsl.conf}"

usage() {
  cat <<'EOF'
Usage: scripts/setup-wsl.sh [--check|--apply]

  --check   check WSL readiness (default; does not modify files)
  --apply   enable systemd=true in /etc/wsl.conf (requires root/sudo),
            then try to enable lingering for the user who invoked sudo
  -h,--help show this help

After --apply, run `wsl --shutdown` from Windows, then reopen WSL.
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --check) MODE="check" ;;
    --apply) MODE="apply" ;;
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

wsl_conf_systemd_enabled() {
  [ -f "$WSL_CONF" ] || return 1
  awk '
    function trim(s) { sub(/^[ \t\r]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
    /^[ \t]*\[/ {
      t = trim($0)
      in_boot = (tolower(t) == "[boot]")
      next
    }
    in_boot {
      t = trim($0)
      if (t == "" || t ~ /^#/) next
      n = split(t, a, "=")
      if (n >= 2 && trim(a[1]) == "systemd") {
        found = 1
        if (tolower(trim(a[2])) == "true") ok = 1
      }
    }
    END { exit((found && ok) ? 0 : 1) }
  ' "$WSL_CONF"
}

apply_systemd_conf() {
  local tmp
  if [ -f "$WSL_CONF" ]; then
    [ -f "${WSL_CONF}.fleet-bak" ] || cp -a "$WSL_CONF" "${WSL_CONF}.fleet-bak"
  fi
  tmp="$(mktemp "${WSL_CONF}.fleet.XXXXXX")"
  if [ -f "$WSL_CONF" ]; then
    awk '
      function trim(s) { sub(/^[ \t\r]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
      BEGIN { in_boot = 0; done = 0; saw_boot = 0 }
      /^[ \t]*\[/ {
        t = trim($0)
        if (in_boot && !done) { print "systemd=true"; done = 1 }
        in_boot = (tolower(t) == "[boot]")
        if (in_boot) saw_boot = 1
        print $0
        next
      }
      in_boot {
        t = trim($0)
        if (tolower(t) ~ /^systemd[ \t]*=/) {
          if (!done) { print "systemd=true"; done = 1 }
          next
        }
      }
      { print $0 }
      END {
        if (in_boot && !done) { print "systemd=true"; done = 1 }
        if (!saw_boot) { print ""; print "[boot]"; print "systemd=true" }
      }
    ' "$WSL_CONF" > "$tmp"
    chmod --reference="$WSL_CONF" "$tmp" 2>/dev/null || chmod 0644 "$tmp"
  else
    printf '[boot]\nsystemd=true\n' > "$tmp"
    chmod 0644 "$tmp"
  fi
  mv "$tmp" "$WSL_CONF"
}

if ! is_wsl; then
  echo "ERROR: this script is only for WSL. This environment was detected as native Linux/a VM." >&2
  echo "For native Linux/VM, use: scripts/setup-host.sh" >&2
  exit 2
fi

echo "== WSL check =="
distro="${WSL_DISTRO_NAME:-}"
if [ -z "$distro" ] && [ -r /etc/os-release ]; then
  # shellcheck disable=SC1091
  distro="$(. /etc/os-release && printf '%s' "${PRETTY_NAME:-Linux}")"
fi
echo "  Distribution: ${distro:-unknown}"
echo "  Kernel      : $(uname -r)"
echo "  Repo        : $ROOT"

needs_restart=0
ready=1

# 1. The repository must be on a Linux filesystem, not DrvFs /mnt/c.
fs_type="$(findmnt -no FSTYPE -T "$ROOT" 2>/dev/null || echo unknown)"
fs_warn=0
case "$ROOT" in
  /mnt/[a-zA-Z]/*) fs_warn=1 ;;
esac
case "$fs_type" in
  ext2|ext3|ext4|xfs|btrfs) ;;
  *) fs_warn=1 ;;
esac
if [ "$fs_warn" -eq 1 ]; then
  echo "  [WARN] repository is on filesystem $fs_type ($ROOT)."
  echo "         Move it to the WSL Linux filesystem, e.g.: ~/fleet-compliance"
  echo "         (/mnt/c is slow; permissions/symlinks may be problematic, and it may be noexec)."
else
  echo "  [OK]   repository filesystem: $fs_type"
fi

# 2. /etc/wsl.conf [boot] systemd=true.
systemd_on=0
if [ "$(ps -p 1 -o comm= 2>/dev/null || true)" = "systemd" ] && [ -d /run/systemd/system ]; then
  systemd_on=1
fi

if wsl_conf_systemd_enabled; then
  echo "  [OK]   $WSL_CONF: [boot] systemd=true"
else
  echo "  [WARN] $WSL_CONF does not contain [boot] systemd=true"
  ready=0
fi

if [ "$systemd_on" -eq 1 ]; then
  echo "  [OK]   PID 1: systemd active"
  user_state="$(systemctl --user is-system-running 2>/dev/null || true)"
  case "$user_state" in
    running|degraded) echo "  [OK]   systemd --user: $user_state" ;;
    *) echo "  [WARN] systemd --user is not running (state: ${user_state:-unknown})"; ready=0 ;;
  esac
else
  echo "  [WARN] PID 1 is not systemd (systemd is not active in this WSL instance)"
  ready=0
fi

# 3. User lingering (optional, recommended to keep timers running).
real_user="${SUDO_USER:-${USER:-}}"
if [ -n "$real_user" ] && linger_value="$(loginctl show-user "$real_user" -p Linger --value 2>/dev/null || true)" && [ -n "$linger_value" ]; then
  linger="$linger_value"
else
  linger="unknown"
fi
if [ "$linger" = "yes" ]; then
  echo "  [OK]   linger user ${real_user:-?}: yes"
else
  echo "  [INFO] linger user ${real_user:-?}: ${linger}"
  echo "         Optional: sudo loginctl enable-linger ${real_user:-<user>} to keep the timer/stack"
  echo "         running under systemd --user after the WSL terminal closes."
fi

# 4. Mode --apply.
if [ "$MODE" = "apply" ]; then
  if ! wsl_conf_systemd_enabled; then
    can_write=0
    if [ -e "$WSL_CONF" ]; then
      [ -w "$WSL_CONF" ] && can_write=1
    else
      [ -w "$(dirname "$WSL_CONF")" ] && can_write=1
    fi
    if [ "$can_write" -ne 1 ]; then
      echo
      echo "ERROR: cannot write to $WSL_CONF. Run with sudo:" >&2
      echo "  sudo $0 --apply" >&2
      exit 1
    fi
    apply_systemd_conf
    echo "  [CHANGED] $WSL_CONF: wrote [boot] systemd=true (backup: ${WSL_CONF}.fleet-bak)"
    needs_restart=1
  fi
  if [ "$systemd_on" -eq 1 ] && [ -n "$real_user" ] && [ "$real_user" != "root" ] && [ "$linger" != "yes" ]; then
    if loginctl enable-linger "$real_user" 2>/dev/null; then
      echo "  [CHANGED] lingering enabled for $real_user"
    else
      echo "  [INFO] could not enable lingering automatically; run: sudo loginctl enable-linger $real_user"
    fi
  fi
  if [ "$needs_restart" -eq 1 ] || [ "$systemd_on" -ne 1 ]; then
    cat <<'EOF'

Next steps (from Windows PowerShell/CMD):
  wsl --shutdown
Then reopen WSL and run:
  scripts/setup-wsl.sh
  scripts/setup-host.sh --install
EOF
    exit 0
  fi
fi

# 5. Basic prerequisites.
missing=0
for cmd in python3 ansible ansible-playbook curl tar systemctl findmnt; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "  [MISSING] command: $cmd"
    missing=1
  fi
done
if [ "$missing" -eq 1 ]; then
  echo "         Install with: scripts/setup-host.sh --install (requires sudo)"
  ready=0
else
  echo "  [OK]   basic prerequisites are available"
fi

echo
echo "WSL notes:"
echo "- Windows Firewall remains the actual network boundary; ufw/auditd in WSL"
echo "  only manage the Linux namespace inside WSL."
echo "- Clone the repository in ~ (WSL ext4), not /mnt/c."
echo "- Prometheus/Grafana bind to 127.0.0.1: use http://localhost:3000"
echo "  from a Windows browser (WSL localhostForwarding is enabled by default)."
echo "- 'wsl --shutdown' stops all WSL processes; after reopening WSL,"
echo "  run scripts/start-stack.sh (systemd --user timers will resume too)."

if [ "$MODE" = "check" ] && [ "$ready" -ne 1 ]; then
  echo
  echo "Not ready. If systemd is not active, run:"
  echo "  sudo scripts/setup-wsl.sh --apply"
  echo "then run 'wsl --shutdown' from Windows and reopen WSL."
  exit 1
fi
echo
echo "WSL is ready for local/rootless mode."
