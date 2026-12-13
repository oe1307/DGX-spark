#!/bin/bash
# Install a persistent dashboard forward; never apply or replace workloads.
set -euo pipefail
umask 077
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
[[ $EUID -eq 0 && $# -eq 1 ]]
WORK=$1
[[ "$WORK" =~ ^/var/lib/local-ai-nemoclaw-pilot\.[[:alnum:]]{8}$ ]]
B="$WORK/boot-assets"
D="$B/dashboard-unit"
NC="$WORK/dist/linux_arm64/bin/nemoclaw"
OLD=local-ai-openclaw-forward.service
NEW=local-ai-pilot-dashboard.service
for dir in "$WORK" "$B"; do
  [[ -d "$dir" && ! -L "$dir" && $(stat -c '%u:%a' "$dir") == 0:700 ]]
done
for unit in docker.service litellm.service local-ai-pilot-guard.service local-ai-pilot-material.service local-ai-pilot-proxy.service local-ai-pilot-relay.socket "$OLD"; do
  systemctl is-active --quiet "$unit"
done
[[ $(systemctl show -p Transient --value "$OLD") == yes ]]
[[ $(systemctl show -p LoadState --value "$NEW") == not-found ]]
[[ ! -e "/etc/systemd/system/$NEW" && ! -L "/etc/systemd/system/$NEW" ]]
systemctl is-enabled --quiet local-ai-pilot-guard.service
systemctl is-enabled --quiet local-ai-pilot-relay.socket
[[ -x "$NC" ]]
/usr/bin/curl --noproxy '*' -fsS --max-time 5 -o /dev/null http://127.0.0.1:18789/
/usr/bin/curl --noproxy '*' -fsS --max-time 5 -o /dev/null http://127.0.0.1:8000/health
/usr/sbin/nft list table inet local_ai_pilot_guard |
  sed -E 's/counter packets [0-9]+ bytes [0-9]+/counter/g' |
  diff -w "$B/guard.nft" -

mkdir -m 700 "$D"
cat > "$D/check.py" <<'PY'
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

os.umask(0o077)
work = Path(__file__).resolve().parents[2]
base = work / "boot-assets"
nc = str(work / "dist/linux_arm64/bin/nemoclaw")

def require(ok, message):
    if not ok:
        raise SystemExit(message)

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None

opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())

def get(url, key=None):
    req = urllib.request.Request(url)
    if key is not None:
        req.add_header("Authorization", "Bearer " + key)
    try:
        with opener.open(req, timeout=3) as r:
            return r.status, r.read(65537)
    except urllib.error.HTTPError as e:
        return e.code, b""

def http_ready():
    deadline = time.monotonic() + 45
    while time.monotonic() < deadline:
        try:
            if get("http://127.0.0.1:18789/")[0] == 200:
                return
        except OSError:
            pass
        time.sleep(1)
    raise SystemExit("Dashboard HTTP check failed.")

def guard_ok():
    rules = subprocess.check_output(
        ["/usr/sbin/nft", "list", "table", "inet", "local_ai_pilot_guard"],
        text=True, timeout=10)
    rules = re.sub(r"counter packets \d+ bytes \d+", "counter", rules)
    require(rules.split() == (base / "guard.nft").read_text().split(),
            "Pilot guard differs; refusing dashboard start.")

def gateway_ok():
    docker = "/usr/bin/docker"
    rows = subprocess.check_output([docker, "ps", "--filter",
        "label=nemoclaw.nvidia.com/uid", "--format", "{{.ID}} {{.Names}}"],
        text=True, timeout=10).splitlines()
    ids = [r.split()[0] for r in rows if r.split()[1].endswith("-gateway")]
    if len(ids) != 1:
        return False
    port = subprocess.check_output([docker, "port", ids[0], "17681/tcp"],
        text=True, timeout=10).strip()
    require(port == "127.0.0.1:17681", "Unexpected gateway binding.")
    restart = subprocess.check_output([docker, "inspect", "--format",
        "{{.HostConfig.RestartPolicy.Name}}", ids[0]],
        text=True, timeout=10).strip()
    require(restart == "unless-stopped", "Unexpected gateway restart policy.")
    return True

def preflight():
    guard_ok()
    key = Path("/run/local-ai-agent-pilot/credentials/agent.key").read_text().strip()
    require(re.fullmatch(r"[0-9a-f]{64}", key), "Missing inference credential.")
    deadline = time.monotonic() + 480
    while time.monotonic() < deadline:
        try:
            if (get("http://127.0.0.1:8000/health")[0] == 200 and gateway_ok()):
                url = "http://172.30.96.1:14001/v1/models"
                if get(url)[0] == 401 and get(url, "invalid-pilot-test-key")[0] == 401:
                    status, body = get(url, key)
                    if status == 200 and len(body) <= 65536:
                        if [m["id"] for m in json.loads(body)["data"]] == ["local-fast"]:
                            break
        except (OSError, ValueError, KeyError, subprocess.SubprocessError):
            pass
        time.sleep(5)
    else:
        raise SystemExit("Baseline not ready; refusing dashboard start.")
    guard_ok()
    out = Path(tempfile.mkdtemp(prefix="dashboard-plan-", dir=base))
    env = dict(os.environ, LOCAL_AI_AGENT_KEY=key)
    with (out / "plan.json").open("xb") as stdout, (out / "plan.stderr").open("xb") as stderr:
        result = subprocess.run([nc, "plan", "--non-interactive", "-o", "json",
            "--progress", "off", "--state-dir", str(work / "state"),
            str(work / "deployment-dashboard.yaml")], cwd=work, env=env,
            stdout=stdout, stderr=stderr, timeout=240)
    require(result.returncode == 0, "Plan failed; see private boot-assets plan logs.")
    plan = json.loads((out / "plan.json").read_text())
    require(plan.get("outcome") == "planned" and plan.get("complete") is True
            and not plan.get("deferred") and not plan.get("unverified"),
            "Plan incomplete; manual review required.")
    changes = plan.get("changes", [])
    print("Plan changes:", len(changes), flush=True)
    require(not changes, "Manual recovery required; no apply performed.")
    require(bool(plan.get("agents", {}).get("assistant", {}).get("runtimeId")),
            "No recorded runtime; manual recovery required.")
    print("Dashboard readiness: PASS", flush=True)

require(os.geteuid() == 0 and len(sys.argv) == 2, "Root and mode required.")
if sys.argv[1] == "preflight":
    preflight()
elif sys.argv[1] == "http":
    http_ready()
    print("Dashboard HTTP 200", flush=True)
else:
    raise SystemExit("Unknown mode.")
PY
/usr/bin/python3 -I -m py_compile "$D/check.py"
# Test the read-only gate with the original forward still running.
/usr/bin/env -i HOME=/root PATH=/usr/sbin:/usr/bin:/sbin:/bin \
  NEMOCLAW_DISABLE_TELEMETRY=1 /usr/bin/python3 -I "$D/check.py" preflight

cat > "$D/$NEW" <<UNIT
[Unit]
Description=Local AI checked OpenClaw dashboard forward
Requires=docker.service litellm.service local-ai-pilot-relay.socket
BindsTo=local-ai-pilot-guard.service
After=docker.service litellm.service local-ai-pilot-relay.socket local-ai-pilot-guard.service
RequiresMountsFor=$WORK

[Service]
Type=exec
UMask=0077
NoNewPrivileges=yes
WorkingDirectory=$WORK
Environment=HOME=/root
Environment=PATH=/usr/sbin:/usr/bin:/sbin:/bin
Environment=NEMOCLAW_DISABLE_TELEMETRY=1
ExecStartPre=/usr/bin/python3 -I $D/check.py preflight
ExecStart=$NC osh --state-dir $WORK/state -- forward service assistant --target-port 18789 --local 127.0.0.1:18789
ExecStartPost=/usr/bin/python3 -I $D/check.py http
TimeoutStartSec=15min
Restart=no

[Install]
WantedBy=multi-user.target
UNIT
/usr/bin/systemd-analyze verify "$D/$NEW"
systemctl cat "$OLD" > "$D/previous-forward.txt"
echo 'Save all OpenClaw work and confirm no task is running.'
echo 'Type ENABLE-DASHBOARD to back up data and switch only the dashboard forward:'
read -r answer < /dev/tty
[[ "$answer" == ENABLE-DASHBOARD ]] || { echo 'Cancelled; original forward unchanged.'; exit 1; }

# Private current snapshot; live archive is not an application-consistent backup.
BACKUP="$D/pre-reboot"
mkdir -m 700 "$BACKUP"
cp -a --reflink=auto "$WORK/deployment-dashboard.yaml" "$WORK/state" \
  "$WORK/pre-dashboard-token-rotation/rotation-apply.json" "$BACKUP/"
/usr/bin/env -i HOME=/root PATH=/usr/sbin:/usr/bin:/sbin:/bin \
  NEMOCLAW_DISABLE_TELEMETRY=1 "$NC" osh --state-dir "$WORK/state" -- \
  sandbox exec -n assistant --no-tty --no-login-shell -- \
  tar -C /sandbox -cf - workspace artifacts \
  > "$BACKUP/sandbox-data.tar" 2> "$BACKUP/sandbox-data.stderr"
[[ ! -s "$BACKUP/sandbox-data.stderr" ]]
/usr/bin/python3 -I - "$BACKUP/sandbox-data.tar" <<'PY'
import sys, tarfile
with tarfile.open(sys.argv[1], "r:") as t:
    members = t.getmembers()
    if not {"workspace", "artifacts"} <= {m.name.split("/")[0] for m in members}:
        raise SystemExit("Archive roots missing")
    if not any(m.name.startswith("artifacts/.fabric/state/nvidia.fabric.openclaw/") for m in members):
        raise SystemExit("Native home missing")
    for m in members:
        if m.isfile():
            with t.extractfile(m) as f:
                while f.read(1024 * 1024):
                    pass
print("Backup archive: PASS")
PY
(cd "$BACKUP"; sha256sum sandbox-data.tar > SHA256SUMS; sha256sum -c SHA256SUMS)
install -o root -g root -m 0644 "$D/$NEW" "/etc/systemd/system/$NEW"
systemctl daemon-reload

# Only the forwarding service is changed; rollback never applies NemoClaw.
rollback() {
  systemctl disable "$NEW" || true
  systemctl stop "$NEW" || return 1
  if systemctl is-active --quiet "$OLD"; then
    return 0
  fi
  [[ -z $(/usr/bin/ss -H -lnt '( sport = :18789 )') ]] || return 1
  if [[ $(systemctl show -p LoadState --value "$OLD") == not-found ]]; then
    /usr/bin/systemd-run --unit="$OLD" \
      -p Type=exec -p UMask=0077 -p NoNewPrivileges=yes \
      -p "WorkingDirectory=$WORK" \
      /usr/bin/env -i HOME=/root PATH=/usr/sbin:/usr/bin:/sbin:/bin \
      NEMOCLAW_DISABLE_TELEMETRY=1 "$NC" osh --state-dir "$WORK/state" -- \
      forward service assistant --target-port 18789 --local 127.0.0.1:18789 || return 1
  else
    [[ $(systemctl show -p Transient --value "$OLD") == yes ]] || return 1
    systemctl start "$OLD" || return 1
  fi
  /usr/bin/python3 -I "$D/check.py" http || return 1
}
finish() {
  local rc=$?
  trap - EXIT INT TERM
  if (( rc != 0 )); then
    echo 'Dashboard switch failed; trying original forward.'
    if rollback; then
      echo 'Forward rollback: PASS'
    else
      echo 'Forward rollback incomplete; do not reboot or rerun.'
    fi
  fi
  exit "$rc"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
systemctl stop "$OLD"
[[ -z $(/usr/bin/ss -H -lnt '( sport = :18789 )') ]]
systemctl start "$NEW"
systemctl is-active "$NEW"
systemctl enable "$NEW"
systemctl is-enabled "$NEW"
/usr/bin/ss -lntp '( sport = :18789 )'
/usr/bin/curl --noproxy '*' -fsS --max-time 5 -o /dev/null \
  -w 'OpenClaw HTTP %{http_code}\n' http://127.0.0.1:18789/
/usr/bin/curl --noproxy '*' -fsS --max-time 5 -o /dev/null \
  -w 'vLLM HTTP %{http_code}\n' http://127.0.0.1:8000/health
echo 'Persistent dashboard forward: PASS'
echo 'No apply performed; reboot remains untested.'
