# Naskah Demo Video (±3 menit)

> Rekam hanya setelah lab VM dan stack benar-benar aktif. Jangan tampilkan
> password, SSH key, IP publik, token webhook, atau data sensitif.

## 0:00–0:25 — Tujuan dan arsitektur

“Ini Linux Fleet Management & Compliance Dashboard. Ansible mengelola node,
Node Exporter menyediakan metrics host, checker menghasilkan compliance state
melalui textfile collector, dan Prometheus mengambil semuanya untuk Grafana
serta Alertmanager.”

Tampilkan diagram `docs/architecture.md` dan inventory 3 node.

## 0:25–1:05 — Fleet dan dashboard

Tampilkan `ansible all -m ping`, lalu dashboard Grafana. Sorot gauge skor,
tabel check gagal, tren tujuh hari, serta status up/down tiap node. Jelaskan
bahwa skor berasal dari 12 check dengan kebijakan fail-closed.

## 1:05–1:45 — Alert node down

Matikan Node Exporter pada satu VM lab, bukan host workstation (pada demo
rootless: `systemctl --user stop node_exporter@fleet-db-01.service`). Tunjukkan
`up == 0`, alert `NodeDown` setelah satu menit, status di Alertmanager, dan
log notifikasi (pada mode rootless: `.local/run/notifications.log`). Nyalakan
kembali service dan tunjukkan alert resolve.

## 1:45–2:25 — Config drift

Ubah satu setting/paket yang aman pada node lab. Tunjukkan metric
`config_drift{item=...} 1`, tunggu alert 10 menit, lalu kembalikan perubahan
dan tunjukkan metric `0`/alert resolved. Jangan melakukan eksperimen ini pada
server produksi.

## 2:25–3:00 — Laporan dan penutup

Jalankan `scripts/weekly-report.py` atau tampilkan laporan yang dihasilkan
timer. Tunjukkan rata-rata skor, check paling sering gagal, dan rentang data.
Tutup dengan batasan v1: Prometheus menyimpan histori 15 hari, notifikasi
eksternal opsional, serta semua konfigurasi dapat direview dari Git.
