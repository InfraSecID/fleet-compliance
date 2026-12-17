# Linux Fleet Management & Compliance Dashboard

Portfolio project untuk inventarisasi tiga node Linux, pemeriksaan baseline
keamanan, deteksi config drift, observability, alerting, dan laporan mingguan.
Seluruh komponen dapat dijalankan di **Linux native**, **WSL2 di Windows**, atau
**fleet VM nyata** lewat SSH. Mode lokal adalah simulasi proses di satu kernel,
bukan pengganti isolasi VM.

## Dukungan lingkungan

| Lingkungan | Mode yang disarankan | Yang dijalankan | Catatan |
|---|---|---|---|
| **Linux native** (fisik/laptop, systemd) | Rootless lokal | 3 Node Exporter proses + checker timer `systemd --user` + Prometheus/Alertmanager/Grafana lokal | Paling mudah; check compliance menilai host Linux itu sendiri |
| **WSL2** (Windows 10 2004+/Windows 11) | Rootless lokal di dalam WSL | Sama seperti Linux native, di dalam distro WSL | **Wajib mengaktifkan systemd** di `/etc/wsl.conf`; clone repo di filesystem Linux WSL (`~`), bukan `/mnt/c` |
| **VM fleet** (3 VM Ubuntu/Debian) | Inventory SSH + system scope | Checker/Node Exporter sebagai service systemd di tiap VM; stack observability di controller | Controller bisa Linux native, VM lain, atau WSL yang punya akses jaringan ke VM |
| Docker (opsional di semua lingkungan) | `FLEET_STACK_MODE=docker` | Prometheus/Alertmanager/Grafana via Docker Compose | Di WSL dengan Docker Desktop, mode rootless lebih direkomendasikan (`FLEET_STACK_MODE=local`) |

Ringkasan singkat:

- **Linux native** → jalankan langsung di host; semua fitur termasuk timer.
- **WSL2** → aktifkan systemd lewat `sudo scripts/setup-wsl.sh --apply`, restart
  WSL (`wsl --shutdown`), lalu pakai langkah yang sama dengan Linux native.
- **VM** → siapkan 3 VM, isi `ansible/inventory/hosts.ssh.ini`, jalankan
  preflight, lalu deploy playbook dengan `-e node_exporter_systemd_scope=system`.

## Arsitektur

```mermaid
flowchart LR
  A[Ansible controller] -->|deploy over SSH / local| B[3 fleet nodes]
  B --> C[Node Exporter :9100]
  D[Compliance checker + systemd timer] -->|atomic .prom file| C
  C -->|scrape every 15s| E[Prometheus]
  E --> F[Grafana dashboard]
  E --> G[Alertmanager]
  G --> H[Optional webhook]
  E -->|query_range| I[Weekly HTML report]
```

Node Exporter textfile collector dipakai karena compliance adalah *state* saat
ini, bukan event stream. Prometheus melakukan scrape pull sehingga bisa
membedakan node mati (`up == 0`) dari check yang gagal. Semua file dan service
diprovide dari repository agar demo dapat diulang dan direview.

## Isi project

| Fase | Implementasi |
|---|---|
| 0 | [docs/architecture.md](docs/architecture.md), komponen dan baseline |
| 1 | [ansible/inventory/](ansible/inventory/), [docs/inventory.md](docs/inventory.md) |
| 2 | Role Node Exporter dan playbook deploy |
| 3 | Checker Python, 12 checks, textfile metrics, timer systemd |
| 4 | Compose, Prometheus rules, Alertmanager, Grafana datasource/dashboard |
| 5 | Baseline per role dan metric `config_drift` + alert |
| 6 | Generator laporan HTML dan systemd timer Senin 07:00 |
| 7 | README ini, [docs/runbook.md](docs/runbook.md), [docs/video-script.md](docs/video-script.md) |

## Prasyarat

### Umum (semua lingkungan)

- Host Linux dengan **systemd** (sebagai PID 1) dan `systemd --user` yang
  berjalan; Python 3.10+; `ansible`/`ansible-playbook`; `curl`; `tar`;
  `util-linux` (`findmnt`, `systemctl`); `iproute2`. PyYAML opsional (checker
  punya fallback parser YAML subset).
- systemd scope `--user` dipakai untuk mode rootless lokal; system scope
  membutuhkan sudo/root untuk deploy VM.
- Stack observability memakai salah satu backend:
  - **Rootless lokal (default, tanpa Docker/root):** binary ter-pin Prometheus,
    Alertmanager, Grafana, Node Exporter di `.local/`.
  - **Docker Engine + Compose v2:** service berjalan sebagai container.
- Akses SSH key dan tiga VM bila memakai mode VM (`hosts.ssh.ini`).
- Port loopback: `3000` (Grafana), `9090` (Prometheus), `9093`
  (Alertmanager), `9095` (webhook sink lokal opsional), `9100–9102`
  (Node Exporter simulasi 3 node).

Cek kesiapan host dan pasang paket prasyarat dasar:

```bash
scripts/setup-host.sh             # doctor lintas platform (non-destruktif)
scripts/setup-host.sh --install   # pasang python3/PyYAML/ansible-core/curl/tar/...
                                  # butuh sudo; mendukung apt-get, dnf, pacman
```

`setup-host.sh` mendeteksi Linux native, VM (`systemd-detect-virt`), container,
atau WSL; juga memeriksa filesystem repo, status `systemd --user`, linger, dan
binary stack lokal. Unduh binary ter-pin (idempotent, tanpa root):

```bash
scripts/install-local-stack.sh
```

### Khusus WSL2

- Windows 10 versi 2004+ atau Windows 11 dengan WSL2 dan distro Ubuntu/Debian.
- **systemd aktif di dalam WSL.** Jika belum, jalankan dari dalam WSL:

  ```bash
  scripts/setup-wsl.sh              # cek kesiapan WSL
  sudo scripts/setup-wsl.sh --apply # tulis [boot] systemd=true + linger
  ```

  Lalu dari Windows PowerShell/CMD: `wsl --shutdown`, buka WSL lagi, dan
  verifikasi dengan `scripts/setup-wsl.sh` (harus melaporkan siap). Manualnya,
  `/etc/wsl.conf` berisi:

  ```ini
  [boot]
  systemd=true
  ```

- **Clone repo di filesystem Linux WSL** (misal `~/fleet-compliance`), **bukan**
  `/mnt/c/...`. Filesystem DrvFs `/mnt/c` lambat, permission/symlink bisa
  bermasalah, dan sering `noexec`.
- Windows Firewall tetap menjadi boundary jaringan sebenarnya; `ufw`/`auditd`
  di WSL hanya mengatur namespace Linux di dalam WSL.

### Khusus VM fleet

- Tiga VM Ubuntu/Debian (bisa LXD, VirtualBox, VMware, KVM, cloud) dengan IP
  yang bisa dijangkau controller.
- Akun SSH khusus (misal `ansible`) dengan key-based auth dan sudo NOPASSWD
  untuk deploy.
- Port `9100` VM hanya diizinkan dari IP controller/Prometheus; jangan buka ke
  seluruh jaringan publik.

## Mulai cepat: Linux native (rootless, tanpa root)

Diuji di Linux Mint/Ubuntu tanpa passwordless sudo dan tanpa Docker. Semua
komponen berjalan sebagai user biasa lewat systemd `--user` + proses lokal yang
di-bind ke loopback.

```bash
git clone <url-repo> ~/fleet-compliance
cd ~/fleet-compliance

scripts/setup-host.sh --install     # sekali; pasang paket prasyarat
cp .env.example .env
# Ganti GRAFANA_ADMIN_PASSWORD dengan nilai kuat; webhook opsional.
chmod 600 .env

scripts/install-local-stack.sh      # unduh binary ter-pin ke .local/

cd ansible
ANSIBLE_CONFIG=ansible.cfg ansible -i inventory/hosts.ini fleet -m ping
ANSIBLE_CONFIG=ansible.cfg ansible-playbook -i inventory/hosts.ini playbooks/site.yml
cd ..

scripts/start-stack.sh

curl -fsS http://127.0.0.1:9100/metrics | grep -E '^(compliance_|config_drift)'
curl -fsS http://127.0.0.1:9090/-/healthy
curl -fsS http://127.0.0.1:3000/api/health
```

Dashboard: <http://127.0.0.1:3000> (login memakai kredensial `.env`).
Prometheus ada di <http://127.0.0.1:9090>; Alertmanager di
<http://127.0.0.1:9093>.

Catatan mode lokal:

- Tiga node (`fleet-web-01`, `fleet-db-01`, `fleet-bastion-01`) adalah proses
  logis di host yang sama (`ansible_connection=local`) dengan port `9100–9102`
  dan direktori state `state/<node>/`. Ketiganya berbagi kernel/akun Linux host;
  check yang bergantung pada service/kernel menggambarkan host tersebut, bukan
  tiga OS berbeda. Untuk isolasi nyata, pakai mode VM.
- `scripts/start-stack.sh` menjalankan stack rootless sebagai unit transient
  `systemd --user` `fleet-stack.service` agar tetap hidup setelah terminal
  ditutup. Unit ini oneshot + `RemainAfterExit=yes`; proses anak dibersihkan
  oleh `scripts/stop-stack.sh`. Tanpa `systemd --user`, script fallback ke
  `nohup` + pidfile di `.local/run/`.
- Startup Grafana di VM/WSL/laptop lambat bisa memakan **60–180 detik** untuk
  inisialisasi database/plugin; script menunggu health check sebelum selesai.
- Pada mode user-systemd, timer tetap bergantung pada sesi user. Bila harus
  terus berjalan setelah logout, aktifkan lingering secara sadar:
  `sudo loginctl enable-linger "$USER"` (membutuhkan hak administrator).
- Menghentikan stack: `scripts/stop-stack.sh` (Docker Compose dan/atau proses
  lokal; Node Exporter milik systemd tidak ikut dimatikan).

## WSL2 (Windows Subsystem for Linux)

WSL2 menjalankan distro Linux penuh di atas kernel WSL; project ini berjalan
di dalam distro tersebut dengan langkah yang sama seperti Linux native, asalkan
systemd aktif dan repo tidak berada di `/mnt/c`.

### 1. Siapkan WSL2 dan pindahkan repo ke filesystem Linux

Dari Windows PowerShell (jika belum ada distro):

```powershell
wsl --install -d Ubuntu
```

Di dalam terminal Ubuntu/WSL:

```bash
cd ~
git clone <url-repo> ~/fleet-compliance
cd ~/fleet-compliance
```

Jika repo sebelumnya di `/mnt/c/...`, clone ulang atau salin ke `~/` agar
berada di ext4 WSL, bukan DrvFs.

### 2. Aktifkan systemd dan linger

```bash
scripts/setup-wsl.sh
sudo scripts/setup-wsl.sh --apply
```

`--apply` membuat backup `/etc/wsl.conf.fleet-bak`, menulis `[boot] systemd=true`
(tanpa menghapus section lain), dan mencoba `loginctl enable-linger` untuk user
Anda. Setelah itu **dari Windows** jalankan:

```powershell
wsl --shutdown
```

Buka lagi terminal WSL, lalu verifikasi dari repo:

```bash
cd ~/fleet-compliance
scripts/setup-wsl.sh   # harus melaporkan "WSL siap untuk mode lokal/rootless"
```

Jika systemd belum mau aktif, periksa `/etc/wsl.conf` manual:

```ini
[boot]
systemd=true
```

...lalu `wsl --shutdown` lagi. Pada WSL dengan systemd aktif, `systemctl --user`
dan timer `fleet-compliance-*` dapat berjalan. Linger menjaga user manager/timer
tetap hidup setelah terminal terakhir ditutup (selama distro WSL belum
di-`wsl --shutdown`).

### 3. Jalankan stack di WSL

```bash
cd ~/fleet-compliance
scripts/setup-host.sh --install
cp .env.example .env && chmod 600 .env   # ganti GRAFANA_ADMIN_PASSWORD

scripts/install-local-stack.sh

cd ansible
ANSIBLE_CONFIG=ansible.cfg ansible-playbook -i inventory/hosts.ini playbooks/site.yml
cd ..

scripts/start-stack.sh
```

Akses dari browser Windows memakai alamat yang sama karena WSL2 meneruskan
localhost secara default (`localhostForwarding=true`):

- Grafana: <http://localhost:3000>
- Prometheus: <http://localhost:9090>
- Alertmanager: <http://localhost:9093>

Jika browser Windows tidak bisa membuka `localhost`, jalankan `curl` di dalam
WSL untuk memastikan stack sehat, lalu periksa pengaturan `localhostForwarding`
pada `%UserProfile%\.wslconfig`. Jangan mengubah service menjadi bind ke
`0.0.0.0` tanpa aturan firewall yang jelas. Jika memakai Docker Desktop untuk
WSL dan mode Compose bermasalah dengan `host network`, paksa mode rootless:

```bash
FLEET_STACK_MODE=local scripts/start-stack.sh
FLEET_STACK_MODE=local scripts/stop-stack.sh
```

### 4. Perilaku khusus WSL

- **`wsl --shutdown` menghentikan seluruh proses WSL**, termasuk stack dan
  timer user. Data tetap ada di `.local/run/data/`; setelah WSL dibuka lagi,
  timer berjalan kembali (jika linger aktif) dan jalankan
  `scripts/start-stack.sh` untuk menyalakan stack.
- Stack rootless memakai `systemd --user` di WSL. Tanpa systemd (WSL lama atau
  `[boot] systemd=true` belum aktif), timer dan scope `--user` tidak berjalan;
  selesaikan langkah `setup-wsl.sh --apply` lebih dulu.
- **Check compliance menilai lingkungan Linux di dalam WSL**, bukan Windows.
  Windows Firewall/Defender adalah boundary host sebenarnya; `ufw` dan `auditd`
  di WSL hanya mengatur/audit namespace Linux di dalam WSL. Kernel WSL dikelola
  Microsoft dan tidak semua fitur keamanan kernel identik dengan VM Linux penuh.
- **SSH server di WSL**: check `ssh_root_login`/`ssh_password_auth` membaca
  konfigurasi `/etc/ssh/sshd_config` + drop-in di WSL. Jika ingin SSH dari
  Windows/LAN ke WSL, aktifkan `sshd` dan siapkan port forwarding Windows
  (misal `netsh interface portproxy`); jangan buka firewall Windows secara
  sembarangan.
- **Hardening `/tmp`, `/var/tmp`, `/dev/shm` di WSL**: WSL memproses
  `/etc/fstab` saat boot (default `[automount] mountFsTab=true`). Setelah
  menambah entri fstab, jalankan `wsl --shutdown` lalu buka lagi; verifikasi
  dengan `findmnt -no TARGET,OPTIONS /tmp /var/tmp /dev/shm`.
- Untuk fleet compliance produksi dengan jaminan isolasi kernel/firewall/audit,
  gunakan mode **VM**, bukan WSL atau simulasi tiga proses lokal.

## Deploy ke VM (mode SSH, system scope)

Controller dapat berupa Linux native, VM lain, atau WSL2 yang bisa menjangkau
IP VM. Semua langkah dijalankan dari root repo.

1. Siapkan tiga VM Ubuntu/Debian dan akun SSH khusus (misal `ansible`) dengan
   sudo NOPASSWD untuk deploy. Batasi firewall VM agar port `9100` hanya
   menerima koneksi dari IP controller/Prometheus.
2. Buat kunci SSH dedicated (tidak pernah di-commit) dan salin ke tiap VM:

   ```bash
   ssh-keygen -t ed25519 -f ~/.ssh/id_ed25519_fleet
   ssh-copy-id -i ~/.ssh/id_ed25519_fleet.pub ansible@<ip-vm>
   ```

3. Ganti alamat dokumentasi di `ansible/inventory/hosts.ssh.ini`; sesuaikan
   `ansible_host`, `ansible_user`, key, dan source IP yang diizinkan. Jangan
   commit alamat sensitif atau private key.
4. Jalankan preflight (cek kunci, inventory, syntax playbook, SSH, dan sudo):

   ```bash
   scripts/prepare-ssh-deploy.sh
   ```

   `--syntax-only` hanya memvalidasi tanpa koneksi. Alamat contoh
   `192.168.56.10x` dianggap placeholder sehingga cek koneksi dilewati sampai
   diganti IP VM nyata.
5. Deploy sebagai service systemd sistem:

   ```bash
   cd ansible
   ANSIBLE_CONFIG=ansible.cfg ansible-playbook \
     -i inventory/hosts.ssh.ini playbooks/site.yml \
     -e node_exporter_systemd_scope=system
   ```

   Pada mode ini Node Exporter berjalan sebagai akun `node_exporter`, sedangkan
   checker berjalan sebagai root dengan `ProtectSystem=strict` (hanya boleh
   menulis direktori textfile) karena check seperti `sshd -T` dan `ufw status`
   membutuhkan hak baca sistem. File metrics ditulis `0644` agar tetap terbaca
   Node Exporter. Role juga membuat user sistem `node_exporter` dan unit
   `/etc/systemd/system/`.
6. Ubah target pada `docker-compose/config/prometheus/prometheus.yml` menjadi
   IP VM aktual (port 9100, sesuaikan label `node`/`role`), lalu jalankan stack
   di controller. Jangan biarkan port exporter terbuka ke seluruh jaringan.
7. Bila controller berada di WSL, pastikan VM dapat dijangkau dari WSL
   (misal `ping <ip-vm>`); pada Windows 11 dengan mode NAT WSL2, akses ke LAN
   umumnya lewat alamat IP Windows/NAT, sedangkan `networkingMode=mirrored`
   di `.wslconfig` membuat WSL berbagi antarmuka jaringan Windows. Firewall
   Windows juga harus mengizinkan lalu lintas tersebut bila diperlukan.

VM dibuat manual agar project tidak melakukan perubahan hypervisor atau
konfigurasi firewall host tanpa persetujuan. Alamat pada `hosts.ssh.ini` adalah
contoh dokumentasi, bukan VM yang sudah dibuat.

## Menjalankan stack observability

`scripts/start-stack.sh` memilih backend:

- `FLEET_STACK_MODE=auto` (default): Docker Compose bila `docker compose`
  tersedia; jika tidak, rootless lokal.
- `FLEET_STACK_MODE=local`: paksa rootless lokal (disarankan di WSL tanpa
  Docker Engine native atau bila Docker Desktop mengganggu `host network`).
- `FLEET_STACK_MODE=docker`: paksa Docker Compose; gagal jika Docker tidak ada.

Mode rootless:

- Menyalakan Prometheus (`:9090`), Alertmanager (`:9093`), Grafana (`:3000`),
  tiga Node Exporter (`:9100–:9102` bila belum jalan), dan webhook sink lokal
  (`:9095`) di dalam loopback.
- Memakai unit user `fleet-stack.service` bila `systemd --user` tersedia;
  fallback `nohup` + pidfile di `.local/run/` jika tidak.
- Log proses: `.local/run/logs/`; log unit: `journalctl --user -u fleet-stack.service`.
- Data runtime: `.local/run/data/` (TSDB Prometheus, state Alertmanager, DB
  Grafana). Jangan hapus direktori ini kecuali memang boleh dibuang.
- Health: `curl -fsS http://127.0.0.1:9090/-/healthy`,
  `curl -fsS http://127.0.0.1:9093/-/healthy`,
  `curl -fsS http://127.0.0.1:3000/api/health`.
- Menghentikan: `scripts/stop-stack.sh`.

Mode Docker Compose memakai `docker-compose/docker-compose.yml` dengan
`network_mode: host` (Linux) dan bind ke loopback; port mapping container tidak
disediakan untuk macOS/Windows karena project menargetkan Linux/WSL2. Data
Compose disimpan di volume Docker (`prometheus-data`, `alertmanager-data`,
`grafana-data`).

`.env` wajib diisi dan di-`chmod 600`; jangan commit. Tanpa
`ALERTMANAGER_WEBHOOK_URL`, mode rootless mengarahkan webhook ke sink lokal
`http://127.0.0.1:9095/` agar pengiriman notifikasi tetap bisa dibuktikan; setiap
payload dicatat di `.local/run/notifications.log`.

## Compliance & drift

Checker memeriksa 12 ID unik di `compliance-checker/checks.yaml`; hasil
`compliance_check`, `compliance_score`, timestamp, dan `config_drift` ditulis
atomik untuk Node Exporter. Bila command/file tidak bisa diverifikasi,
perilakunya fail-closed. Baseline paket, service, sysctl, dan hash file ada di
`compliance-checker/baselines/`.

12 check tersebut: `ssh_root_login`, `ssh_password_auth`, `firewall_active`,
`fail2ban_running`, `unattended_upgrades`, `kernel_aslr`,
`no_pending_security_updates`, `uid0_only_root`, `password_max_days`,
`auditd_running`, `shadow_perm`, dan `tmp_hardened`.

Check `no_pending_security_updates` memakai simulasi upgrade OS sebagai sinyal
konservatif; ia **bukan** pemindai CVE dengan database advisory. Untuk bukti
CVE kritis, jalankan Trivy/debsecan terpisah pada node dan integrasikan hasil
tersebut sebelum memakai skor ini sebagai kontrol produksi.

Jalankan aman tanpa menulis ke collector:

```bash
python3 compliance-checker/main.py --node fleet-web-01 --dry-run
scripts/demo-drift.sh
```

Skrip drift memakai baseline sementara yang sengaja meminta paket fiktif; ia
tidak mengubah setting host.

### Contoh menyiapkan host agar 12/12 (Ubuntu/Debian/Mint/WSL)

Check di atas menilai **host Linux tempat checker berjalan**. Di VM, jalankan
langkah yang sesuai di tiap VM; di WSL, jalankan di dalam distro WSL. Contoh
remediasi konservatif (pahami risikonya, sesuaikan kebijakan, dan jangan
menyalin mentah ke produksi tanpa review; pastikan Anda punya akses SSH key
sebelum mematikan login password):

```bash
sudo apt-get update
sudo apt-get -y upgrade
sudo apt-get install -y openssh-server fail2ban auditd unattended-upgrades ufw

# SSH: key-only, root login off (drop-in dibaca sebelum sshd_config)
sudo tee /etc/ssh/sshd_config.d/99-fleet-compliance.conf >/dev/null <<'EOF'
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
EOF
sudo mkdir -p /run/sshd
sudo sshd -t
sudo systemctl enable --now ssh

# fail2ban, auditd, unattended-upgrades
sudo tee /etc/fail2ban/jail.local >/dev/null <<'EOF'
[DEFAULT]
bantime = 1h
findtime = 10m
maxretry = 5
[sshd]
enabled = true
EOF
sudo systemctl enable --now fail2ban
sudo systemctl enable auditd
sudo systemctl enable --now unattended-upgrades

# Password policy
sudo sed -ri 's/^PASS_MAX_DAYS[[:space:]]+.*/PASS_MAX_DAYS\t90/' /etc/login.defs
sudo chage -M 90 "$USER"

# Firewall: default deny incoming; izinkan SSH hanya dari LAN Anda
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow from <CIDR-LAN-ANDA> to any port 22 proto tcp
sudo ufw --force enable

# Hardening mount tmp (runtime + persisten lewat /etc/fstab)
grep -qE '^[^#]*[[:space:]]/tmp[[:space:]]' /etc/fstab || \
  echo '/tmp /tmp none bind,nosuid,nodev,noexec 0 0' | sudo tee -a /etc/fstab
grep -qE '^[^#]*[[:space:]]/var/tmp[[:space:]]' /etc/fstab || \
  echo '/var/tmp /var/tmp none bind,nosuid,nodev,noexec 0 0' | sudo tee -a /etc/fstab
grep -qE '^[^#]*[[:space:]]/dev/shm[[:space:]]' /etc/fstab || \
  echo 'tmpfs /dev/shm tmpfs rw,nosuid,nodev,noexec,mode=1777 0 0' | sudo tee -a /etc/fstab
sudo mount --bind /tmp /tmp && sudo mount -o remount,bind,nosuid,nodev,noexec /tmp
sudo mount --bind /var/tmp /var/tmp && sudo mount -o remount,bind,nosuid,nodev,noexec /var/tmp
sudo mount -o remount,noexec,nosuid,nodev /dev/shm
```

- Di **VM**, reboot node atau verifikasi ulang service/mount.
- Di **WSL**, jalankan `wsl --shutdown` dari Windows lalu buka lagi setelah
  mengubah `/etc/fstab`; pastikan `findmnt -no TARGET,OPTIONS /tmp /var/tmp /dev/shm`
  menunjukkan `noexec,nosuid,nodev`.
- Efek samping `noexec` di `/tmp`: aplikasi yang mengeksekusi file langsung
  dari `/tmp` bisa gagal. Itu memang konsekuensi hardening yang diperiksa.
- `ufw` di WSL tidak menggantikan Windows Firewall; di VM pastikan aturan SSH
  dan port 9100 sesuai topologi sebelum mengaktifkan firewall.
- Jika baseline role di `compliance-checker/baselines/` berbeda (misal WSL
  tidak memasang paket tertentu), sesuaikan baseline untuk kebutuhan demo;
  jangan memalsukan check fail-closed hanya agar skor terlihat hijau.

Untuk alert drift nyata, jalankan checker timer dan stack observability, lalu
lakukan perubahan terkontrol di VM lab dan pulihkan baseline setelah bukti
diambil.

## Alert dan webhook opsional

Rules: compliance score <70% selama 5 menit, target node down 1 menit,
`ssh_root_login` gagal, config drift selama 10 menit, dan checker stale.
Alertmanager menampilkan alert lokal. Untuk notifikasi keluar, atur
`ALERTMANAGER_WEBHOOK_URL` di `.env` ke endpoint webhook HTTP(S) yang Anda
kendalikan; `scripts/start-stack.sh` merender konfigurasi ke `.local/` dengan
mode 0600. Tanpa URL, tidak ada notifikasi eksternal. Pada mode rootless, bila
URL eksternal kosong, runner mengarahkan webhook ke sink lokal
`http://127.0.0.1:9095/` (`scripts/notify-sink.py`) agar pengiriman notifikasi
tetap dapat dibuktikan; setiap payload dicatat di
`.local/run/notifications.log`. Jangan masukkan URL rahasia ke file yang
di-commit.

## Laporan mingguan

```bash
python3 scripts/weekly-report.py
# output: reports/weekly-YYYY-MM-DD.html
```

Script mengambil `compliance_score` dan check gagal dari Prometheus API tujuh
hari terakhir. Pasang `scripts/systemd/fleet-weekly-report.{service,timer}` ke
`~/.config/systemd/user/`, sesuaikan path `%h/fleet-compliance` jika clone
berada di lokasi berbeda, lalu jalankan:

```bash
systemctl --user daemon-reload
systemctl --user enable --now fleet-weekly-report.timer
```

Di WSL/Linux yang memakai sesi user ephemeral, aktifkan linger
(`sudo loginctl enable-linger "$USER"`) agar timer tetap hidup setelah logout;
di WSL timer hanya hidup selama distro WSL berjalan (bukan setelah
`wsl --shutdown` sampai distro dibuka kembali). Jika laporan dibuat di luar
checkout, ubah `--output` agar file tidak masuk Git.

## Validasi dan troubleshooting

```bash
scripts/setup-host.sh
python3 -m unittest discover -s tests -v
python3 -m py_compile compliance-checker/main.py scripts/weekly-report.py
(cd ansible && ANSIBLE_CONFIG=ansible.cfg ansible-playbook -i inventory/hosts.ini playbooks/site.yml --syntax-check)
python3 scripts/render-alertmanager-config.py
.local/bin/promtool check config docker-compose/config/prometheus/prometheus.yml
.local/bin/promtool check rules docker-compose/config/prometheus/alerts.yml
.local/bin/amtool check-config .local/alertmanager.yml
```

Catatan: `promtool` v3.17 tidak lagi mengenal flag `--rule-files`; rule
dimuat dari `rule_files` di dalam file config tersebut. `promtool check rules`
tetap dipakai untuk memvalidasi file rules secara terpisah.

Masalah umum:

| Gejala | Penyebab / solusi |
|---|---|
| WSL: `System has not been booted with systemd as init system` | Aktifkan `[boot] systemd=true` via `sudo scripts/setup-wsl.sh --apply`, lalu `wsl --shutdown` dari Windows dan buka WSL lagi |
| WSL: permission/symlink gagal atau sangat lambat | Repo berada di `/mnt/c`; pindahkan ke `~/fleet-compliance` (ext4) |
| Browser Windows tidak bisa buka `localhost:3000` | Pastikan stack sehat via `curl` di WSL; cek `localhostForwarding` di `%UserProfile%\.wslconfig`; coba mode mirrored networking atau akses dari dalam WSL |
| `scripts/start-stack.sh` di WSL memilih Docker Desktop lalu bermasalah | `FLEET_STACK_MODE=local scripts/start-stack.sh` (dan hentikan dengan env yang sama) |
| Grafana belum `200` setelah start | WSL/VM lambat bisa butuh 60–180 detik inisialisasi DB/plugin; script menunggu sampai 240 detik. Cek `.local/run/logs/grafana.log` |
| Stack mati setelah terminal ditutup | Pastikan `systemd --user` aktif dan `scripts/start-stack.sh` memakai unit `fleet-stack.service`; aktifkan linger bila perlu |
| Timer tidak berjalan setelah logout / `wsl --shutdown` | `sudo loginctl enable-linger "$USER"`; di WSL timer hanya hidup saat distro berjalan, jalankan lagi `scripts/start-stack.sh` setelah WSL dibuka |
| Checker stale / metrics tidak muncul | Cek `systemctl --user list-timers`, jalankan `systemctl --user start fleet-compliance-<node>.service`, pastikan `state/<node>/textfile/compliance.prom` ada dan mode `0644` |
| VM: `Permission denied (publickey)` | Jalankan `scripts/prepare-ssh-deploy.sh`; cek `ansible_user`, path key `~/.ssh/id_ed25519_fleet`, dan `known_hosts` (host_key_checking=True) |
| VM: sudo gagal saat deploy | Akun SSH butuh sudo NOPASSWD untuk mode system scope; jangan pakai password interaktif |
| Script di `/tmp` gagal dieksekusi | Hardening `noexec` di `/tmp` memang disengaja; jalankan script dari repo/home |
| Port sudah dipakai proses lain | Cek `ss -tlnp` untuk 3000/9090/9093/9095/9100–9102; hentikan stack lama dengan `scripts/stop-stack.sh` |

Panduan operasi, penambahan node, rollback, dan batasan demo ada di
[docs/runbook.md](docs/runbook.md). Periksa `journalctl --user` untuk mode
simulasi/rootless, `journalctl --user -u fleet-stack.service` untuk stack
lokal, dan `journalctl -u fleet-compliance-<node>.service` untuk system scope
VM.
