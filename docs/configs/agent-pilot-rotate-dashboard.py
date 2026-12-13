#!/usr/bin/python3
"""Rotate the pilot dashboard token without requesting sandbox replacement.

Run as root, with an idle agent and the existing authenticated deployment.
Retain all private files on failure; do not replay automatically.
"""
import hashlib
import json
import os
import re
import subprocess
import sys
import tarfile
from pathlib import Path

def require(condition, message):
    if not condition:
        raise SystemExit(message)

def dashboard(result):
    require(result.get("outcome") == "succeeded", "Apply result not successful.")
    entries = [i for i in result.get("interfaces", [])
               if i.get("sandbox") == "assistant" and i.get("interface") == "dashboard"]
    require(len(entries) == 1 and entries[0].get("port") == 18789,
            "Unexpected dashboard interface.")
    path = entries[0]["tokenPath"]
    require(path.startswith("/sandbox/artifacts/") and path.endswith("/dashboard.token"),
            "Unexpected token path.")
    return path

def verify_plan(p, restarting):
    changes = p.get("changes", [])
    expected = {"fabric_agent.assistant", "terraform_data.agent_assistant"}
    resources = {c.get("resource") for c in changes}
    require(p.get("outcome") == "planned" and p.get("complete") is True
            and not p.get("deferred") and not p.get("unverified"),
            "Plan incomplete; stop.")
    for c in changes:
        print(c.get("resource"), c.get("actions"), flush=True)
    if restarting:
        require("fabric_agent.assistant" in resources
                and resources <= expected and len(changes) == len(resources)
                and all(c.get("actions") == ["update"] for c in changes),
                "Unexpected changes; runtime may be stopped. Do not apply.")
    else:
        require(not changes, "Unexpected drift; do not stop runtime.")

def health():
    subprocess.run(["/usr/bin/curl", "--noproxy", "*", "-fsS", "--max-time", "5",
                    "-o", "/dev/null", "-w", "vLLM HTTP %{http_code}\n",
                    "http://127.0.0.1:8000/health"], check=True)

require(os.geteuid() == 0 and len(sys.argv) == 2, "Run as root with the existing WORK path.")
os.umask(0o077)
work = Path(sys.argv[1]).resolve(strict=True)
require(work.is_dir() and work.stat().st_uid == 0
        and work.stat().st_mode & 0o077 == 0, "WORK must be private and root-owned.")
nc = str(work / "dist/linux_arm64/bin/nemoclaw")
old = json.loads((work / "dashboard-apply.json").read_text())
old_path = dashboard(old)
agent = old["agents"]["assistant"]
base = [nc, "osh", "--state-dir", str(work / "state"), "--",
        "sandbox", "exec", "-n", "assistant", "--no-tty", "--no-login-shell", "--"]
cfg = work / "deployment-dashboard.yaml"
key = Path("/run/local-ai-agent-pilot/credentials/agent.key").read_text().strip()
require(re.fullmatch(r"[0-9a-f]{64}", key), "Inference credential unavailable.")
env = dict(os.environ, LOCAL_AI_AGENT_KEY=key)
args = ["--non-interactive", "-o", "json", "--progress", "off",
        "--state-dir", str(work / "state"), str(cfg)]
require(not subprocess.check_output(["ss", "-H", "-lnt", "( sport = :18789 )"],
                                     text=True).strip(), "Close dashboard forward first.")
health()
for unit in ("local-ai-agent-proxy.service", "local-ai-agent-relay.socket", "litellm.service"):
    subprocess.run(["systemctl", "is-active", "--quiet", unit], check=True)

backup = work / "pre-dashboard-token-rotation"
backup.mkdir(mode=0o700)

def saved(name, command, env=None):
    with (backup / name).open("xb") as out, (backup / (name + ".stderr")).open("xb") as err:
        rc = subprocess.run(command, cwd=work, env=env, stdout=out, stderr=err).returncode
    print(name + " exit:", rc, flush=True)
    require(rc == 0, "Operation failed; retain private logs and do not rerun.")
    return backup / name

def token_digest(path):
    r = subprocess.run(base + ["cat", path], cwd=work,
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True)
    value = r.stdout.strip()
    require(bool(value), "Empty token.")
    return hashlib.sha256(value).hexdigest()

verify_plan(json.loads(saved("before-plan.json", [nc, "plan"] + args, env).read_text()), False)
old_digest = token_digest(old_path)
(backup / "old-token.sha256").write_text(old_digest + "\n")
subprocess.run(["/usr/bin/cp", "-a", "--reflink=auto", str(cfg),
                str(work / "state"), str(backup)], check=True)
archive = saved("sandbox-data.tar", base + ["tar", "-C", "/sandbox", "-cf", "-",
                                            "workspace", "artifacts"])
require((backup / "sandbox-data.tar.stderr").stat().st_size == 0,
        "Backup stderr not empty; stop.")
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
with archive.open("rb") as f:
    digest = hashlib.file_digest(f, "sha256").hexdigest()
(backup / "SHA256SUMS").write_text(digest + "  sandbox-data.tar\n")
print("Backup: PASS", flush=True)
print("If idle and you accept a brief OpenClaw outage, type ROTATE-TOKEN:", flush=True)
with open("/dev/tty") as tty:
    require(tty.readline().strip() == "ROTATE-TOKEN", "Cancelled; runtime not stopped.")

stop = json.loads(saved("stop.json", base + ["fabric-agent-ctl", "stop",
                                            "--agent", agent["agent"],
                                            "--runtime-id", agent["runtimeId"]]).read_text())
require(stop.get("operation") == "stop" and stop.get("status") == "succeeded",
        "Stop not confirmed; do not replay.")
verify_plan(json.loads(saved("restart-plan.json", [nc, "plan"] + args, env).read_text()), True)
print("Runtime-only plan: PASS", flush=True)
result = json.loads(saved("rotation-apply.json", [nc, "apply"] + args, env).read_text())
new_path = dashboard(result)
require(result["agents"]["assistant"]["runtimeId"] != agent["runtimeId"],
        "Runtime ID did not change.")
require(token_digest(new_path) != old_digest, "Token did not change; keep forward closed.")
print("Dashboard token changed: True", flush=True)
health()
print("Rotation: PASS; keep this apply result for future connections.", flush=True)
