# Runbook Operasional

## Lingkungan eksekusi

- **Linux native / WSL2**: `scripts/setup-host.sh` memeriksa prasyarat;
  `scripts/setup-host.sh --install` memasang paket dasar (apt/dnf/pacman).
  Khusus WSL, aktifkan systemd lebih dulu dengan
  `sudo scripts/setup-wsl.sh --apply`, lalu `wsl --shutdown` dari Windows dan
  buka kembali WSL. Clone repo harus berada di filesystem Linux WSL (`~`),
  bukan `/mnt/c`.
- **VM fleet**: controller (Linux native/VM/WSL) menjalankan Ansible ke VM
  melalui `ansible/inventory/hosts.ssh.ini`; VM target memakai scope `system`
  dan akun SSH dengan sudo NOPASSWD.
- Stack rootless dijalankan oleh `scripts/start-stack.sh` sebagai unit
  `systemd --user` `fleet-stack.service` bila tersedia (fallback nohup).
  `FLEET_STACK_MODE=local|docker|auto` dapat memaksa backend.

## Menambah node ke fleet

1. Buat VM Ubuntu/Debian di jaringan lab dan buat akun SSH tanpa password
   interaktif; batasi sudo sesuai kebutuhan instalasi.
2. Tambahkan node ke salah satu grup di `ansible/inventory/hosts.ssh.ini`:
   hostname inventory, alamat IP, role, port 9100, alamat listen dan source
   Prometheus yang diperbolehkan.
3. Tambahkan baseline untuk role di `compliance-checker/baselines/` bila
   role-nya baru.
4. Verifikasi akses SSH dan preflight deploy (kunci dedicated, syntax,
   SSH, sudo NOPASSWD):

   ```bash
   scripts/prepare-ssh-deploy.sh
   cd ansible
   ANSIBLE_CONFIG=ansible.cfg ansible -i inventory/hosts.ssh.ini fleet -m ping
   ```

5. Deploy:

   ```bash
   ANSIBLE_CONFIG=ansible.cfg ansible-playbook \
     -i inventory/hosts.ssh.ini playbooks/site.yml \
     -e node_exporter_systemd_scope=system
   ```

6. Tambahkan target IP/label node baru pada `docker-compose/config/prometheus/prometheus.yml`,
   reload Prometheus melalui `POST /-/reload`, lalu cek `up{job="node"}`.

## Menambah compliance check

1. Tambahkan item baru di `compliance-checker/checks.yaml` dengan ID unik,
   deskripsi, severity, timeout, jenis, dan kriteria lulus yang eksplisit.
2. Default saat alat/file tidak tersedia adalah fail (fail-closed). Set
   `on_missing: skip` hanya jika ketidaktersediaan memang bukan pelanggaran.
3. Jalankan checker `--dry-run`, validasi bahwa ada metric baru, lalu jalankan
   `python3 -m unittest discover -s tests -v`.
4. Bila check perlu alert khusus, tambahkan rule di `alerts.yml` dan test
   sintaks memakai `promtool check rules`.

## Node Exporter down

1. Periksa target `up{job="node"}` di Prometheus, alamat, port, dan label.
2. Pada simulasi: `systemctl --user status node_exporter@fleet-web-01`.
   Untuk system scope: `systemctl status node_exporter@fleet-web-01`.
3. Periksa log unit: `journalctl --user -u node_exporter@fleet-web-01` atau
   `journalctl -u node_exporter@fleet-web-01`.
4. Dari node jalankan binary dengan opsi unit secara manual, lalu verifikasi
   `curl http://127.0.0.1:9100/metrics`.
5. Untuk VM, verifikasi firewall hanya menerima koneksi dari host Prometheus,
   bukan seluruh subnet publik. Perbaiki inventory/config dan jalankan playbook
   ulang; role seharusnya idempotent.

## Checker stale atau metrics tidak muncul

- Pastikan timer aktif (`systemctl --user list-timers` atau
  `systemctl list-timers`).
- Untuk unit user, sesi user harus aktif; enable lingering hanya jika memang
  dibutuhkan dan setelah memahami dampaknya.
- Jalankan oneshot untuk melihat error langsung:
  `systemctl --user start fleet-compliance-fleet-web-01.service`.
- Pastikan checker menulis `compliance.prom` di textfile collector directory
  dan Node Exporter memiliki izin baca.
- Lihat log; kegagalan konfigurasi ditandai exit non-zero, sedangkan check
  individual yang gagal tetap menghasilkan metrics dan tidak menghentikan run.

## Alert drift, resolusi, dan rollback

1. Gunakan VM lab, pastikan baseline aktual tersimpan dalam Git, dan siapkan
   rollback sebelum mengubah service/sysctl.
2. Ubah satu item secara manual pada node lab; tunggu timer dan interval alert
   (10 menit), lalu lihat Prometheus `config_drift == 1` dan Alertmanager.
3. Kembalikan tepat ke baseline dan verifikasi metric menjadi `0`; alert akan
   resolve setelah evaluasi Prometheus.
4. Jangan gunakan `scripts/demo-drift.sh` sebagai bukti notifikasi end-to-end:
   skrip itu hanya memakai baseline sementara, tidak mengubah host, dan
   memverifikasi jalur metric checker.
5. Untuk uji end-to-end di mode rootless, baseline ter-deploy ada di
   `.local/lib/fleet-compliance/baselines/<node>.yml` (satu file per node).
   Ubah file runtime tersebut (bukan source di Git), jalankan
   `systemctl --user start fleet-compliance-<node>.service`, tunggu alert,
   lalu pulihkan dengan menjalankan ulang playbook.

Rollback konfigurasi Ansible dengan revert perubahan baseline/inventory di
Git lalu jalankan playbook lagi. Bila versi exporter bermasalah, pin versi
sebelumnya di `ansible/inventory/group_vars/all.yml` dan deploy ulang. Untuk
menghentikan stack: `scripts/stop-stack.sh`; pada mode Docker data
dashboard/TSDB tetap ada di Docker volumes, sedangkan pada mode rootless data
ada di `.local/run/data/`. Jangan hapus data tersebut kecuali memang boleh
dibuang.

## Stack observability: mode rootless (tanpa Docker)

1. Siapkan binary ter-pin: `scripts/install-local-stack.sh` (idempotent).
2. Isi `.env` (minimal `GRAFANA_ADMIN_PASSWORD`; `ALERTMANAGER_WEBHOOK_URL`
   opsional, contoh `http://127.0.0.1:9095/` untuk webhook sink lokal).
3. Jalankan node exporter + timer lewat playbook, lalu `scripts/start-stack.sh`.
4. Health check:
   - `curl -fsS http://127.0.0.1:9090/-/healthy`
   - `curl -fsS http://127.0.0.1:9093/-/healthy`
   - `curl -fsS http://127.0.0.1:3000/api/health`
5. Log proses ada di `.local/run/logs/`; bila memakai unit user, lihat juga
   `journalctl --user -u fleet-stack.service`. Pidfile fallback ada di
   `.local/run/`. Notifikasi webhook yang diterima sink tercatat di
   `.local/run/notifications.log`. Startup Grafana di VM/WSL/laptop lambat
   bisa memakan 60–180 detik sebelum `/api/health` merespons.
6. Hentikan dengan `scripts/stop-stack.sh`. Unit systemd `--user`
   (`node_exporter@*`, `fleet-compliance-*`) tetap berjalan sampai dihentikan
   lewat `systemctl --user`.

Bila Prometheus gagal start, validasi config dengan
`.local/bin/promtool check config docker-compose/config/prometheus/prometheus.yml`.
Bila Grafana tidak menemukan dashboard, pastikan provisioning hasil render ada
di `.local/run/grafana-provisioning/dashboards/dashboards.yml`.

## Laporan mingguan

Jalankan `python3 scripts/weekly-report.py` secara manual untuk menguji koneksi
Prometheus. Timer user disimpan di `scripts/systemd`; sesuaikan clone path,
kemudian `systemctl --user enable --now fleet-weekly-report.timer`. Cek status
timer dan output di `reports/`.

## Safety / konfigurasi rahasia

- Jangan commit `.env`, Grafana password, webhook URL, SSH private key, atau
  output laporan yang mungkin berisi data internal.
- `scripts/setup-host.sh` hanya memeriksa dependensi; jalankan dengan
  `--install` bila ingin memasang paket prasyarat (memerlukan sudo).
- Playbook mode SSH dapat membuat user sistem dan memasang unit systemd pada
  VM target; periksa inventory dan jalankan `--syntax-check`/`--check` dahulu.
- Batasi akses ke Grafana/Prometheus dan pastikan port 9100 tidak terekspos
  di luar jaringan monitoring.
