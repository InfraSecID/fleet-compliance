# Dokumen Arsitektur — Linux Fleet Management & Compliance Dashboard
**Versi:** 1.0 &nbsp;|&nbsp; **Tanggal:** 2026-12-13 &nbsp;|&nbsp; **Status:** Arsitektur v1 diimplementasikan; VM nyata masih opsional

Dokumen ini menjelaskan **kenapa** arsitektur dipilih demikian, bukan hanya
**apa** yang dibangun. Setiap keputusan disertai alasan agar bisa dipertahankan
saat wawancara/defense project.

---

## 1. Ringkasan Project

Membangun sistem monitoring + compliance untuk fleet Linux (3 node simulasi)
yang mampu:

1. **Inventarisasi otomatis** — OS, kernel, paket, service per node.
2. **Compliance checking** — baseline keamanan ala CIS Benchmark (subset).
3. **Visualisasi** — skor compliance, config drift, health node di Grafana.
4. **Alerting** — notifikasi saat node drift/down/skor rendah.
5. **Laporan mingguan otomatis** — dihasilkan dari data Prometheus.

Semua berjalan **lokal** (1 host + 3 VM/container), tanpa cloud.

---

## 2. Diagram Arsitektur

### 2.1 Mermaid — Topologi & Alur Data

```mermaid
flowchart TB
    subgraph FLEET["Fleet Nodes (3 VM Ubuntu 22.04)"]
        N1["fleet-web-01"]
        N2["fleet-db-01"]
        N3["fleet-bastion-01"]
    end

    subgraph NODE_AGENT["Agent di setiap node"]
        NE["Node Exporter :9100<br/>(metrics OS/hardware)"]
        CC["Compliance Checker<br/>(systemd timer, tiap 5 menit)"]
        TF["textfile collector<br/>/var/lib/node_exporter/textfile_collector/*.prom"]
    end

    subgraph CTRL["Ansible Controller (host)"]
        ANS["Ansible<br/>inventory + roles + playbooks"]
        REP["weekly-report.py<br/>(systemd timer, Senin 07:00)"]
    end

    subgraph OBS["Observability Stack (Docker Compose, host)"]
        PROM["Prometheus :9090<br/>scrape tiap 15s, retention 15d"]
        AM["Alertmanager :9093<br/>routing + templating"]
        GF["Grafana :3000<br/>dashboard"]
    end

    subgraph NOTIFY["Notifikasi"]
        TG["Telegram Bot / Webhook"]
    end

    %% Alur metrics
    N1 --> NE
    N2 --> NE
    N3 --> NE
    NE -->|"/metrics HTTP"| PROM
    CC -->|"tulis .prom"| TF
    TF -->|"scrape via node_exporter"| NE
    PROM -->|"HTTP query"| GF
    PROM -->|"alert firing"| AM
    AM -->|"template pesan"| TG

    %% Alur compliance/inventarisasi
    ANS -->|"SSH (ansible.builtin)"| N1
    ANS -->|"SSH"| N2
    ANS -->|"SSH"| N3
    ANS -->|"deploy compliance-checker"| CC

    %% Alur laporan
    PROM -->|"/api/v1/query_range"| REP
    REP -->|"reports/weekly-YYYY-MM-DD.html"| GF
```

### 2.2 ASCII — Alur Data (ringkas)

```
                       ┌──────────────────────────────────────────────┐
                       │            HOST (Linux Mint 22.3)            │
                       │                                              │
  ┌──────────────┐     │   ┌──────────────┐      ┌──────────────┐     │
  │ fleet-web-01 │──┐  │   │              │      │              │     │
  └──────────────┘  │  │   │  Ansible     │      │  Grafana     │────┐
  ┌──────────────┐  │  │   │  Controller  │      │  :3000       │    │
  │ fleet-db-01  │──┼──┼──▶│  inventory/  │      └──────▲───────┘    │
  └──────────────┘  │  │   │  roles/      │             │ query      │
  ┌──────────────┐  │  │   │  playbooks/  │             │            │
  │bastion-01    │──┘  │   └──────┬───────┘      ┌──────┴───────┐    │
  └──────────────┘     │          │ SSH          │  Prometheus  │◀───┘
                       │          ▼              │  :9090       │
                       │   deploy agent &        │  scrape 15s  │
                       │   compliance timer      └──────┬───────┘
                       │                                │ firing
                       │                         ┌──────▼───────┐
                       │                         │ Alertmanager │──▶ Telegram
                       │                         │   :9093      │
                       │                         └──────────────┘
                       └──────────────────────────────────────────────┘

  ALUR METRICS (pull):
    Node Exporter :9100/metrics  ──scrape──▶  Prometheus  ──query──▶  Grafana
    (node_exporter --collector.textfile.directory=...)
         ▲
         └── file compliance.prom ditulis oleh compliance-checker (timer 5m)

  ALUR COMPLIANCE (push-file, bukan pushgateway):
    Ansible deploy ─▶ compliance-checker/main.py jalan tiap 5m
                   ─▶ tulis /var/lib/node_exporter/textfile_collector/compliance.prom
                   ─▶ node_exporter expose ─▶ Prometheus scrape ─▶ Grafana/Alert
```

---

## 3. Daftar Komponen dan Peran (plus ALASAN pemilihan)

| # | Komponen | Versi (stable terbaru) | Peran | Kenapa komponen ini? |
|---|----------|------------------------|-------|----------------------|
| 1 | **Node Exporter** | 1.13.1 | Expose metrics OS/hardware (CPU, mem, disk, uptime) dari tiap node | Standar de-facto ecosystem Prometheus; tidak perlu agent lain; sudah mendukung **textfile collector** sehingga compliance metrics bisa ikut ter-scrape tanpa komponen tambahan. |
| 2 | **Ansible** | Core 2.21.x (local validation) | Inventory management, deploy agent, eksekusi compliance check, orkestrasi drift remediation | Agentless (cuma butuh SSH), **idempotent** (module `state=present` → run ke-2 `changed=0`), declarative — cocok untuk demo idempotency. |
| 3 | **Prometheus** | 3.17.0 | Metrics collection, storage TSDB, eval alert rules, query API untuk laporan | Pull model → node yang mati otomatis terdeteksi (`up == 0`); PromQL memudahkan hitung skor rata-rata 7 hari untuk laporan. |
| 4 | **Grafana** | 13.4.0 | Visualisasi: gauge skor, tabel fail, tren 7 hari, status node | Provisioning via file → dashboard reproducible dari Git (tidak klik-klik manual). |
| 5 | **Alertmanager** | 0.35.1 | Dedup, silencing, routing, templating alert → webhook opsional | Dipisah dari Prometheus karena **alerting policy berbeda dari storage**; bisa route per severity tanpa ubah rules. |
| 6 | **Custom Compliance Checker** (Python) | Python 3.10+ (uji lokal 3.12) | Menjalankan baseline checks → output format Prometheus di textfile collector | Kenapa Python, bukan Ansible saja: Ansible bagus untuk **remediation**, tapi butuh SSH setiap 5 menit = overhead & single point of failure (controller mati = monitoring mati). Checker lokal jalan **otomatis di node**, Ansible cuma untuk deploy. |
| 7 | **systemd timer** | bawaan OS | Menjalankan checker tiap 5 menit + laporan mingguan Senin 07:00 | Kenapa systemd timer, bukan cron: punya `OnCalendar` konsisten, log via `journalctl`, dependency (`After=network-online.target`), dan retry (`Persistent=true` jika host sempat mati. |
| 8 | **PostgreSQL** | 17.x | *(Opsional)* historis hasil compliance untuk long-term trend | **Keputusan: TIDAK dipakai di v1.** Prometheus TSDB (retention 15–90 hari) sudah cukup untuk tren 7–30 hari. Menambah DB = menambah backup/maintenance yang tidak menambah nilai demo. Bisa ditambahkan nanti untuk audit jangka panjang (>90 hari). |
| 9 | **Docker Compose** (atau **runner rootless**) | v2 / binary ter-pin | Menjalankan Prometheus/Grafana/Alertmanager sebagai satu stack | Mode utama memakai Compose; bila Docker tidak tersedia, `scripts/start-stack.sh` otomatis menjalankan binary yang sama sebagai proses user (`.local/run/`). Ansible tidak memakai Docker untuk agent di node karena targetnya host fisik/VM nyata. |

### Kenapa arsitektur ini (keputusan desain penting)

1. **Pull model, bukan push** — Prometheus meng-scrape node. Node mati →
   `up==0` → alert. Kalau push (Pushgateway), metric lama "stuck" dan kita
   tidak bisa bedakan "node mati" vs "node sehat tapi agent mati".
2. **Textfile collector, bukan Pushgateway** — compliance checker menghasilkan
   *state* (pass/fail saat ini), bukan *event rate*. Pushgateway dirancang untuk
   job batch pendek; menyimpan state di sana menyebabkan metric basi dan
   konflik antar-instance. Textfile collector: file `.prom` atomik
   (tulis tmp → rename), dibaca node_exporter lokal → satu endpoint per node.
3. **`for: 5m` pada ComplianceScoreLow** — butuh konfirmasi beberapa siklus
   scrape agar false positive dari checker yang gagal jalan tidak langsung
   membangunkan orang. Beda dengan NodeDown (`for: 1m`) yang memang harus cepat.
4. **Compliance checker berjalan di node (systemd timer)** — availability
   monitoring tidak bergantung pada Ansible controller.
5. **Konfigurasi sebagai kode (Git)** — semua dashboard, alert rule, inventory
   adalah file yang bisa di-review & di-rollback.
6. **Dua mode runtime, satu konfigurasi** — Prometheus/Alertmanager/Grafana
   membaca file yang sama baik dijalankan Docker Compose maupun proses lokal
   rootless. Mode rootless hanya merender salinan provisioning (path absolut)
   dan memakai `systemd --user`; berguna untuk host tanpa root/Docker, dan
   membuat project bisa diuji di Linux mana pun.

---

## 4. Baseline Compliance yang Dicek (12 item)

Setiap check punya: **ID unik**, deskripsi, severity, cara verifikasi, dan
referensi CIS Benchmark.

| # | Check ID | Deskripsi | Severity | Cara verifikasi (command/logic) | CIS Ref |
|---|----------|-----------|----------|--------------------------------|---------|
| 1 | `ssh_root_login` | SSH root login disabled | **critical** | `sshd -T \| grep permitrootlogin` → harus `no` | 5.2.10 |
| 2 | `ssh_password_auth` | SSH password authentication disabled (pakai key) | **critical** | `sshd -T \| grep passwordauthentication` → `no` | 5.2.7 |
| 3 | `firewall_active` | Firewall (ufw/nftables/iptables) aktif & default deny | **critical** | `ufw status` = active, ATAU `nft list ruleset` punya chain input policy drop, ATAU `iptables -S INPUT` policy DROP | 3.5.1 |
| 4 | `fail2ban_running` | Fail2ban service running (anti brute-force) | high | `systemctl is-active fail2ban` = active | 5.2.1.2 (profil) |
| 5 | `unattended_upgrades` | Automatic security updates aktif | high | `systemctl is-active unattended-upgrades` = active + `Unattended-Upgrade "1" di /etc/apt/apt.conf.d/20auto-upgrades` | 1.9 / 1.10 |
| 6 | `kernel_aslr` | `kernel.randomize_va_space=2` (ASLR penuh) | high | `sysctl -n kernel.randomize_va_space` = `2` | 1.5.3 |
| 7 | `no_pending_security_updates` | Tidak ada upgrade OS tertunda (proxy konservatif; bukan pemindai CVE) | **critical** | `apt-get -s upgrade` tidak melaporkan paket tertunda. Untuk verifikasi CVE kritis, jalankan Trivy/debsecan dengan database advisory terpisah. | 1.10 |
| 8 | `uid0_only_root` | Hanya user `root` yang memiliki UID 0 | **critical** | `awk -F: '$3==0{print $1}' /etc/passwd` → hanya `root` | 6.2.4 |
| 9 | `password_max_days` | `PASS_MAX_DAYS <= 90` | medium | `grep ^PASS_MAX_DAYS /etc/login.defs` ≤ 90 | 5.5.1.2 |
| 10 | `auditd_running` | Auditd running & enabled | high | `systemctl is-active auditd` = active | 4.1.3 |
| 11 | `shadow_perm` | `/etc/shadow` permission `640` atau lebih ketat | **critical** | `stat -c %a /etc/shadow` ∈ {600, 640, 400} (angka ≤ 640 & group-write off) | 6.1.2 |
| 12 | `secure_tmp_perm` | `/tmp`, `/var/tmp`, `/dev/shm` mounted `noexec,nosuid,nodev` | medium | `findmnt -n -o OPTIONS /tmp` mengandung ketiga opsi | 1.1.2–1.1.4 |

**Skor compliance:**
```
compliance_score = jumlah_check_pass / jumlah_check_total
```
Semua check **equal weight** di v1 (sederhana & mudah dijelaskan). Catatan:
bisa ditingkatkan ke weighted score (critical=3, high=2, ...) — tercatat sebagai
enhancement, bukan scope v1.

**Drift detection (Phase 5)** — baseline terpisah di `compliance-checker/baselines/`:
- daftar paket wajib terinstall
- sysctl wajib tertentu
- service wajib enabled+running
- hash isi file kunci (`/etc/ssh/sshd_config`)

→ menghasilkan `config_drift{node,item} 1` bila aktual ≠ baseline.

---

## 5. Struktur Folder Project

```
fleet-compliance/
├── README.md                      # Dokumentasi utama (Phase 7)
├── .gitignore                     # abaikan .env, reports/, file rahasia
├── .env.example                   # template credential (TG_TOKEN, dst)
├── ansible/
│   ├── ansible.cfg                # konfigurasi: inventory path, host key checking
│   ├── inventory/
│   │   ├── hosts.ini              # grup [web],[db],[bastion],[fleet:children]
│   │   └── group_vars/
│   │       ├── all.yml            # variabel global (node_exporter version, dst)
│   │       └── fleet.yml
│   ├── roles/
│   │   ├── node-exporter/         # Phase 2: install binary + systemd + firewall
│   │   │   ├── defaults/main.yml
│   │   │   ├── handlers/main.yml
│   │   │   ├── tasks/main.yml
│   │   │   └── templates/node-exporter.service.j2
│   │   └── compliance-check/      # Phase 3: deploy checker + timer
│   │       ├── defaults/main.yml
│   │       ├── handlers/main.yml
│   │       ├── tasks/main.yml
│   │       ├── templates/
│   │       │   ├── compliance-check.service.j2
│   │       │   └── compliance-check.timer.j2
│   │       └── files/             # (checker di-sync dari repo compliance-checker/)
│   └── playbooks/
│       ├── deploy-node-exporter.yml   # Phase 2
│       ├── deploy-compliance.yml      # Phase 3
│       ├── site.yml                   # full converge
│       └── simulate-drift.yml         # Phase 5 (remediate kembali ke baseline)
│
├── compliance-checker/
│   ├── main.py                    # engine: load YAML checks → run → tulis .prom
│   ├── checks.yaml                # definisi 12 check (id, severity, cmd/logic)
│   ├── baselines/                 # Phase 5: baseline per-role
│   │   ├── web.yml
│   │   ├── db.yml
│   │   └── bastion.yml
│   └── checks/                    # check custom Python (opsional, plugin)
│       └── __init__.py
│
├── docker-compose/
│   ├── docker-compose.yml         # Phase 4: prometheus, grafana, alertmanager
│   ├── .env                       # (gitignored) password & token
│   └── config/
│       ├── prometheus/
│       │   ├── prometheus.yml     # scrape fleet:9100 tiap 15s
│       │   └── alerts.yml         # ComplianceScoreLow, NodeDown, dst
│       ├── alertmanager/
│       │   ├── alertmanager.yml   # route → telegram webhook
│       │   └── templates/tg.tmpl  # template pesan informatif
│       └── grafana/
│           ├── provisioning/
│           │   ├── datasources/prometheus.yml
│           │   └── dashboards/dashboards.yml
│           └── dashboards/
│               └── fleet-compliance.json
│
├── scripts/
│   ├── weekly-report.py           # Phase 6: query Prom API → laporan HTML
│   ├── setup-host.sh              # doctor prasyarat; --install paket dasar
│   └── demo-drift.sh              # simulasi drift + verifikasi alert
│
├── docs/
│   ├── architecture.md            # ← dokumen ini (Phase 0)
│   ├── inventory.md               # IP/hostname tiap VM (Phase 1)
│   ├── runbook.md                 # operasional (Phase 7)
│   └── video-script.md            # narasi video demo 3 menit (Phase 7)
│
└── reports/                       # output laporan (gitignored)
    └── weekly-YYYY-MM-DD.html
```

---

## 6. Prasyarat (tools di host)

### 6.1 Status saat Phase 0 (hasil pengecekan aktual)

| Tool | Status | Keterangan |
|------|--------|------------|
| git | ✅ `/usr/bin/git` | sudah ada |
| python3 | ✅ 3.12.3 | ≥ 3.10 terpenuhi |
| ansible / ansible-playbook | ❌ belum | install via pip/pipx |
| docker + docker compose | ❌ belum | install Docker CE official |
| lxc / lxd (opsional) | ❌ belum | alternatif ringan untuk 3 node |
| virtualbox (opsional) | ❌ belum | alternatif VM berat |
| curl, jq, net-tools | perlu dicek | untuk verifikasi |

**Host:** Linux Mint 22.3 (base Ubuntu 24.04), kernel 7.0.0-44, x86_64.

### 6.2 Rencana install (Phase 1 akan eksekusi)

```bash
# 1. Ansible (isolated, tidak ganggu system Python)
pipx install ansible-core        # atau: pip install --user ansible

# 2. Docker CE + compose plugin (resmi Docker, bukan snap)
curl -fsSL https://get.docker.com | sh
sudo usermod -aG docker $USER    # login ulang agar effective

# 3. Backend node simulasi — DIPILIH DI PHASE 1 (lihat 6.3)
#    LXD:  sudo snap install lxd && lxd init --auto
#    atau VirtualBox + cloud image

# 4. Dependensi Python checker
python3 -m venv .venv && . .venv/bin/activate
pip install pyyaml prometheus-client
```

### 6.3 Keputusan backend fleet (untuk didiskusikan di Phase 1)

| Opsi | Kelebihan | Kekurangan |
|------|-----------|------------|
| **LXD container** (disarankan) | Ringan (RAM kecil), cepat, `lxc launch ubuntu:22.04` = 1 perintah, networking bridge bawaan | Bukan kernel terpisah (bagi compliance demo: cukup, karena check berbasis config) |
| VirtualBox VM | Paling mirip server nyata (kernel terpisah) | Berat, setup cloud-image + cloud-init lebih lama |
| `systemd-nspawn` / podman | Ringan | networking & snapshot lebih manual |

> **Rekomendasi: LXD** untuk demo cepat + opsi 1 VM VirtualBox bila ingin
> membuktikan isolasi kernel. Keputusan final di Phase 1.

### 6.4 Credential management

- Semua secret (Telegram bot token, password Grafana, dsb) di **`.env`**,
  template di **`.env.example`**, dan `.env` masuk **`.gitignore`**.
- Tidak ada credential yang dihardcode di config; config hanya membaca
  `${VAR}` dari environment (docker-compose `env_file`).
- Ansible vault dipakai bila ada password sensitif di inventory.

---

## 7. Peta Fase → Deliverable

| Fase | Deliverable | Bukti keberhasilan |
|------|-------------|--------------------|
| 0 | dokumen ini | arsitektur dan asumsi dicatat |
| 1 | inventory lokal + SSH contoh + `docs/inventory.md` | local ping; VM SSH perlu alamat dan credential operator |
| 2 | role `node-exporter` + playbook | syntax/idempotency check; deploy memerlukan systemd/akses VM |
| 3 | checker + role/timer | unit test dan output textfile |
| 4 | Compose + dashboard | file tervalidasi; container runtime diperlukan untuk start |
| 5 | baseline + drift metric/alert | drift aman diuji via baseline sementara; alert VM perlu lab berjalan |
| 6 | weekly report + timer | generator HTML diuji dengan API mock |
| 7 | README + runbook + script video | dokumen operasi dan demo tersedia |

---

## 8. Risiko & Mitigasi

| Risiko | Mitigasi |
|--------|----------|
| Host tidak bisa virtualisasi (nested virt off) | Pakai LXD container (butuh hanya systemd + namespace, bukan KVM) |
| Port 9090/3000/9093 bentrok dengan aplikasi lain | Semua port dikonfigurasi di docker-compose; cek `ss -tlnp` sebelum up |
| Checker gagal → metric basi → skor salah | Tulis metric `compliance_last_run_timestamp`; alert `CheckerStale` bila > 15 menit |
| False positive alert saat setup | Route awal ke `group: test` (log-only), aktifkan Telegram setelah stack stabil |
| Docker butuh re-login setelah install | Dokumentasikan `newgrp docker` / re-login di setup-host.sh |

---

**Batasan implementasi lokal:** inventory lokal berisi tiga host logis pada satu
kernel. Pembuatan VM, SSH key, perubahan firewall/host, serta screenshot/video
dashboard memerlukan lingkungan lab interaktif dan tidak dilakukan otomatis.
Gunakan `docs/inventory.md` dan `docs/runbook.md` untuk mengaktifkan mode VM.
