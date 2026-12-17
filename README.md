# Linux Fleet Management & Compliance Dashboard

Portfolio project untuk inventarisasi tiga node Linux, pemeriksaan baseline
keamanan, deteksi config drift, observability, alerting, dan laporan mingguan.
Seluruh komponen dapat dijalankan di satu host Linux untuk demo; mode inventory
SSH tersedia untuk VM nyata. Mode lokal adalah simulasi proses di satu kernel,
bukan pengganti isolasi VM.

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

Node Exporter textfile collector is used because compliance is current state,
not an event stream. Prometheus pulls the state and can distinguish an offline
node (`up == 0`) from a failed check. All files and services are provisioned
from the repository so the demo can be repeated and reviewed.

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

- Linux host (x86_64/arm64), Python 3.10+; PyYAML opsional (checker punya
  fallback YAML subset).
- Ansible Core untuk deploy/validasi inventory.
- systemd (scope `--user` untuk mode rootless, atau system scope dengan root).
- Stack observability berjalan dalam salah satu dari dua mode:
  - **Rootless (default, tanpa Docker/root):** binary Prometheus, Alertmanager,
    Grafana, dan Node Exporter di `.local/`.
  - **Docker:** Docker Engine + Compose v2; service dijalankan sebagai container.
- Akses SSH key dan tiga VM jika memakai mode SSH.
- Port lokal 3000, 9090, 9093, 9095 (opsional webhook sink), 9100–9102 tersedia.

`scripts/setup-host.sh` hanya memeriksa tool yang ada—tidak mengubah host,
memasang paket, membuat VM, atau mengaktifkan layanan.
Untuk mengunduh binary ter-pin ke `.local/` (idempotent, tanpa root):

```bash
scripts/install-local-stack.sh
```

## Mulai cepat: simulasi lokal (rootless, tanpa root)

Cara ini diuji di Linux Mint/Ubuntu tanpa passwordless sudo dan tanpa Docker.
Semua komponen berjalan sebagai user biasa lewat systemd `--user` + proses
lokal yang di-bind ke loopback.

```bash
cp .env.example .env
# Ganti GRAFANA_ADMIN_PASSWORD dengan nilai kuat; webhook opsional.
chmod 600 .env

scripts/install-local-stack.sh   # unduh binary ter-pin ke .local/ (sekali)

cd ansible
ANSIBLE_CONFIG=ansible.cfg ansible -i inventory/hosts.ini fleet -m ping
ANSIBLE_CONFIG=ansible.cfg ansible-playbook -i inventory/hosts.ini playbooks/site.yml
cd ..

scripts/start-stack.sh
curl -fsS http://127.0.0.1:9100/metrics | grep -E '^(compliance_|config_drift)'
curl -fsS http://127.0.0.1:9090/-/healthy
curl -fsS http://127.0.0.1:3000/api/health
```

`scripts/start-stack.sh` otomatis memilih backend:

- **Docker Compose** bila `docker compose` tersedia.
- **Lokal/rootless** bila tidak: `scripts/run-local-stack.sh` menjalankan
  Prometheus (:9090), Alertmanager (:9093), Grafana (:3000), tiga Node Exporter
  (:9100–9102 bila belum jalan), dan webhook sink lokal (:9095) sebagai proses
  user dengan pidfile/log di `.local/run/`.

Dashboard: <http://127.0.0.1:3000> (login menggunakan `.env`). Prometheus dan
Grafana di Compose memakai host network Linux dan di-bind ke loopback; ini
disengaja agar UI/API tidak terbuka ke jaringan umum. Tidak ada port mapping
untuk container-mode di macOS/Windows—project menargetkan host Linux.

Mode lokal memakai tiga proses Node Exporter pada port 9100–9102 dan
`ansible_connection=local`. Node berbagi kernel dan akun Linux host, jadi check
yang bergantung pada service/kernel menggambarkan host, bukan tiga OS berbeda.
Untuk demo fleet sesungguhnya, gunakan VM dan inventory SSH.
Pada mode user-systemd, timer tetap bergantung pada sesi user; bila harus terus
berjalan setelah logout, aktifkan lingering secara sadar menggunakan
`loginctl enable-linger "$USER"` (membutuhkan hak administrator).

Menghentikan stack: `scripts/stop-stack.sh` (Docker Compose atau pidfile lokal;
Node Exporter milik systemd tidak ikut dimatikan).

## Deploy ke VM

1. Siapkan tiga Ubuntu/Debian node, akun SSH khusus dengan sudo NOPASSWD
   untuk deploy, key-based auth, dan aturan firewall yang hanya mengizinkan
   port 9100 dari IP host Prometheus.
2. Buat kunci SSH dedicated (tidak pernah di-commit) dan salin ke tiap VM:

   ```bash
   ssh-keygen -t ed25519 -f ~/.ssh/id_ed25519_fleet
   ssh-copy-id -i ~/.ssh/id_ed25519_fleet.pub ansible@<ip-vm>
   ```

3. Ganti alamat dokumentasi di `ansible/inventory/hosts.ssh.ini`; atur user/key
   sesuai host. Jangan commit alamat sensitif atau private key.
4. Jalankan preflight (cek kunci, inventory, syntax playbook, SSH, dan sudo):

   ```bash
   scripts/prepare-ssh-deploy.sh
   ```

   `--syntax-only` menjalankan validasi tanpa mencoba koneksi. Alamat contoh
   `192.168.56.10x` sengaja dianggap placeholder dan membuat cek koneksi
   dilewati sampai diganti IP VM nyata.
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
   Node Exporter.

6. Ubah target pada
   `docker-compose/config/prometheus/prometheus.yml` menjadi IP VM aktual
   (port 9100), lalu jalankan stack. Jangan biarkan port exporter terbuka ke
   seluruh jaringan.

Node dibuat manual agar project tidak melakukan perubahan hypervisor atau
konfigurasi firewall host tanpa persetujuan. Alamat pada `hosts.ssh.ini` adalah
contoh dokumentasi, bukan VM yang sudah dibuat.

## Compliance & drift

Checker memeriksa 12 ID unik di `compliance-checker/checks.yaml`; hasil
`compliance_check`, `compliance_score`, timestamp, dan `config_drift` ditulis
atomik untuk Node Exporter. Bila command/file tidak bisa diverifikasi,
perilakunya fail-closed. Baseline paket, service, sysctl, dan hash file ada di
`compliance-checker/baselines/`.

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
tidak mengubah setting host. Untuk alert drift nyata, jalankan checker timer
dan stack observability, lalu lakukan perubahan terkontrol di VM lab dan
pulihkan baseline setelah bukti diambil.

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

Jika laporan dibuat di luar checkout, ubah `--output` agar file tidak masuk Git.

## Validasi dan troubleshooting

```bash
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

Panduan operasi, penambahan node, rollback, dan batasan demo ada di
[docs/runbook.md](docs/runbook.md). Periksa `journalctl --user` untuk mode
simulasi dan `journalctl -u fleet-compliance-<node>.service` untuk system scope.
