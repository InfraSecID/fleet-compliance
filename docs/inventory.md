# Fleet Inventory

## Local demo mode

`ansible/inventory/hosts.ini` defines three logical nodes on the same host:

| Inventory name | Group | Connection | Node Exporter |
|---|---|---|---|
| `fleet-web-01` | `web` | local | `127.0.0.1:9100` |
| `fleet-db-01` | `db` | local | `127.0.0.1:9101` |
| `fleet-bastion-01` | `bastion` | local | `127.0.0.1:9102` |

These are not isolated VMs: this mode demonstrates the Ansible, checker,
metrics, and dashboard workflow without a hypervisor. `ansible all -m ping`
succeeded for all three local hosts on 2026-12-13.

## SSH mode for actual VMs

`ansible/inventory/hosts.ssh.ini` contains example documentation addresses, not
provisioned hosts. Replace `ansible_host` with the actual VM IP and set
`ansible_user`/the private key to a dedicated SSH account that has already been
configured. Do not store private keys, passwords, or production IPs in Git.
Because `host_key_checking=True`, verify each host fingerprint through a
trusted channel before adding it to `~/.ssh/known_hosts`.

| Inventory name | Group | Example IP (must be replaced) |
|---|---|---|
| `fleet-web-01` | `web` | `192.168.56.101` |
| `fleet-db-01` | `db` | `192.168.56.102` |
| `fleet-bastion-01` | `bastion` | `192.168.56.103` |

Before deploying, verify network access, the SSH key, and the required
privileges:

```bash
cd ansible
ANSIBLE_CONFIG=ansible.cfg ansible -i inventory/hosts.ssh.ini fleet -m ping
```

No VMs have been provisioned, and no successful SSH connection is claimed.
