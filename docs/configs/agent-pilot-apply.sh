#!/bin/bash
# Run once as the trusted operator, after the preparation stage succeeded.
set +x
set -euo pipefail
[[ $EUID -ne 0 && $# -eq 1 ]] || { echo 'Use the ordinary Gateway user and the existing pilot directory.' >&2; exit 1; }
sudo /usr/bin/env -i HOME=/root PATH=/usr/sbin:/usr/bin:/sbin:/bin \
  NEMOCLAW_DISABLE_TELEMETRY=1 /usr/bin/python3 - "$1" <<'PY'
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys

NFT = ['/usr/sbin/nft']
DOCKER = ['/usr/bin/docker', '--host', 'unix:///var/run/docker.sock']
TABLE = 'local_ai_pilot_guard'
CIDR = '172.30.96.0/24'
GATEWAY = '172.30.96.1'
PORT = 14001
LABEL = 'nemoclaw.nvidia.com/uid'
RUNTIME = pathlib.Path('/run/local-ai-agent-pilot')


def require(ok, reason):
    if not ok:
        raise SystemExit(reason)


def run(args, **kw):
    return subprocess.run(args, check=True, **kw)


def capture(args):
    return run(args, stdout=subprocess.PIPE, text=True).stdout


def read_json(args):
    return json.loads(capture(args))


def guard_closed():
    items = read_json(NFT + ['-j', 'list', 'table', 'inet', TABLE])['nftables']
    chains = [x['chain'] for x in items if 'chain' in x]
    rules = [x['rule'] for x in items if 'rule' in x]
    require(len(chains) == 1 and chains[0]['name'] == 'input'
            and chains[0]['hook'] == 'input' and chains[0]['prio'] == -10
            and chains[0]['policy'] == 'accept' and len(rules) == 1,
            'Unexpected guard structure; stop without changing it.')
    expr = rules[0]['expr']
    expected = [
        {'match': {'op': '==', 'left': {'payload': {'protocol': 'ip', 'field': 'daddr'}}, 'right': GATEWAY}},
        {'match': {'op': '==', 'left': {'payload': {'protocol': 'tcp', 'field': 'dport'}}, 'right': PORT}},
    ]
    require(len(expr) == 4 and expr[:2] == expected and 'counter' in expr[2]
            and expr[3] == {'drop': None}, 'Expected all-deny rule absent; stop.')


def reviewed_plan(p):
    changes = p.get('changes', [])
    deferred = p.get('deferred', [])
    return (p.get('outcome') == 'planned' and len(changes) == 9
            and all(c.get('actions') == ['create'] for c in changes)
            and len(deferred) == 2
            and any(x.startswith('Gateway version and compute-driver compatibility') for x in deferred)
            and any(x.startswith('The provider has not verified the selected image') for x in deferred))


def bridge_name(network, uid, before):
    ident = network.get('Id', '')
    require(re.fullmatch(r'[0-9a-f]{64}', ident) and ident not in before,
            'Network is not a new Docker network.')
    require(network.get('Driver') == 'bridge' and network.get('Scope') == 'local'
            and (network.get('Labels') or {}).get(LABEL) == uid,
            'Network owner/driver mismatch.')
    config = network.get('IPAM', {}).get('Config') or []
    require(any(c.get('Subnet') == CIDR and c.get('Gateway') == GATEWAY for c in config),
            'Network address mismatch.')
    name = (network.get('Options') or {}).get('com.docker.network.bridge.name') or 'br-' + ident[:12]
    require(re.fullmatch(r'[A-Za-z0-9_.-]{1,15}', name), 'Invalid bridge name.')
    return name


def healthy(before):
    run(['systemctl', 'is-active', '--quiet', 'litellm.service'])
    run(['/usr/bin/curl', '-fsS', '--max-time', '10', '-o', '/dev/null',
         '-w', 'vLLM HTTP %{http_code}\n', 'http://127.0.0.1:8000/health'])
    require(before <= set(capture(DOCKER + ['ps', '-q', '--no-trunc']).split()),
            'A previously running container is no longer running; do not open access.')


def main():
    os.umask(0o077)
    work = pathlib.Path(sys.argv[1])
    require(re.fullmatch(r'/var/lib/local-ai-nemoclaw-pilot\.[A-Za-z0-9]{8}', str(work))
            and not work.is_symlink() and work.stat().st_uid == 0
            and work.stat().st_mode & 0o777 == 0o700, 'Invalid pilot directory.')
    os.chdir(work)
    nc = str(work / 'dist/linux_arm64/bin/nemoclaw')
    require(pathlib.Path(nc).is_file() and pathlib.Path('state').is_dir(), 'Missing pilot CLI/state.')
    require(not pathlib.Path('initial-apply.json').exists(), 'Prior apply detected; retain state and inspect it.')
    previous = json.loads(pathlib.Path('plan-with-key.json').read_text())
    require(reviewed_plan(previous), 'Saved plan differs from reviewed initial plan.')
    uid_match = re.search(r'^  uid: ([0-9a-f-]{36})\s*$', pathlib.Path('deployment.yaml').read_text(), re.M)
    require(uid_match and re.fullmatch(r'[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}', uid_match[1]), 'Missing deployment UID.')
    uid = uid_match[1]
    for unit in ('local-ai-agent-proxy.service', 'local-ai-agent-relay.socket'):
        run(['systemctl', 'is-active', '--quiet', unit])
    guard_closed()
    key = (RUNTIME / 'credentials/agent.key').read_text().strip()
    require(re.fullmatch(r'[0-9a-f]{64}', key), 'Invalid agent credential.')
    env = dict(os.environ, LOCAL_AI_AGENT_KEY=key)
    owner = 'label=' + LABEL + '=' + uid
    before = set(capture(DOCKER + ['ps', '-q', '--no-trunc']).split())
    networks_before = set(capture(DOCKER + ['network', 'ls', '-q', '--no-trunc']).split())
    require(not capture(DOCKER + ['network', 'ls', '-q', '--filter', owner]).strip(),
            'Owned network already exists; inspect the prior operation.')
    healthy(before)
    backup = pathlib.Path('pre-initial-apply')
    backup.mkdir(mode=0o700)
    shutil.copy2('deployment.yaml', backup / 'deployment.yaml')
    shutil.copytree('state', backup / 'state', symlinks=True)
    (backup / 'nft-before.txt').write_text(capture(NFT + ['list', 'ruleset']))
    (backup / 'running-containers.txt').write_text('\n'.join(sorted(before)) + '\n')
    args = ['--non-interactive', '-o', 'json', '--progress', 'off', '--state-dir', str(work / 'state'), str(work / 'deployment.yaml')]
    print('Refreshing plan with guard closed...', flush=True)
    with open('initial-apply-plan.json', 'xb') as out, open('initial-apply-plan.stderr', 'xb') as err:
        run([nc, 'plan'] + args, env=env, stdout=out, stderr=err)
    fresh = json.loads(pathlib.Path('initial-apply-plan.json').read_text())
    require(reviewed_plan(fresh) and sorted(c['resource'] for c in fresh['changes']) == sorted(c['resource'] for c in previous['changes']),
            'Fresh plan differs; no apply. Inspect root-only plan logs.')
    guard_closed()
    print('Applying the reviewed deployment (guard stays closed; no inference request)...', flush=True)
    with open('initial-apply.json', 'xb') as out, open('initial-apply.stderr', 'xb') as err:
        result = subprocess.run([nc, 'apply'] + args, env=env, stdout=out, stderr=err)
    del env, key
    print('Apply exit code:', result.returncode, flush=True)
    require(result.returncode == 0, 'Apply failed; keep guard closed and retain all state/logs.')
    applied = json.loads(pathlib.Path('initial-apply.json').read_text())
    agent = applied.get('agents', {}).get('assistant', {})
    require(applied.get('outcome') == 'succeeded' and agent.get('agent') and agent.get('runtimeId'),
            'Apply result or agent runtime incomplete; keep guard closed.')
    print('Apply outcome: succeeded; assistant runtime present', flush=True)
    owned = capture(DOCKER + ['network', 'ls', '-q', '--no-trunc', '--filter', owner]).split()
    require(bool(owned), 'No owned network; keep guard closed.')
    nets = read_json(DOCKER + ['network', 'inspect'] + owned)
    matching = [n for n in nets if any(c.get('Subnet') == CIDR for c in (n.get('IPAM', {}).get('Config') or []))]
    require(len(matching) == 1, 'Expected exactly one owned pilot network; keep guard closed.')
    iface = bridge_name(matching[0], uid, networks_before)
    links = read_json(['/usr/sbin/ip', '-j', '-4', 'addr', 'show', 'dev', iface])
    require(len(links) == 1 and links[0]['ifname'] == iface
            and (pathlib.Path('/sys/class/net') / iface / 'bridge').is_dir()
            and any(a.get('local') == GATEWAY and a.get('prefixlen') == 24 for a in links[0].get('addr_info', [])),
            'Actual Linux bridge/address does not match; keep guard closed.')
    healthy(before)
    new_ids = sorted(set(capture(DOCKER + ['ps', '-q', '--no-trunc']).split()) - before)
    require(bool(new_ids), 'No new running container; keep guard closed.')
    for container in read_json(DOCKER + ['inspect'] + new_ids):
        require(container.get('HostConfig', {}).get('NetworkMode') != 'host',
                'New container uses host network; keep guard closed.')
        for bindings in (container.get('NetworkSettings', {}).get('Ports') or {}).values():
            for binding in bindings or []:
                require(binding.get('HostIp') in ('127.0.0.1', '::1'),
                        'Unexpected non-loopback published port; keep guard closed.')
    for unit in ('local-ai-agent-proxy.service', 'local-ai-agent-relay.socket'):
        run(['systemctl', 'is-active', '--quiet', unit])
    guard_closed()
    rule = (f'insert rule inet {TABLE} input iifname "{iface}" ip saddr {CIDR} '
            f'ip daddr {GATEWAY} tcp dport {PORT} counter accept\n')
    run(NFT + ['-c', '-f', '-'], input=rule, text=True)
    run(NFT + ['-f', '-'], input=rule, text=True)
    print('Verified owned bridge allowed; all other ingress to pilot endpoint remains denied.', flush=True)
    run(NFT + ['list', 'table', 'inet', TABLE])
    run(['free', '-h'])
    run(['vmstat', '1', '5'])
    print('Initial apply and limited ingress configured. Live agent invocation and isolation tests are still required.', flush=True)


if __name__ == '__main__':
    main()
PY
