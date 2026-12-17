#!/usr/bin/env python3
"""
fleet-compliance checker
========================
Runs baseline compliance checks and writes the results in Prometheus textfile
metrics format (read by the node_exporter textfile collector).

Why use the textfile collector instead of Pushgateway?
  - These checks produce *state* (current pass/fail), not an event rate.
  - Pushgateway is designed for short batch jobs; state stored there becomes
    stale and can conflict across instances.
  - Textfile: write atomically (tmp -> rename), read by the local node_exporter,
    one endpoint per node. Node down = endpoint down = `up == 0` (pull model).

Dependencies: NONE are required. PyYAML is used when available; otherwise, the
built-in fallback parser handles the YAML subset used by this project's config
files. Runs on any Linux (Debian/Ubuntu/Mint/Fedora/Arch/RHEL), Python >= 3.8.

Usage:
  python3 main.py --node fleet-web-01 --state-dir ./state/fleet-web-01
  python3 main.py --dry-run          # cetak metrics ke stdout
  FLEET_NODE=fleet-db-01 python3 main.py
"""
from __future__ import annotations

import argparse
import os
import re
import shlex
import socket
import subprocess
import sys
import tempfile
import time

CMD_TIMEOUT_DEFAULT = 20  # seconds; prevent a hung check from blocking the timer

# ---------------------------------------------------------------------------
# YAML loader: use PyYAML if available, otherwise use the subset parser
# ---------------------------------------------------------------------------
# Force the fallback for parity testing: FLEET_YAML=mini|pyyaml
_FORCE_MINI = os.environ.get("FLEET_YAML", "").lower() == "mini"


def _scalar(token: str):
    token = token.strip()
    if token == "" or token in ("null", "~", "Null", "NULL"):
        return None
    if len(token) >= 2 and token.startswith('"') and token.endswith('"'):
        body = token[1:-1]
        return body.replace("\\n", "\n").replace('\\"', '"').replace("\\\\", "\\")
    if len(token) >= 2 and token.startswith("'") and token.endswith("'"):
        return token[1:-1].replace("''", "'")
    if token in ("true", "True", "TRUE"):
        return True
    if token in ("false", "False", "FALSE"):
        return False
    if token == "{}":
        return {}
    if token == "[]":
        return []
    if re.fullmatch(r"-?\d+", token):
        return int(token)
    if re.fullmatch(r"-?\d+\.\d+", token):
        return float(token)
    # Flow-style collections ([...] / {...} closed by a delimiter) are unsupported
    if (token.startswith("[") and token.endswith("]")) or (
        token.startswith("{") and token.endswith("}")
    ):
        raise ValueError(
            "flow-style YAML is not supported by the fallback parser: %r "
            "(install PyYAML: pip install pyyaml)" % token
        )
    return token


class _MiniYAML:
    """YAML subset parser: mapping, sequence, scalar, block literal.
    Sufficient for this project's checks/baselines/profile files.
    Comments are supported only as full lines (starting with #)."""

    def __init__(self, text: str):
        self.lines = []
        for raw in text.splitlines():
            if not raw.strip() or raw.lstrip().startswith("#"):
                continue
            indent = len(raw) - len(raw.lstrip(" "))
            self.lines.append((indent, raw.strip()))
        self.pos = 0

    def parse(self):
        if not self.lines:
            return None
        value = self._block(self.lines[0][0])
        if self.pos != len(self.lines):
            raise ValueError("line could not be parsed: %r" % (self.lines[self.pos],))
        return value

    def _block(self, indent: int):
        _ind, content = self.lines[self.pos]
        if content.startswith("-") and (content == "-" or content[1] in " \t"):
            return self._seq(indent)
        return self._map(indent)

    @staticmethod
    def _is_keyval(s: str) -> bool:
        # "key: value" or "key:" -- not a plain scalar or a quoted value
        if s.startswith(('"', "'")):
            return False
        return re.match(r"^[^:\s][^:]*:(\s|$)", s) is not None

    def _seq(self, indent: int):
        out = []
        while self.pos < len(self.lines):
            ind, content = self.lines[self.pos]
            if ind < indent:
                break
            if ind > indent:
                raise ValueError("excess indentation in sequence: %r" % content)
            if not (content.startswith("-") and (content == "-" or content[1] in " \t")):
                break
            rest = content[1:].strip()
            self.pos += 1
            if rest == "":
                if self.pos < len(self.lines) and self.lines[self.pos][0] > indent:
                    out.append(self._block(self.lines[self.pos][0]))
                else:
                    out.append(None)
            elif self._is_keyval(rest):
                # "- key: value" -> a mapping that starts on this line
                item_indent = indent + 2
                self.lines.insert(self.pos, (item_indent, rest))
                out.append(self._map(item_indent))
            else:
                out.append(_scalar(rest))
        return out

    def _literal(self, key_indent: int) -> str:
        # self.pos MUST already point to the FIRST line of the literal content
        # (after the "key: |" line). Do not increment it here.
        buf, base = [], None
        while self.pos < len(self.lines) and self.lines[self.pos][0] > key_indent:
            li, lc = self.lines[self.pos]
            if base is None:
                base = li
            buf.append(" " * max(0, li - base) + lc)
            self.pos += 1
        return "\n".join(buf)

    def _map(self, indent: int):
        out = {}
        while self.pos < len(self.lines):
            ind, content = self.lines[self.pos]
            if ind < indent:
                break
            if ind > indent:
                raise ValueError("excess indentation: %r" % content)
            if content.startswith("-") and (content == "-" or content[1] in " \t"):
                break
            m = re.match(r"^([^:]+):(?:\s+(.*))?$", content)
            if not m:
                raise ValueError("not a 'key: value' pair: %r" % content)
            key, rest = m.group(1).strip(), m.group(2)
            self.pos += 1
            if rest is None or rest.strip() == "":
                if self.pos < len(self.lines) and self.lines[self.pos][0] > indent:
                    nxt_ind, nxt = self.lines[self.pos]
                    if nxt.strip() in ("|", "|-", "|+"):
                        out[key] = self._literal(indent)
                    else:
                        out[key] = self._block(nxt_ind)
                else:
                    out[key] = None
            else:
                rest = rest.strip()
                if rest in ("|", "|-", "|+"):
                    out[key] = self._literal(indent)
                else:
                    out[key] = _scalar(rest)
        return out


def load_yaml(path: str):
    """Load a YAML file. Use PyYAML if available (unless mini is forced)."""
    with open(path, encoding="utf-8") as fh:
        text = fh.read()
    if not _FORCE_MINI:
        try:
            import yaml  # type: ignore

            return yaml.safe_load(text)
        except ImportError:
            pass
    return _MiniYAML(text).parse()


# ---------------------------------------------------------------------------
# Run checks
# ---------------------------------------------------------------------------
def _run(cmd: str, timeout: int):
    """Run a shell command. Return (rc, stdout+stderr)."""
    try:
        p = subprocess.run(
            cmd, shell=True, executable="/bin/sh",
            capture_output=True, text=True, timeout=timeout,
        )
        return p.returncode, ((p.stdout or "") + (p.stderr or "")).strip()
    except subprocess.TimeoutExpired:
        return 124, "TIMEOUT"


def _interpret(out: str, rc: int, spec: dict):
    """Convert check output to a pass/fail/skip status.

    spec may contain one of these keys:
      expect_equals : output value MUST match (after stripping)
      expect_regex  : output MUST match the regex (search)
      expect_not_regex: output MUST NOT match the regex
      expect_rc_zero: rc MUST be 0 (default if no expect_* key is present)
    on_missing: behavior if the command is missing/rc=127 -> pass|fail|skip (default fail)
    """
    if rc == 127:
        return {"pass": "pass", "fail": "fail", "skip": "skip"}.get(
            spec.get("on_missing", "fail"), "fail")
    if rc == 124:
        return "fail"  # A hung check cannot be verified, so it is non-compliant (fail-closed)

    if "expect_equals" in spec:
        return "pass" if out.strip() == str(spec["expect_equals"]).strip() else "fail"
    if "expect_regex" in spec:
        return "pass" if re.search(spec["expect_regex"], out, re.M) else "fail"
    if "expect_not_regex" in spec:
        return "fail" if re.search(spec["expect_not_regex"], out, re.M) else "pass"
    if "expect_rc_zero" in spec:
        return "pass" if rc == 0 else "fail"
    return "pass" if rc == 0 else "fail"


def run_check(check: dict, node: str) -> dict:
    """Run one check. Return a dict with id/status/detail/duration."""
    cid = check.get("id", "unknown")
    kind = check.get("type", "shell")
    timeout = int(check.get("timeout", CMD_TIMEOUT_DEFAULT))
    t0 = time.time()

    if kind == "shell":
        rc, out = _run(check.get("cmd", "false"), timeout)
        status = _interpret(out, rc, check)
        detail = out.splitlines()[0][:200] if out else "rc=%d" % rc
    elif kind == "file_mode":
        # Get file permissions with stat and compare the numeric modes.
        path = check["path"]
        want_max = int(str(check.get("mode_max", "640")), 8)
        rc, out = _run(
            "stat -c %%a -- %s 2>/dev/null || echo MISSING" % shlex.quote(path),
            timeout,
        )
        if out.strip() == "MISSING" or rc != 0:
            status = {"pass": "pass", "fail": "fail"}.get(
                check.get("on_missing", "fail"), "fail")
            detail = "file does not exist: %s" % path
        else:
            try:
                actual = int(out.strip(), 8)
                # Permissions may only be a subset of the configured maximum;
                # numeric ordering would incorrectly allow modes such as 0444.
                ok = (actual & ~want_max) == 0
                status = "pass" if ok else "fail"
                detail = "%s = %o (max %o)" % (path, actual, want_max)
            except ValueError:
                status, detail = "fail", "invalid stat output: %r" % out
    elif kind == "sysctl":
        key = check["key"]
        want = str(check["expect_equals"])
        if not re.fullmatch(r"[A-Za-z0-9_.-]+", key):
            status, detail = "fail", "invalid sysctl name: %r" % key
            return {
                "id": cid,
                "status": status,
                "detail": detail,
                "severity": check.get("severity", "medium"),
                "description": check.get("description", ""),
                "duration_ms": int((time.time() - t0) * 1000),
            }
        rc, out = _run("sysctl -n %s 2>/dev/null || echo MISSING" % shlex.quote(key), timeout)
        if out.strip() == "MISSING":
            status = {"pass": "pass", "fail": "fail"}.get(
                check.get("on_missing", "fail"), "fail")
            detail = "sysctl does not exist: %s" % key
        else:
            status = "pass" if out.strip() == want else "fail"
            detail = "%s = %s (want %s)" % (key, out.strip(), want)
    elif kind == "uid0":
        rc, out = _run("awk -F: '$3==0 {print $1}' /etc/passwd", timeout)
        users = [u for u in out.split() if u]
        status = "pass" if users == ["root"] else "fail"
        detail = "UID 0: %s" % (users or "none")
    elif kind == "regex_file":
        path = check["path"]
        rc, out = _run("cat -- %s 2>/dev/null || echo MISSING" % shlex.quote(path), timeout)
        if out.strip() == "MISSING":
            status = {"pass": "pass", "fail": "fail"}.get(
                check.get("on_missing", "fail"), "fail")
            detail = "file does not exist: %s" % path
        else:
            status = _interpret(out, 0, check)
            detail = "%s checked" % path
    else:
        status, detail = "fail", "unknown type: %s" % kind

    return {
        "id": cid,
        "status": status,
        "detail": detail,
        "severity": check.get("severity", "medium"),
        "description": check.get("description", ""),
        "duration_ms": int((time.time() - t0) * 1000),
    }


# ---------------------------------------------------------------------------
# Drift detection: state aktual vs baseline
# ---------------------------------------------------------------------------
def _installed_packages(timeout=30):
    """List installed packages -- detect the package manager automatically."""
    for cmd in (
        "dpkg-query -W -f='${Package}\\n' 2>/dev/null",
        "rpm -qa --qf '%{NAME}\\n' 2>/dev/null",
        "pacman -Qq 2>/dev/null",
        "apk info 2>/dev/null",
    ):
        rc, out = _run(cmd, timeout)
        if rc == 0:
            return set(out.split())
    return None


def _service_state(name, timeout=10):
    """Return (active, enabled) via systemctl; fall back to service/init."""
    safe_name = shlex.quote(name)
    rc_a, out_a = _run("systemctl is-active %s 2>/dev/null" % safe_name, timeout)
    if rc_a in (0, 3, 4):  # 3=inactive, 4=unknown in some versions
        rc_e, out_e = _run("systemctl is-enabled %s 2>/dev/null" % safe_name, timeout)
        return out_a.strip() == "active", out_e.strip() in ("enabled", "static", "alias")
    # Non-systemd (OpenRC/SysV)
    rc, out = _run("service %s status 2>/dev/null" % safe_name, timeout)
    return rc == 0 and "not running" not in out.lower(), None


def check_drift(baseline: dict, node: str) -> list:
    """Compare actual state with the baseline -> list drift items.

    Drift = configuration deviates from the declared baseline.
    Why separate it from compliance checks? Compliance = general security rules
    (CIS); drift = "our own promise for this node". They have separate alerts
    because remediation has different owners.
    """
    drifts = []

    # 1. Required packages are present
    installed = _installed_packages()
    if installed is None:
        drifts.append({
            "item": "pkg:inventory",
            "detail": "package manager is unavailable; required packages cannot be verified",
        })
    else:
        for pkg in baseline.get("required_packages", []):
            if pkg not in installed:
                drifts.append({"item": "pkg:%s" % pkg, "detail": "package missing"})

    # 2. Required services are running
    for svc in baseline.get("required_services", []):
        active, enabled = _service_state(svc)
        if active is False:
            drifts.append({"item": "svc:%s" % svc, "detail": "service is inactive"})
        elif enabled is False:
            drifts.append({"item": "svc:%s" % svc, "detail": "service is active but not enabled"})

    # 3. Required sysctl values
    for key, want in baseline.get("required_sysctl", {}).items():
        rc, out = _run("sysctl -n %s 2>/dev/null || echo MISSING" % key, 5)
        if out.strip() == "MISSING" or out.strip() != str(want):
            drifts.append({"item": "sysctl:%s" % key,
                           "detail": "=%s want %s" % (out.strip(), want)})

    # 4. Key file hashes (detect undocumented changes)
    import hashlib

    for path, want_hash in baseline.get("file_hashes", {}).items():
        try:
            with open(path, "rb") as fh:
                got = hashlib.sha256(fh.read()).hexdigest()
            if got != want_hash:
                drifts.append({"item": "file:%s" % path,
                               "detail": "hash changed (drift)"})
        except OSError:
            drifts.append({"item": "file:%s" % path, "detail": "file missing"})

    return drifts


# ---------------------------------------------------------------------------
# Prometheus metrics output (textfile format)
# ---------------------------------------------------------------------------
def _esc(v: str) -> str:
    """Escape a label value according to the Prometheus text exposition format."""
    return str(v).replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")


def render_metrics(node: str, results: list, drifts: list, score: float,
                   started: float) -> str:
    lines = [
        "# HELP compliance_check Result of a single compliance check (1=pass,0=fail).",
        "# TYPE compliance_check gauge",
    ]
    for r in results:
        val = 1 if r["status"] == "pass" else 0
        lines.append(
            'compliance_check{node="%s",check="%s",severity="%s",status="%s"} %d'
            % (_esc(node), _esc(r["id"]), _esc(r["severity"]), r["status"], val)
        )
    lines += [
        "# HELP compliance_score Fraction of compliance checks passed on the node.",
        "# TYPE compliance_score gauge",
        'compliance_score{node="%s"} %.4f' % (_esc(node), score),
        "# HELP compliance_check_duration_seconds Duration of each compliance check.",
        "# TYPE compliance_check_duration_seconds gauge",
    ]
    for r in results:
        lines.append(
            'compliance_check_duration_seconds{node="%s",check="%s"} %.3f'
            % (_esc(node), _esc(r["id"]), r["duration_ms"] / 1000.0)
        )
    lines += [
        "# HELP compliance_last_run_timestamp_seconds Unix time of last checker run.",
        "# TYPE compliance_last_run_timestamp_seconds gauge",
        'compliance_last_run_timestamp_seconds{node="%s"} %d'
        % (_esc(node), int(started)),
        "# HELP config_drift 1 if item has drifted from declared baseline.",
        "# TYPE config_drift gauge",
    ]
    for d in drifts:
        lines.append(
            'config_drift{node="%s",item="%s"} 1'
            % (_esc(node), _esc(d["item"]))
        )
    # Baseline items WITHOUT drift are also exported (0) so Grafana can show
    # a table of "all baseline items" without a negative query.
    for d in getattr(render_metrics, "_all_items", []):
        if d not in {x["item"] for x in drifts}:
            lines.append(
                'config_drift{node="%s",item="%s"} 0' % (_esc(node), _esc(d))
            )
    return "\n".join(lines) + "\n"


def atomic_write(path: str, content: str):
    """Write a file atomically (tmp -> rename) so node_exporter never reads
    a partially written file (race with the textfile collector)."""
    d = os.path.dirname(os.path.abspath(path)) or "."
    os.makedirs(d, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=d, prefix=".compliance-", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(content)
        # mkstemp creates mode 0600; in system scope, the checker runs as root
        # while node_exporter is a restricted user that must read this file.
        # Metrics are not secret, so 0644 is safe and compatible.
        os.chmod(tmp, 0o644)
        os.replace(tmp, path)
    except BaseException:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise


def load_checks(path: str) -> list:
    cfg = load_yaml(path)
    if isinstance(cfg, dict):
        checks = cfg.get("checks")
    elif isinstance(cfg, list):
        checks = cfg
    else:
        raise ValueError("checks file must contain a mapping with a 'checks' key or a sequence")
    if not isinstance(checks, list) or not checks:
        raise ValueError("checks file must contain a non-empty list of checks")
    if not all(isinstance(check, dict) for check in checks):
        raise ValueError("each check must be a mapping")
    ids = [c.get("id") for c in checks]
    if any(not isinstance(cid, str) or not cid.strip() for cid in ids):
        raise ValueError("each check must have a non-empty id")
    dupes = {i for i in ids if ids.count(i) > 1}
    if dupes:
        raise SystemExit("duplicate check IDs: %s" % ", ".join(sorted(dupes)))
    for check in checks:
        if check.get("type", "shell") == "shell" and not isinstance(check.get("cmd"), str):
            raise ValueError("check %s must have a string cmd" % check["id"])
    return checks


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description="Fleet compliance checker")
    ap.add_argument("--node", default=os.environ.get("FLEET_NODE") or socket.gethostname(),
                    help="node name (metric label)")
    ap.add_argument("--checks", default=os.environ.get("FLEET_CHECKS") or
                    os.path.join(os.path.dirname(os.path.abspath(__file__)), "checks.yaml"),
                    help="checks definition file (YAML)")
    ap.add_argument("--baseline", default=os.environ.get("FLEET_BASELINE") or "",
                    help="baseline file for drift detection (optional)")
    ap.add_argument("--output", default=os.environ.get("FLEET_OUTPUT") or "",
                    help="output .prom path (default: stdout with --dry-run)")
    ap.add_argument("--dry-run", action="store_true", help="print to stdout")
    ap.add_argument("--state-dir", default=os.environ.get("FLEET_STATE_DIR") or "",
                    help="node state directory (for simulated files)")
    args = ap.parse_args(argv)

    started = time.time()
    checks = load_checks(args.checks)

    # List all baseline items so config_drift=0 metrics are emitted too.
    all_items = []
    drifts = []
    baseline = None
    if args.baseline:
        if not os.path.isfile(args.baseline):
            raise FileNotFoundError("baseline not found: %s" % args.baseline)
        baseline = load_yaml(args.baseline)
        if not isinstance(baseline, dict):
            raise ValueError("baseline must be a YAML mapping")
        # Precompute all items (for exporting 0 values).
        installed = _installed_packages()
        for pkg in baseline.get("required_packages", []):
            all_items.append("pkg:%s" % pkg)
        for svc in baseline.get("required_services", []):
            all_items.append("svc:%s" % svc)
        for key in baseline.get("required_sysctl", {}):
            all_items.append("sysctl:%s" % key)
        for path in baseline.get("file_hashes", {}):
            all_items.append("file:%s" % path)
        drifts = check_drift(baseline, args.node)
    render_metrics._all_items = all_items

    results = [run_check(c, args.node) for c in checks]
    n = len(results)
    passed = sum(1 for r in results if r["status"] == "pass")
    score = round(passed / n, 4) if n else 0.0

    metrics = render_metrics(args.node, results, drifts, score, started)

    if args.dry_run:
        sys.stdout.write(metrics)
    else:
        out = args.output or os.environ.get("FLEET_OUTPUT")
        if not out:
            out = (
                os.path.join(args.state_dir, "textfile", "compliance.prom")
                if args.state_dir
                else "/tmp/compliance_%s.prom" % args.node
            )
        atomic_write(out, metrics)

    # Summary to stdout (also recorded in the systemd journal).
    fails = [r["id"] for r in results if r["status"] != "pass"]
    summary_stream = sys.stderr if args.dry_run else sys.stdout
    print("[%s] score=%.2f (%d/%d pass)%s%s" % (
        args.node, score, passed, n,
        " fail=" + ",".join(fails) if fails else "",
        " drift=%d" % len(drifts) if args.baseline else "",
    ), file=summary_stream)
    for d in drifts:
        print("  DRIFT %s: %s" % (d["item"], d["detail"]), file=summary_stream)
    # Always exit 0: the checker must keep running when checks fail (a failure
    # is data, not an error). Exit non-zero only for fatal errors (broken config).
    return 0


if __name__ == "__main__":
    sys.exit(main())
