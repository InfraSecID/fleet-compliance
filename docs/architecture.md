# Architecture Document — Linux Fleet Management & Compliance Dashboard
**Version:** 1.0 &nbsp;|&nbsp; **Date:** 2026-12-13 &nbsp;|&nbsp; **Status:** Architecture v1 implemented; real VMs remain optional

This document explains **why** the architecture was chosen, not just
**what** was built. Each decision includes a rationale that can be defended
during a project interview/review.

---

## 1. Project Summary

Build a monitoring and compliance system for a Linux fleet (three simulated
nodes) that can:

1. **Automated inventory** — OS, kernel, packages, and services per node.
2. **Compliance checking** — CIS Benchmark-style security baselines (subset).
3. **Visualization** — compliance score, config drift, and node health in Grafana.
4. **Alerting** — notifications when a node drifts/goes down or its score is low.
5. **Automated weekly reports** — generated from Prometheus data.

Everything runs **locally** (one host + three VMs/containers), without cloud services.

---

## 2. Architecture Diagram

### 2.1 Mermaid — Topology & Data Flow

```mermaid
flowchart TB
    subgraph FLEET["Fleet Nodes (3 VM Ubuntu 22.04)"]
        N1["fleet-web-01"]
        N2["fleet-db-01"]
        N3["fleet-bastion-01"]
    end

    subgraph NODE_AGENT["Agent on each node"]
        NE["Node Exporter :9100<br/>(metrics OS/hardware)"]
        CC["Compliance Checker<br/>(systemd timer, every 5 minutes)"]
        TF["textfile collector<br/>/var/lib/node_exporter/textfile_collector/*.prom"]
    end

    subgraph CTRL["Ansible Controller (host)"]
        ANS["Ansible<br/>inventory + roles + playbooks"]
        REP["weekly-report.py<br/>(systemd timer, Monday 07:00)"]
    end

    subgraph OBS["Observability Stack (Docker Compose, host)"]
        PROM["Prometheus :9090<br/>scrape every 15s, retention 15d"]
        AM["Alertmanager :9093<br/>routing + templating"]
        GF["Grafana :3000<br/>dashboard"]
    end

    subgraph NOTIFY["Notifications"]
        TG["Telegram Bot / Webhook"]
    end

    %% Metrics flow
    N1 --> NE
    N2 --> NE
    N3 --> NE
    NE -->|"/metrics HTTP"| PROM
    CC -->|"write .prom"| TF
    TF -->|"scrape via node_exporter"| NE
    PROM -->|"HTTP query"| GF
    PROM -->|"alert firing"| AM
    AM -->|"message template"| TG

    %% Compliance/inventory flow
    ANS -->|"SSH (ansible.builtin)"| N1
    ANS -->|"SSH"| N2
    ANS -->|"SSH"| N3
    ANS -->|"deploy compliance-checker"| CC

    %% Report flow
    PROM -->|"/api/v1/query_range"| REP
    REP -->|"reports/weekly-YYYY-MM-DD.html"| GF
```

### 2.2 ASCII — Data Flow (summary)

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

  METRICS FLOW (pull):
    Node Exporter :9100/metrics  ──scrape──▶  Prometheus  ──query──▶  Grafana
    (node_exporter --collector.textfile.directory=...)
         ▲
         └── compliance.prom file written by compliance-checker (5m timer)

  COMPLIANCE FLOW (push-file, not Pushgateway):
    Ansible deploy ─▶ compliance-checker/main.py runs every 5m
                   ─▶ writes /var/lib/node_exporter/textfile_collector/compliance.prom
                   ─▶ node_exporter expose ─▶ Prometheus scrape ─▶ Grafana/Alert
```

---

## 3. Components and Roles (with selection rationale)

| # | Component | Version (latest stable) | Role | Why this component? |
|---|----------|------------------------|-------|----------------------|
| 1 | **Node Exporter** | 1.13.1 | Expose OS/hardware metrics (CPU, memory, disk, uptime) from each node | The de-facto Prometheus ecosystem standard; no other agent is needed; it supports the **textfile collector**, so compliance metrics can be scraped without an additional component. |
| 2 | **Ansible** | Core 2.21.x (local validation) | Inventory management, agent deployment, compliance check execution, and drift remediation orchestration | Agentless (requires only SSH), **idempotent** (module `state=present` → second run `changed=0`), and declarative — suitable for demonstrating idempotency. |
| 3 | **Prometheus** | 3.17.0 | Metrics collection, TSDB storage, alert rule evaluation, and query API for reports | Pull model → down nodes are detected automatically (`up == 0`); PromQL makes it easy to calculate the seven-day average score for reports. |
| 4 | **Grafana** | 13.4.0 | Visualization: score gauge, failed-check table, seven-day trend, node status | File-based provisioning → dashboards are reproducible from Git (no manual clicking). |
| 5 | **Alertmanager** | 0.35.1 | Deduplication, silencing, routing, and alert templating → optional webhook | Separated from Prometheus because **alerting policy differs from storage**; alerts can be routed by severity without changing rules. |
| 6 | **Custom Compliance Checker** (Python) | Python 3.10+ (local test 3.12) | Run baseline checks → write Prometheus-format output to the textfile collector | Why Python instead of Ansible alone: Ansible is good for **remediation**, but SSH every five minutes adds overhead and creates a single point of failure (controller down = monitoring down). The checker runs **automatically on the node**; Ansible is only used for deployment. |
| 7 | **systemd timer** | OS default | Run the checker every five minutes + weekly report Monday at 07:00 | Why a systemd timer instead of cron: consistent `OnCalendar`, logs via `journalctl`, dependencies (`After=network-online.target`), and retry (`Persistent=true`) if the host was down. |
| 8 | **PostgreSQL** | 17.x | *(Optional)* compliance result history for long-term trends | **Decision: NOT used in v1.** Prometheus TSDB (15–90 day retention) is sufficient for seven-to-30-day trends. Adding a database adds backup/maintenance work without improving the demo. It can be added later for long-term auditing (>90 days). |
| 9 | **Docker Compose** (or **rootless runner**) | v2 / pinned binaries | Run Prometheus/Grafana/Alertmanager as one stack | The primary mode uses Compose; if Docker is unavailable, `scripts/start-stack.sh` automatically runs the same binaries as user processes (`.local/run/`). Ansible does not use Docker for node agents because the targets are real physical hosts/VMs. |

### Why this architecture (key design decisions)

1. **Pull model, not push** — Prometheus scrapes nodes. Node down →
   `up==0` → alert. With push (Pushgateway), old metrics get stuck and we
   cannot distinguish "node down" from "node healthy but agent down".
2. **Textfile collector, not Pushgateway** — the compliance checker produces
   *state* (current pass/fail), not an *event rate*. Pushgateway is designed for
   short batch jobs; storing state there makes metrics stale and causes
   conflicts between instances. The textfile collector uses an atomic `.prom`
   file (write temp → rename), read by the local node_exporter → one endpoint per node.
3. **`for: 5m` on ComplianceScoreLow** — confirmation across several scrape
   cycles prevents false positives from a checker failure from waking someone
   immediately. NodeDown (`for: 1m`) is different and should be fast.
4. **The compliance checker runs on the node (systemd timer)** — monitoring
   availability does not depend on the Ansible controller.
5. **Configuration as code (Git)** — all dashboards, alert rules, and inventory
   are files that can be reviewed and rolled back.
6. **Two runtime modes, one configuration** — Prometheus/Alertmanager/Grafana
   read the same files whether run through Docker Compose or as local rootless
   processes. Rootless mode only renders a provisioning copy (absolute paths)
   and uses `systemd --user`; it is useful on hosts without root/Docker and
   allows the project to be tested on any Linux system.

---

## 4. Compliance Baselines Checked (12 items)

Each check has a **unique ID**, description, severity, verification method, and
CIS Benchmark reference.

| # | Check ID | Description | Severity | Verification method (command/logic) | CIS Ref |
|---|----------|-----------|----------|--------------------------------|---------|
| 1 | `ssh_root_login` | SSH root login disabled | **critical** | `sshd -T \| grep permitrootlogin` → must be `no` | 5.2.10 |
| 2 | `ssh_password_auth` | SSH password authentication disabled (use keys) | **critical** | `sshd -T \| grep passwordauthentication` → `no` | 5.2.7 |
| 3 | `firewall_active` | Firewall (ufw/nftables/iptables) active with default deny | **critical** | `ufw status` = active, OR `nft list ruleset` has an input chain with drop policy, OR `iptables -S INPUT` policy is DROP | 3.5.1 |
| 4 | `fail2ban_running` | Fail2ban service running (brute-force protection) | high | `systemctl is-active fail2ban` = active | 5.2.1.2 (profile) |
| 5 | `unattended_upgrades` | Automatic security updates active | high | `systemctl is-active unattended-upgrades` = active + `Unattended-Upgrade "1"` in `/etc/apt/apt.conf.d/20auto-upgrades` | 1.9 / 1.10 |
| 6 | `kernel_aslr` | `kernel.randomize_va_space=2` (full ASLR) | high | `sysctl -n kernel.randomize_va_space` = `2` | 1.5.3 |
| 7 | `no_pending_security_updates` | No pending OS upgrades (conservative proxy; not a CVE scanner) | **critical** | `apt-get -s upgrade` reports no pending packages. To check for critical CVEs, run Trivy/debsecan with a separate advisory database. | 1.10 |
| 8 | `uid0_only_root` | Only user `root` has UID 0 | **critical** | `awk -F: '$3==0{print $1}' /etc/passwd` → only `root` | 6.2.4 |
| 9 | `password_max_days` | `PASS_MAX_DAYS <= 90` | medium | `grep ^PASS_MAX_DAYS /etc/login.defs` ≤ 90 | 5.5.1.2 |
| 10 | `auditd_running` | Auditd running and enabled | high | `systemctl is-active auditd` = active | 4.1.3 |
| 11 | `shadow_perm` | `/etc/shadow` permissions are `640` or stricter | **critical** | `stat -c %a /etc/shadow` ∈ {600, 640, 400} (value ≤ 640 and group-write disabled) | 6.1.2 |
| 12 | `secure_tmp_perm` | `/tmp`, `/var/tmp`, `/dev/shm` mounted with `noexec,nosuid,nodev` | medium | `findmnt -n -o OPTIONS /tmp` contains all three options | 1.1.2–1.1.4 |

**Compliance score:**
```
compliance_score = passed_check_count / total_check_count
```
All checks have **equal weight** in v1 (simple and easy to explain). Note:
this could be improved with a weighted score (critical=3, high=2, ...) — tracked
as an enhancement, outside the v1 scope.

**Drift detection (Phase 5)** — separate baselines in `compliance-checker/baselines/`:
- list of required installed packages
- required sysctl values
- required enabled+running services
- hashes of key file contents (`/etc/ssh/sshd_config`)

→ produces `config_drift{node,item} 1` when actual state ≠ baseline.

---

## 5. Project Directory Structure

```
fleet-compliance/
├── README.md                      # Main documentation (Phase 7)
├── .gitignore                     # ignore .env, reports/, secret files
├── .env.example                   # credential template (TG_TOKEN, etc.)
├── ansible/
│   ├── ansible.cfg                # configuration: inventory path, host key checking
│   ├── inventory/
│   │   ├── hosts.ini              # groups [web],[db],[bastion],[fleet:children]
│   │   └── group_vars/
│   │       ├── all.yml            # global variables (node_exporter version, etc.)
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
│   │       └── files/             # (checker synced from the compliance-checker repository)
│   └── playbooks/
│       ├── deploy-node-exporter.yml   # Phase 2
│       ├── deploy-compliance.yml      # Phase 3
│       ├── site.yml                   # full converge
│       └── simulate-drift.yml         # Phase 5 (remediate back to baseline)
│
├── compliance-checker/
│   ├── main.py                    # engine: load YAML checks → run → write .prom
│   ├── checks.yaml                # 12 check definitions (id, severity, cmd/logic)
│   ├── baselines/                 # Phase 5: per-role baselines
│   │   ├── web.yml
│   │   ├── db.yml
│   │   └── bastion.yml
│   └── checks/                    # custom Python checks (optional plugin)
│       └── __init__.py
│
├── docker-compose/
│   ├── docker-compose.yml         # Phase 4: Prometheus, Grafana, Alertmanager
│   ├── .env                       # (gitignored) password and token
│   └── config/
│       ├── prometheus/
│       │   ├── prometheus.yml     # scrape fleet:9100 every 15s
│       │   └── alerts.yml         # ComplianceScoreLow, NodeDown, etc.
│       ├── alertmanager/
│       │   ├── alertmanager.yml   # route → Telegram webhook
│       │   └── templates/tg.tmpl  # informative message template
│       └── grafana/
│           ├── provisioning/
│           │   ├── datasources/prometheus.yml
│           │   └── dashboards/dashboards.yml
│           └── dashboards/
│               └── fleet-compliance.json
│
├── scripts/
│   ├── weekly-report.py           # Phase 6: query Prometheus API → HTML report
│   ├── setup-host.sh              # prerequisite checker; --install basic packages
│   └── demo-drift.sh              # simulate drift + verify alert
│
├── docs/
│   ├── architecture.md            # ← this document (Phase 0)
│   ├── inventory.md               # IP/hostname for each VM (Phase 1)
│   ├── runbook.md                 # operations (Phase 7)
│   └── video-script.md            # three-minute demo video narration (Phase 7)
│
└── reports/                       # report output (gitignored)
    └── weekly-YYYY-MM-DD.html
```

---

## 6. Prerequisites (host tools)

### 6.1 Status at Phase 0 (actual check results)

| Tool | Status | Notes |
|------|--------|------------|
| git | ✅ `/usr/bin/git` | already installed |
| python3 | ✅ 3.12.3 | ≥ 3.10 requirement met |
| ansible / ansible-playbook | ❌ missing | install via pip/pipx |
| docker + docker compose | ❌ missing | install official Docker CE |
| lxc / lxd (optional) | ❌ missing | lightweight alternative for three nodes |
| virtualbox (optional) | ❌ missing | heavier VM alternative |
| curl, jq, net-tools | needs checking | for verification |

**Host:** Linux Mint 22.3 (Ubuntu 24.04 base), kernel 7.0.0-44, x86_64.

### 6.2 Installation plan (to be executed in Phase 1)

```bash
# 1. Ansible (isolated; does not interfere with system Python)
pipx install ansible-core        # or: pip install --user ansible

# 2. Docker CE + Compose plugin (official Docker package, not snap)
curl -fsSL https://get.docker.com | sh
sudo usermod -aG docker $USER    # log in again for the change to take effect

# 3. Simulated node backend — TO BE SELECTED IN PHASE 1 (see 6.3)
#    LXD:  sudo snap install lxd && lxd init --auto
#    or VirtualBox + cloud image

# 4. Python checker dependencies
python3 -m venv .venv && . .venv/bin/activate
pip install pyyaml prometheus-client
```

### 6.3 Fleet backend decision (to discuss in Phase 1)

| Option | Advantages | Disadvantages |
|------|-----------|------------|
| **LXD container** (recommended) | Lightweight (low RAM), fast, `lxc launch ubuntu:22.04` = one command, built-in bridge networking | Not a separate kernel (sufficient for a compliance demo because checks are config-based) |
| VirtualBox VM | Closest to a real server (separate kernel) | Heavy; cloud-image + cloud-init setup takes longer |
| `systemd-nspawn` / podman | Lightweight | Networking and snapshots are more manual |

> **Recommendation: LXD** for a quick demo + optionally one VirtualBox VM to
> demonstrate kernel isolation. Final decision in Phase 1.

### 6.4 Credential management

- Store all secrets (Telegram bot token, Grafana password, etc.) in **`.env`**,
  use **`.env.example`** as the template, and keep `.env` in **`.gitignore`**.
- Do not hardcode credentials in config; config reads `${VAR}` from the
  environment (`env_file` in Docker Compose).
- Use Ansible Vault for sensitive passwords in inventory.

---

## 7. Phase → Deliverable Map

| Phase | Deliverable | Evidence of completion |
|------|-------------|--------------------|
| 0 | this document | architecture and assumptions documented |
| 1 | local inventory + SSH example + `docs/inventory.md` | local ping; VM SSH requires operator-provided addresses and credentials |
| 2 | `node-exporter` role + playbook | syntax/idempotency checks; deployment requires systemd/VM access |
| 3 | checker + role/timer | unit tests and textfile output |
| 4 | Compose + dashboard | files validated; a container runtime is required to start |
| 5 | baseline + drift metric/alert | drift safely tested via a temporary baseline; VM alert requires a running lab |
| 6 | weekly report + timer | HTML generator tested with a mocked API |
| 7 | README + runbook + video script | operations documentation and demo are available |

---

## 8. Risks & Mitigations

| Risk | Mitigation |
|--------|----------|
| Host cannot virtualize (nested virt off) | Use an LXD container (requires only systemd + namespaces, not KVM) |
| Ports 9090/3000/9093 conflict with another application | All ports are configured in Docker Compose; check `ss -tlnp` before starting |
| Checker fails → stale metrics → incorrect score | Write the `compliance_last_run_timestamp` metric; alert with `CheckerStale` if > 15 minutes |
| False-positive alerts during setup | Initially route to `group: test` (log-only); enable Telegram after the stack is stable |
| Docker requires re-login after installation | Document `newgrp docker` / re-login in setup-host.sh |

---

**Local implementation limitation:** the local inventory contains three logical
hosts on one kernel. Creating VMs/SSH keys, changing the firewall/host, and
capturing dashboard screenshots/videos require an interactive lab environment
and are not automated. Use `docs/inventory.md` and `docs/runbook.md` to enable
VM mode.
