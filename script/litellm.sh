#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
export SOPS_AGE_KEY_FILE="${SOPS_AGE_KEY_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/sops/age/keys.txt}"
file=secret/litellm.enc.yaml
env_file=compose/litellm/.env
umask 077

case "${1:-}" in
    init)
        bash script/secrets.sh init
        tmp=
        trap 'rm -f "$tmp"' EXIT
        if [[ ! -e $file ]]; then
            if [[ -e $env_file ]]; then
                echo "Restore $file before running init. Keeping $env_file unchanged." >&2
                exit 1
            fi
            tmp=$(mktemp secret/.litellm.XXXXXXXX)
            python3 - <<'PY' | env -i PATH="$PATH" HOME="$HOME" sops encrypt --filename-override "$file" > "$tmp"
import secrets
for name, prefix in [("MASTER_KEY", "sk-"), ("SALT_KEY", "sk-"), ("DB_PASSWORD", "")]:
    print(f'LITELLM_{name}: "{prefix}{secrets.token_hex(32)}"')
PY
            ln -T "$tmp" "$file"
            rm -f "$tmp"
        fi

        # Compose automatically reads the included project's .env.
        # Validate before replacing it, and never print credentials.
        tmp=$(mktemp "$env_file.XXXXXXXX")
        sops decrypt --output-type json "$file" | python3 -c '
import json, re, sys
data = json.load(sys.stdin)
for key, prefix in [("MASTER_KEY", "sk-"), ("SALT_KEY", "sk-"), ("DB_PASSWORD", "")]:
    name = "LITELLM_" + key
    value = data.get(name)
    if not isinstance(value, str) or not re.fullmatch(prefix + "[0-9a-f]{64}", value):
        sys.exit("Invalid or missing " + name)
    print(f"{name}={value}")
' > "$tmp"
        mv -fT "$tmp" "$env_file"
        ;;
    models)
        exec sops exec-env "$file" 'printf "Authorization: Bearer %s\n" "$LITELLM_MASTER_KEY" | curl -fsS -H @- http://127.0.0.1:4000/v1/models'
        ;;
    *) echo "Usage: bash script/litellm.sh {init|models}" >&2; exit 1 ;;
esac
