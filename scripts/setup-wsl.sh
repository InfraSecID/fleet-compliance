#!/usr/bin/env bash
# =============================================================================
# setup-wsl.sh -- periksa dan siapkan WSL2 untuk fleet-compliance
# =============================================================================
# MENGAPA script ini ada:
#   - Mode rootless/timer membutuhkan systemd --user di dalam WSL.
#   - WSL default sering belum mengaktifkan systemd di /etc/wsl.conf.
#   - Repo di /mnt/c (DrvFs/9p) bermasalah untuk permission, symlink, dan
#     performa; clone harus di filesystem Linux (mis. ~/fleet-compliance).
#   - Linger diperlukan agar systemd --user/timer tetap hidup setelah
#     terminal WSL ditutup (opsional tetapi disarankan untuk demo stabil).
#
# Pemakaian:
#   scripts/setup-wsl.sh              # cek kesiapan (non-destruktif)
#   sudo scripts/setup-wsl.sh --apply # tulis [boot] systemd=true + linger
#
# Setelah --apply: jalankan `wsl --shutdown` dari Windows PowerShell/CMD,
# buka lagi WSL, lalu jalankan scripts/setup-host.sh.
# =============================================================================
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
MODE="check"
WSL_CONF="${FLEET_WSL_CONF:-/etc/wsl.conf}"

usage() {
  cat <<'EOF'
Pemakaian: scripts/setup-wsl.sh [--check|--apply]

  --check   periksa kesiapan WSL (default, tidak mengubah file)
  --apply   aktifkan systemd=true di /etc/wsl.conf (butuh root/sudo)
            lalu coba aktifkan linger untuk user pemanggil sudo
  -h,--help tampilkan bantuan ini

Setelah --apply, jalankan `wsl --shutdown` dari Windows lalu buka WSL lagi.
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --check) MODE="check" ;;
    --apply) MODE="apply" ;;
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
  echo "ERROR: skrip ini hanya untuk WSL. Lingkungan ini terdeteksi sebagai Linux native/VM." >&2
  echo "Untuk Linux native/VM gunakan: scripts/setup-host.sh" >&2
  exit 2
fi

echo "== Pemeriksaan WSL =="
distro="${WSL_DISTRO_NAME:-}"
if [ -z "$distro" ] && [ -r /etc/os-release ]; then
  # shellcheck disable=SC1091
  distro="$(. /etc/os-release && printf '%s' "${PRETTY_NAME:-Linux}")"
fi
echo "  Distro      : ${distro:-tidak diketahui}"
echo "  Kernel      : $(uname -r)"
echo "  Repo        : $ROOT"

needs_restart=0
ready=1

# 1. Filesystem repo harus filesystem Linux, bukan DrvFs /mnt/c.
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
  echo "  [WARN] repo berada di filesystem $fs_type ($ROOT)."
  echo "         Pindahkan ke filesystem Linux WSL, misal: ~/fleet-compliance"
  echo "         (/mnt/c lambat, permission/symlink bisa bermasalah, dan noexec)."
else
  echo "  [OK]   filesystem repo: $fs_type"
fi

# 2. /etc/wsl.conf [boot] systemd=true.
systemd_on=0
if [ "$(ps -p 1 -o comm= 2>/dev/null || true)" = "systemd" ] && [ -d /run/systemd/system ]; then
  systemd_on=1
fi

if wsl_conf_systemd_enabled; then
  echo "  [OK]   $WSL_CONF: [boot] systemd=true"
else
  echo "  [WARN] $WSL_CONF belum berisi [boot] systemd=true"
  ready=0
fi

if [ "$systemd_on" -eq 1 ]; then
  echo "  [OK]   PID 1: systemd aktif"
  user_state="$(systemctl --user is-system-running 2>/dev/null || true)"
  case "$user_state" in
    running|degraded) echo "  [OK]   systemd --user: $user_state" ;;
    *) echo "  [WARN] systemd --user belum berjalan (state: ${user_state:-unknown})"; ready=0 ;;
  esac
else
  echo "  [WARN] PID 1 bukan systemd (systemd belum aktif di WSL ini)"
  ready=0
fi

# 3. Linger untuk user (opsional, disarankan agar timer tetap hidup).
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
  echo "         Opsional: sudo loginctl enable-linger ${real_user:-<user>} agar timer/stack"
  echo "         systemd --user tetap hidup setelah terminal WSL ditutup."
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
      echo "ERROR: tidak bisa menulis $WSL_CONF. Jalankan dengan sudo:" >&2
      echo "  sudo $0 --apply" >&2
      exit 1
    fi
    apply_systemd_conf
    echo "  [UBAH] $WSL_CONF: [boot] systemd=true ditulis (backup: ${WSL_CONF}.fleet-bak)"
    needs_restart=1
  fi
  if [ "$systemd_on" -eq 1 ] && [ -n "$real_user" ] && [ "$real_user" != "root" ] && [ "$linger" != "yes" ]; then
    if loginctl enable-linger "$real_user" 2>/dev/null; then
      echo "  [UBAH] linger diaktifkan untuk $real_user"
    else
      echo "  [INFO] tidak dapat mengaktifkan linger otomatis; jalankan: sudo loginctl enable-linger $real_user"
    fi
  fi
  if [ "$needs_restart" -eq 1 ] || [ "$systemd_on" -ne 1 ]; then
    cat <<'EOF'

Langkah berikutnya (dari Windows PowerShell/CMD):
  wsl --shutdown
Lalu buka lagi WSL dan jalankan:
  scripts/setup-wsl.sh
  scripts/setup-host.sh --install
EOF
    exit 0
  fi
fi

# 5. Prasyarat dasar.
missing=0
for cmd in python3 ansible ansible-playbook curl tar systemctl findmnt; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "  [MISS] perintah: $cmd"
    missing=1
  fi
done
if [ "$missing" -eq 1 ]; then
  echo "         Pasang dengan: scripts/setup-host.sh --install (butuh sudo)"
  ready=0
else
  echo "  [OK]   prasyarat dasar tersedia"
fi

echo
echo "Catatan WSL:"
echo "- Windows Firewall tetap boundary jaringan sebenarnya; ufw/auditd di WSL"
echo "  hanya mengatur namespace Linux di dalam WSL."
echo "- Clone repo di ~ (ext4 WSL), bukan /mnt/c."
echo "- Prometheus/Grafana bind ke 127.0.0.1: dari browser Windows gunakan"
echo "  http://localhost:3000 (localhostForwarding WSL default)."
echo "- 'wsl --shutdown' menghentikan seluruh proses WSL; setelah dibuka lagi"
echo "  jalankan scripts/start-stack.sh (timer systemd --user ikut hidup lagi)."

if [ "$MODE" = "check" ] && [ "$ready" -ne 1 ]; then
  echo
  echo "Belum siap. Jika systemd belum aktif, jalankan:"
  echo "  sudo scripts/setup-wsl.sh --apply"
  echo "lalu 'wsl --shutdown' dari Windows dan buka WSL lagi."
  exit 1
fi
echo
echo "WSL siap untuk mode lokal/rootless."
