# Linux Fleet Management & Compliance Dashboard

![Linux](https://img.shields.io/badge/Linux-OS-FCC624?logo=linux&logoColor=black)
![Ubuntu](https://img.shields.io/badge/Ubuntu-Linux-E95420?logo=ubuntu&logoColor=white)
![Debian](https://img.shields.io/badge/Debian-Linux-A81D33?logo=debian&logoColor=white)
![Ansible](https://img.shields.io/badge/Ansible-Automation-EE0000?logo=ansible&logoColor=white)
![Python](https://img.shields.io/badge/Python-3.10%2B-3776AB?logo=python&logoColor=white)
![Prometheus](https://img.shields.io/badge/Prometheus-Monitoring-E6522C?logo=prometheus&logoColor=white)
![Node Exporter](https://img.shields.io/badge/Node%20Exporter-Metrics-E6522C?logo=prometheus&logoColor=white)
![Grafana](https://img.shields.io/badge/Grafana-Dashboard-F46800?logo=grafana&logoColor=white)
![Alertmanager](https://img.shields.io/badge/Alertmanager-Alerting-E6522C?logo=prometheus&logoColor=white)
![Docker Compose](https://img.shields.io/badge/Docker%20Compose-Optional-2496ED?logo=docker&logoColor=white)
![Fail2ban](https://img.shields.io/badge/Fail2ban-Intrusion%20Prevention-CC0000)
![UFW](https://img.shields.io/badge/UFW-Firewall-0078D4)

Portfolio project for managing three Linux nodes, checking security baselines,
detecting configuration drift, observability, alerting, and weekly reporting.
All components can run on **native Linux**, **WSL2 on Windows**, or a **real VM
fleet** over SSH. Local mode simulates processes on a single kernel; it is not
a replacement for VM isolation.

## Environment support

| Environment | Recommended mode | Components | Notes |
|---|---|---|---|
| **Native Linux** (physical machine/laptop, systemd) | Local rootless | 3 Node Exporter processes + `systemd --user` checker timer + local Prometheus/Alertmanager/Grafana | Easiest option; compliance checks assess the Linux host itself |
| **WSL2** (Windows 10 2004+/Windows 11) | Rootless inside WSL | Same as native Linux, inside the WSL distribution | **systemd must be enabled** in `/etc/wsl.conf`; clone the repository in the WSL Linux filesystem (`~`), not `/mnt/c` |
| **VM fleet** (3 Ubuntu/Debian VMs) | SSH inventory + system scope | Checker/Node Exporter as systemd services on each VM; observability stack on the controller | The controller can be native Linux, another VM, or WSL with network access to the VMs |
| Docker (optional in all environments) | `FLEET_STACK_MODE=docker` | Prometheus/Alertmanager/Grafana via Docker Compose | With Docker Desktop on WSL, rootless mode is recommended (`FLEET_STACK_MODE=local`) |

Quick summary:

- **Native Linux** → run directly on the host; all features, including timers, are available.
- **WSL2** → enable systemd with `sudo scripts/setup-wsl.sh --apply`, restart
 WSL (`wsl --shutdown`), then follow the native Linux steps.
- **VM** → prepare 3 VMs, populate `ansible/inventory/hosts.ssh.ini`, run
 preflight, then deploy the playbook with `-e node_exporter_systemd_scope=system`.

## Architecture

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

The Node Exporter textfile collector is used because compliance represents
current *state*, not an event stream. Prometheus uses pull-based scraping, which
distinguishes a down node (`up == 0`) from a failed check. All files and services
are provided by the repository so the demo can be repeated and reviewed.

## Project contents

| Phase | Implementation |
|---|---|
| 0 | [docs/architecture.md](docs/architecture.md), components and baselines |
| 1 | [ansible/inventory/](ansible/inventory/), [docs/inventory.md](docs/inventory.md) |
| 2 | Node Exporter role and deployment playbook |
| 3 | Python checker, 12 checks, textfile metrics, systemd timer |
| 4 | Compose, Prometheus rules, Alertmanager, Grafana datasource/dashboard |
| 5 | Per-role baselines and `config_drift` metric + alert |
| 6 | HTML report generator and systemd timer for Monday at 07:00 |
| 7 | This README, [docs/runbook.md](docs/runbook.md), [docs/video-script.md](docs/video-script.md) |

## Prerequisites

### General (all environments)

- Linux host with **systemd** (as PID 1) and a running `systemd --user`;
  Python 3.10+; `ansible`/`ansible-playbook`; `curl`; `tar`;
  `util-linux` (`findmnt`, `systemctl`); `iproute2`. PyYAML is optional (the
  checker has a fallback subset YAML parser).
- The `--user` systemd scope is used for local rootless mode; system scope
  requires sudo/root for VM deployment.
- The observability stack uses one of these backends:
  - **Local rootless (default, no Docker/root):** pinned Prometheus,
    Alertmanager, Grafana, and Node Exporter binaries in `.local/`.
  - **Docker Engine + Compose v2:** services run as containers.
- SSH key access and three VMs are required for VM mode (`hosts.ssh.ini`).
- Loopback ports: `3000` (Grafana), `9090` (Prometheus), `9093`
  (Alertmanager), `9095` (optional local webhook sink), `9100–9102`
  (simulated 3-node Node Exporter instances).

Check host readiness and install basic prerequisite packages:

```bash
scripts/setup-host.sh             # cross-platform doctor (non-destructive)
scripts/setup-host.sh --install   # install python3/PyYAML/ansible-core/curl/tar/...
                                  # requires sudo; supports apt-get, dnf, pacman
```

`setup-host.sh` detects native Linux, VMs (`systemd-detect-virt`), containers,
or WSL; it also checks the repository filesystem, `systemd --user` status,
linger, and local stack binaries. Download pinned binaries (idempotent, no root):

```bash
scripts/install-local-stack.sh
```

### WSL2-specific

- Windows 10 version 2004+ or Windows 11 with WSL2 and an Ubuntu/Debian distribution.
- **systemd must be enabled inside WSL.** If it is not, run this from WSL:

  ```bash
  scripts/setup-wsl.sh              # check WSL readiness
  sudo scripts/setup-wsl.sh --apply # write [boot] systemd=true + enable linger
  ```

  Then, from Windows PowerShell/CMD, run `wsl --shutdown`, reopen WSL, and
  verify with `scripts/setup-wsl.sh` (it should report that WSL is ready).
  Alternatively, ensure `/etc/wsl.conf` contains:

  ```ini
  [boot]
  systemd=true
  ```

- **Clone the repository in the WSL Linux filesystem** (for example,
  `~/fleet-compliance`), **not** `/mnt/c/...`. The DrvFs `/mnt/c` filesystem is
  slow, permissions/symlinks can be problematic, and it is often mounted `noexec`.
- Windows Firewall remains the actual network boundary; `ufw`/`auditd` in WSL
  only manage the Linux namespace inside WSL.

### VM fleet-specific

- Three Ubuntu/Debian VMs (for example, LXD, VirtualBox, VMware, KVM, or cloud)
  with IPs reachable from the controller.
- A dedicated SSH account (for example, `ansible`) with key-based
  authentication and NOPASSWD sudo for deployment.
- VM port `9100` should only be allowed from the controller/Prometheus IP; do
  not expose it to the public internet.

## Quick start: native Linux (rootless, no root)

Tested on Linux Mint/Ubuntu without passwordless sudo and without Docker. All
components run as a regular user via systemd `--user` and local processes bound
to loopback.

```bash
git clone <url-repo> ~/fleet-compliance
cd ~/fleet-compliance

scripts/setup-host.sh --install     # run once; install prerequisite packages
cp .env.example .env
# Replace GRAFANA_ADMIN_PASSWORD with a strong value; webhook is optional.
chmod 600 .env

scripts/install-local-stack.sh      # download pinned binaries to .local/

cd ansible
ANSIBLE_CONFIG=ansible.cfg ansible -i inventory/hosts.ini fleet -m ping
ANSIBLE_CONFIG=ansible.cfg ansible-playbook -i inventory/hosts.ini playbooks/site.yml
cd ..

scripts/start-stack.sh

curl -fsS http://127.0.0.1:9100/metrics | grep -E '^(compliance_|config_drift)'
curl -fsS http://127.0.0.1:9090/-/healthy
curl -fsS http://127.0.0.1:3000/api/health
```

Dashboard: <http://127.0.0.1:3000> (log in with the `.env` credentials).
Prometheus is at <http://127.0.0.1:9090>; Alertmanager is at
<http://127.0.0.1:9093>.

Local mode notes:

- The three nodes (`fleet-web-01`, `fleet-db-01`, `fleet-bastion-01`) are
  logical processes on the same host (`ansible_connection=local`), using ports
  `9100–9102` and `state/<node>/` directories. They share the host's Linux
  kernel and account; checks that depend on services/kernel describe that host,
  not three separate operating systems. Use VM mode for real isolation.
- `scripts/start-stack.sh` runs the rootless stack as a transient
  `systemd --user` unit, `fleet-stack.service`, so it stays running after the
  terminal closes. This is a oneshot unit with `RemainAfterExit=yes`; child
  processes are cleaned up by `scripts/stop-stack.sh`. Without `systemd --user`,
  the script falls back to `nohup` and a pidfile in `.local/run/`.
- Grafana startup on a slow VM/WSL/laptop can take **60–180 seconds** to
  initialize its database/plugins; the script waits for the health check.
- In user-systemd mode, timers still depend on the user session. To keep them
  running after logout, explicitly enable lingering:
  `sudo loginctl enable-linger "$USER"` (requires administrator privileges).
- Stop the stack with `scripts/stop-stack.sh` (Docker Compose and/or local
  processes; systemd-managed Node Exporter instances are not stopped).

## WSL2 (Windows Subsystem for Linux)

WSL2 runs a full Linux distribution on the WSL kernel; this project runs inside
that distribution using the same steps as native Linux, provided systemd is
enabled and the repository is not in `/mnt/c`.

### 1. Set up WSL2 and move the repository to the Linux filesystem

From Windows PowerShell (if you do not already have a distribution):

```powershell
wsl --install -d Ubuntu
```

In the Ubuntu/WSL terminal:

```bash
cd ~
git clone <url-repo> ~/fleet-compliance
cd ~/fleet-compliance
```

If the repository was previously in `/mnt/c/...`, clone it again or copy it to
`~/` so it resides on WSL's ext4 filesystem rather than DrvFs.

### 2. Enable systemd and lingering

```bash
scripts/setup-wsl.sh
sudo scripts/setup-wsl.sh --apply
```

`--apply` creates a backup at `/etc/wsl.conf.fleet-bak`, writes
`[boot] systemd=true` (without removing other sections), and attempts to run
`loginctl enable-linger` for your user. Then, **from Windows**, run:

```powershell
wsl --shutdown
```

Reopen the WSL terminal, then verify from the repository:

```bash
cd ~/fleet-compliance
scripts/setup-wsl.sh   # should report that WSL is ready for local/rootless mode
```

If systemd still does not start, check `/etc/wsl.conf` manually:

```ini
[boot]
systemd=true
```

...then run `wsl --shutdown` again. With systemd enabled in WSL, `systemctl --user`
and `fleet-compliance-*` timers can run. Lingering keeps the user manager/timers
running after the last terminal closes (until the WSL distribution is shut down
with `wsl --shutdown`).

### 3. Run the stack in WSL

```bash
cd ~/fleet-compliance
scripts/setup-host.sh --install
cp .env.example .env && chmod 600 .env   # replace GRAFANA_ADMIN_PASSWORD

scripts/install-local-stack.sh

cd ansible
ANSIBLE_CONFIG=ansible.cfg ansible-playbook -i inventory/hosts.ini playbooks/site.yml
cd ..

scripts/start-stack.sh
```

Access the same addresses from a Windows browser because WSL2 forwards
localhost by default (`localhostForwarding=true`):

- Grafana: <http://localhost:3000>
- Prometheus: <http://localhost:9090>
- Alertmanager: <http://localhost:9093>

If a Windows browser cannot open `localhost`, run `curl` inside WSL to confirm
the stack is healthy, then check the `localhostForwarding` setting in
`%UserProfile%\.wslconfig`. Do not change services to bind to `0.0.0.0` without
clear firewall rules. If using Docker Desktop for WSL and Compose mode has
problems with `host network`, force rootless mode:

```bash
FLEET_STACK_MODE=local scripts/start-stack.sh
FLEET_STACK_MODE=local scripts/stop-stack.sh
```

### 4. WSL-specific behavior

- **`wsl --shutdown` stops all WSL processes**, including the stack and user
  timers. Data remains in `.local/run/data/`; after reopening WSL, timers resume
  (if lingering is enabled). Run `scripts/start-stack.sh` to start the stack.
- The rootless stack uses `systemd --user` in WSL. Without systemd (older WSL
  or `[boot] systemd=true` not enabled), timers and the `--user` scope will not
  work; complete the `setup-wsl.sh --apply` step first.
- **Compliance checks assess the Linux environment inside WSL**, not Windows.
  Windows Firewall/Defender is the actual host boundary; `ufw` and `auditd` in
  WSL only manage/audit the Linux namespace inside WSL. The WSL kernel is
  managed by Microsoft, and not all kernel security features are identical to
  those of a full Linux VM.
- **SSH server in WSL**: the `ssh_root_login`/`ssh_password_auth` checks read
  `/etc/ssh/sshd_config` and drop-ins in WSL. To SSH from Windows/LAN into WSL,
  enable `sshd` and configure Windows port forwarding (for example,
  `netsh interface portproxy`); do not open the Windows firewall indiscriminately.
- **Hardening `/tmp`, `/var/tmp`, `/dev/shm` in WSL**: WSL processes
  `/etc/fstab` at boot (default `[automount] mountFsTab=true`). After adding an
  fstab entry, run `wsl --shutdown` and reopen WSL; verify with
  `findmnt -no TARGET,OPTIONS /tmp /var/tmp /dev/shm`.
- For production fleet compliance with kernel/firewall/audit isolation
  guarantees, use **VM** mode rather than WSL or the three-process local simulation.

## Deploy to VMs (SSH mode, system scope)

The controller can be native Linux, another VM, or WSL2 with access to the VM
IPs. Run all steps from the repository root.

1. Prepare three Ubuntu/Debian VMs and a dedicated SSH account (for example,
   `ansible`) with NOPASSWD sudo for deployment. Restrict the VM firewall so
   port `9100` only accepts connections from the controller/Prometheus IP.
2. Create a dedicated SSH key (never commit it) and copy it to each VM:

   ```bash
   ssh-keygen -t ed25519 -f ~/.ssh/id_ed25519_fleet
   ssh-copy-id -i ~/.ssh/id_ed25519_fleet.pub ansible@<ip-vm>
   ```

3. Replace the documentation addresses in `ansible/inventory/hosts.ssh.ini`;
   adjust `ansible_host`, `ansible_user`, the key, and allowed source IPs. Do
   not commit sensitive addresses or private keys.
4. Run preflight (check the key, inventory, playbook syntax, SSH, and sudo):

   ```bash
   scripts/prepare-ssh-deploy.sh
   ```

   `--syntax-only` validates without connecting. The example address
   `192.168.56.10x` is treated as a placeholder, so the connection check is
   skipped until it is replaced with a real VM IP.
5. Deploy as system-level systemd services:

   ```bash
   cd ansible
   ANSIBLE_CONFIG=ansible.cfg ansible-playbook \
     -i inventory/hosts.ssh.ini playbooks/site.yml \
     -e node_exporter_systemd_scope=system
   ```

   In this mode, Node Exporter runs as the `node_exporter` account, while the
   checker runs as root with `ProtectSystem=strict` (it may only write to the
   textfile directory) because checks such as `sshd -T` and `ufw status` need
   system read access. Metrics files are written as `0644` so Node Exporter can
   read them. The role also creates the `node_exporter` system user and a unit
   in `/etc/systemd/system/`.
6. Change the targets in `docker-compose/config/prometheus/prometheus.yml` to
   the actual VM IPs (port 9100; adjust the `node`/`role` labels), then run the
   stack on the controller. Do not expose the exporter port to the entire network.
7. If the controller is in WSL, ensure the VMs are reachable from WSL (for
   example, `ping <ip-vm>`). On Windows 11 with WSL2 NAT mode, LAN access
   generally goes through the Windows/NAT IP, while `networkingMode=mirrored`
   in `.wslconfig` lets WSL share the Windows network interfaces. The Windows
   firewall must also allow this traffic if needed.

Create VMs manually so the project does not modify the hypervisor or host
firewall configuration without approval. Addresses in `hosts.ssh.ini` are
documentation examples, not already-provisioned VMs.

## Running the observability stack

`scripts/start-stack.sh` memilih backend:

- `FLEET_STACK_MODE=auto` (default): use Docker Compose if `docker compose`
  is available; otherwise use local rootless mode.
- `FLEET_STACK_MODE=local`: force local rootless mode (recommended on WSL
  without native Docker Engine or when Docker Desktop interferes with `host network`).
- `FLEET_STACK_MODE=docker`: force Docker Compose; fails if Docker is unavailable.

Rootless mode:

- Starts Prometheus (`:9090`), Alertmanager (`:9093`), Grafana (`:3000`),
  three Node Exporters (`:9100–:9102` if not already running), and a local
  webhook sink (`:9095`) on loopback.
- Uses the `fleet-stack.service` user unit when `systemd --user` is available;
  otherwise falls back to `nohup` and a pidfile in `.local/run/`.
- Process logs: `.local/run/logs/`; unit logs: `journalctl --user -u fleet-stack.service`.
- Runtime data: `.local/run/data/` (Prometheus TSDB, Alertmanager state, and
  Grafana database). Do not remove this directory unless you intend to delete its data.
- Health checks: `curl -fsS http://127.0.0.1:9090/-/healthy`,
  `curl -fsS http://127.0.0.1:9093/-/healthy`,
  `curl -fsS http://127.0.0.1:3000/api/health`.
- Stop with `scripts/stop-stack.sh`.

Docker Compose mode uses `docker-compose/docker-compose.yml` with
`network_mode: host` (Linux) and binds to loopback; container port mappings are
not provided for macOS/Windows because the project targets Linux/WSL2. Compose
data is stored in Docker volumes (`prometheus-data`, `alertmanager-data`,
`grafana-data`).

Populate `.env` and set its permissions to `chmod 600`; do not commit it.
Without `ALERTMANAGER_WEBHOOK_URL`, rootless mode routes webhooks to the local
sink at `http://127.0.0.1:9095/` so notification delivery can still be
demonstrated; each payload is logged in `.local/run/notifications.log`.

## Compliance and drift

The checker runs 12 unique checks defined in `compliance-checker/checks.yaml`;
`compliance_check`, `compliance_score`, timestamp, and `config_drift` results
are written atomically for Node Exporter. If a command/file cannot be verified,
the checker fails closed. Package, service, sysctl, and file-hash baselines are
in `compliance-checker/baselines/`.

The 12 checks are: `ssh_root_login`, `ssh_password_auth`, `firewall_active`,
`fail2ban_running`, `unattended_upgrades`, `kernel_aslr`,
`no_pending_security_updates`, `uid0_only_root`, `password_max_days`,
`auditd_running`, `shadow_perm`, and `tmp_hardened`.

The `no_pending_security_updates` check uses an OS upgrade simulation as a
conservative signal; it is **not** a CVE scanner backed by an advisory
database. For critical CVE evidence, run Trivy/debsecan separately on the nodes
and integrate those results before using this score as a production control.

Run safely without writing to the collector:

```bash
python3 compliance-checker/main.py --node fleet-web-01 --dry-run
scripts/demo-drift.sh
```

The drift script uses a temporary baseline that intentionally requests a
fictional package; it does not change host settings.

### Example: configure a host to pass 12/12 checks (Ubuntu/Debian/Mint/WSL)

The checks above assess the **Linux host where the checker runs**. On VMs, run
the applicable steps on each VM; on WSL, run them inside the WSL distribution.
The following is a conservative remediation example (understand the risks,
adapt it to your policy, and do not copy it to production without review; ensure
you have SSH key access before disabling password login):

```bash
sudo apt-get update
sudo apt-get -y upgrade
sudo apt-get install -y openssh-server fail2ban auditd unattended-upgrades ufw

# SSH: key-only, root login disabled (drop-in is read before sshd_config)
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

# Firewall: deny incoming by default; allow SSH only from your LAN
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

- On **VMs**, reboot the node or verify the services/mounts again.
- On **WSL**, run `wsl --shutdown` from Windows and reopen WSL after changing
  `/etc/fstab`; ensure `findmnt -no TARGET,OPTIONS /tmp /var/tmp /dev/shm`
  shows `noexec,nosuid,nodev`.
- Side effect of `noexec` on `/tmp`: applications that execute files directly
  from `/tmp` may fail. This is an intentional consequence of the hardening being checked.
- `ufw` in WSL does not replace Windows Firewall; on VMs, verify SSH and port
  9100 rules match your topology before enabling the firewall.
- If role baselines in `compliance-checker/baselines/` differ (for example,
  WSL does not install a particular package), adjust the baselines for the
  demo; do not falsify fail-closed checks just to make the score look green.

For a real drift alert, run the checker timer and observability stack, then make
a controlled change in a lab VM and restore the baseline after collecting evidence.

## Alerts and optional webhook

Rules cover a compliance score below 70% for 5 minutes, a node target down for
1 minute, a failing `ssh_root_login` check, config drift for 10 minutes, and a
stale checker. Alertmanager displays local alerts. For outbound notifications,
set `ALERTMANAGER_WEBHOOK_URL` in `.env` to an HTTP(S) webhook endpoint you
control; `scripts/start-stack.sh` renders the configuration into `.local/` with
permissions `0600`. Without a URL, no external notifications are sent. In
rootless mode, if the external URL is empty, the runner routes webhooks to the
local sink at `http://127.0.0.1:9095/` (`scripts/notify-sink.py`) so
notification delivery can still be demonstrated; each payload is logged in
`.local/run/notifications.log`. Do not put secret URLs in committed files.

## Weekly reports

```bash
python3 scripts/weekly-report.py
# output: reports/weekly-YYYY-MM-DD.html
```

The script retrieves `compliance_score` and failed checks from the Prometheus
API for the previous seven days. Install
`scripts/systemd/fleet-weekly-report.{service,timer}` in
`~/.config/systemd/user/`, adjust the `%h/fleet-compliance` path if the
repository was cloned elsewhere, then run:

```bash
systemctl --user daemon-reload
systemctl --user enable --now fleet-weekly-report.timer
```

On WSL/Linux with ephemeral user sessions, enable lingering
(`sudo loginctl enable-linger "$USER"`) to keep the timer running after logout.
In WSL, the timer runs only while the distribution is running (not after
`wsl --shutdown`, until the distribution is reopened). If the report is
generated outside the checkout, change `--output` so the file is not added to Git.

## Validation and troubleshooting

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

Note: `promtool` v3.17 no longer recognizes the `--rule-files` flag; rules are
loaded from `rule_files` in the configuration file. `promtool check rules` is
still used to validate the rules file separately.

Common issues:

| Symptom | Cause / solution |
|---|---|
| WSL: `System has not been booted with systemd as init system` | Enable `[boot] systemd=true` with `sudo scripts/setup-wsl.sh --apply`, then run `wsl --shutdown` from Windows and reopen WSL |
| WSL: permissions/symlinks fail or operations are very slow | The repository is in `/mnt/c`; move it to `~/fleet-compliance` (ext4) |
| Windows browser cannot open `localhost:3000` | Confirm the stack is healthy with `curl` in WSL; check `localhostForwarding` in `%UserProfile%\.wslconfig`; try mirrored networking or access it from inside WSL |
| `scripts/start-stack.sh` selects Docker Desktop in WSL and then has problems | Run `FLEET_STACK_MODE=local scripts/start-stack.sh` (and stop it with the same environment setting) |
| Grafana does not return `200` after startup | A slow WSL/VM may need 60–180 seconds to initialize the DB/plugins; the script waits up to 240 seconds. Check `.local/run/logs/grafana.log` |
| Stack stops after the terminal closes | Ensure `systemd --user` is active and `scripts/start-stack.sh` uses the `fleet-stack.service` unit; enable lingering if needed |
| Timer does not run after logout / `wsl --shutdown` | Run `sudo loginctl enable-linger "$USER"`; in WSL, timers only run while the distribution is running. Run `scripts/start-stack.sh` again after reopening WSL |
| Checker is stale / metrics are missing | Check `systemctl --user list-timers`, run `systemctl --user start fleet-compliance-<node>.service`, and ensure `state/<node>/textfile/compliance.prom` exists with mode `0644` |
| VM: `Permission denied (publickey)` | Run `scripts/prepare-ssh-deploy.sh`; check `ansible_user`, key path `~/.ssh/id_ed25519_fleet`, and `known_hosts` (`host_key_checking=True`) |
| VM: sudo fails during deployment | The SSH account needs NOPASSWD sudo for system scope; do not use interactive passwords |
| Script in `/tmp` fails to execute | `noexec` hardening on `/tmp` is intentional; run the script from the repository/home directory |
| Port is already in use | Check `ss -tlnp` for 3000/9090/9093/9095/9100–9102; stop the old stack with `scripts/stop-stack.sh` |

Operational guidance, adding nodes, rollback, and demo limitations are in
[docs/runbook.md](docs/runbook.md). Check `journalctl --user` for
simulation/rootless mode, `journalctl --user -u fleet-stack.service` for the
local stack, and `journalctl -u fleet-compliance-<node>.service` for VM system
scope.

## License

Copyright (c) 2026 InfraSecID

This project is licensed under the MIT License. You are free to use, modify,
and distribute this software, subject to the terms below.

> Permission is hereby granted, free of charge, to any person obtaining a copy
> of this software and associated documentation files (the "Software"), to deal
> in the Software without restriction, including without limitation the rights
> to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
> copies of the Software, and to permit persons to whom the Software is
> furnished to do so, subject to the following conditions:
>
> The above copyright notice and this permission notice shall be included in all
> copies or substantial portions of the Software.
>
> THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
> IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
> FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
> AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
> LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
> OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
> SOFTWARE.
