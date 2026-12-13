#!/usr/bin/python3
"""Recover the existing pilot runtime after reboot, with operator approval.

Never request sandbox replacement. The NemoClaw apply CLI recomputes its plan,
so a checked preview cannot guarantee that the subsequent apply is identical.
Do not run concurrently with another deployment operation, or retry on failure.
"""
import hashlib
import json
import os
import re
import subprocess
import sys
import tarfile
import tempfile
import urllib.error
import urllib.request
from pathlib import Path

def require(ok, message):
    if not ok:
        raise SystemExit(message)

def private_dir(path):
    require(path.is_dir() and not path.is_symlink() and
            path.stat().st_uid == 0 and path.stat().st_mode & 0o777 == 0o700,
            "Expected a private root-owned directory.")

def active(unit):
    subprocess.run(["/usr/bin/systemctl", "is-active", "--quiet", unit], check=True)

def digest(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()

def guard_ok():
    active("local-ai-pilot-guard.service")
    rules = subprocess.check_output(
        ["/usr/sbin/nft", "list", "table", "inet", "local_ai_pilot_guard"],
        text=True)
    rules = re.sub(r"counter packets \d+ bytes \d+", "counter", rules)
    require(rules.split() == (boot / "guard.nft").read_text().split(),
            "Guard differs; stop.")

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None

opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())

def get(url, token=None):
    req = urllib.request.Request(url)
    if token is not None:
        req.add_header("Authorization", "Bearer " + token)
    try:
        with opener.open(req, timeout=10) as r:
            return r.status, r.read(65537)
    except urllib.error.HTTPError as e:
        return e.code, b""

def health():
    require(get("http://127.0.0.1:8000/health")[0] == 200, "vLLM not ready.")
    for host, label in (("127.0.0.1", "Proxy"), ("172.30.96.1", "Relay")):
        url = "http://" + host + ":14001/v1/models"
        try:
            require(get(url)[0] == 401 and get(url, "invalid-pilot-test-key")[0] == 401,
                    label + " authentication failed.")
            status, body = get(url, key)
            require(status == 200 and len(body) <= 65536 and
                    [m["id"] for m in json.loads(body)["data"]] == ["local-fast"],
                    label + " catalog check failed.")
        except (OSError, ValueError, KeyError):
            raise SystemExit(label + " health check failed.")
        print(label + " HTTP 401/401/200, local-fast: PASS", flush=True)
    print("vLLM HTTP 200", flush=True)

def dashboard_closed():
    state = subprocess.check_output(
        ["/usr/bin/systemctl", "show", "-p", "ActiveState", "--value",
         "local-ai-pilot-dashboard.service"], text=True).strip()
    require(state in ("failed", "inactive"), "Dashboard must be stopped.")
    require(not subprocess.check_output(
        ["/usr/bin/ss", "-H", "-lnt", "( sport = :18789 )"], text=True).strip(),
        "Dashboard port in use.")

def saved(name, command, child_env=None):
    path = backup / name
    with path.open("xb") as out, (backup / (name + ".stderr")).open("xb") as err:
        rc = subprocess.run(command, cwd=work, env=child_env, stdout=out, stderr=err).returncode
    print(name + " exit:", rc, flush=True)
    require(rc == 0, "Operation failed. Retain private logs; do not rerun.")
    return path

def verify_plan(plan):
    require(plan.get("outcome") == "planned" and plan.get("complete") is True
            and not plan.get("deferred") and not plan.get("unverified")
            and not plan.get("warnings"), "Plan requires manual review.")
    changes = [(c.get("resource"), c.get("actions")) for c in plan.get("changes", [])]
    require(changes == [("fabric_agent.assistant", ["update"])],
            "Unexpected plan; no apply performed.")
    agent = plan.get("agents", {}).get("assistant", {})
    require(agent.get("agent") == "primary" and bool(agent.get("runtimeId")),
            "Missing recorded runtime; no apply performed.")
    print("Runtime-only update: PASS", flush=True)
    return agent["runtimeId"]

require(os.geteuid() == 0 and len(sys.argv) == 2, "Root and WORK required.")
os.umask(0o077)
work = Path(sys.argv[1])
require(re.fullmatch(r"/var/lib/local-ai-nemoclaw-pilot\.[A-Za-z0-9]{8}", str(work)),
        "Unexpected WORK path.")
boot = work / "boot-assets"
private_dir(work)
private_dir(boot)
previous = boot / "dashboard-unit/pre-reboot"
private_dir(previous)
cfg = work / "deployment-dashboard.yaml"
require(cfg.read_bytes() == (previous / cfg.name).read_bytes(),
        "Deployment differs from pre-reboot backup; manual review required.")
expected = (previous / "SHA256SUMS").read_text().split()
require(len(expected) == 2 and expected[1] == "sandbox-data.tar"
        and digest(previous / "sandbox-data.tar") == expected[0],
        "Pre-reboot archive checksum failed.")
print("Pre-reboot archive SHA-256: PASS", flush=True)
keyfile = Path("/run/local-ai-agent-pilot/credentials/agent.key")
require(not keyfile.is_symlink() and keyfile.stat().st_uid == 0
        and keyfile.stat().st_mode & 0o777 == 0o600, "Credential permissions differ.")
key = keyfile.read_text().strip()
require(re.fullmatch(r"[0-9a-f]{64}", key), "Credential unavailable.")
env = dict(os.environ, LOCAL_AI_AGENT_KEY=key)
nc = str(work / "dist/linux_arm64/bin/nemoclaw")
args = ["--non-interactive", "-o", "json", "--progress", "off",
        "--state-dir", str(work / "state"), str(cfg)]
osh = [nc, "osh", "--state-dir", str(work / "state"), "--",
       "sandbox", "exec", "-n", "assistant", "--no-tty", "--no-login-shell", "--"]
for unit in ("docker.service", "litellm.service", "local-ai-pilot-material.service",
             "local-ai-pilot-proxy.service", "local-ai-pilot-relay.socket"):
    active(unit)
guard_ok()
dashboard_closed()
health()

backup = Path(tempfile.mkdtemp(prefix="runtime-recovery-", dir=boot))
print("Private recovery directory created.", flush=True)
before = json.loads(saved("before-plan.json", [nc, "plan"] + args, env).read_text())
old_id = verify_plan(before)
subprocess.run(["/usr/bin/cp", "-a", "--reflink=auto", str(cfg),
                str(work / "state"), str(backup)], check=True)
archive = saved("sandbox-data.tar", osh + ["tar", "-C", "/sandbox", "-cf", "-",
                                         "workspace", "artifacts"])
require((backup / "sandbox-data.tar.stderr").stat().st_size == 0,
        "Archive stderr not empty; stop.")
with tarfile.open(archive, "r:") as t:
    members = t.getmembers()
    require({"workspace", "artifacts"} <= {m.name.split("/")[0] for m in members}
            and any(m.name.startswith("artifacts/.fabric/state/nvidia.fabric.openclaw/")
                    for m in members), "Required archive paths missing.")
    for m in members:
        if m.isfile():
            with t.extractfile(m) as f:
                while f.read(1024 * 1024):
                    pass
(backup / "SHA256SUMS").write_text(digest(archive) + "  sandbox-data.tar\n")
print("Current sandbox archive: PASS", flush=True)
print("Confirm no other deployment operation or agent work is running.", flush=True)
print("Apply recomputes its plan; approve runtime recovery only if this risk is acceptable.", flush=True)
print("Type RECOVER-RUNTIME to continue:", flush=True)
with open("/dev/tty") as tty:
    require(tty.readline().strip() == "RECOVER-RUNTIME", "Cancelled; no apply performed.")

guard_ok()
dashboard_closed()
health()
fresh = json.loads(saved("approved-plan.json", [nc, "plan"] + args, env).read_text())
require(verify_plan(fresh) == old_id, "Recorded runtime changed; no apply performed.")
result = json.loads(saved("recovery-apply.json", [nc, "apply"] + args, env).read_text())
require(result.get("outcome") == "succeeded", "Apply not successful; do not retry.")
require([(c.get("resource"), c.get("actions")) for c in result.get("changes", [])]
        == [("fabric_agent.assistant", ["update"])],
        "Unexpected applied changes; keep dashboard closed and review.")
agent = result.get("agents", {}).get("assistant", {})
require(agent.get("agent") == "primary" and bool(agent.get("runtimeId"))
        and agent["runtimeId"] != old_id, "New runtime not confirmed.")
entries = [i for i in result.get("interfaces", [])
           if i.get("sandbox") == "assistant" and i.get("interface") == "dashboard"]
require(len(entries) == 1 and entries[0].get("port") == 18789,
        "Dashboard interface differs.")
token = entries[0].get("tokenPath", "")
require(token.startswith("/sandbox/artifacts/") and token.endswith("/dashboard.token")
        and ".." not in Path(token).parts, "Unexpected token path.")
# Verify existence without displaying any secret.
with (backup / "token-check.stderr").open("xb") as err:
    subprocess.run(osh + ["test", "-s", token], cwd=work, stdout=subprocess.DEVNULL,
                   stderr=err, check=True)
print("New runtime and dashboard token: PASS", flush=True)
guard_ok()
health()
# The installed dashboard unit runs its own fresh no-change plan and HTTP gate.
subprocess.run(["/usr/bin/systemctl", "start", "local-ai-pilot-dashboard.service"], check=True)
active("local-ai-pilot-dashboard.service")
require(get("http://127.0.0.1:18789/")[0] == 200, "Dashboard HTTP check failed.")
print("OpenClaw HTTP 200", flush=True)
print("Runtime recovery: PASS", flush=True)
print("Current apply result:", backup / "recovery-apply.json", flush=True)
print("Verify browser login and a new inference request separately.", flush=True)
