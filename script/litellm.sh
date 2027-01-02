#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
export SOPS_AGE_KEY_FILE="${SOPS_AGE_KEY_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/sops/age/keys.txt}"
file=secret/litellm.enc.yaml
umask 077

case "${1:-}" in
    init)
        bash script/secrets.sh init
        # Never replace credentials associated with an existing database.
        tmp=$(mktemp secret/.litellm.XXXXXXXX)
        trap 'rm -f "$tmp"' EXIT
        if [[ ! -e $file ]]; then
            python3 - <<'PY' | env -i PATH="$PATH" HOME="$HOME" sops encrypt --filename-override "$file" > "$tmp"
import secrets
for name, prefix in [("MASTER_KEY", "sk-"), ("SALT_KEY", "sk-"), ("DB_PASSWORD", "")]:
    print(f'LITELLM_{name}: "{prefix}{secrets.token_hex(32)}"')
PY
            ln -T "$tmp" "$file"
        fi

        # Compose automatically reads the included project's .env.
        # Validate before replacing it, and never print credentials.
        env_tmp=$(mktemp compose/litellm/.env.XXXXXXXX)
        trap 'rm -f "$tmp" "$env_tmp"' EXIT
        sops decrypt --output-type json "$file" | python3 -c '
import json, re, sys
data = json.load(sys.stdin)
for key, prefix in [("MASTER_KEY", "sk-"), ("SALT_KEY", "sk-"), ("DB_PASSWORD", "")]:
    name = "LITELLM_" + key
    value = data.get(name)
    if not isinstance(value, str) or not re.fullmatch(prefix + "[0-9a-f]{64}", value):
        sys.exit("Invalid or missing " + name)
    print(f"{name}={value}")
' > "$env_tmp"
        mv -fT "$env_tmp" compose/litellm/.env
        ;;
    up) exec docker compose up -d --wait litellm ;;
    check) exec docker compose config --quiet ;;
    logs) exec docker compose logs --tail=100 litellm postgres ;;
    stop) exec docker compose stop litellm postgres ;;
    models)
        exec sops exec-env "$file" 'curl -fsS -H "Authorization: Bearer $LITELLM_MASTER_KEY" http://127.0.0.1:4000/v1/models'
        ;;
    *) echo "Usage: bash script/litellm.sh {init|check|up|models|logs|stop}" >&2; exit 1 ;;
esac
