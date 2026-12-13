# Inventory Fleet

## Mode demo lokal

`ansible/inventory/hosts.ini` mendefinisikan tiga node logis di host yang sama:

| Inventory name | Group | Connection | Node Exporter |
|---|---|---|---|
| `fleet-web-01` | `web` | local | `127.0.0.1:9100` |
| `fleet-db-01` | `db` | local | `127.0.0.1:9101` |
| `fleet-bastion-01` | `bastion` | local | `127.0.0.1:9102` |

Ketiganya bukan VM terisolasi: mode ini membuktikan alur Ansible, checker,
metrics, dan dashboard tanpa hypervisor. `ansible all -m ping` berhasil untuk
ketiga host lokal pada 2026-12-13.

## Mode SSH untuk VM sebenarnya

File `ansible/inventory/hosts.ssh.ini` berisi alamat contoh dokumentasi,
bukan hasil provisioning. Ganti `ansible_host` dengan IP VM aktual dan
`ansible_user`/private key dengan akun SSH khusus yang sudah disiapkan.
Jangan simpan private key, password, atau IP produksi di Git. Karena
`host_key_checking=True`, verifikasi fingerprint host melalui kanal tepercaya
sebelum menambahkannya ke `~/.ssh/known_hosts`.

| Inventory name | Group | Contoh IP (wajib diganti) |
|---|---|---|
| `fleet-web-01` | `web` | `192.168.56.101` |
| `fleet-db-01` | `db` | `192.168.56.102` |
| `fleet-bastion-01` | `bastion` | `192.168.56.103` |

Sebelum deploy, verifikasi jaringan, SSH key, dan privilege yang dibutuhkan:

```bash
cd ansible
ANSIBLE_CONFIG=ansible.cfg ansible -i inventory/hosts.ssh.ini fleet -m ping
```

Belum ada VM yang diprovision atau SSH connection yang diklaim berhasil.
