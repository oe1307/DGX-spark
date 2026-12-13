#!/bin/bash
# Complete only bridge authorization after a successful initial apply.
set +x
set -euo pipefail
[[ $EUID -ne 0 && $# -eq 1 ]] || { echo 'Use the ordinary operator and existing pilot directory.' >&2; exit 1; }
sudo /usr/bin/env -i HOME=/root PATH=/usr/sbin:/usr/bin:/sbin:/bin /usr/bin/python3 - "$1" <<'PY'
import ipaddress
import json
import pathlib
import re
import subprocess
import sys

DOCKER = ['/usr/bin/docker', '--host', 'unix:///var/run/docker.sock']
NFT = ['/usr/sbin/nft']
TABLE = 'local_ai_pilot_guard'
LABEL = 'nemoclaw.nvidia.com/uid'
CIDR = '172.30.96.0/24'
GATEWAY = '172.30.96.1'
PORT = 14001
COMMENT = 'local-ai-pilot-bridge-allow'


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def capture(args):
    return subprocess.check_output(args, text=True)


def inspect(args):
    return json.loads(capture(args))


def guard_closed(items):
    chains = [x['chain'] for x in items if 'chain' in x]
    rules = [x['rule'] for x in items if 'rule' in x]
    require(len(chains) == 1 and chains[0]['name'] == 'input'
            and chains[0]['hook'] == 'input' and chains[0]['prio'] == -10
            and chains[0]['policy'] == 'accept' and len(rules) == 1,
            'Guard is not in the original all-deny state; inspect it, do not overwrite.')
    expr = rules[0]['expr']
    expected = [
        {'match': {'op': '==', 'left': {'payload': {'protocol': 'ip', 'field': 'daddr'}}, 'right': GATEWAY}},
        {'match': {'op': '==', 'left': {'payload': {'protocol': 'tcp', 'field': 'dport'}}, 'right': PORT}},
    ]
    require(len(expr) == 4 and expr[:2] == expected and 'counter' in expr[2]
            and expr[3] == {'drop': None}, 'Unexpected guard rule; stop.')


def select_bridge(networks, uid, before):
    target = ipaddress.ip_network(CIDR)
    matches = []
    for network in networks:
        for config in network.get('IPAM', {}).get('Config') or []:
            subnet = config.get('Subnet')
            if not subnet:
                continue
            net = ipaddress.ip_network(subnet, strict=False)
            if net.version == 4 and target.overlaps(net):
                require(subnet == CIDR and config.get('Gateway') == GATEWAY,
                        'Overlapping or mismatched network; stop.')
                matches.append(network)
    require(len(matches) == 1, 'Expected exactly one matching Docker network.')
    n = matches[0]
    ident = n.get('Id', '')
    require(re.fullmatch(r'[0-9a-f]{64}', ident) and n.get('Driver') == 'bridge'
            and n.get('Scope') == 'local' and (n.get('Labels') or {}).get(LABEL) == uid,
            'Bridge identity or ownership mismatch.')
    attached = set(n.get('Containers') or {})
    require(bool(attached) and not (before & attached), 'Missing pilot attachment or existing container shares bridge.')
    iface = (n.get('Options') or {}).get('com.docker.network.bridge.name') or 'br-' + ident[:12]
    require(re.fullmatch(r'[A-Za-z0-9_.-]{1,15}', iface), 'Invalid bridge interface.')
    return iface, attached


def container_safe(c):
    require(c.get('HostConfig', {}).get('NetworkMode') != 'host', 'New container has host networking.')
    for bindings in (c.get('NetworkSettings', {}).get('Ports') or {}).values():
        for b in bindings or []:
            require(b.get('HostIp') in ('127.0.0.1', '::1'), 'New container has non-loopback published port.')


def main():
    work = pathlib.Path(sys.argv[1])
    require(re.fullmatch(r'/var/lib/local-ai-nemoclaw-pilot\.[A-Za-z0-9]{8}', str(work))
            and not work.is_symlink() and work.stat().st_uid == 0
            and work.stat().st_mode & 0o777 == 0o700, 'Invalid pilot directory.')
    result = json.loads((work / 'initial-apply.json').read_text())
    agent = result.get('agents', {}).get('assistant', {})
    require(result.get('outcome') == 'succeeded' and not result.get('error')
            and agent.get('agent') and agent.get('runtimeId'), 'No successful apply result.')
    uid = re.search(r'^  uid: ([0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})\s*$',
                    (work / 'deployment.yaml').read_text(), re.M)
    require(uid, 'Deployment UID not found.')
    baseline = work / 'pre-initial-apply/running-containers.txt'
    before = set(baseline.read_text().split())
    require(bool(before) and all(re.fullmatch(r'[0-9a-f]{64}', x) for x in before), 'Invalid container baseline.')
    active = set(capture(DOCKER + ['ps', '-q', '--no-trunc']).split())
    require(before <= active, 'An existing container is not running.')
    owned = set(capture(DOCKER + ['ps', '-q', '--no-trunc', '--filter', 'label=' + LABEL + '=' + uid[1]]).split())
    require(bool(owned) and not (owned & before), 'No new running owned container.')
    for unit in ('litellm.service', 'local-ai-agent-proxy.service', 'local-ai-agent-relay.socket'):
        subprocess.run(['systemctl', 'is-active', '--quiet', unit], check=True)
    subprocess.run(['/usr/bin/curl', '-fsS', '--max-time', '10', '-o', '/dev/null',
                    '-w', 'vLLM HTTP %{http_code}\n', 'http://127.0.0.1:8000/health'], check=True)
    guard_args = NFT + ['-j', 'list', 'table', 'inet', TABLE]
    guard_closed(inspect(guard_args)['nftables'])
    listeners = capture(['ss', '-H', '-lnt', '( sport = :14001 )']).splitlines()
    require({line.split()[3] for line in listeners} == {'127.0.0.1:14001', GATEWAY + ':14001'},
            'Unexpected listener; stop.')
    ids = capture(DOCKER + ['network', 'ls', '-q', '--no-trunc']).split()
    iface, attached = select_bridge(inspect(DOCKER + ['network', 'inspect'] + ids), uid[1], before)
    links = inspect(['/usr/sbin/ip', '-j', '-4', 'addr', 'show', 'dev', iface])
    require(len(links) == 1 and links[0]['ifname'] == iface
            and (pathlib.Path('/sys/class/net') / iface / 'bridge').is_dir()
            and any(a.get('local') == GATEWAY and a.get('prefixlen') == 24 for a in links[0].get('addr_info', [])),
            'Actual Linux bridge/address mismatch.')
    require(attached <= active, 'Unexpected bridge attachment state.')
    new_ids = sorted(active - before)
    for container in inspect(DOCKER + ['inspect'] + new_ids):
        container_safe(container)
    print('Successful apply, existing containers, owned bridge and listeners: PASS', flush=True)
    guard_closed(inspect(guard_args)['nftables'])
    rule = (f'insert rule inet {TABLE} input iifname "{iface}" ip saddr {CIDR} '
            f'ip daddr {GATEWAY} tcp dport {PORT} counter accept comment "{COMMENT}"\n')
    subprocess.run(NFT + ['-c', '-f', '-'], input=rule, text=True, check=True)
    subprocess.run(NFT + ['-f', '-'], input=rule, text=True, check=True)
    print('Owned bridge allowed; original drop remains. No apply was run.', flush=True)
    subprocess.run(NFT + ['-a', 'list', 'table', 'inet', TABLE], check=True)


if __name__ == '__main__':
    main()
PY
