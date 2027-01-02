#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
[[ ${1:-} == init ]] || { echo "Usage: bash script/open-webui.sh init" >&2; exit 1; }
export SOPS_AGE_KEY_FILE="${SOPS_AGE_KEY_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/sops/age/keys.txt}"
file=secret/open-webui.enc.yaml
env_file=compose/open-webui/.env
tmp=
trap 'rm -f "$tmp"' EXIT

if [[ ! -e $file ]]; then
    if [[ -e $env_file ]]; then
        echo "Restore $file before running init. Keeping $env_file unchanged." >&2
        exit 1
    fi
    bash script/secrets.sh init
    tmp=$(mktemp secret/.open-webui.XXXXXXXX)
    # Only the host needs the master key. Never pass it on the command line.
    sops decrypt --output-type json secret/litellm.enc.yaml | python3 -c '
import json, sys, urllib.request
master = json.load(sys.stdin)["LITELLM_MASTER_KEY"]
request = urllib.request.Request(
    "http://127.0.0.1:4000/key/generate",
    data=json.dumps({"models": ["muse-glimmer"]}).encode(),
    headers={"Authorization": "Bearer " + master, "Content-Type": "application/json"},
)
with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(request, timeout=30) as response:
    key = json.load(response)["key"]
print("OPEN_WEBUI_LITELLM_KEY: " + json.dumps(key))
' | env -i PATH="$PATH" HOME="$HOME" sops encrypt --filename-override "$file" > "$tmp"
    ln -T "$tmp" "$file"
    rm -f "$tmp"
fi

tmp=$(mktemp "$env_file.XXXXXXXX")
sops decrypt --output-type json "$file" | python3 -c '
import json, re, sys
key = json.load(sys.stdin)["OPEN_WEBUI_LITELLM_KEY"]
if not isinstance(key, str) or not re.fullmatch(r"sk-[A-Za-z0-9_-]+", key):
    sys.exit("Invalid Open WebUI key")
print("OPEN_WEBUI_LITELLM_KEY=" + key)
' > "$tmp"
mv -fT "$tmp" "$env_file"
