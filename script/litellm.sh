#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
export SOPS_AGE_KEY_FILE="${SOPS_AGE_KEY_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/sops/age/keys.txt}"
file=secret/litellm.enc.yaml
compose='docker compose -f compose.yaml -f compose/litellm/compose.yaml'

case "${1:-}" in
    init)
        bash script/secrets.sh init
        # Never replace credentials associated with an existing database.
        umask 077
        tmp=$(mktemp secret/.litellm.XXXXXXXX)
        trap 'rm -f "$tmp"' EXIT
        python3 - <<'PY' | env -i PATH="$PATH" HOME="$HOME" sops encrypt --filename-override "$file" > "$tmp"
import secrets
for name, prefix in [("MASTER_KEY", "sk-"), ("SALT_KEY", "sk-"), ("DB_PASSWORD", "")]:
    print(f'LITELLM_{name}: "{prefix}{secrets.token_hex(32)}"')
PY
        ln -T "$tmp" "$file"
        ;;
    up) exec sops exec-env "$file" "$compose up -d --wait litellm" ;;
    check) exec sops exec-env "$file" "$compose config --quiet" ;;
    logs) exec sops exec-env "$file" "$compose logs --tail=100 litellm postgres" ;;
    stop) exec sops exec-env "$file" "$compose stop litellm postgres" ;;
    models)
        exec sops exec-env "$file" 'curl -fsS -H "Authorization: Bearer $LITELLM_MASTER_KEY" http://127.0.0.1:4000/v1/models'
        ;;
    *) echo "Usage: bash script/litellm.sh {init|check|up|models|logs|stop}" >&2; exit 1 ;;
esac
