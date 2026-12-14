#!/usr/bin/env python3
"""Read-only, secret-free readiness snapshot for the DGX Spark host."""
import argparse
import http.client
import json
import os
import re
import subprocess
import time
from datetime import datetime, timezone

MODEL = "nvidia/Qwen3.8-Flash-Next-FP4-Local"
GRACE = {"desktop": 180, "docker": 120, "litellm": 180,
         "qwen38": 2700, "open-webui": 300, "searxng": 180, "pilot": 180}
PORTS = (4000, 8000, 8080, 8888)
PROPERTIES = ("LoadState,ActiveState,SubState,UnitFileState,Result,NRestarts,"
              "ExecMainStartTimestampMonotonic,ActiveEnterTimestampMonotonic")


def command(*args):
    # Ignore proxy, Docker context and other inherited command configuration.
    env = {k: os.environ[k] for k in ("HOME", "XDG_RUNTIME_DIR", "DBUS_SESSION_BUS_ADDRESS")
           if k in os.environ}
    env.update(PATH="/usr/bin:/bin", LC_ALL="C", SYSTEMD_COLORS="0")
    try:
        p = subprocess.run(args, stdin=subprocess.DEVNULL, capture_output=True,
                           text=True, errors="replace", timeout=8, env=env)
        return p.returncode, p.stdout, p.stderr
    except (OSError, subprocess.TimeoutExpired):
        return None, "", ""


def unit(name, user=False):
    rc, out, _ = command("/usr/bin/systemctl", *(["--user"] if user else []),
                         "--no-pager", "--no-ask-password", "show", name,
                         "--property=" + PROPERTIES)
    values = dict(line.split("=", 1) for line in out.splitlines() if "=" in line)
    return values if rc == 0 and "LoadState" in values else None


def recent(age, grace):
    return age is not None and 0 <= age < grace


def unit_age(info, uptime):
    if info is None or uptime is None:
        return None
    try:
        stamp = int(info.get("ExecMainStartTimestampMonotonic", "0"))
        stamp = stamp or int(info.get("ActiveEnterTimestampMonotonic", "0"))
        return uptime - stamp / 1e6 if stamp > 0 else None
    except ValueError:
        return None


def unit_status(info, uptime, grace):
    if info is None:
        return "UNKNOWN", "systemd query unavailable"
    if info["LoadState"] != "loaded":
        return "FAIL", "unit not loaded"
    state = info.get("ActiveState")
    if state == "active":
        return "PASS", "active"
    if state == "failed":
        return "FAIL", "unit failed"
    if state == "activating":
        if info.get("SubState") == "auto-restart":
            try:
                if int(info.get("NRestarts", "0")) >= 3:
                    return "FAIL", "repeated auto-restart"
            except ValueError:
                return "UNKNOWN", "restart count unavailable"
        age = unit_age(info, uptime)
        if recent(age, grace) or recent(uptime, grace):
            return "WAIT", "activating"
        return "FAIL", "activation exceeds grace"
    return "FAIL", "unit not active"


def enabled(info):
    if info is None:
        return "UNKNOWN", "enable state unavailable"
    return ("PASS", "enabled") if info.get("UnitFileState") == "enabled" else ("FAIL", "not persistently enabled")


def desktop_online(info, uptime):
    start = info.get("ExecMainStartTimestampMonotonic", "0")
    try:
        start = int(start)
    except ValueError:
        start = 0
    if start <= 0:
        return "UNKNOWN", "current invocation start unavailable"
    rc, out, _ = command("/usr/bin/journalctl", "--user", "--boot=0", "--no-pager", "--quiet",
                         "--unit=desktop-commander.service", "--output=json",
                         "--output-fields=MESSAGE", "--lines=300")
    if rc != 0:
        return "UNKNOWN", "journal unavailable"
    ready = online = tls_error = offline = seen = False
    for line in out.splitlines():
        try:
            entry = json.loads(line)
            msg = entry.get("MESSAGE", "")
            if int(entry["__MONOTONIC_TIMESTAMP"]) < start or not isinstance(msg, str):
                continue
        except (ValueError, KeyError, TypeError, AttributeError):
            continue
        seen = True
        msg = re.sub(r"\x1b\[[0-?]*[ -/]*[@-~]", "", msg)
        if re.search(r"Status:\s*Offline|Device marked as offline", msg, re.I):
            ready = online = False
            offline = True
        if "UNABLE_TO_GET_ISSUER_CERT_LOCALLY" in msg:
            ready = online = False
            tls_error = True
        if "Device ready" in msg:
            ready = True
        if "Status: Online" in msg or "Device marked as online" in msg:
            online = True
        if ready and online:
            tls_error = offline = False
    if ready and online:
        return "PASS", "current invocation Online markers (not a remote round trip)"
    if tls_error:
        return "FAIL", "current invocation TLS certificate error"
    if recent(unit_age(info, uptime), GRACE["desktop"]):
        return "WAIT", "awaiting current invocation Online markers"
    if not seen or (len(out.splitlines()) >= 300 and not offline):
        return "UNKNOWN", "current invocation journal evidence unavailable or truncated"
    return "FAIL", "Online not confirmed after grace"


def container(name, sudo=False):
    fmt = '{{.State.Status}}|{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}|{{.State.StartedAt}}|{{.HostConfig.RestartPolicy.Name}}'
    rc, out, err = command(*(["/usr/bin/sudo", "-n"] if sudo else []),
                           "/usr/bin/docker", "--host=unix:///var/run/docker.sock",
                           "inspect", "--type=container", "--format=" + fmt, name)
    if rc != 0:
        if rc is not None and re.search(r"No such (object|container):", err, re.I):
            return ("missing", "none", None, "")
        return None
    fields = out.strip().split("|")
    if len(fields) != 4:
        return None
    state, health, started, policy = fields
    try:
        age = (datetime.now(timezone.utc) - datetime.fromisoformat(started.replace("Z", "+00:00"))).total_seconds()
    except (ValueError, TypeError, OverflowError):
        age = None
    return state, health, age, policy


def container_status(info, grace):
    if info is None:
        return "UNKNOWN", "Docker inspect unavailable (permissions or daemon)"
    state, health, age, policy = info
    if state != "running":
        return "FAIL", "container missing, stopped or restarting"
    if policy != "unless-stopped":
        return "FAIL", "restart policy differs from baseline"
    if health == "unhealthy":
        return "FAIL", "container unhealthy"
    if health == "starting":
        if age is None or age < 0:
            return "UNKNOWN", "container start time unavailable"
        return ("WAIT", "healthcheck starting") if recent(age, grace) else ("FAIL", "healthcheck exceeds grace")
    if health in ("healthy", "none"):
        return "PASS", "running; healthcheck " + health
    return "UNKNOWN", "unrecognized health state"


def http_get(port, path, read_json=False):
    # Numeric loopback only; no proxy, redirects, cookies, auth or external search.
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
    try:
        conn.request("GET", path, headers={"Connection": "close"})
        response = conn.getresponse()
        if read_json and response.status == 200:
            # Bound both body size and total read time, even for a slow peer.
            deadline = time.monotonic() + 5
            body = bytearray()
            while len(body) <= 1048576 and time.monotonic() < deadline:
                chunk = response.read1(min(65536, 1048577 - len(body)))
                if not chunk:
                    return response.status, json.loads(body)
                body.extend(chunk)
            return response.status, None
        return response.status, None
    except (OSError, http.client.HTTPException, ValueError, RecursionError):
        return None, None
    finally:
        conn.close()


def http_status(code, expected, starting):
    if code == expected:
        return "PASS", "expected HTTP " + str(expected)
    if starting and code in (None, 429, 500, 502, 503, 504):
        return "WAIT", "endpoint not ready within startup grace"
    return "FAIL", "endpoint unreachable" if code is None else "unexpected HTTP status"


def model_matches(data):
    return (isinstance(data, dict) and isinstance(data.get("data"), list)
            and any(isinstance(m, dict) and m.get("id") == MODEL
                    and m.get("max_model_len") == 65536 for m in data["data"]))


def listener_status(ports):
    rc, out, _ = command("/usr/bin/ss", "-H", "-ltn")
    if rc != 0:
        return "UNKNOWN", "listener query unavailable"
    for line in out.splitlines():
        fields = line.split()
        if len(fields) < 4 or ":" not in fields[3]:
            return "UNKNOWN", "listener format unavailable"
        host, port = fields[3].rsplit(":", 1)
        if port in {str(p) for p in ports} and host not in ("127.0.0.1", "[::1]", "::1"):
            return "FAIL", "non-loopback listener on monitored port"
    return "PASS", "no non-loopback listener on monitored ports (absence checked by HTTP)"


def boot_uptime():
    # systemd journal timestamps and unit timestamps use CLOCK_MONOTONIC.
    return time.clock_gettime(time.CLOCK_MONOTONIC)


def snapshot(sudo=False, pilot=False):
    uptime = boot_uptime()
    docker_starting = False
    rows = []
    def add(name, result):
        rows.append((name, *result))
    desktop = unit("desktop-commander.service", user=True)
    state = unit_status(desktop, uptime, GRACE["desktop"])
    add("Desktop Commander unit", state)
    add("Desktop Commander enable", enabled(desktop))
    rc, out, _ = command("/usr/bin/loginctl", "show-user", str(os.getuid()), "--property=Linger", "--value")
    add("Desktop Commander linger", ("UNKNOWN", "linger query unavailable") if rc != 0 else
        (("PASS", "enabled") if out.strip() == "yes" else ("FAIL", "not enabled")))
    if state[0] == "PASS":
        add("Desktop Commander Online", desktop_online(desktop, uptime))
    for name, key in (("docker.service", "docker"), ("litellm.service", "litellm")):
        info = unit(name)
        status = unit_status(info, uptime, GRACE[key])
        add(name, status)
        add(name + " enable", enabled(info))
        if key == "docker":
            docker_starting = status[0] == "WAIT"
        if key == "litellm":
            starting = status[0] == "WAIT" or (status[0] == "PASS" and recent(unit_age(info, uptime), GRACE[key]))
            add("LiteLLM unauthenticated models", http_status(http_get(4000, "/v1/models")[0], 401, starting))
    for name, label, port, path in (("qwen38", "vLLM", 8000, "/health"),
                                   ("open-webui", "Open WebUI", 8080, "/"),
                                   ("searxng", "SearXNG", 8888, "/")):
        info = container(name, sudo)
        status = container_status(info, GRACE[name])
        if docker_starting and (info is None or info[0] == "missing"):
            status = "WAIT", "waiting for Docker activation"
        add(label + " container", status)
        starting = status[0] == "WAIT" or (status[0] == "PASS" and recent(info[2], GRACE[name]))
        if info is None and recent(uptime, GRACE[name]):
            starting = True  # HTTP grace only; inspection remains UNKNOWN.
        code, _ = http_get(port, path)
        health = http_status(code, 200, starting)
        add(label + " HTTP", health)
        if name == "qwen38" and health[0] == "PASS":
            code, data = http_get(port, "/v1/models", True)
            result = http_status(code, 200, starting)
            if result[0] == "PASS":
                result = ("PASS", "expected model and 64K limit") if model_matches(data) else ("FAIL", "model list differs or invalid")
            add("vLLM model", result)
    if pilot:
        for suffix in ("guard.service", "material.service", "proxy.service", "relay.socket", "dashboard.service"):
            name = "local-ai-pilot-" + suffix
            info = unit(name)
            status = unit_status(info, uptime, GRACE["pilot"])
            if suffix == "dashboard.service" and status[0] == "FAIL":
                status = "REVIEW", "dashboard gate may require approved manual recovery; inspect privately"
            add(name, status)
            if suffix in ("guard.service", "relay.socket", "dashboard.service"):
                add(name + " enable", enabled(info))
            if suffix == "dashboard.service" and status[0] == "PASS":
                add("OpenClaw HTTP", http_status(http_get(18789, "/")[0], 200,
                                                recent(unit_age(info, uptime), GRACE["pilot"])))
    add("loopback listeners", listener_status(PORTS + ((18789,) if pilot else ())))
    return rows


def exit_status(rows):
    states = {row[1] for row in rows}
    return 1 if "FAIL" in states else 3 if states & {"UNKNOWN", "REVIEW"} else 2 if "WAIT" in states else 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sudo-docker", action="store_true", help="explicit noninteractive sudo for Docker inspect only")
    parser.add_argument("--pilot", action="store_true", help="include documented NemoClaw pilot units and dashboard")
    args = parser.parse_args()
    try:
        rows = snapshot(args.sudo_docker, args.pilot)
    except Exception:
        # Never print unexpected exception text or raw diagnostics.
        print("UNKNOWN Overall: diagnostic internal error")
        return 3
    for name, status, reason in rows:
        print(f"{status:7} {name}: {reason}")
    result = exit_status(rows)
    print("Overall:", {0: "PASS", 1: "FAIL", 2: "WAIT", 3: "UNKNOWN/REVIEW"}[result])
    return result


if __name__ == "__main__":
    raise SystemExit(main())
