#!/bin/bash
# Run as the trusted, non-root Gateway operator. Prepare only; no NemoClaw apply.
set +x
set -euo pipefail
umask 077
[[ $EUID -ne 0 && $# -eq 1 ]] || { echo 'Run as the Gateway user with the existing pilot directory.' >&2; exit 1; }
WORK=$1
[[ "$WORK" =~ ^/var/lib/local-ai-nemoclaw-pilot\.[[:alnum:]]{8}$ ]] || { echo 'Invalid pilot directory.' >&2; exit 1; }
GATEWAY="$HOME/local-ai/gateway"
RUNTIME=/run/local-ai-agent-pilot
PROXY=local-ai-agent-proxy
RELAY=local-ai-agent-relay
REF=e7771525475a0a1c26bb7d33cd04e57884ec6a0b4d7a87dd8cbb887a6186b54e
SHA=77f5ece80a2ed9876983687836970afb6343013e52633b79ee34b7a167188a25
SUDO=(sudo -n)
sudo -v
[[ -x "$GATEWAY/.venv/bin/python" && -f "$GATEWAY/.env" ]]
"${SUDO[@]}" test ! -L "$WORK"
[[ $("${SUDO[@]}" stat -c '%u:%a' "$WORK") == 0:700 ]]
"${SUDO[@]}" test -f "$WORK/deployment.yaml"
"${SUDO[@]}" test -d "$WORK/state"
"${SUDO[@]}" test -x "$WORK/dist/linux_arm64/bin/nemoclaw"
"${SUDO[@]}" test ! -e "$RUNTIME"
listeners=$(ss -H -lnt '( sport = :14001 or sport = :17681 )')
[[ -z "$listeners" ]] || { echo 'Candidate port is occupied; stop.' >&2; exit 1; }
for unit in "$PROXY.service" "$RELAY.service" "$RELAY.socket"; do
  state=$(systemctl show -p LoadState --value "$unit" || true)
  [[ "$state" == not-found ]] || { echo "Unit already exists: $unit" >&2; exit 1; }
done
if "${SUDO[@]}" /usr/sbin/nft list table inet local_ai_pilot_guard >/dev/null 2>&1; then
  echo 'Guard already exists; inspect it rather than overwrite.' >&2; exit 1
fi
CHECK=$(mktemp -d)
trap 'rm -f -- "$CHECK/agent_proxy.py"; rmdir -- "$CHECK" 2>/dev/null || true' EXIT
/usr/bin/curl -fsSL "https://raw.githubusercontent.com/oe1307/localLLM/$REF/docs/configs/agent_proxy.py" -o "$CHECK/agent_proxy.py"
printf '%s  %s\n' "$SHA" "$CHECK/agent_proxy.py" | sha256sum -c -
"$GATEWAY/.venv/bin/python" -I -c 'import httpx, anyio, starlette, uvicorn'
"${SUDO[@]}" /bin/bash -s -- "$WORK" <<'ROOT'
set -eu
umask 077
B="$1/pre-bridge"
mkdir -m 700 "$B"
/usr/sbin/nft list ruleset > "$B/nft-before.txt"
/usr/bin/docker --host unix:///var/run/docker.sock ps --format '{{.ID}} {{.Names}} {{.Image}} {{.Status}}' > "$B/docker-before.txt"
cp -p "$1/deployment.yaml" "$B/deployment.yaml"
cp -a "$1/state" "$B/state"
ROOT
# Atomic creation: a collision causes the whole transaction to fail.
"${SUDO[@]}" /usr/sbin/nft -f - <<'NFT'
create table inet local_ai_pilot_guard
add chain inet local_ai_pilot_guard input { type filter hook input priority -10; policy accept; }
add rule inet local_ai_pilot_guard input ip daddr 172.30.96.1 tcp dport 14001 counter drop
NFT
echo 'Guard: installed (all access to bridge endpoint denied)'
# On any later failure retain the guard. Stop the new units before removing it.
trap 'rc=$?; rm -f -- "$CHECK/agent_proxy.py"; rmdir -- "$CHECK" 2>/dev/null || true; if (( rc != 0 )); then echo "Preparation stopped; guard and partial pilot resources retained. Use the documented rollback." >&2; fi' EXIT
"${SUDO[@]}" mkdir -m 755 "$RUNTIME"
"${SUDO[@]}" mkdir -m 700 "$RUNTIME/credentials"
"${SUDO[@]}" install -m 0644 -- "$CHECK/agent_proxy.py" "$RUNTIME/agent_proxy.py"
printf '%s  %s\n' "$SHA" "$RUNTIME/agent_proxy.py" | "${SUDO[@]}" sha256sum -c -
"${SUDO[@]}" /bin/sh -c 'umask 077; /usr/bin/openssl rand -hex 32 > "$1/agent.key"' sh "$RUNTIME/credentials"
# Source the existing trusted shell file as the ordinary user, never as root.
(
  set +u
  . "$GATEWAY/.env"
  test -n "${LITELLM_MASTER_KEY:-}"
  printf '%s' "$LITELLM_MASTER_KEY"
) | "${SUDO[@]}" /bin/sh -c 'umask 077; cat > "$1/master.key"' sh "$RUNTIME/credentials"
"${SUDO[@]}" test -s "$RUNTIME/credentials/master.key"
"${SUDO[@]}" systemd-run --unit="$PROXY" --uid="$(id -u)" --gid="$(id -g)" \
  -p Type=exec -p NoNewPrivileges=yes -p ProtectSystem=strict \
  -p ProtectHome=read-only -p PrivateTmp=yes -p UMask=0077 \
  -p MemoryMax=512M -p TasksMax=64 \
  -p "LoadCredential=agent.key:$RUNTIME/credentials/agent.key" \
  -p "LoadCredential=master.key:$RUNTIME/credentials/master.key" \
  "$GATEWAY/.venv/bin/python" -I -u -c '
import os, pathlib, runpy
p = pathlib.Path(os.environ["CREDENTIALS_DIRECTORY"])
os.environ["LOCAL_AI_AGENT_KEY"] = (p / "agent.key").read_text().strip()
os.environ["LITELLM_MASTER_KEY"] = (p / "master.key").read_text().strip()
runpy.run_path("/run/local-ai-agent-pilot/agent_proxy.py", run_name="__main__")'
# Real HTTP model-catalog check without revealing keys or response bodies.
"${SUDO[@]}" /usr/bin/python3 - "$RUNTIME/credentials/agent.key" <<'PY'
import json, pathlib, sys, time, urllib.error, urllib.request
url = "http://127.0.0.1:14001/v1/models"
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
key = pathlib.Path(sys.argv[1]).read_text().strip()
for _ in range(20):
    try:
        opener.open(url, timeout=2).close()
    except urllib.error.HTTPError as e:
        if e.code != 401:
            raise SystemExit("Unexpected unauthenticated status")
        break
    except OSError:
        time.sleep(0.5)
    else:
        raise SystemExit("Missing authentication; stop")
else:
    raise SystemExit("Proxy did not start")
with opener.open(urllib.request.Request(url, headers={"Authorization": "Bearer " + key}), timeout=10) as r:
    assert r.status == 200 and [m["id"] for m in json.load(r)["data"]] == ["local-fast"]
print("Proxy real HTTP: 401/200, local-fast: PASS")
PY
# FreeBind does not modify the host-wide ip_nonlocal_bind setting. All ingress is still denied.
"${SUDO[@]}" systemd-run --unit="$RELAY" \
  --socket-property=ListenStream=172.30.96.1:14001 \
  --socket-property=FreeBind=yes --socket-property=Accept=no \
  -p DynamicUser=yes -p NoNewPrivileges=yes -p ProtectSystem=strict \
  -p ProtectHome=yes -p PrivateTmp=yes -p MemoryMax=128M \
  /usr/lib/systemd/systemd-socket-proxyd --connections-max=8 127.0.0.1:14001
systemctl is-active "$PROXY.service"
systemctl is-active "$RELAY.socket"
"${SUDO[@]}" /usr/sbin/nft list table inet local_ai_pilot_guard
ss -H -lnt '( sport = :14001 or sport = :17681 )'
"${SUDO[@]}" /usr/bin/env -i HOME=/root PATH=/usr/sbin:/usr/bin:/sbin:/bin \
  NEMOCLAW_DISABLE_TELEMETRY=1 /bin/bash -s -- "$WORK" "$RUNTIME" <<'ROOT'
set -eu
umask 077
cd "$1"
export LOCAL_AI_AGENT_KEY="$(cat "$2/credentials/agent.key")"
set -C
if ! "$1/dist/linux_arm64/bin/nemoclaw" plan --non-interactive -o json --progress off \
  --state-dir "$1/state" "$1/deployment.yaml" > plan-with-key.json 2> plan-with-key.stderr; then
  echo 'Plan failed; inspect the root-only logs locally without sharing secrets.' >&2
  exit 1
fi
unset LOCAL_AI_AGENT_KEY
/usr/bin/python3 - <<'PY'
import json
with open("plan-with-key.json") as f:
    p = json.load(f)
keys = ("outcome", "complete", "changes", "deferred", "unverified", "warnings")
print(json.dumps({k: p[k] for k in keys if k in p}, ensure_ascii=False, indent=2))
PY
ROOT
/usr/bin/curl -fsS --max-time 10 -o /dev/null -w 'vLLM HTTP %{http_code}\n' http://127.0.0.1:8000/health
free -h
echo 'Preparation complete; bridge access remains blocked. Do not apply yet.'
