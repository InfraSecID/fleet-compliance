# Operations Runbook

## Execution environments

- **Native Linux / WSL2**: `scripts/setup-host.sh` checks prerequisites;
  `scripts/setup-host.sh --install` installs basic packages (apt/dnf/pacman).
  For WSL, enable systemd first with
  `sudo scripts/setup-wsl.sh --apply`, then run `wsl --shutdown` from Windows
  and reopen WSL. The repository clone must be on the WSL Linux filesystem
  (`~`), not `/mnt/c`.
- **VM fleet**: the controller (native Linux/VM/WSL) runs Ansible against the
  VMs through `ansible/inventory/hosts.ssh.ini`; target VMs use system scope
  and an SSH account with NOPASSWD sudo.
- The rootless stack runs as the `systemd --user` unit `fleet-stack.service`
  through `scripts/start-stack.sh` when available (otherwise it falls back to
  `nohup`). `FLEET_STACK_MODE=local|docker|auto` can force the backend.

## Adding a node to the fleet

1. Create an Ubuntu/Debian VM on the lab network and create a dedicated SSH
   account without interactive password authentication; limit sudo to what
   installation requires.
2. Add the node to a group in `ansible/inventory/hosts.ssh.ini`: inventory
   hostname, IP address, role, port 9100, listen address, and the allowed
   Prometheus source.
3. If this is a new role, add a baseline for it under
   `compliance-checker/baselines/`.
4. Verify SSH access and deployment preflight (dedicated key, syntax, SSH, and
   NOPASSWD sudo):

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

6. Add the new node's IP/label to
   `docker-compose/config/prometheus/prometheus.yml`, reload Prometheus with
   `POST /-/reload`, then check `up{job="node"}`.

## Adding a compliance check

1. Add a new item to `compliance-checker/checks.yaml` with a unique ID,
   description, severity, timeout, type, and explicit pass criteria.
2. By default, unavailable tools/files cause a failure (fail-closed). Set
   `on_missing: skip` only when unavailability is not itself a violation.
3. Run the checker with `--dry-run`, verify that a new metric is present, then
   run `python3 -m unittest discover -s tests -v`.
4. If the check needs a dedicated alert, add a rule to `alerts.yml` and test
   its syntax with `promtool check rules`.

## Node Exporter is down

1. Check the `up{job="node"}` target in Prometheus, along with the address,
   port, and labels.
2. In simulation: `systemctl --user status node_exporter@fleet-web-01`.
   For system scope: `systemctl status node_exporter@fleet-web-01`.
3. Check unit logs: `journalctl --user -u node_exporter@fleet-web-01` or
   `journalctl -u node_exporter@fleet-web-01`.
4. On the node, run the binary manually with the unit's options, then verify
   `curl http://127.0.0.1:9100/metrics`.
5. For VMs, verify that the firewall accepts connections only from the
   Prometheus host, not from the entire public subnet. Fix the inventory/config
   and rerun the playbook; the role should be idempotent.

## Checker is stale or metrics are missing

- Ensure the timer is active (`systemctl --user list-timers` or
  `systemctl list-timers`).
- For a user unit, the user session must be active. Enable lingering only if
  needed and after understanding its impact.
- Run the oneshot to see errors immediately:
  `systemctl --user start fleet-compliance-fleet-web-01.service`.
- Ensure the checker writes `compliance.prom` to the textfile collector
  directory and that Node Exporter has read permission.
- Check the logs: configuration failures exit non-zero, while individual
  failed checks still produce metrics and do not stop the run.

## Drift alerts, resolution, and rollback

1. Use a lab VM, ensure the actual baseline is stored in Git, and prepare a
   rollback before changing a service/sysctl.
2. Manually change one item on the lab node; wait for the timer and alert
   interval (10 minutes), then check `config_drift == 1` in Prometheus and
   inspect Alertmanager.
3. Restore the exact baseline and verify the metric becomes `0`; the alert
   resolves after Prometheus evaluates it.
4. Do not use `scripts/demo-drift.sh` as proof of end-to-end notification
   delivery: it uses only a temporary baseline, does not change the host, and
   verifies the checker metric path.
5. For an end-to-end test in rootless mode, deployed baselines are in
   `.local/lib/fleet-compliance/baselines/<node>.yml` (one file per node).
   Change that runtime file (not the Git source), run
   `systemctl --user start fleet-compliance-<node>.service`, wait for the
   alert, then restore it by rerunning the playbook.

Roll back Ansible configuration by reverting the baseline/inventory changes in
Git and rerunning the playbook. If an exporter version is problematic, pin the
previous version in `ansible/inventory/group_vars/all.yml` and redeploy. To
stop the stack, run `scripts/stop-stack.sh`. In Docker mode, dashboard/TSDB
data remains in Docker volumes; in rootless mode, data is in
`.local/run/data/`. Do not delete that data unless it is safe to discard.

## Observability stack: rootless mode (without Docker)

1. Install pinned binaries: `scripts/install-local-stack.sh` (idempotent).
2. Populate `.env` (at minimum, `GRAFANA_ADMIN_PASSWORD`; optional
   `ALERTMANAGER_WEBHOOK_URL`, for example `http://127.0.0.1:9095/` for the
   local webhook sink).
3. Deploy Node Exporter and the timer through the playbook, then run
   `scripts/start-stack.sh`.
4. Health checks:
   - `curl -fsS http://127.0.0.1:9090/-/healthy`
   - `curl -fsS http://127.0.0.1:9093/-/healthy`
   - `curl -fsS http://127.0.0.1:3000/api/health`
5. Process logs are in `.local/run/logs/`; if using the user unit, also check
   `journalctl --user -u fleet-stack.service`. The fallback pidfile is in
   `.local/run/`. Notifications received by the webhook sink are recorded in
   `.local/run/notifications.log`. Grafana startup on a VM/WSL/laptop can be
   slow and may take 60–180 seconds before `/api/health` responds.
6. Stop the stack with `scripts/stop-stack.sh`. The `systemd --user` units
   (`node_exporter@*`, `fleet-compliance-*`) keep running until stopped with
   `systemctl --user`.

If Prometheus fails to start, validate the configuration with
`.local/bin/promtool check config docker-compose/config/prometheus/prometheus.yml`.
If Grafana cannot find the dashboard, ensure the rendered provisioning file
exists at `.local/run/grafana-provisioning/dashboards/dashboards.yml`.

## Weekly report

Run `python3 scripts/weekly-report.py` manually to test the Prometheus
connection. The user timer is in `scripts/systemd`; adjust the clone path, then
run `systemctl --user enable --now fleet-weekly-report.timer`. Check the timer
status and output in `reports/`.

## Safety / secret configuration

- Do not commit `.env`, Grafana passwords, webhook URLs, SSH private keys, or
  report output that may contain internal data.
- `scripts/setup-host.sh` only checks dependencies; run it with `--install`
  to install prerequisite packages (requires sudo).
- SSH-mode playbooks can create a system user and install systemd units on the
  target VM; inspect the inventory and run `--syntax-check`/`--check` first.
- Restrict access to Grafana/Prometheus and ensure port 9100 is not exposed
  outside the monitoring network.
