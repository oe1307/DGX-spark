#!/bin/bash
# Stage persistent inference services without replacing running transient units.
set -euo pipefail
umask 077
[[ $EUID -eq 0 && $# -eq 1 ]]
WORK=$1
[[ "$WORK" =~ ^/var/lib/local-ai-nemoclaw-pilot\.[[:alnum:]]{8}$ ]]
B="$WORK/boot-assets"
S="$B/inference-units"
R=/run/local-ai-agent-pilot
GUARD=local-ai-pilot-guard.service
MATERIAL=local-ai-pilot-material.service
PROXY=local-ai-pilot-proxy.service
SOCKET=local-ai-pilot-relay.socket
RELAY=local-ai-pilot-relay.service
SHA=77f5ece80a2ed9876983687836970afb6343013e52633b79ee34b7a167188a25
for dir in "$WORK" "$B"; do
  [[ -d "$dir" && ! -L "$dir" && $(stat -c '%u:%a' "$dir") == 0:700 ]]
done
systemctl is-active --quiet "$GUARD"
systemctl is-enabled --quiet "$GUARD"
for unit in local-ai-agent-proxy.service local-ai-agent-relay.socket local-ai-openclaw-forward.service litellm.service; do
  systemctl is-active --quiet "$unit"
done
for file in agent_proxy.py agent.key.cred master.key.cred guard.nft; do
  [[ -f "$B/$file" && ! -L "$B/$file" && $(stat -c '%u:%a' "$B/$file") == 0:600 ]]
done
printf '%s  %s\n' "$SHA" "$B/agent_proxy.py" | sha256sum -c -
/usr/sbin/nft list table inet local_ai_pilot_guard |
  sed -E 's/counter packets [0-9]+ bytes [0-9]+/counter/g' |
  diff -w "$B/guard.nft" -
[[ -f "$B/ensure-guard.sh" && ! -L "$B/ensure-guard.sh" && $(stat -c '%u:%a' "$B/ensure-guard.sh") == 0:700 ]]
[[ $(stat -c '%u:%g:%a' "$R") == 0:0:755 && ! -L "$R" ]]
[[ $(stat -c '%u:%g:%a' "$R/credentials") == 0:0:700 && ! -L "$R/credentials" ]]
cmp -s "$B/agent_proxy.py" "$R/agent_proxy.py"

# Preserve the actual non-root proxy identity and its existing venv.
U=$(systemctl show local-ai-agent-proxy.service -p User --value)
G=$(systemctl show local-ai-agent-proxy.service -p Group --value)
[[ "$U" =~ ^[A-Za-z0-9_.-]+$ && "$G" =~ ^[A-Za-z0-9_.-]+$ ]]
IFS=: read -r NAME _ UID_NUM _ _ HOME_DIR _ < <(getent passwd "$U")
[[ "$UID_NUM" =~ ^[0-9]+$ && "$UID_NUM" != 0 && "$HOME_DIR" =~ ^/home/[A-Za-z0-9_.-]+$ ]]
getent group "$G" >/dev/null
PY="$HOME_DIR/local-ai/gateway/.venv/bin/python"
[[ -x "$PY" ]]
for unit in "$MATERIAL" "$PROXY" "$SOCKET" "$RELAY"; do
  [[ $(systemctl show -p LoadState --value "$unit") == not-found ]]
  [[ ! -e "/etc/systemd/system/$unit" && ! -L "/etc/systemd/system/$unit" ]]
done
mkdir -m 700 "$S"

cat > "$S/restore-runtime.sh" <<'RESTORE'
#!/bin/bash
set -euo pipefail
umask 077
[[ $EUID -eq 0 ]]
B=$(dirname -- "$(dirname -- "$0")")
R=/run/local-ai-agent-pilot
C=$CREDENTIALS_DIRECTORY
SHA=77f5ece80a2ed9876983687836970afb6343013e52633b79ee34b7a167188a25
printf '%s  %s\n' "$SHA" "$B/agent_proxy.py" | sha256sum -c -
[[ -f "$C/agent.key" && -s "$C/master.key" ]]
/usr/bin/python3 - "$C/agent.key" <<'PYTHON'
import re, sys
from pathlib import Path
assert re.fullmatch(rb"[0-9a-f]{64}", Path(sys.argv[1]).read_bytes().strip())
PYTHON
ensure_dir() {
  local p=$1 mode=$2
  [[ ! -L "$p" ]]
  if [[ ! -e "$p" ]]; then
    mkdir -m "$mode" -- "$p"
  fi
  [[ -d "$p" && $(stat -c '%u:%g:%a' "$p") == "0:0:$mode" ]]
}
check_existing() {
  local src=$1 dst=$2 mode=$3
  [[ ! -L "$dst" ]]
  if [[ -e "$dst" ]]; then
    [[ -f "$dst" && $(stat -c '%u:%g:%a' "$dst") == "0:0:$mode" ]]
    cmp -s "$src" "$dst"
  fi
}
ensure_dir "$R" 755
ensure_dir "$R/credentials" 700
check_existing "$B/agent_proxy.py" "$R/agent_proxy.py" 644
for key in agent.key master.key; do
  check_existing "$C/$key" "$R/credentials/$key" 600
done
# Existing matching files remain untouched. Only missing files are restored.
if [[ ! -e "$R/agent_proxy.py" ]]; then
  install -o root -g root -m 0644 "$B/agent_proxy.py" "$R/agent_proxy.py"
fi
for key in agent.key master.key; do
  if [[ ! -e "$R/credentials/$key" ]]; then
    install -o root -g root -m 0600 "$C/$key" "$R/credentials/$key"
  fi
done
echo 'Runtime material: PASS'
RESTORE
chmod 700 "$S/restore-runtime.sh"
/bin/bash -n "$S/restore-runtime.sh"

cat > "$S/$MATERIAL" <<UNIT
[Unit]
Description=Restore local AI pilot material to volatile runtime storage
Requires=$GUARD
After=$GUARD
RequiresMountsFor=$B

[Service]
Type=oneshot
RemainAfterExit=yes
UMask=0077
LoadCredentialEncrypted=agent.key:$B/agent.key.cred
LoadCredentialEncrypted=master.key:$B/master.key.cred
ExecStart=/bin/bash $S/restore-runtime.sh
UNIT

cat > "$S/$PROXY" <<UNIT
[Unit]
Description=Local AI restricted inference proxy
Requires=$MATERIAL litellm.service
BindsTo=$GUARD
After=$MATERIAL $GUARD litellm.service

[Service]
Type=exec
User=$U
Group=$G
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=read-only
PrivateTmp=yes
UMask=0077
MemoryMax=512M
TasksMax=64
LoadCredential=agent.key:$R/credentials/agent.key
LoadCredential=master.key:$R/credentials/master.key
ExecStart=$PY -I -u -c 'import os,pathlib,runpy; p=pathlib.Path(os.environ["CREDENTIALS_DIRECTORY"]); os.environ["LOCAL_AI_AGENT_KEY"]=(p/"agent.key").read_text().strip(); os.environ["LITELLM_MASTER_KEY"]=(p/"master.key").read_text().strip(); runpy.run_path("/run/local-ai-agent-pilot/agent_proxy.py",run_name="__main__")'
Restart=on-failure
RestartSec=5
UNIT

cat > "$S/$SOCKET" <<UNIT
[Unit]
Description=Local AI guarded inference relay socket
DefaultDependencies=no
BindsTo=$GUARD
Requires=$PROXY
After=$GUARD $PROXY
Before=shutdown.target
Conflicts=shutdown.target

[Socket]
ListenStream=172.30.96.1:14001
FreeBind=yes
Accept=no
Service=$RELAY
ExecStartPre=/bin/bash $B/ensure-guard.sh

[Install]
WantedBy=multi-user.target
UNIT

cat > "$S/$RELAY" <<UNIT
[Unit]
Description=Local AI guarded inference relay
BindsTo=$GUARD
Requires=$PROXY $SOCKET
After=$GUARD $PROXY $SOCKET

[Service]
Type=exec
DynamicUser=yes
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
MemoryMax=128M
ExecStart=/usr/lib/systemd/systemd-socket-proxyd --connections-max=8 127.0.0.1:14001
UNIT

/usr/bin/systemd-analyze verify "$S/$MATERIAL" "$S/$PROXY" "$S/$SOCKET" "$S/$RELAY"
for unit in "$MATERIAL" "$PROXY" "$SOCKET" "$RELAY"; do
  install -o root -g root -m 0644 "$S/$unit" "/etc/systemd/system/$unit"
done
systemctl daemon-reload
# Start material verification only; it must not replace any matching files.
systemctl start "$MATERIAL"
systemctl is-active "$MATERIAL"
for unit in "$PROXY" "$SOCKET" "$RELAY"; do
  [[ $(systemctl show -p ActiveState --value "$unit") == inactive ]]
done
[[ $(systemctl is-enabled "$SOCKET" || true) == disabled ]]
for unit in local-ai-agent-proxy.service local-ai-agent-relay.socket local-ai-openclaw-forward.service; do
  systemctl is-active --quiet "$unit"
done
/usr/bin/curl --noproxy '*' -sS --max-time 5 -o /dev/null \
  -w 'OpenClaw HTTP %{http_code}\n' http://127.0.0.1:18789/
/usr/bin/curl --noproxy '*' -fsS --max-time 5 -o /dev/null \
  -w 'vLLM HTTP %{http_code}\n' http://127.0.0.1:8000/health
echo 'Persistent inference units staged: PASS'
echo 'New proxy and relay are inactive; no enable or cutover was performed.'
