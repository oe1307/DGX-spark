#!/bin/bash
# Install the dedicated pilot guard service, without changing live rules.
set -euo pipefail
umask 077
[[ $EUID -eq 0 && $# -eq 1 ]]
WORK=$1
[[ "$WORK" =~ ^/var/lib/local-ai-nemoclaw-pilot\.[[:alnum:]]{8}$ ]]
B="$WORK/boot-assets"
UNIT=local-ai-pilot-guard.service
HELPER="$B/ensure-guard.sh"
TARGET="/etc/systemd/system/$UNIT"
for dir in "$WORK" "$B"; do
  [[ -d "$dir" && ! -L "$dir" && $(stat -c '%u:%a' "$dir") == 0:700 ]]
done
[[ -f "$B/guard.nft" && ! -L "$B/guard.nft" ]]
[[ $(stat -c '%u:%a' "$B/guard.nft") == 0:600 ]]
for file in "$HELPER" "$B/$UNIT" "$TARGET"; do
  [[ ! -e "$file" && ! -L "$file" ]] || { echo 'Prior files exist; stop.'; exit 1; }
done
[[ $(systemctl show -p LoadState --value "$UNIT") == not-found ]]

diff -w "$B/guard.nft" - <<'NFT'
table inet local_ai_pilot_guard {
 chain input {
  type filter hook input priority filter - 10; policy accept;
  iifname "lo" ip daddr 172.30.96.1 tcp dport 14001 fib saddr type local counter accept comment "local-ai-pilot-loopback-allow"
  ip daddr 172.30.96.1 tcp dport 14001 counter drop
 }
}
NFT
/usr/sbin/nft list table inet local_ai_pilot_guard |
  sed -E 's/counter packets [0-9]+ bytes [0-9]+/counter/g' |
  diff -w "$B/guard.nft" -

cat > "$HELPER" <<'GUARD'
#!/bin/bash
set -euo pipefail
BASE=$(dirname -- "$0")
[[ $EUID -eq 0 ]]
# Exclusive creation in one atomic transaction. Never flush a ruleset.
if ! /usr/sbin/nft list table inet local_ai_pilot_guard >/dev/null 2>&1; then
  /usr/sbin/nft -f - <<'NFT'
create table inet local_ai_pilot_guard
add chain inet local_ai_pilot_guard input { type filter hook input priority -10; policy accept; }
add rule inet local_ai_pilot_guard input iifname "lo" ip daddr 172.30.96.1 tcp dport 14001 fib saddr type local counter accept comment "local-ai-pilot-loopback-allow"
add rule inet local_ai_pilot_guard input ip daddr 172.30.96.1 tcp dport 14001 counter drop
NFT
fi
/usr/sbin/nft list table inet local_ai_pilot_guard |
  sed -E 's/counter packets [0-9]+ bytes [0-9]+/counter/g' |
  diff -w "$BASE/guard.nft" -
echo 'Pilot guard: PASS'
GUARD
chmod 700 "$HELPER"

# Kernel/nft test in a disposable network namespace, not on the live ruleset.
# Check missing table, existing table, and refusal of unexpected drift.
/usr/bin/unshare --net /bin/bash -euc '
  /bin/bash "$1"
  /bin/bash "$1"
  /usr/sbin/nft add rule inet local_ai_pilot_guard input counter
  if /bin/bash "$1" >/dev/null 2>&1; then
    echo "Unexpected drift accepted" >&2
    exit 1
  fi
' bash "$HELPER"
echo 'Isolated guard tests: PASS'

cat > "$B/$UNIT" <<UNITFILE
[Unit]
Description=Dedicated local AI pilot firewall guard
DefaultDependencies=no
RequiresMountsFor=$B
After=local-fs.target nftables.service
Before=local-ai-agent-relay.socket local-ai-agent-relay.service shutdown.target
Conflicts=shutdown.target

[Service]
Type=oneshot
RemainAfterExit=yes
UMask=0077
ExecStart=/bin/bash $HELPER

[Install]
WantedBy=multi-user.target
UNITFILE
/usr/bin/systemd-analyze verify "$B/$UNIT"
install -m 0644 "$B/$UNIT" "$TARGET"
systemctl daemon-reload
# Live table was already verified. Starting this unit only verifies it again.
systemctl start "$UNIT"
systemctl is-active "$UNIT"
systemctl enable "$UNIT"
systemctl is-enabled "$UNIT"
/usr/sbin/nft list table inet local_ai_pilot_guard
/usr/bin/curl --noproxy '*' -fsS --max-time 5 \
  -o /dev/null -w 'vLLM HTTP %{http_code}\n' http://127.0.0.1:8000/health
echo 'Guard boot service: PASS'
