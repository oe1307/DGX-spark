#!/usr/bin/env bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."

fail() {
    echo "$1" >&2
    exit 1
}

export SOPS_AGE_KEY_FILE="${SOPS_AGE_KEY_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/sops/age/keys.txt}"
[[ $SOPS_AGE_KEY_FILE == /* ]] || fail "Use an absolute path for the age identity."
SOPS_AGE_KEY_FILE=$(realpath -m -- "$SOPS_AGE_KEY_FILE")
[[ $SOPS_AGE_KEY_FILE != "$(pwd -P)"/* ]] || fail "Keep the age identity outside the repository."

file=secret/tailscale.enc.yaml

check_config() {
    local recipient expected
    [[ -f $SOPS_AGE_KEY_FILE ]] || fail "Expected a regular age identity file."
    recipient=$(age-keygen -y "$SOPS_AGE_KEY_FILE")
    expected=$(sed "s/AGE_PUBLIC_KEY/$recipient/" .sops.yaml.example)
    if [[ $1 == init && ! -e .sops.yaml ]]; then
        (set -C; printf '%s\n' "$expected" > .sops.yaml)
    fi
    [[ -f .sops.yaml ]] || fail "Expected a regular .sops.yaml file. Run init first."
    cmp -s .sops.yaml - <<< "$expected" ||
        fail "Unexpected SOPS configuration. Check the recipient and creation rules."
}

case "${1:-}" in
    init)
        mkdir -p secret
        if [[ ! -e $SOPS_AGE_KEY_FILE ]]; then
            if [[ -e .sops.yaml ]] || compgen -G 'secret/*.enc.yaml' >/dev/null; then
                fail "Restore the original age identity before running init."
            fi
            mkdir -p "$(dirname "$SOPS_AGE_KEY_FILE")"
            age-keygen -o "$SOPS_AGE_KEY_FILE"
        fi
        check_config init
        chmod 600 "$SOPS_AGE_KEY_FILE"
        echo "Back up $SOPS_AGE_KEY_FILE outside the repository."
        ;;
    set-tailscale)
        check_config verify
        unset key
        read -r -s -p 'Tailscale auth key: ' key
        echo >&2
        [[ $key =~ ^tskey-auth-[a-zA-Z0-9_-]+$ ]] || fail "Expected a Tailscale auth key."
        tmp=$(mktemp secret/.tailscale.XXXXXXXX)
        trap 'rm -f "$tmp"' EXIT
        # Inherited SOPS_CONFIG or recipient variables can override the checked rules.
        printf 'TS_AUTHKEY: %s\n' "$key" |
            env -i PATH="$PATH" HOME="$HOME" sops encrypt --filename-override "$file" > "$tmp"
        mv -fT "$tmp" "$file"
        ;;
    run-tailscale)
        unset TS_AUTHKEY
        cd ansible
        exec ansible-playbook site.yaml --tags tailscale -K -e tailscale_use_sops=true
        ;;
    *)
        fail "Usage: bash script/secrets.sh {init|set-tailscale|run-tailscale}"
        ;;
esac
