#!/bin/bash
# Cut over the inference proxy and relay only. Do not stop the agent or model.
# Run once after successful staging, while all agent work is idle.
set -euo pipefail
umask 077
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
[[ $EUID -eq 0 && $# -eq 1 ]]
WORK=$1
[[ "$WORK" =~ ^/var/lib/local-ai-nemoclaw-pilot\.[[:alnum:]]{8}$ ]]
B="$WORK/boot-assets"
S="$B/inference-units"
R=/run/local-ai-agent-pilot
GUARD=local-ai-pilot-guard.service
MATERIAL=local-ai-pilot-material.service
OP=local-ai-agent-proxy.service
OS=local-ai-agent-relay.socket
OR=local-ai-agent-relay.service
NP=local-ai-pilot-proxy.service
NS=local-ai-pilot-relay.socket
NR=local-ai-pilot-relay.service
FORWARD=local-ai-openclaw-forward.service
SHA=77f5ece80a2ed9876983687836970afb6343013e52633b79ee34b7a167188a25

guard_ok() {
  systemctl is-active --quiet "$GUARD" &&
    /usr/sbin/nft list table inet local_ai_pilot_guard |
      sed -E 's/counter packets [0-9]+ bytes [0-9]+/counter/g' |
      diff -w "$B/guard.nft" -
}
health() {
  /usr/bin/curl --noproxy '*' -fsS --max-time 5 -o /dev/null \
    -w 'vLLM HTTP %{http_code}\n' http://127.0.0.1:8000/health
  /usr/bin/curl --noproxy '*' -fsS --max-time 5 -o /dev/null \
    -w 'OpenClaw HTTP %{http_code}\n' http://127.0.0.1:18789/
}
probe() {
  /usr/bin/python3 -I - "$R/credentials/agent.key" <<'PYTHON'
import json
import pathlib
import sys
import time
import urllib.error
import urllib.request

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None

opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())
key = pathlib.Path(sys.argv[1]).read_text().strip()
def get(url, token=None):
    req = urllib.request.Request(url)
    if token is not None:
        req.add_header("Authorization", "Bearer " + token)
    try:
        with opener.open(req, timeout=3) as response:
            return response.status, response.read(65537)
    except urllib.error.HTTPError as e:
        return e.code, b""

for host, label in (("127.0.0.1", "Proxy"), ("172.30.96.1", "Relay")):
    url = "http://" + host + ":14001/v1/models"
    try:
        for i in range(30):
            try:
                status, _ = get(url)
                break
            except (OSError, TimeoutError):
                time.sleep(1)
        else:
            raise ValueError("listener unavailable")
        if status != 401 or get(url, "invalid-pilot-test-key")[0] != 401:
            raise ValueError("authentication failed")
        status, body = get(url, key)
        if status != 200 or len(body) > 65536:
            raise ValueError("catalog unavailable")
        if [m["id"] for m in json.loads(body)["data"]] != ["local-fast"]:
            raise ValueError("unexpected catalog")
    except Exception:
        print(label + " authentication/catalog: FAIL", flush=True)
        sys.exit(1)
    print(label + " HTTP 401/401/200, local-fast: PASS", flush=True)
PYTHON
}
ports_free() {
  local listeners
  listeners=$(/usr/bin/ss -H -lnt '( sport = :14001 )')
  [[ -z "$listeners" ]]
}
for dir in "$WORK" "$B" "$S"; do
  [[ -d "$dir" && ! -L "$dir" && $(stat -c '%u:%a' "$dir") == 0:700 ]]
done
for unit in "$GUARD" "$MATERIAL" "$OP" "$OS" "$OR" "$FORWARD" litellm.service; do
  systemctl is-active --quiet "$unit"
done
for unit in "$OP" "$OS" "$OR"; do
  [[ $(systemctl show -p Transient --value "$unit") == yes ]]
done
for unit in "$MATERIAL" "$NP" "$NS" "$NR"; do
  cmp -s "$S/$unit" "/etc/systemd/system/$unit"
  [[ $(systemctl show -p Transient --value "$unit") == no ]]
done
for unit in "$NP" "$NS" "$NR"; do
  [[ $(systemctl show -p ActiveState --value "$unit") == inactive ]]
done
[[ $(systemctl is-enabled "$NS" || true) == disabled ]]
systemctl is-enabled --quiet "$GUARD"
guard_ok
printf '%s  %s\n' "$SHA" "$R/agent_proxy.py" | sha256sum -c -
cmp -s "$R/agent_proxy.py" "$B/agent_proxy.py"
for k in agent.key master.key; do
  [[ ! -L "$R/credentials/$k" && $(stat -c '%u:%a' "$R/credentials/$k") == 0:600 ]]
  /usr/bin/systemd-creds --name="$k" --newline=no decrypt "$B/$k.cred" - |
    cmp -s "$R/credentials/$k" -
done

U=$(systemctl show -p User --value "$OP")
G=$(systemctl show -p Group --value "$OP")
[[ "$U" == "$(systemctl show -p User --value "$NP")" ]]
[[ "$G" == "$(systemctl show -p Group --value "$NP")" ]]
[[ "$U" =~ ^[A-Za-z0-9_.-]+$ && "$G" =~ ^[A-Za-z0-9_.-]+$ ]]
IFS=: read -r NAME _ UID_NUM _ _ HOME_DIR _ < <(getent passwd "$U")
[[ "$UID_NUM" =~ ^[0-9]+$ && "$UID_NUM" != 0 && "$HOME_DIR" =~ ^/home/[A-Za-z0-9_.-]+$ ]]
PY="$HOME_DIR/local-ai/gateway/.venv/bin/python"
[[ -x "$PY" ]]
/usr/bin/systemd-analyze verify "$S/$MATERIAL" "$S/$NP" "$S/$NS" "$S/$NR"
health
probe
echo 'Pre-cutover checks: PASS'

# Keep the previous runtime unit definitions for manual recovery if needed.
D="$B/inference-cutover"
mkdir -m 700 "$D"
systemctl cat "$OP" "$OS" "$OR" > "$D/previous-transient-units.txt"
echo 'Confirm OpenClaw has no running tasks and accept a temporary inference interruption.'
echo 'Type CUTOVER-INFERENCE to continue:'
read -r approval < /dev/tty
[[ "$approval" == CUTOVER-INFERENCE ]] || { echo 'Cancelled; no running services stopped.'; exit 1; }

rollback() {
  systemctl disable "$NS"
  systemctl stop "$NS" "$NR" "$NP"
  guard_ok
  # Stop the original socket and service together if the initial stop was partial.
  for unit in "$OS" "$OR" "$OP"; do
    if systemctl is-active --quiet "$unit"; then
      systemctl stop "$unit"
    fi
  done
  ports_free
  # If systemd retained the stopped transient unit, restart it. Otherwise use
  # the same guarded, non-root proxy configuration as the original pilot.
  if [[ $(systemctl show -p LoadState --value "$OP") == not-found ]]; then
    /usr/bin/systemd-run --unit="$OP" --uid="$U" --gid="$G" \
      -p Type=exec -p NoNewPrivileges=yes -p ProtectSystem=strict \
      -p ProtectHome=read-only -p PrivateTmp=yes -p UMask=0077 \
      -p MemoryMax=512M -p TasksMax=64 \
      -p "LoadCredential=agent.key:$R/credentials/agent.key" \
      -p "LoadCredential=master.key:$R/credentials/master.key" \
      "$PY" -I -u -c 'import os,pathlib,runpy; p=pathlib.Path(os.environ["CREDENTIALS_DIRECTORY"]); os.environ["LOCAL_AI_AGENT_KEY"]=(p/"agent.key").read_text().strip(); os.environ["LITELLM_MASTER_KEY"]=(p/"master.key").read_text().strip(); runpy.run_path("/run/local-ai-agent-pilot/agent_proxy.py",run_name="__main__")'
  else
    [[ $(systemctl show -p Transient --value "$OP") == yes ]]
    systemctl start "$OP"
  fi
  guard_ok
  local socket_state relay_state
  socket_state=$(systemctl show -p LoadState --value "$OS")
  relay_state=$(systemctl show -p LoadState --value "$OR")
  if [[ "$socket_state" == not-found && "$relay_state" == not-found ]]; then
    /usr/bin/systemd-run --unit="$OS" \
      --socket-property=ListenStream=172.30.96.1:14001 \
      --socket-property=FreeBind=yes --socket-property=Accept=no \
      -p DynamicUser=yes -p NoNewPrivileges=yes -p ProtectSystem=strict \
      -p ProtectHome=yes -p PrivateTmp=yes -p MemoryMax=128M \
      /usr/lib/systemd/systemd-socket-proxyd --connections-max=8 127.0.0.1:14001
  elif [[ "$socket_state" == loaded && "$relay_state" == loaded ]]; then
    [[ $(systemctl show -p Transient --value "$OS") == yes ]]
    [[ $(systemctl show -p Transient --value "$OR") == yes ]]
    systemctl start "$OS"
  else
    echo 'Old transient unit state is inconsistent; manual recovery required.'
    return 1
  fi
  probe
  health
}
committed=0
finish() {
  local rc=$?
  trap - EXIT INT TERM
  if (( committed == 1 )); then
    exit "$rc"
  fi
  echo 'Cutover failed or interrupted; attempting guarded rollback.'
  set +e
  (set -euo pipefail; rollback)
  local rollback_rc=$?
  if (( rollback_rc == 0 )); then
    echo 'Rollback: PASS; original temporary path restored.'
  else
    echo 'Rollback: incomplete. Do not reboot or retry. Inspect pilot units locally.'
  fi
  exit 1
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

systemctl stop "$OS" "$OR"
systemctl stop "$OP"
ports_free
guard_ok
systemctl start "$NS"
probe
systemctl is-active "$NP" "$NS" "$NR"
guard_ok
health
systemctl enable "$NS"
systemctl is-enabled "$NS"
committed=1
echo 'Persistent inference cutover: PASS'
echo 'Guard, material, proxy and relay are ready; host reboot remains untested.'
