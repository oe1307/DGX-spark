#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $EUID == 0 || $(uname -m) != aarch64 || $(. /etc/os-release && echo "$VERSION_CODENAME") != noble ]]; then
    echo "Run as the regular Ansible user on the Ubuntu 24.04 ARM64 DGX Spark." >&2
    exit 1
fi

sudo apt-get update
sudo apt-get install -y age ansible-core ca-certificates curl

version=v3.13.3
sha256=53b0abacd38ef1b12a66d6c100956691b9cefce018d91f81e73ddf7438b94d77
if ! command -v sops >/dev/null; then
    tmp=$(mktemp)
    trap 'rm -f "$tmp"' EXIT
    curl -fsSL "https://github.com/getsops/sops/releases/download/$version/sops-$version.linux.arm64" -o "$tmp"
    printf '%s  %s\n' "$sha256" "$tmp" | sha256sum -c -
    sudo install -m 0755 "$tmp" /usr/local/bin/sops
fi

bash script/secrets.sh init
