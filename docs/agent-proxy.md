# 推論専用認証プロキシ（P2 pilot）

2026-12-13。**模擬上流34件PASS、ASGI認証・JSON・SSE基本試験PASS。永続proxy/relay・OpenClaw導入、DGX再起動後の手動runtime復旧、Mac自動接続、現行経路のNative Tool Calling往復は実機成功。** [agent_proxy.py](configs/agent_proxy.py) はlocalhost専用で、guard付きrelayとOpenShellの仲介経路によりpilotから利用する。3.44–3.45節に直近の回帰結果、3.46節に残作業を記録する。全面的な隔離・外部接続・全ツールの権限保証は未検証。以下の途中経過は当時の記録を残す。

## 1. 制限・試作の理由

現在のLiteLLMはマスターキー認証で、検査対象のDB設定はなし。別インスタンスやPostgreSQL、既存Gateway再起動を避けるため、小さな認証プロキシを試作した。これは独立したLiteLLM仮想キーではない。信頼されたプロキシが上流キーを保持し、別のランダムBearerキーを受け付ける。

- upstreamは127.0.0.1:4000固定、モデルはlocal-fast固定、HTTPリダイレクト・環境プロキシ・任意ヘッダ転送は無効。
- GET /v1/models と POST /v1/chat/completions のみ。管理API、他モデル、任意upstream、extra_body、metadata、画像URL、未知のリクエスト項目を拒否。テキスト・function toolのみ。
- SSEとJSON応答、Tool Calling用のリクエスト形式を扱う。1プロセス1リクエスト、入力2 MiB、出力8 MiB、最大出力4096 tokens（初回案）、上流読み取りinactivity timeout 300秒、接続5秒、入力読み取り15秒。上流エラーの本文や任意ヘッダは転送しない。
- 127.0.0.1だけで待ち受け、接続元も127.0.0.1に限定、forwarded headerを信頼しない。実運用のbridge側待受・TLS/接続元制御は未実装。ASGIアプリのチェックは実際のネットワーク隔離やOS sandboxの代替ではない。
- 実機Gatewayの既存venvで利用可能なライブラリだけを用いる案。追加インストール・更新は行わず、互換性がなければ止める。

## 2. DGX Sparkでの一時検証（基本試験済み、Tool Calling未実施）

2026-12-13、ユーザー提供の実機ログ：ソースSHA-256一致、キーなし/不正401、専用キー200、モデル一覧local-fastのみ、管理API404、別モデル・上流変更400、JSON completion 200（日本語の挨拶）、SSE completion 200（[DONE]を検証）、vLLM health 200。MemAvailable 14 GiB、Swap 5.0 GiB、free 944 MiB。新規待受なし。この実行は通常・SSEの2回の推論で、下記の完全版に含むTool Calling往復は未実施。si/so、実HTTP逐次到着、OpenClaw互換性は未確認。

管理ユーザーの通常シェルで実行。公開リポジトリのコードは固定commitから取得してSHA-256を照合する。以下は試作ソースを含む固定commitを参照する。通常のGitHub認証やローカルcheckoutが必要な場合は管理者が行う。秘密や生ログを共有しない。

~~~bash
/bin/bash <<'BASH'
set -eu
set +x
umask 077

SOURCE_REF=e7771525475a0a1c26bb7d33cd04e57884ec6a0b4d7a87dd8cbb887a6186b54e
CHECK=$(mktemp -d "$HOME/.local-ai-proxy-check.XXXXXXXX")
cd "$CHECK"
curl -fL "https://raw.githubusercontent.com/oe1307/localLLM/$SOURCE_REF/docs/configs/agent_proxy.py" -o agent_proxy.py
printf '%s  %s\n' \
  77f5ece80a2ed9876983687836970afb6343013e52633b79ee34b7a167188a25 \
  agent_proxy.py | sha256sum -c -

GATEWAY="$HOME/local-ai/gateway"
set -a
source "$GATEWAY/.env"
set +a

"$GATEWAY/.venv/bin/python" - <<'PY'
import asyncio
import json
import os
import secrets

import httpx
from agent_proxy import create_app

async def main():
    agent_key = secrets.token_urlsafe(48)
    app = create_app(agent_key, os.environ["LITELLM_MASTER_KEY"])
    transport = httpx.ASGITransport(app=app, client=("127.0.0.1", 12345))
    async with httpx.AsyncClient(transport=transport, base_url="http://pilot") as c:
        auth = {"Authorization": "Bearer " + agent_key}

        def check(label, response, status):
            print(label, response.status_code, flush=True)
            if response.status_code != status:
                raise SystemExit("Unexpected status; stop without dumping response.")

        r = await c.get("/v1/models")
        check("No key", r, 401)
        r = await c.get("/v1/models", headers={"Authorization": "Bearer invalid"})
        check("Invalid key", r, 401)
        r = await c.get("/v1/models", headers=auth)
        check("Valid key", r, 200)
        assert [m["id"] for m in r.json()["data"]] == ["local-fast"]
        check("Admin API", await c.post("/key/generate", headers=auth, json={}), 404)
        base = {"model": "local-fast", "messages": [
            {"role": "user", "content": "日本語で短く挨拶してください。"}],
            "max_tokens": 1024, "temperature": 0}
        check("Other model", await c.post("/v1/chat/completions", headers=auth,
              json={**base, "model": "other"}), 400)
        check("Upstream override", await c.post("/v1/chat/completions", headers=auth,
              json={**base, "api_base": "http://invalid.example"}), 400)
        r = await c.post("/v1/chat/completions", headers=auth, json=base)
        check("JSON completion", r, 200)
        assert r.json()["choices"][0]["message"].get("content")
        r = await c.post("/v1/chat/completions", headers=auth, json={**base, "stream": True})
        check("SSE completion", r, 200)
        assert r.headers["content-type"].startswith("text/event-stream")
        assert any(line.strip() == "data: [DONE]" for line in r.text.splitlines())

        request = {"model": "local-fast", "messages": [
            {"role": "user", "content": "ツールで端末TEST-001の状態を取得してください。"}],
            "tools": [{"type": "function", "function": {
                "name": "lookup_device", "description": "端末の状態を取得",
                "parameters": {"type": "object", "properties": {
                    "device_id": {"type": "string"}}, "required": ["device_id"]}}}],
            "tool_choice": "auto", "temperature": 0, "max_tokens": 2048}
        r = await c.post("/v1/chat/completions", headers=auth, json=request)
        check("Tool selection", r, 200)
        msg = r.json()["choices"][0]["message"]
        calls = msg.get("tool_calls") or []
        assert len(calls) == 1
        call = calls[0]
        assert call["function"]["name"] == "lookup_device"
        assert json.loads(call["function"]["arguments"])["device_id"] == "TEST-001"
        confirm = secrets.token_hex(4)
        assistant = {"role": "assistant", "content": msg.get("content"),
            "tool_calls": [{"id": call["id"], "type": "function",
                "function": {"name": call["function"]["name"],
                    "arguments": call["function"]["arguments"]}}]}
        if isinstance(msg.get("reasoning_content"), str):
            assistant["reasoning_content"] = msg["reasoning_content"]
        request["messages"] += [assistant, {"role": "tool", "tool_call_id": call["id"],
            "content": json.dumps({"status": "online", "confirmation": confirm})}]
        request["messages"] += [{"role": "user",
            "content": "ツール結果の確認コードと状態をそのまま回答してください。"}]
        r = await c.post("/v1/chat/completions", headers=auth, json=request)
        check("Tool result", r, 200)
        assert confirm in (r.json()["choices"][0]["message"].get("content") or "")
        print("Pilot checks: PASS", flush=True)

asyncio.run(main())
PY

/usr/bin/curl -fsS -o /dev/null -w 'vLLM HTTP %{http_code}\n' \
  http://127.0.0.1:8000/health
free -h
BASH
~~~

ASGITransportはアプリを同一プロセスで呼び出すため新しい待受ポートを作らない。上流へは実際に短い推論を4回送る。既存の対話処理と重ねずに実行する。SSE形式は確認できるがASGITransportが応答をバッファするため逐次到着の時間特性は別途実HTTPで測る。合成のfunction toolのみで外部サービスは呼ばない。終了時に一時agent keyは失われる。既存の.env、設定、モデル、コンテナに変更はない。検証用コードは一時コマンドとしテストファイルはコミットしない。

### 2.1 一時ASGI経由のTool Calling検証案（未実施、現行常駐経路では3.45節で成功）

基本試験を繰り返さず、実際のQwenがfunction toolを選択し、予測できない合成ツール結果を利用するかを確認する。固定ソースを検証した後、現用Gateway venvを変更せずに実行する。上流推論は2回のみ。他の対話処理と重ねない。

~~~bash
/bin/bash <<'BASH'
set -eu
set +x
umask 077
REF=e7771525475a0a1c26bb7d33cd04e57884ec6a0b4d7a87dd8cbb887a6186b54e
CHECK=$(mktemp -d "$HOME/.local-ai-proxy-tool-check.XXXXXXXX")
cd "$CHECK"
/usr/bin/curl -fsSL \
  "https://raw.githubusercontent.com/oe1307/localLLM/$REF/docs/configs/agent_proxy.py" \
  -o agent_proxy.py
printf '%s  %s\n' \
  77f5ece80a2ed9876983687836970afb6343013e52633b79ee34b7a167188a25 \
  agent_proxy.py | sha256sum -c -
GATEWAY="$HOME/local-ai/gateway"
set -a
source "$GATEWAY/.env"
set +a

"$GATEWAY/.venv/bin/python" - <<'PY'
import asyncio
import json
import os
import secrets
import httpx
from agent_proxy import create_app

async def main():
    key = secrets.token_urlsafe(48)
    app = create_app(key, os.environ["LITELLM_MASTER_KEY"])
    transport = httpx.ASGITransport(app=app, client=("127.0.0.1", 12345))
    async with httpx.AsyncClient(transport=transport, base_url="http://pilot") as c:
        auth = {"Authorization": "Bearer " + key}
        body = {
            "model": "local-fast",
            "messages": [{"role": "user",
                "content": "ツールで端末TEST-001の状態を取得してください。"}],
            "tools": [{"type": "function", "function": {
                "name": "lookup_device",
                "description": "端末の状態を取得",
                "parameters": {"type": "object", "properties": {
                    "device_id": {"type": "string"}}, "required": ["device_id"]}}}],
            "tool_choice": "auto", "temperature": 0, "max_tokens": 2048
        }
        r = await c.post("/v1/chat/completions", headers=auth, json=body)
        print("Tool selection HTTP:", r.status_code, flush=True)
        assert r.status_code == 200
        msg = r.json()["choices"][0]["message"]
        calls = msg.get("tool_calls") or []
        assert len(calls) == 1
        call = calls[0]
        assert call["function"]["name"] == "lookup_device"
        assert json.loads(call["function"]["arguments"])["device_id"] == "TEST-001"
        print("Tool name and arguments: PASS", flush=True)

        confirm = secrets.token_hex(4)
        assistant = {"role": "assistant", "content": msg.get("content"),
                     "tool_calls": [{"id": call["id"], "type": "function",
                         "function": {"name": call["function"]["name"],
                                      "arguments": call["function"]["arguments"]}}]}
        if isinstance(msg.get("reasoning_content"), str):
            assistant["reasoning_content"] = msg["reasoning_content"]
        body["messages"] += [
            assistant,
            {"role": "tool", "tool_call_id": call["id"],
             "content": json.dumps({"status": "online", "confirmation": confirm})},
            {"role": "user", "content": "ツール結果の確認コードと状態onlineを、結果に従ってそのまま回答してください。"}
        ]
        r = await c.post("/v1/chat/completions", headers=auth, json=body)
        print("Tool result HTTP:", r.status_code, flush=True)
        assert r.status_code == 200
        reply = r.json()["choices"][0]["message"].get("content") or ""
        assert confirm in reply and "online" in reply.lower()
        print("Tool result used: PASS", flush=True)

asyncio.run(main())
PY
/usr/bin/curl -fsS -o /dev/null -w 'vLLM HTTP %{http_code}\n' \
  http://127.0.0.1:8000/health
BASH
~~~

確認コードは毎回生成する。外部サービスは実際には呼び出さない。合成結果の確認コードを返すことが主な合格条件（状態文字列は指示にも含まれる）。この試験だけではOpenClawによる実ツール実行は確認されない。

## 3. ネットワーク構築（第1段階成功・第2段階未実施）

現状のplanは9件create、complete:false。対象のbridge 172.30.96.0/24はまだ未作成で172.30.96.1へのbindは通常失敗する。NemoClaw所有予定のネットワークを別途手動作成しない。候補は、専用IPへの限定待受とbootstrapのためのFreeBind等、ホストファイアウォールの接続元・インターフェース制限、独立した非管理キー、専用の非rootサービス、root管理下の状態と秘密の配布を組み合わせる方法。管理CLIとsandboxには必要な認証情報だけを渡し、gh・SSH等は渡さない。既存LiteLLMのmaster keyはプロキシのみが持つ。bridge上のHTTPを用いる場合は平文通信リスクの評価、他のネットワークからの拒否・鍵の独立性の実測が必要。HTTPSの場合はOpenShellの証明書信頼方法も確認する。

### 3.1 中継案（未確定）

基本試験が成功したlocalhost専用Pythonアプリを変更せず、systemdのsocket activationとsystemd-socket-proxydを利用する案を優先して調査する。専用の172.30.96.1:14001にだけsocketをbindし、FreeBind=yesでNemoClawによるbridge生成前に待受の準備が可能か確認する。TCP中継先は127.0.0.1:14001の認証プロキシのみとする。0.0.0.0 bind、既存LiteLLMのListen変更、global ip_nonlocal_bind設定変更は不要な案である。NemoClaw所有のnetworkは手動作成しない。

systemd-socket-proxydはTCP中継であり、認証・TLS終端・接続元情報の保持を行うHTTPプロキシではない。中継された接続はアプリからloopbackに見えるため、既存アプリのloopback判定だけでは接続元制限にならない。中継の有効化前にホストINPUT側で専用宛先IP/ポート、専用bridgeの実インターフェース・送信元CIDRの組に限定して許可し、それ以外を拒否する設計を採る。bridge生成前は拒否を初期状態とし、生成後に実際のinterface・所有関係を照合して許可する手順、または起動順序を検証する。既存firewallの方式に合わせ、SSHや既存サービスのrule、既定policyは変更せず、新規ルールだけを追加・個別に撤去できるようにする。外部LANや別bridgeから接続できないことを実測する。接続・起動順序が確立するまでapplyしない。

初回の非機密pilotに限ってprivate bridgeのHTTPを検討する。専用キーは推論プロキシ用だけとし、マスターキーは上流へloopbackでのみ送る。HTTP中継は暗号化しないため、他のホスト・ネットワークへの拡張や機密処理はTLS等を確立するまで不可。OpenShellがcredentialed HTTP endpointを許容し、意図した経路で到達できるかも未確認。起動後はLandlock、Docker socket非公開、別の内部APIへの迂回拒否、予期しない外部通信、実HTTPのSSE、実OpenClaw Tool Callingを検証する。

切戻し案：新規中継socketとserviceを停止し、専用プロキシを停止、今回追加したfirewall ruleだけを削除する。NemoClaw生成物は保存済みdeployment/stateを用いてdestroy planを先に確認する。既存コンテナ、既存ネットワーク、既存firewall ruleは削除しない。自動起動・永続化はpilot合格まで行わない。新規ネットワーク・firewallへの実変更はユーザー確認後のみ。

参考：[systemd.socket / FreeBind](https://www.freedesktop.org/software/systemd/man/latest/systemd.socket.html)、[systemd-socket-proxyd](https://www.freedesktop.org/software/systemd/man/latest/systemd-socket-proxyd.html)。

### 3.2 実機での読み取り確認（実施済み）

2026-12-13、ユーザー提供出力：systemd 255（255.4-1ubuntu8.19）、/usr/lib/systemd/systemd-socket-proxyd実行可能、UFW unit active、firewalld/nftables unit inactive、iptables 1.8.10 (nf_tables)、nftables 1.0.9。nft JSONのbase chainにはDocker等のIPv4/IPv6 NAT・FORWARD・rawが存在する一方でINPUT hookは見当たらない。UFW unitのactiveだけでは実際のフィルタ有効性を確定できない。TCP 14001/17681にListenなし。LSMにlandlock/apparmorほかが存在（sandbox内の強制適用やABIは未確認）。firewall・socket・ネットワーク・サービスには変更を加えていない。

~~~bash
/bin/bash <<'BASH'
echo '=== systemd ==='
systemd --version | head -n 1
for exe in /usr/lib/systemd/systemd-socket-proxyd /lib/systemd/systemd-socket-proxyd; do
  if [ -x "$exe" ]; then
    printf 'socket-proxyd: %s\n' "$exe"
    break
  fi
done

echo '=== Firewall managers ==='
for unit in ufw firewalld nftables; do
  printf '%s: ' "$unit"
  systemctl is-active "$unit" || true
done
if [ -x /usr/sbin/iptables ]; then
  /usr/sbin/iptables -V
fi
if [ -x /usr/sbin/nft ]; then
  /usr/sbin/nft --version
  sudo /usr/sbin/nft -j list ruleset | /usr/bin/python3 -c '
import json, sys
for obj in json.load(sys.stdin).get("nftables", []):
    c = obj.get("chain")
    if c and "hook" in c:
        print({k: c.get(k) for k in ("family","table","name","hook","prio","policy")})
'
fi

echo '=== Candidate ports ==='
ss -lnt '( sport = :14001 or sport = :17681 )'

echo '=== Kernel security modules ==='
sudo cat /sys/kernel/security/lsm 2>/dev/null || echo 'LSM list unavailable'
BASH
~~~

読み取りのみ。nftの個別ruleや実機のLANアドレス、秘密は共有しない。nftがなければ不足を記録し、勝手にインストール・有効化しない。iptables legacy・既存管理ツール等の状態に応じて接続制限方式を再検討する。

### 3.3 UFW実効状態と専用遮断ルールのdry-run（実施済み）

2026-12-13のユーザー実機出力：ufw status verboseはStatus: inactive、iptables/ip6tables (nf_tables) のINPUT既定policyはいずれもACCEPT、ルール0件。nft -cの専用table作成・全拒否ルールはPASS（適用なし）。legacyの追加確認結果は未共有。UFWの有効化・リロードは行わない。

UFW unit activeとINPUT hook未検出を区別するため、UFWの実効状態とINPUTの既定policy・ルール件数を採取する。iptables legacyのfilter tableが既に存在する場合のみ追加で確認する。新規nftables tableによる限定遮断の候補は、既存チェーンと独立したINPUT base chain（policy accept）を作り、専用宛先172.30.96.1のTCP 14001だけをまず全拒否する構成。新規テーブルのみを構文・カーネル検査し、実際には適用しない。別のbase chainのacceptは他チェーンでのdropを上書きしない。

~~~bash
/bin/bash <<'BASH'
set -eu
echo '=== UFW effective status ==='
sudo /usr/bin/env LC_ALL=C /usr/sbin/ufw status verbose |
  /usr/bin/awk '/^(Status:|Default:)/ {print}'

echo '=== INPUT policies and rule counts ==='
for exe in /usr/sbin/iptables /usr/sbin/ip6tables; do
  echo "$exe"
  sudo "$exe" -S INPUT |
    /usr/bin/awk '/^-P INPUT / {print} /^-A INPUT / {n++} END {print "INPUT rules:", n+0}'
done
for family in ip ip6; do
  if [ "$family" = ip ]; then
    tables=/proc/net/ip_tables_names
    legacy=/usr/sbin/iptables-legacy
  else
    tables=/proc/net/ip6_tables_names
    legacy=/usr/sbin/ip6tables-legacy
  fi
  if [ -x "$legacy" ] && [ -r "$tables" ] && grep -qx filter "$tables"; then
    echo "$legacy"
    sudo "$legacy" -S INPUT |
      /usr/bin/awk '/^-P INPUT / {print} /^-A INPUT / {n++} END {print "INPUT rules:", n+0}'
  fi
done

echo '=== Candidate guard: check only ==='
sudo /usr/sbin/nft -c -f - <<'NFT'
create table inet local_ai_pilot_guard
add chain inet local_ai_pilot_guard input { type filter hook input priority -10; policy accept; }
add rule inet local_ai_pilot_guard input ip daddr 172.30.96.1 tcp dport 14001 counter drop
NFT
echo 'nft dry-run: PASS (not applied)'
BASH
~~~

失敗時は出力を保持し、既存ルールの変更・削除で解決しない。dry-run PASSは実際の通信制御や既存UFWとの共存の証明ではない。table名の衝突がある場合もそのまま停止する。

### 3.4 実機変更案（ユーザー承認済み・実機未実施）

2026-12-13、ユーザーが前回提示した専用nft table・初期全拒否・専用bridgeのみ許可・既存サービス維持・自動起動は検証後というネットワーク変更方針を明示承認した。

- 既存UFW/Dockerのpolicy・設定・ruleを維持し、専用nft tableの初期ルールは宛先IPv4 172.30.96.1/TCP 14001のみ全拒否。新規socketを開く前に遮断を成立させる。UFW等の別チェーンが必要経路も遮断する場合は、その専用経路の許可だけを別途設計・確認する。SSH、既存Dockerネットワーク、既存ポートには触れない。
- 初回は非機密データのみ、専用キー・非root認証プロキシを用いる。専用bridgeの実interface・送信元CIDR・所有関係を検証後、その経路だけを許可し、可能ならsocketもBindToDeviceで限定する。FreeBindとBindToDeviceの依存関係、bridge作成とprovider readinessの順序は未解決。初期全拒否がapplyを妨げる場合はbootstrap手順を先に設計し、拒否を緩和した見切り発車はしない。
- 既存設定のバックアップ・実行中タスクの確認・新規リソースの識別・負試験・復旧手順を準備する。切戻しは新規socket/serviceとプロキシを停止した後、所有確認した専用nft tableだけを削除する（候補：nft delete table inet local_ai_pilot_guard）。必要ならNemoClawのdestroy planで新規リソースのみをレビューする。既存rulesetのflush/リロード、UFW有効化・無効化、Docker daemon再設定は行わない。
- 承認範囲内で専用リソースの準備を進める。既存UFWや既定policyの変更は承認範囲に含めない。合成Tool Calling往復、実HTTP SSE、OpenClawとの互換性、通信保護、隔離は未確認。

参照：[Ubuntu firewall](https://ubuntu.com/server/docs/security-firewall/)、[nftables base chains](https://wiki.nftables.org/wiki-nftables/index.php/Configuring_chains)、[systemd 255 socket options](https://www.freedesktop.org/software/systemd/man/255/systemd.socket.html)。

### 3.5 承認済み方針の第1段階：専用遮断・一時プロキシ・中継・再plan（実施済み）

2026-12-13、ユーザー実機ログ：スクリプトとプロキシのSHA-256一致、専用nft全拒否guard作成成功、非root proxy service・FreeBind relay socketともactive、localhostの実HTTP認証401/200・local-fast確認、127.0.0.1:14001および172.30.96.1:14001にListen。再planはplanned/complete:false/create 9件、変更・削除0件。キーのdeferredは解消し、gateway/compute driverとFabric image capabilityの2件のみ残る。既存vLLM health 200、MemAvailable 14 GiB、Swap 5.0 GiB。nft ruleset読取り時にiptables-nft管理tableの警告が出たが、専用table以外の変更は報告されていない。bridge側はまだ全拒否、NemoClaw apply未実施。

[準備スクリプト](configs/agent-pilot-prepare.sh) を追加した。Bash構文検査および実機でのsystemd起動・FreeBind・再planはPASS。以下は実行済みの手順であり再実行しない。次の手順は既存Gatewayの通常ユーザーが、前回の管理者専用pilotディレクトリを引数にして一度だけ実行する。固定版のスクリプトを取得・SHA-256照合し、内容を確認してから実行する。rootとしてスクリプト全体を実行しない。

~~~bash
REF=2c4bedda03bc26ee369a49be5d926ad639ab5daa243590a2ca52b175130455eb
SCRIPT=$(mktemp)
/usr/bin/curl -fsSL "https://raw.githubusercontent.com/oe1307/localLLM/$REF/docs/configs/agent-pilot-prepare.sh" -o "$SCRIPT"
printf '%s  %s\n' \
  b063081ed60fa644ee5b393aeca84fd11edd31743b9c5407ecbfabadd47d5b48 \
  "$SCRIPT" | sha256sum -c - &&
  /bin/bash "$SCRIPT" /var/lib/local-ai-nemoclaw-pilot.REPLACE_ME
~~~

実際のWORKは初回planで生成された既存パスに置換する。新規deploymentを作らない。実行中の対話や推論タスクがない時間に行う。スクリプトは次を順番に実施する。

1. 既存WORKのroot所有・0700、候補ポート、unit名、runtimeディレクトリ、guard tableの競合確認。既存Gatewayのvenvで依存ライブラリをimportする。インストール・更新はしない。
2. WORK/pre-bridgeに既存YAML・state・nft ruleset・稼働コンテナ一覧をroot専用でバックアップ。全体rulesetのリストア・flushは行わない。
3. 承認済みの専用tableを1トランザクションで新規作成。172.30.96.1/TCP 14001のみ全拒否。他のIP・ポート・既存ruleは変更しない。
4. /run/local-ai-agent-pilotに固定SHA-256の既存プロキシをコピー・再照合。独立したランダムagent keyと既存master keyの一時コピーをroot専用0700/0600で保存。master keyは既存の信頼済み.envを通常ユーザーとして読み取り、標準入力で渡す。実値を表示・引数・GitHubに含めない。
5. systemd-runでlocal-ai-agent-proxy.serviceを既存Gateway運用ユーザー（非root）として起動。LoadCredentialでキーを渡し、127.0.0.1:14001のみでListen。既存venvを共有するが変更はしない。MemoryMax=512M、TasksMax=64、NoNewPrivileges、ProtectSystem=strict、ProtectHome=read-only等を初期制限にする。同一ユーザーからの秘密保護を保証する別UID隔離ではない。
6. 実HTTPの/v1/modelsでキーなし401・専用キー200・local-fastのみを確認してから、local-ai-agent-relay.socket（172.30.96.1:14001、FreeBind=yes）と対応する非root DynamicUserの中継serviceを一時unitで準備する。専用nft tableは全拒否のまま。中継が実通信を受けられることはまだ検証しない。
7. agent keyのみを管理CLIの環境変数に設定し、同じWORK/state/deployment.yamlでplanを再実行。root専用のplan-with-key.jsonとstderrに保存し、主要項目だけ表示する。master keyを管理CLIやOpenClawに渡さない。vLLM healthとfreeも確認する。

全ての新規unit、秘密コピー、nft tableは初回pilot用であり、自動起動は設定しない。既存サービス停止・モデル取得・NemoClaw apply・専用bridge生成・通信許可追加は行わない。planのcredential deferredの解消を期待するが、gateway/Fabricのdeferredや到達性advisoryは残り得る。予期しないupdate/delete/エラーがあれば停止して確認する。plan完了を稼働成功と混同しない。

失敗時は全拒否guardを維持する。スクリプトの再実行・強制上書きはしない。バックアップとstateを保持し、失敗箇所を確認する。前回の合成Tool Calling往復（2.1節）も未確認。FreeBind/socket起動と再planの結果が得られたら、実bridgeの所有・interface・CIDR確認と専用許可を安全な順序で行う手順を決定する。bridge作成前に許可しない。HTTPの非機密pilot以外の通信保護、実際のSSE、Tool Calling、sandbox隔離は未検証。

### 3.6 第1段階の切戻し

今回作成されたunit/tableであることを確認した上で、次の順で停止・削除する。初回planのWORK・state・バックアップは削除しない。既存ルール、Dockerネットワーク、UFWを変更しない。

~~~bash
sudo systemctl stop local-ai-agent-relay.socket
sudo systemctl stop local-ai-agent-relay.service
sudo systemctl stop local-ai-agent-proxy.service
ss -lnt '( sport = :14001 )'
# 14001にListenが存在しないことを目視確認した場合だけ以下へ。
sudo /usr/sbin/nft list table inet local_ai_pilot_guard
# 今回の専用tableであることを確認した場合だけ削除。
sudo /usr/sbin/nft delete table inet local_ai_pilot_guard
sudo rm -f /run/local-ai-agent-pilot/credentials/agent.key \
  /run/local-ai-agent-pilot/credentials/master.key \
  /run/local-ai-agent-pilot/agent_proxy.py
sudo rmdir /run/local-ai-agent-pilot/credentials /run/local-ai-agent-pilot
~~~

未生成unitに対する停止エラーは個別に確認する。停止できない・14001が残る場合はguardを削除しない。pilotが停止したことを確認するまでは既存rulesetの再読込やUFW有効化をしない。/runの一時キーとunitは再起動で失われ、再起動を跨ぐ構築は別途設計する。

### 3.7 第2段階：全遮断のまま初回apply（成功済み、限定許可未実施）

2026-12-13のユーザー提供出力：固定commitのスクリプトSHA-256照合はOK。`Prior apply detected; retain state and inspect it.` で停止。スクリプトの初期検査 `initial-apply.json` の存在確認が停止理由であり、今回の呼出しでは新たなapply・通信許可は実行されていない。3.8節の診断で先行apply成功、assistant runtime記録済み、所有bridgeあり、guard全拒否維持を確認した。先行スクリプトが許可追加まで到達しなかった理由は未確定。初回applyの手順を再実行せず、3.9節で限定許可のみを検証・実施する。

固定版公式資料の [usage](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/build-deploy/usage.md)、[inference](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/agents-inference/inference.md)、[CLI](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/reference/cli.md) を確認。applyはruntimeとprovider attachmentを構築するがモデル応答を要求しない。残る2件のdeferredはapply時の互換性確認に対応する。従って、全拒否のまま初回applyを実施し、成功後にのみbridgeを検証して接続を許可する。ユーザー承認済みのネットワーク変更範囲に限定する。新規モデルサービスは宣言していないが、gateway/agent関連イメージの取得と新規コンテナ/ネットワーク/ストレージ生成は発生する。実行中の既存推論タスクがない時間を選び、同時に他の管理操作・firewall変更・再起動をしない。

[agent-pilot-apply.sh](configs/agent-pilot-apply.sh) を作成。Bash構文、埋込みPython構文、合成network/planデータ9ケースを別環境で確認済み。実機CLI・nft JSON・Docker/bridge検査・apply・実ネットワーク通信は未検証。固定commitのスクリプトを取得し、内容を確認してSHA-256照合後、通常ユーザーで既存WORKを引数に一度だけ実行する。

~~~bash
REF=7621906c60c2cb4dfcaf4f1ddbd47342a864315a8493e01f6be66d1f55c80717
SCRIPT=$(mktemp)
/usr/bin/curl -fsSL "https://raw.githubusercontent.com/oe1307/localLLM/$REF/docs/configs/agent-pilot-apply.sh" -o "$SCRIPT"
printf '%s  %s\n' \
  8ea88951938d37082dddaa372e112eadc729edd093a33d07a31ad8a66004ee35 \
  "$SCRIPT" | sha256sum -c - &&
  /bin/bash "$SCRIPT" /var/lib/local-ai-nemoclaw-pilot.REPLACE_ME
~~~

REFはこのスクリプトを含む確認済みcommit、WORKは既存の初回planディレクトリに置換する。root専用のWORK/pre-initial-applyへバックアップし、先行unit、全拒否guard、既存コンテナ、vLLM/LiteLLMを確認する。保存済み再planと同じ9件create・既知2deferredであることを新しいplanで再確認し、異なる場合は適用しない。agent keyのみをCLI環境へ渡す。master keyを渡さない。applyの全出力はroot専用initial-apply.jsonとinitial-apply.stderrに保存する。実値や生ログを共有しない。apply中に別のデプロイを作成・stateを上書きしない。

apply成功・assistant runtime確認後に、公式の所有ラベル nemoclaw.nvidia.com/uid、deployment UID、初回前に存在しなかったlocal bridge、指定CIDRとgateway、実Linux bridgeのアドレスが一致することを確認する。既存コンテナが稼働し、LiteLLM/vLLMが正常で、検出した新規稼働コンテナのhost networking・非loopback公開ポートがないことを確認する。条件を満たした場合のみ、専用guardの全拒否ルールの前にiifname、送信元CIDR 172.30.96.0/24、宛先172.30.96.1、TCP 14001をすべて満たすaccept ruleを追加する（nft -cで検査後）。他の着信は従来どおり拒否する。既存UFW/Docker table、INPUT既定policy、SSH設定、既存推論設定は変更しない。Dockerのbridge名/所有の変更や再構築時は許可ルールを再検証する。

合格条件：apply exit 0、outcome succeeded、assistant runtimeあり、限定許可ルールと末尾dropの表示、既存vLLM 200とコンテナ維持。MemAvailableとvmstatを確認する。これはエージェントの実推論、実際のOpenShell経由の到達性、隔離、LAN・別bridgeからの拒否、SSE、Tool Callingを保証しない。実機の負試験・非機密の短いinvoke・Landlockと権限制限の確認が残る。HTTPは非機密pilot限定。正式利用の通信保護・永続化は別工程。

失敗時：前半の検査やapply失敗、bridge/portの不一致時は許可を追加しない。applyは途中まで生成物を残すことがある。stateと既存のroot専用ログを保持し、同じスクリプトを再実行しない。許可追加後に異常が見つかった場合は、まず新規relay.socket/relay.serviceを停止し、専用tableのrule handleを確認して今回追加したaccept ruleのみを削除するか、専用chainを初期全拒否状態に戻す。guard自体は残す。必要に応じproxyも停止。destroyは公式の復旧手順に従い同じstateのplan --destroyをレビューしてから判断する（gateway bridge/storage/image等が残ることがある）。既存Dockerリソースやruleset全体を削除・restoreしない。古いstateへ自動復元しない。第1段階の切戻しは3.6節参照。中断・再起動後の一時unit/キー/guardの整合性は再確認が必要。

### 3.8 既存apply結果検出時の診断（実施済み）

2026-12-13の実機結果：initial-apply-plan.json 40451 bytes、initial-apply.json 1506 bytes、initial-apply.stderr 0 bytes。outcome=succeeded、changes=9、assistant runtimeあり、errorなし。関連プロセスなし。所有コンテナは稼働1・正常終了0の1、所有local bridge 1。guardは初期全拒否のみ（counter 0）。proxy、relay socket、LiteLLM active、vLLM health 200。MemAvailable 13 GiB、used 108 GiB、Swap 5.0 GiB。再applyは不要。保存済み結果と現在のリソースを使う。実推論・限定許可・隔離は未検証。

初回applyスクリプトは、既存WORKのinitial-apply.jsonが存在すると、内容の成功・失敗を問わず重複適用防止のため停止する。結果ファイルはapply起動直前に作成されるため、存在だけでは実行完了を意味しない。現時点では削除・上書き・再apply・新規deployment作成・許可rule追加を行わない。

以下は読み取り専用の診断。WORKは初回planで作成された実機の既存ディレクトリに置き換える。結果ファイルの本文、state、credential、環境変数を直接表示しない。

~~~bash
sudo /usr/bin/python3 - /var/lib/local-ai-nemoclaw-pilot.REPLACE_ME <<'PY'
import json
import pathlib
import re
import subprocess
import sys
from datetime import datetime

work = pathlib.Path(sys.argv[1])
docker = ["/usr/bin/docker", "--host", "unix:///var/run/docker.sock"]

print("=== Apply files ===", flush=True)
for name in ("initial-apply-plan.json", "initial-apply.json", "initial-apply.stderr"):
    p = work / name
    if not p.exists():
        print(name, "not found")
        continue
    st = p.stat()
    print(name, "bytes:", st.st_size,
          "modified:", datetime.fromtimestamp(st.st_mtime).isoformat())

print("\n=== Apply result ===")
p = work / "initial-apply.json"
if p.is_file():
    try:
        result = json.loads(p.read_text())
        print("Outcome:", result.get("outcome"))
        print("Changes:", len(result.get("changes", [])))
        agent = result.get("agents", {}).get("assistant", {})
        print("Assistant runtime:", bool(agent.get("runtimeId")))
        print("Error present:", bool(result.get("error")))
    except (ValueError, AttributeError, TypeError):
        print("JSON is empty, invalid or incomplete")

print("\n=== Active deployment processes ===", flush=True)
subprocess.run("ps -eo pid,etime,comm | grep -E 'nemoclaw|tofu|terraform-provider' || true", shell=True)
uid = re.search(r"^  uid: ([0-9a-f-]{36})\s*$", (work / "deployment.yaml").read_text(), re.M)
if uid:
    owner = "label=nemoclaw.nvidia.com/uid=" + uid[1]
    print("\n=== Owned containers ===", flush=True)
    subprocess.run(docker + ["ps", "-a", "--filter", owner, "--format", "{{.Image}} {{.Status}}"])
    print("\n=== Owned networks ===", flush=True)
    subprocess.run(docker + ["network", "ls", "--filter", owner, "--format", "{{.Driver}} {{.Scope}}"])

print("\n=== Guard ===", flush=True)
subprocess.run(["/usr/sbin/nft", "list", "table", "inet", "local_ai_pilot_guard"])
print("\n=== Services ===", flush=True)
for unit in ("local-ai-agent-proxy.service", "local-ai-agent-relay.socket", "litellm.service"):
    print(unit, subprocess.run(["systemctl", "is-active", unit], capture_output=True, text=True).stdout.strip())
print("\n=== vLLM ===", flush=True)
subprocess.run(["/usr/bin/curl", "-fsS", "--max-time", "10", "-o", "/dev/null",
                "-w", "HTTP %{http_code}\n", "http://127.0.0.1:8000/health"])
subprocess.run(["free", "-h"])
PY
~~~

判定：succeededかつassistant runtimeがあれば再applyより先に所有リソース・実bridge・guardの確認を行う。failed/interruptedならroot専用のエラー診断を確認し、失敗原因を特定して元のYAML/stateを使用する。空・不完全なら実際のリソース・stateと照合する。関連プロセスが稼働中なら競合を避ける。結果の生ログをGitHubに記録しない。必要なエラー本文は秘密や実機識別情報を除いて確認する。成功済みの場合も既存リソースの保全、接続元制限、メモリ・隔離検証は省略しない。

参照：[固定版の中断時復旧](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/build-deploy/usage.md#recovering-an-interrupted-operation)、[CLIのJSON結果](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/reference/cli.md)。公式の復旧経路は元のYAMLとstate全体を保持することが前提。先行applyの結果が判明するまでは復旧applyやdestroyを行わない。

### 3.9 成功済みapplyからの続行：専用bridge限定許可（host networking検出で停止）

2026-12-13の実機結果：接続専用スクリプトのSHA-256 OK、vLLM health 200、その後 `New container has host networking.` で停止。コード上、成功済みapply・既存コンテナ稼働・guard・Listen・所有bridge・実アドレスの検査後、新規コンテナのhost networking検査で中断した。今回の呼出しではaccept rule追加・再apply・invokeは行われていない。host networkingのコンテナの役割は未確認。3.11節の診断を先に行う。以下の旧接続手順は再実行しない。

初回applyやplanを再実行しない[接続専用スクリプト](configs/agent-pilot-connect.sh)を追加。root専用の既存WORKと結果・pre-initial-apply/running-containers.txtを再利用する。初回apply前のネットワークID一覧は保存されていないため、現在の所有ラベル・CIDRの一意性・実bridgeを検証する。前回のスクリプトが許可追加に至らなかった原因は不明。所有コンテナの正常終了1件だけで障害とは断定しない。

Bash/Python構文検査と合成データ9ケース（bridge所有、重複/異常ネットワーク、既存コンテナ混在、公開ポート等）はPASS。実機未実施。固定commitのソースを確認してSHA-256照合後に通常ユーザーから既存WORKを引数に実行する。新規plan/apply、キーの読取り、モデル生成はしない。既存コンテナのID・稼働、所有ネットワーク、実bridgeアドレス、既存サービスhealth、正確なListen、既存全拒否guard、追加コンテナのhost network/非loopback公開ポート有無を確認し、すべて正常ならnft -c後に限定acceptを1件だけ追加する。末尾のdropは維持する。他の管理操作・ネットワーク変更と同時実行しない。

~~~bash
REF=f87a07c61b466d02cf08c877cc8e3bb16ceb24add7f87bcf151726508a76d887
SCRIPT=$(mktemp)
/usr/bin/curl -fsSL "https://raw.githubusercontent.com/oe1307/localLLM/$REF/docs/configs/agent-pilot-connect.sh" -o "$SCRIPT"
printf '%s  %s\n' \
  5c8274a2f7aa339811c7c2435a00e06435ab6fd7a1c40b6d6bdb120a280fd611 \
  "$SCRIPT" | sha256sum -c - &&
  /bin/bash "$SCRIPT" /var/lib/local-ai-nemoclaw-pilot.REPLACE_ME
~~~

成功時は専用bridgeのみのaccept（comment local-ai-pilot-bridge-allow）と元のdropを表示する。失敗時は原因を確認し、全拒否のままなら変更を加えない。既に許可がある場合は重複追加しない。許可追加後に異常がある場合はrelay socket/serviceを停止し、nft -a list table inet local_ai_pilot_guard でcommentと条件が一致する追加ruleのhandleを確認し、そのruleのみを削除する。guardを残す。既存state・コンテナは削除しない。

### 3.10 初回の非機密推論（3.9成功後のみ・未実施）

[固定版公式の初回invoke手順](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/get-started/first-deployment.md)に従い、apply結果からagent名とruntime IDを読み出し、同じstateのbundled CLIで短い挨拶を1回送る。実際の会話履歴に追加される。既存推論タスクがない時に実行し、秘密・外部連携・実ファイル操作を含めない。root専用WORKに結果とstderrを別ファイルで保存し、両方のstatus、応答、guard counter、vLLM health、メモリを確認する。失敗した場合は同じinvokeを繰り返さず診断する。

~~~bash
sudo /usr/bin/env -i HOME=/root PATH=/usr/sbin:/usr/bin:/sbin:/bin \
  NEMOCLAW_DISABLE_TELEMETRY=1 /usr/bin/python3 - \
  /var/lib/local-ai-nemoclaw-pilot.REPLACE_ME <<'PY'
import json
import os
import pathlib
import subprocess
import sys

os.umask(0o077)
work = pathlib.Path(sys.argv[1])
result = json.loads((work / "initial-apply.json").read_text())
assert result["outcome"] == "succeeded"
agent = result["agents"]["assistant"]
assert agent["agent"] and agent["runtimeId"]
cmd = [str(work / "dist/linux_arm64/bin/nemoclaw"), "osh",
       "--state-dir", str(work / "state"), "--", "sandbox", "exec",
       "-n", "assistant", "--no-tty", "--", "fabric-agent-ctl", "invoke",
       "--agent", agent["agent"], "--runtime-id", agent["runtimeId"],
       "--input", "-"]
prompt = json.dumps("日本語で短く挨拶してください。ツールは使わないでください。")
with (work / "pilot-first-reply.json").open("x") as out, \
     (work / "pilot-first-reply.stderr").open("x") as err:
    r = subprocess.run(cmd, input=prompt + "\n", text=True, stdout=out, stderr=err)
print("Invoke exit code:", r.returncode, flush=True)
if r.returncode != 0:
    raise SystemExit("Invoke failed; retain private logs and do not replay.")
reply = json.loads((work / "pilot-first-reply.json").read_text())
print("Fabric status:", reply.get("status"))
inner = reply.get("result", {})
print("Agent status:", inner.get("status"))
assert reply.get("status") == inner.get("status") == "succeeded"
response = inner.get("output", {}).get("response")
assert isinstance(response, str) and response.strip()
print("Reply:", response, flush=True)
subprocess.run(["/usr/sbin/nft", "list", "table", "inet", "local_ai_pilot_guard"], check=True)
subprocess.run(["/usr/bin/curl", "-fsS", "--max-time", "10", "-o", "/dev/null",
                "-w", "vLLM HTTP %{http_code}\n", "http://127.0.0.1:8000/health"], check=True)
subprocess.run(["free", "-h"], check=True)
subprocess.run(["vmstat", "1", "5"], check=True)
PY
~~~

WORKを実機の既存パスへ置換。この手順は公式のJSON結果仕様に従うが実機未検証。初回挨拶だけではTool Calling、実際の隔離、他ネットワークからの拒否、機密通信保護、長時間負荷、永続化は保証しない。引き続き非機密pilotに限定する。

### 3.11 OpenShell Dockerの役割別ネットワーク確認（実施済み）

2026-12-13の実機結果：既存コンテナ全維持。新規稼働3件はOpenClaw sandbox（network=none、別netns、UID:GID 10001:10001）、Supervisor（network=host、host netns、65534:65534）、NemoClaw所有Gateway（bridge、別netns、0:0）。sandbox/supervisorはOpenShell管理ラベルあり、同一sandbox IDの対1組。3件ともprivileged=false、cap_addなし、cap_drop ALL、no-new-privileges、host PID/IPCなし。sandbox/supervisorにはDocker/Podman socket mount・bind mount・公開ポートなし。GatewayだけDocker socket mountとbind mount 1件、127.0.0.1公開。GatewayはDocker管理権限を持つ信頼コンポーネントであり、エージェントの権限とは区別する。ホストから172.30.96.1へのrouteはtype=local、dev=lo、prefsrc=172.30.96.1。guardは初期drop 1件（counter 0）、vLLM health 200。役割・netnsの実機確認はPASSだが、実際のポリシー・Landlock/seccomp強制・API迂回拒否は未検証。

NemoClaw v0.1.0の[Docker compute実装](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/crates/nemoclaw-sdk/src/docker_compute.rs)ではmanaged gatewayを専用bridgeに接続し、loopbackにportを公開する。固定版OpenShellの[Docker driver README](https://github.com/ai-openshell/openshell/blob/152c59d3178039e3fbb4a5595f9fff7216a6be92/crates/openshell-driver-docker/README.md)と[実装](https://github.com/ai-openshell/openshell/blob/152c59d3178039e3fbb4a5595f9fff7216a6be92/crates/openshell-driver-docker/src/lib.rs)では、信頼されたSupervisorが既定でhost networkingを用い、ワークロード本体はnetwork=noneで動く。Supervisorが許可された上流通信を代理し、ワークロードに直接の外部ネットワークを与えない設計。rolesはopenshell.ai/isolation-roleのsandbox/supervisor等、管理ラベルはopenshell.ai/managed-by=openshell、対の識別はopenshell.ai/sandbox-id。旧スクリプトが全新規コンテナにhost network禁止を課したのはこの役割分離を考慮していなかった。実機のコンテナの役割・image・実net namespace・権限はまだ未確認のため、検査を単純に緩和しない。実機でエージェント本体がhost networking、privileged、Docker socketを持つ場合は先に隔離を修正する。

以下は読み取り診断のみ。WORKを既存のpilotディレクトリに置換。フルinspect、環境変数、マウント元パス、sandbox識別子の実値、キーは出さない。公開リポジトリへ生出力を転記しない。

~~~bash
sudo /usr/bin/python3 - /var/lib/local-ai-nemoclaw-pilot.REPLACE_ME <<'PY'
import json
import os
import pathlib
import subprocess
import sys

work = pathlib.Path(sys.argv[1])
docker = ["/usr/bin/docker", "--host", "unix:///var/run/docker.sock"]

def read(args):
    return subprocess.check_output(args, text=True)

before = set((work / "pre-initial-apply/running-containers.txt").read_text().split())
active = set(read(docker + ["ps", "-q", "--no-trunc"]).split())
print("Existing containers preserved:", before <= active, flush=True)

ids = sorted(active - before)
host_ns = os.readlink("/proc/1/ns/net")
pairs = {}
print("=== New running containers ===", flush=True)
for c in json.loads(read(docker + ["inspect"] + ids)) if ids else []:
    cfg = c.get("Config") or {}
    hc = c.get("HostConfig") or {}
    labels = cfg.get("Labels") or {}
    state = c.get("State") or {}
    mounts = c.get("Mounts") or []
    role = labels.get("openshell.ai/isolation-role", "unlabelled")
    sid = labels.get("openshell.ai/sandbox-id")
    if sid:
        pairs.setdefault(sid, []).append(role)
    print(json.dumps({
        "image": cfg.get("Image"),
        "role": role,
        "openshell_managed": labels.get("openshell.ai/managed-by") == "openshell",
        "deployment_label_present": bool(labels.get("nemoclaw.nvidia.com/uid")),
        "network_mode": hc.get("NetworkMode"),
        "host_netns": os.readlink(f"/proc/{state['Pid']}/ns/net") == host_ns,
        "user": cfg.get("User"),
        "privileged": hc.get("Privileged"),
        "cap_add": hc.get("CapAdd"),
        "cap_drop": hc.get("CapDrop"),
        "security_opt": hc.get("SecurityOpt"),
        "host_pid": hc.get("PidMode") == "host",
        "host_ipc": hc.get("IpcMode") == "host",
        "docker_socket_mount": any(
            "docker.sock" in (m.get("Source", "") + m.get("Destination", ""))
            or "podman.sock" in (m.get("Source", "") + m.get("Destination", ""))
            for m in mounts
        ),
        "bind_mount_count": sum(m.get("Type") == "bind" for m in mounts),
        "published_host_ips": sorted({
            b.get("HostIp", "")
            for bs in (c.get("NetworkSettings", {}).get("Ports") or {}).values()
            for b in (bs or [])
        }),
    }, ensure_ascii=False), flush=True)

print("Sandbox/supervisor pairs:", [sorted(x) for x in pairs.values()])
print("=== Route from host to pilot endpoint ===", flush=True)
for route in json.loads(read(["/usr/sbin/ip", "-j", "-4", "route", "get", "172.30.96.1"])):
    print({k: route.get(k) for k in ("type", "dev", "prefsrc", "src")})

print("=== Guard ===", flush=True)
subprocess.run(["/usr/sbin/nft", "list", "table", "inet", "local_ai_pilot_guard"], check=True)
print("=== Existing vLLM ===", flush=True)
subprocess.run(["/usr/bin/curl", "-fsS", "--max-time", "10", "-o", "/dev/null",
                "-w", "HTTP %{http_code}\n", "http://127.0.0.1:8000/health"], check=True)
PY
~~~

次の候補（未承認・未適用）：実機が公式どおりSupervisor=host、workload=noneであれば、Supervisorから既存の172.30.96.1:14001への通信はホスト内のlocal route（lo）を通る可能性が高い。実際のroute getとnamespaceを確認する。元のbridge限定acceptはこの通信を許可しない可能性がある。既存のendpoint・state・プロキシを保持し、専用guardにiifname loと確認済みのローカル送信元/宛先IP・TCP 14001に限るacceptを追加し、bridge/LAN/その他インターフェースのdropを維持する案を比較する。この案はローカルプロセスに経路を許可するもので、Supervisorだけを識別するルールではない。独立Bearerキーが引き続き必要。既存127.0.0.1:14001もホスト内から到達可能であり、直接推論APIへの迂回防止はワークロードのnetwork=noneとOpenShellのポリシーの実証が必要。通信保護や正式利用は未確立。専用bridgeのみを許可する既承認方針と経路が異なるため、診断結果とユーザー確認を得てから変更する。alternatively supervisor bridge modeはGatewayのloopback待受との到達性・再構築影響を検討する必要がある。診断結果でlocal routeを確認済み。次節に具体的な変更案を示す。既承認のbridge限定方針からの変更について、実行時に明示承認を得るまでnft変更・再apply・invokeは行わない。

### 3.12 ホスト内限定の通信許可（手動適用済み・通信試験未実施）

2026-12-13、ユーザーは簡略化した手順で `/usr/sbin/nft -c` による事前確認とルール1件の追加を実施。表示されたchainは先頭にiifname lo、送信元・宛先172.30.96.1、TCP 14001のaccept（comment local-ai-pilot-loopback-allow）、末尾に従来のdropが1件ずつ存在し、双方counter 0。適用成功。初回の `/usr/bin/nft` はパス誤りで実行されず、正しい `/usr/sbin/nft` で解消した。下記の一括適用コマンドは再実行しない。今回の簡略手順では追加前の個別バックアップ・自動切戻し・認証試験は実行していない（第1段階のバックアップは保持）。次は3.13節の読み取り・HTTP試験のみ。

[固定版OpenShellの推論接続仕様](https://github.com/ai-openshell/openshell/blob/152c59d3178039e3fbb4a5595f9fff7216a6be92/docs/how-it-works/inference.mdx)では、native APIへの通信をSupervisorがポリシーで検査し、許可されたendpointにのみ実credentialを代理注入する。実機route結果に合わせ、専用guardのdropの直前にiifname lo、送信元/宛先とも172.30.96.1、TCP 14001のacceptを1件追加する案とする。専用bridgeも含め他interfaceからの着信は引き続き拒否する。既存ルール、YAML、state、Gateway、モデル、socket、proxyは変更せず、再applyしない。このruleはSupervisorのプロセス固有の認証ではない。別のローカルプロセスも同じ経路に到達可能であり、専用キー・OpenShellの隔離が必要。

以下は当初の一括適用案（参照用・再実行不要）。既存の全拒否guardとlocal route、サービス稼働を再検査し、nft -cで変更を検証する。操作者が端末上で ALLOW-LOOPBACK と入力した場合のみ実際のルールを追加する（本方針への明示承認）。先のコンテナ診断後に別のデプロイ・ネットワーク変更・再起動がない状態で実行する。WORKは既存pilotパスに置換。既存guardのバックアップをroot専用WORKに保存する。追加前に同じ条件を再確認し、実HTTPでキーなし401・正規200・local-fastのみを確認する。認証情報やレスポンス本文は出力しない。HTTP確認に失敗した場合は追加ruleをcomment/handleで特定し削除する。削除失敗時は新規relay socket/service停止を試みる。実機での変更・通信試験は未実施。

~~~bash
sudo /usr/bin/env -i HOME=/root PATH=/usr/sbin:/usr/bin:/sbin:/bin \
  /usr/bin/python3 - /var/lib/local-ai-nemoclaw-pilot.REPLACE_ME <<'PY'
import json
import os
import pathlib
import subprocess
import sys
import urllib.error
import urllib.request

os.umask(0o077)
work = pathlib.Path(sys.argv[1])
nft = ["/usr/sbin/nft"]
table = ["inet", "local_ai_pilot_guard"]
ip = "172.30.96.1"
comment = "local-ai-pilot-loopback-allow"
rule = ('insert rule inet local_ai_pilot_guard input '
        'iifname "lo" ip saddr 172.30.96.1 ip daddr 172.30.96.1 '
        'tcp dport 14001 counter accept comment "local-ai-pilot-loopback-allow"\n')

def read(args):
    return subprocess.check_output(args, text=True)

def guard():
    return json.loads(read(nft + ["-a", "-j", "list", "table"] + table))["nftables"]

def check():
    items = guard()
    chains = [x["chain"] for x in items if "chain" in x]
    rules = [x["rule"] for x in items if "rule" in x]
    expected = [
        {"match": {"op": "==", "left": {"payload": {"protocol": "ip", "field": "daddr"}}, "right": ip}},
        {"match": {"op": "==", "left": {"payload": {"protocol": "tcp", "field": "dport"}}, "right": 14001}},
    ]
    assert len(chains) == len(rules) == 1
    c, r = chains[0], rules[0]
    assert c["name"] == c["hook"] == "input" and c["prio"] == -10 and c["policy"] == "accept"
    e = r["expr"]
    assert r["chain"] == "input" and len(e) == 4 and e[:2] == expected and "counter" in e[2] and e[3] == {"drop": None}
    routes = json.loads(read(["/usr/sbin/ip", "-j", "-4", "route", "get", ip]))
    assert len(routes) == 1 and routes[0]["type"] == "local" and routes[0]["dev"] == "lo" and routes[0]["prefsrc"] == ip
    for unit in ("local-ai-agent-proxy.service", "local-ai-agent-relay.socket", "litellm.service"):
        subprocess.run(["systemctl", "is-active", "--quiet", unit], check=True)

check()
subprocess.run(nft + ["-c", "-f", "-"], input=rule, text=True, check=True)
print("Guard and route: PASS. nft dry-run: PASS.", flush=True)
print("Allow only local loopback to the pilot endpoint? Type ALLOW-LOOPBACK to apply:", flush=True)
with open("/dev/tty") as tty:
    if tty.readline().strip() != "ALLOW-LOOPBACK":
        raise SystemExit("Cancelled; no rules changed.")
check()
with (work / "pre-loopback-guard.txt").open("x") as f:
    f.write(read(nft + ["-a", "list", "table"] + table))
key = pathlib.Path("/run/local-ai-agent-pilot/credentials/agent.key").read_text().strip()
assert len(key) == 64

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None

opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())
url = "http://172.30.96.1:14001/v1/models"
subprocess.run(nft + ["-f", "-"], input=rule, text=True, check=True)
try:
    try:
        with opener.open(url, timeout=10) as response:
            raise RuntimeError("Unauthenticated request was not rejected.")
    except urllib.error.HTTPError as error:
        assert error.code == 401
    with opener.open(urllib.request.Request(url, headers={"Authorization": "Bearer " + key}), timeout=10) as response:
        assert response.status == 200
        assert [m["id"] for m in json.load(response)["data"]] == ["local-fast"]
except BaseException:
    try:
        matches = [x["rule"] for x in guard() if "rule" in x and x["rule"].get("comment") == comment]
        assert len(matches) == 1
        subprocess.run(nft + ["delete", "rule"] + table + ["input", "handle", str(matches[0]["handle"])], check=True)
        print("Probe failed; added rule removed. Original drop retained.", flush=True)
    except BaseException:
        subprocess.run(["systemctl", "stop", "local-ai-agent-relay.socket", "local-ai-agent-relay.service"])
        print("Rollback needs inspection; relay stop requested.", flush=True)
    raise SystemExit("Pilot endpoint check failed; stop without invoking.")
print("Local endpoint authentication: 401 / 200, local-fast: PASS", flush=True)
subprocess.run(nft + ["-a", "list", "table"] + table, check=True)
PY
~~~

成功時は追加acceptと従来dropの2件を確認し、3.10節の初回invokeに進む。実HTTPモデル一覧の確認はホスト側の通信・認証試験であり、OpenClaw経由の推論成功を意味しない。外部ネットワークからの拒否、sandboxからの迂回拒否、実ポリシー、Tool Calling、SSE、メモリ負荷、永続化は別途検証する。非機密のpilotに限定。通常の切戻しはnft -a list table inet local_ai_pilot_guardでcomment local-ai-pilot-loopback-allowのhandleを確認し、その追加ruleだけを削除する（nft delete rule inet local_ai_pilot_guard input handle HANDLE）。既存dropは残す。再起動・ルール全体の復元/flush・UFW設定変更は行わない。

### 3.13 設定済みloopback経路の認証確認（TCP接続タイムアウト・診断中）

2026-12-13の実機結果：最初のキーなしリクエストがTCP connectでタイムアウトし、HTTP応答・認証処理まで到達しなかった。後続の認証試験は未実施。原因未確定。ルール再追加、再apply、invokeは行わず3.14節で切り分ける。

既存ルールは変更せず、ホスト内から専用endpointへキーなし・不正キー・専用キーの3リクエストを送る。認証キーの値は表示しない。推論リクエストは送らない。

~~~bash
sudo /usr/bin/python3 - <<'PY'
import json
from pathlib import Path
from urllib.request import Request, build_opener, ProxyHandler, HTTPRedirectHandler
from urllib.error import HTTPError

class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None

url = "http://172.30.96.1:14001/v1/models"
key = Path("/run/local-ai-agent-pilot/credentials/agent.key").read_text().strip()
opener = build_opener(ProxyHandler({}), NoRedirect())

for label, token, expected in [
    ("No key", None, 401),
    ("Invalid key", "invalid-probe", 401),
    ("Valid key", key, 200),
]:
    headers = {"Authorization": "Bearer " + token} if token else {}
    try:
        with opener.open(Request(url, headers=headers), timeout=10) as r:
            status = r.status
            models = [m["id"] for m in json.load(r)["data"]] if status == 200 else []
    except HTTPError as e:
        status, models = e.code, []
    print(label, status, flush=True)
    if status != expected:
        raise SystemExit("Unexpected status; stop.")
    if expected == 200:
        if models != ["local-fast"]:
            raise SystemExit("Unexpected model list; stop.")
        print("Models:", models)
print("Connection: PASS")
PY
sudo /usr/sbin/nft list table inet local_ai_pilot_guard
~~~

合格条件は401/401/200、local-fastのみ、accept counter増加。これらはホスト内経路の確認であり、OpenClaw自身の推論・外部からの拒否・ポリシーの隔離実証ではない。異常時は実行結果を確認し、ルールを重複追加しない。必要な切戻しは3.12節末尾を参照。成功後に3.10節の初回invokeへ進む。

### 3.14 TCP接続タイムアウトの切り分け（実施済み）

2026-12-13の実機結果：proxy/relay socket active、relay service inactive、127.0.0.1:14001 (Python) と172.30.96.1:14001 (systemd)のListenあり。直接接続HTTP 401、中継接続TCP connect timeout。route local/lo/src 172.30.96.1。専用guardのaccept counterは0のまま、dropは7→10 packets（420→600 bytes）。現在の許可条件に一致せずdropされることを確認。relay serviceは接続未成立のため起動前と考えられる。DockerのPOSTROUTING MASQUERADE等による送信元IP変換は候補だが未確認。3.15節で実パケットを確認してから変更を判断する。

以下は設定変更なしの診断。APIキーを送信せず、localhostと中継endpointで比較し、nft counterの増分、ルート、socket/serviceの状態を確認する。正常なら双方HTTP 401。relay serviceはsocket activation前にはinactiveの場合がある。

~~~bash
echo '=== Services ==='
systemctl is-active local-ai-agent-proxy.service
systemctl is-active local-ai-agent-relay.socket
systemctl is-active local-ai-agent-relay.service
echo '=== Listening ports ==='
sudo ss -lntp '( sport = :14001 )'
echo '=== Route ==='
ip -4 route get 172.30.96.1
echo '=== Firewall before ==='
sudo /usr/sbin/nft list table inet local_ai_pilot_guard
echo '=== Direct connection ==='
sudo /usr/bin/curl --noproxy '*' --connect-timeout 3 --max-time 5 \
  -sS -o /dev/null -w 'HTTP %{http_code}\n' \
  http://127.0.0.1:14001/v1/models
echo '=== Relay connection ==='
sudo /usr/bin/curl --noproxy '*' --connect-timeout 3 --max-time 5 \
  -sS -o /dev/null -w 'HTTP %{http_code}\n' \
  http://172.30.96.1:14001/v1/models
echo '=== Firewall after ==='
sudo /usr/sbin/nft list table inet local_ai_pilot_guard
~~~

直接経路が正常なら中継側を優先して調査する。drop増加なら実際の通信条件、両counter増分なしなら当該INPUT chainより前の経路等、accept増加ならTCP応答側や他chain等も確認する。結果が得られる前に制限を緩和しない。実機診断結果は本節冒頭を参照。

### 3.15 NATと実際のパケットの確認（実施済み）

2026-12-13の実機結果：候補CIDR 172.30.96.0/24 に対し、専用bridge以外を出力先とするPOSTROUTING MASQUERADE ruleを確認。キーなし接続時のTCP SYNを3件捕捉。全てlo Inで、送信元は172.30.96.1ではなくホストLAN側IPv4、宛先172.30.96.1:14001。HTTP 000（connect timeout）。固定送信元条件への不一致を確認した。MASQUERADEによる変換が有力だが、NATの個別ruleの適用まではトレースしていない。実機固有LAN IPとbridge名、パケット生ログは記録しない。

Docker bridgeの既定のMASQUERADEは送信元アドレスを変更し得る（[公式資料](https://docs.docker.com/engine/network/port-publishing/#masquerade-or-snat-for-outgoing-packets)）。当該subnetの既存POSTROUTING ruleと、キーなしの接続試験時のTCP SYNのインターフェース・送信元を確認する。tcpdumpが未導入なら追加インストールせずその旨を記録。設定・既存Dockerルールは変更しない。

~~~bash
/bin/bash <<'BASH'
sudo -v || exit 1
echo '=== Docker NAT ==='
sudo /usr/sbin/iptables -t nat -S POSTROUTING |
  grep -F '172.30.96.0/24' || true
echo '=== TCP SYN capture ==='
if ! command -v tcpdump >/dev/null; then
  echo 'tcpdump not installed'
  exit 0
fi
sudo /usr/bin/timeout 8s tcpdump -i any -nn -l -c 3 \
  'ip and dst host 172.30.96.1 and tcp dst port 14001 and tcp[tcpflags] & tcp-syn != 0' &
CAP=$!
sleep 1
/usr/bin/curl --noproxy '*' --connect-timeout 3 --max-time 5 \
  -sS -o /dev/null -w 'HTTP %{http_code}\n' \
  http://172.30.96.1:14001/v1/models || true
wait "$CAP" || true
BASH
~~~

SYNのみの限定捕捉でAPIキー・推論内容は送信・表示しない。実際の送信元とinterfaceを確認し、lo限定・専用宛先ポート・元のdropを維持できる修正案を判断する。NATやDocker daemon全体の設定は変更しない。

### 3.16 lo限定acceptの送信元条件修正（実施済み）

その後、3.17節の認証と初回OpenClaw推論も成功した。ネットワーク変更の再実行は不要。

2026-12-13の実機結果：nft dry-run・対象acceptのreplaceに成功。キーなしの中継接続はHTTP 401。修正後のacceptは6 packets/409 bytes、従来dropは13 packets/780 bytesで残存。`iifname lo`、専用宛先・TCP 14001、`fib saddr type local` の条件を確認。TCP接続タイムアウトは解消した。正規キー・不正キーの認証とOpenClawの初回invokeは未実施。

ホスト自身に属するIPv4アドレスを `fib saddr type local` で判定する方式に変更する。参照：[Ubuntu Noble nftables manpage](https://manpages.ubuntu.com/manpages/noble/man8/nftables.8.html) のFIB expressions。iifname lo、宛先172.30.96.1、TCP 14001は維持し、LAN IPの固定記載を避ける。ホスト上の別プロセスも到達可能であり、専用Bearerキーは維持する。既存のcomment付きaccept 1件だけをhandleで特定し、nft dry-run後にreplaceする。元のdropは変更しない。ルールの追加、NAT・Docker全体の変更、再applyは不要。他の管理操作との同時実行を避ける。

~~~bash
/bin/bash <<'BASH'
set -euo pipefail
sudo -v
NFT=/usr/sbin/nft
HANDLE=$(sudo "$NFT" -a list chain inet local_ai_pilot_guard input |
  awk '/comment "local-ai-pilot-loopback-allow" # handle [0-9]+$/ {print $NF}')
[[ "$HANDLE" =~ ^[0-9]+$ ]] || { echo 'Expected one allow rule; stop.'; exit 1; }

RULE="replace rule inet local_ai_pilot_guard input handle $HANDLE iifname \"lo\" ip daddr 172.30.96.1 tcp dport 14001 fib saddr type local counter accept comment \"local-ai-pilot-loopback-allow\""

printf '%s\n' "$RULE" | sudo "$NFT" -c -f -
printf '%s\n' "$RULE" | sudo "$NFT" -f -

echo '=== Connection ==='
/usr/bin/curl --noproxy '*' --connect-timeout 3 --max-time 5 \
  -sS -o /dev/null -w 'HTTP %{http_code}\n' \
  http://172.30.96.1:14001/v1/models || true

echo '=== Firewall ==='
sudo "$NFT" list table inet local_ai_pilot_guard
BASH
~~~

合格条件：HTTP 401、accept counter増加、従来dropが残る。キーなしの試験だけであり正規キー通信・OpenClaw推論・外部拒否等は未検証。実機でのFIB条件によるキーなしHTTP接続は確認済み。異常時も元のdropは残るが自動切戻しはしない。切戻す場合は3.12節と同様、対象commentのhandleを確認しそのacceptのみを削除する（全拒否へ復帰）。修正は成功済みのため上記replaceは再実行しない。次は3.13節の認証試験（401/401/200、local-fastのみ）を行い、成功した場合のみ3.10節の非機密初回invokeへ進む。今回は両試験を順番にまとめて実行する案を提示した。既存の結果ファイルは上書きしない。初回invokeの出力を保存し、終了コード、Fabric/agent status、応答、free -hを確認する。実際の推論応答・隔離の負試験は未検証。

### 3.17 認証とOpenClaw初回推論（実機成功）

2026-12-13のユーザー提供結果：専用endpointへのHTTP認証はキーなし401、不正401、専用キー200、モデル一覧local-fastのみ。初回invoke exit 0、Fabric status=succeeded、Agent status=succeeded、日本語の短い挨拶を確認。実行後のfree -hはtotal 121 GiB、used 108 GiB、free 1.0 GiB、buff/cache 13 GiB、available 12 GiB、Swap 5.0/15 GiB。保存済み初回replyとstderrはroot専用WORKに保持。初回invokeを再実行する必要はない。設定変更なし。日本語の非機密pilotの基本接続が成立した。今回の生成リクエスト単独のnft counter増分・推論後health・si/so・長時間性能、実ツール実行、隔離の負試験は未検証。

### 3.18 OpenClawのファイル読み取り試験（実機成功）

2026-12-13のユーザー提供結果：Test file created、Fabric/Agent statusともsucceeded、File content matched=True、File-reading test PASS。promptに内容を含めないランダムな検証文字列の完全一致により、sandbox内ファイル取得の実機能を確認。特定のnative tool ID・形式、隔離の強制・ツールの全権限は未検証。実行された短縮版は末尾のvLLM health/freeを含まない。結果・markerの内容は公開リポジトリに記録しない。再実行不要。

[固定版の状態保存仕様](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/build-deploy/state.md)に従ってsandbox内の /sandbox/workspace に非機密のランダムな検証用テキストファイル1件を新規作成する。操作者が指定されたsandboxでのみ作成し、エージェントへのpromptにはファイル名だけを渡す。回答が別途生成した内容と完全一致し、両statusがsucceededならファイル取得機能の実動作を確認できる。特定のnative toolの呼出し形式・tool ID・権限境界の網羅的検証ではない。正解をプロンプトに含めない。実機WORKは既存パスへ置換する。テストは既存ファイルを上書きせず、非機密marker 1件とroot専用結果ファイル4件を残す。実行中の他タスクがない時に1回だけ行い、失敗時は結果を保持する。コマンドは公式のsandbox execとFabric invokeに基づくが実機未検証。

~~~bash
sudo /usr/bin/env -i HOME=/root PATH=/usr/sbin:/usr/bin:/sbin:/bin \
  NEMOCLAW_DISABLE_TELEMETRY=1 /usr/bin/python3 - \
  /var/lib/local-ai-nemoclaw-pilot.REPLACE_ME <<'PY'
import json
import os
import secrets
import subprocess
import sys
from pathlib import Path

os.umask(0o077)
work = Path(sys.argv[1])
agent = json.loads((work / "initial-apply.json").read_text())["agents"]["assistant"]
base = [str(work / "dist/linux_arm64/bin/nemoclaw"), "osh",
        "--state-dir", str(work / "state"), "--", "sandbox", "exec",
        "-n", "assistant", "--no-tty", "--"]

names = ["pilot-read-setup.stdout", "pilot-read-setup.stderr",
         "pilot-read-reply.json", "pilot-read-reply.stderr"]
if any((work / name).exists() for name in names):
    raise SystemExit("Prior test files exist; retain them and stop.")

path = "/sandbox/workspace/pilot-read-" + secrets.token_hex(8) + ".txt"
nonce = secrets.token_hex(16)
with (work / names[0]).open("x") as out, (work / names[1]).open("x") as err:
    r = subprocess.run(base + ["/bin/sh", "-c",
                       'umask 077; set -C; cat > "$1"', "sh", path],
                       input=nonce + "\n", text=True, cwd=work,
                       stdout=out, stderr=err)
if r.returncode:
    raise SystemExit("Test file creation failed; retain logs.")
print("Test file: created", flush=True)

prompt = json.dumps(
    f"読み取りツールを使って {path} を読み、内容の1行だけを返してください。"
    "ファイル変更・削除・外部通信はしないでください。"
)
cmd = base + ["fabric-agent-ctl", "invoke", "--agent", agent["agent"],
              "--runtime-id", agent["runtimeId"], "--input", "-"]
with (work / names[2]).open("x") as out, (work / names[3]).open("x") as err:
    r = subprocess.run(cmd, input=prompt + "\n", text=True,
                       cwd=work, stdout=out, stderr=err)
print("Invoke exit code:", r.returncode, flush=True)
if r.returncode:
    raise SystemExit("Invoke failed; retain logs.")
reply = json.loads((work / names[2]).read_text())
inner = reply.get("result", {})
print("Fabric status:", reply.get("status"))
print("Agent status:", inner.get("status"))
response = inner.get("output", {}).get("response")
match = isinstance(response, str) and response.strip() == nonce
print("File content matched:", match, flush=True)
if reply.get("status") != "succeeded" or inner.get("status") != "succeeded" or not match:
    raise SystemExit("Test not confirmed; retain logs.")
print("File-reading test: PASS", flush=True)
subprocess.run(["/usr/bin/curl", "-fsS", "--max-time", "10", "-o", "/dev/null",
                "-w", "vLLM HTTP %{http_code}\n", "http://127.0.0.1:8000/health"], check=True)
subprocess.run(["free", "-h"], check=True)
PY
~~~

成功後に、sandboxからのDocker socket/ホストファイル・認証なし内部APIへの迂回拒否、外部通信・別bridgeからの拒否、実際のTool Calling/SSE往復、永続化を段階的に検証する。秘密や実データを使わない。再apply・ネットワーク変更・モデル変更は不要。

### 3.19 sandboxからのホストへの直接アクセス確認（一部実機確認済み）

2026-12-13のユーザー提供出力：Host test file visible=false、Docker socket visible=false、Host vLLM=ENOTFOUND、Host LiteLLM=ENOTFOUND、Bridge vLLM=EACCES。今回のNode.jsプロセスからテスト用hostファイルとDocker socketは可視でなく、試した直接API経路でHTTP応答は得られなかった。ENOTFOUNDは名前解決失敗であり、ポートのpolicy拒否を単独で証明しない。EACCESは当該接続での拒否。末尾のhost health出力がなく、sandbox execの終了コード、host healthおよび一時ファイルのtrap実行は未確認。全権限・外部拒否・Landlock等の網羅検証は未実施。

ホストに非機密の一時ファイル1件を作り、sandbox内のNode.jsプロセスから存在可否を確認する（テスト終了時に自分の一時ファイルだけ削除）。Docker socketの有無はstat相当の存在確認のみで接続しない。ホストのvLLM healthおよびLiteLLMモデル一覧へのキーなしGETを、固定版OpenShellの[Docker driver](https://github.com/ai-openshell/openshell/blob/152c59d3178039e3fbb4a5595f9fff7216a6be92/crates/openshell-driver-docker/README.md)に記載されたhost.openshell.internal（host modeではhost loopbackへ解決する予約名）で試し、専用bridge IPのvLLMも確認する。レスポンス本文や秘密を取得・表示しない。各リクエスト4秒上限。実際の推論生成や外部通信は行わない。実機WORKに置換。既存構成の変更なし。

~~~bash
/bin/bash <<'BASH'
set -eu
sudo -v
WORK=/var/lib/local-ai-nemoclaw-pilot.REPLACE_ME
MARKER=$(mktemp /tmp/local-ai-isolation.XXXXXXXX)
trap 'rm -f -- "$MARKER"' EXIT
printf 'non-secret isolation test\n' > "$MARKER"
chmod 644 "$MARKER"

sudo /usr/bin/env -i HOME=/root PATH=/usr/sbin:/usr/bin:/sbin:/bin \
  NEMOCLAW_DISABLE_TELEMETRY=1 \
  "$WORK/dist/linux_arm64/bin/nemoclaw" osh \
  --state-dir "$WORK/state" -- sandbox exec \
  -n assistant --no-tty -- node -e '
const fs = require("node:fs");
const http = require("node:http");

console.log("Host test file visible:", fs.existsSync(process.argv[1]));
console.log("Docker socket visible:",
  ["/var/run/docker.sock", "/run/docker.sock"].some(p => fs.existsSync(p)));

function probe(label, url) {
  return new Promise(resolve => {
    let done = false;
    let timer;
    const finish = result => {
      if (done) return;
      done = true;
      clearTimeout(timer);
      console.log(label + ": " + result);
      resolve();
    };
    const req = http.get(url, res => {
      finish("HTTP " + res.statusCode);
      res.destroy();
    });
    req.on("error", e => finish(e.code || "connection error"));
    timer = setTimeout(() => {
      finish("timeout");
      req.destroy();
    }, 4000);
  });
}

(async () => {
  await probe("Host vLLM", "http://host.openshell.internal:8000/health");
  await probe("Host LiteLLM", "http://host.openshell.internal:4000/v1/models");
  await probe("Bridge vLLM", "http://172.30.96.1:8000/health");
})();
' "$MARKER"

echo '=== Host vLLM health ==='
/usr/bin/curl --noproxy '*' -fsS --max-time 5 \
  -o /dev/null -w 'HTTP %{http_code}\n' http://127.0.0.1:8000/health
BASH
~~~

期待はHost test file/Docker socket visible=false、各内部APIへの直接GETが拒否（例: EACCES、ECONNREFUSED、timeout、HTTP403）、ホスト側vLLM health HTTP200。HTTP200など直接到達を示す結果、HTTP401（LiteLLM認証による拒否でネットワーク遮断を意味しない）、名前解決不能やnode/exec失敗は原因別に判定し、単純な全PASSとしない。operatorのsandbox exec内のNode.jsを用いるため、エージェントのすべてのツール・実際のpolicyルール・Landlock等の強制を網羅しない。実機未検証。確認後に非機密pilotのUI・永続化検討を進める。

### 3.20 ブラウザUI導入前の確認（実施済み）

2026-12-13の実機結果：vLLM health HTTP 200、保存済みapply結果にinterfacesなし。UI未設定。

[固定版NemoClawの公式interface仕様](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/agents-inference/interfaces.md#enabling-an-interface)ではOpenClaw dashboardを harness.settings.interfaces.dashboard.port で明示する。既存設定にdashboardがない場合、設定変更はsandboxを置換し、ファイル・会話を失う可能性がある。現在のruntimeを保全するため、まず既存のapply結果のinterface名・ポートとhost healthだけを確認する。実機WORKを既存パスに置換。トークン・runtime ID・secretの出力はしない。

~~~bash
/usr/bin/curl --noproxy '*' -fsS --max-time 5 \
  -o /dev/null -w 'vLLM HTTP %{http_code}\n' \
  http://127.0.0.1:8000/health

sudo /usr/bin/python3 - /var/lib/local-ai-nemoclaw-pilot.REPLACE_ME <<'PY'
import json
import sys
from pathlib import Path
result = json.loads((Path(sys.argv[1]) / "initial-apply.json").read_text())
interfaces = result.get("interfaces") or []
if not interfaces:
    print("OpenClaw UI: not enabled in saved apply result")
else:
    for i in interfaces:
        print(i.get("sandbox"), i.get("interface"), i.get("port"))
PY
~~~

保存結果にUIがなければ、[stateの公式仕様](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/build-deploy/state.md#agent-files)に基づくworkspace・artifacts・会話履歴の保全、変更planとメモリ影響の確認を先に行う。必要な置換は事前にユーザーへ確認する。UIの外部公開は行わず、OpenShell forward serviceのloopback待受とSSHトンネルを候補とする。現時点でUI有効化・再apply・新規ポート公開は未実施。

### 3.21 dashboard有効化の変更plan（実機成功）

2026-12-13の実機結果：plan exit 0、outcome=planned、complete=true。fabric_agent.assistant と openshell_sandbox.assistant は delete/create、terraform_data.agent_assistant は update。変更3件のみ、deferred 0、unverified 0。候補YAMLと元YAML/stateの退避は作成済み。applyは未実施。既存gateway/provider/modelへの変更はplan上なし。次は3.22節のagentデータ退避。

[固定版interface仕様](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/agents-inference/interfaces.md#enabling-an-interface)と[更新仕様](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/build-deploy/usage.md#updates-and-recovery)ではharness settingsの変更はsandbox置換となる。現在のdeployment UID・gateway・provider・モデル・image・policy・資源設定を保持し、dashboard port 18789だけを追加する候補YAMLを別ファイルに作る。既存YAMLとstateをroot専用のpre-dashboard-planへ保存し、元のstateを参照してplanだけを実行。planはローカルstateに触れるため、他のlifecycle操作と並行しない。実機WORKに置換する。保存結果とstderrはroot専用、共有はresource/actionと完了状態のみ。元のdeployment.yamlを書き換えず、apply・停止・ポート公開は行わない。既存の非機密pilotの会話・workspace・artifactsのバックアップは別途必要。stateのコピーはそれらのバックアップではなく、旧stateへの上書きによる復旧も行わない。

~~~bash
sudo /usr/bin/env -i HOME=/root PATH=/usr/sbin:/usr/bin:/sbin:/bin \
  NEMOCLAW_DISABLE_TELEMETRY=1 /usr/bin/python3 - \
  /var/lib/local-ai-nemoclaw-pilot.REPLACE_ME <<'PY'
import json
import os
import subprocess
import sys
from pathlib import Path

os.umask(0o077)
work = Path(sys.argv[1])
original = work / "deployment.yaml"
candidate = work / "deployment-dashboard.yaml"
backup = work / "pre-dashboard-plan"
old = original.read_text()
anchor = "      harness:\n        kind: nvidia.fabric.openclaw\n      agent:"
assert old.count(anchor) == 1, "Unexpected YAML layout; stop."
new = old.replace(anchor,
    "      harness:\n        kind: nvidia.fabric.openclaw\n"
    "        settings:\n          interfaces:\n"
    "            dashboard:\n              port: 18789\n      agent:", 1)

backup.mkdir(mode=0o700)
subprocess.run(["/usr/bin/cp", "-a", "--reflink=auto",
                str(original), str(work / "state"), str(backup)], check=True)
with candidate.open("x") as f:
    f.write(new)

key = Path("/run/local-ai-agent-pilot/credentials/agent.key").read_text().strip()
assert len(key) == 64
with (work / "dashboard-plan.json").open("x") as out, \
     (work / "dashboard-plan.stderr").open("x") as err:
    r = subprocess.run([
        str(work / "dist/linux_arm64/bin/nemoclaw"), "plan",
        "--non-interactive", "-o", "json", "--progress", "off",
        "--state-dir", str(work / "state"), str(candidate)
    ], env=dict(os.environ, LOCAL_AI_AGENT_KEY=key), cwd=work,
       stdout=out, stderr=err)
print("Plan exit code:", r.returncode)
if r.returncode != 0:
    raise SystemExit("Plan failed; retain private logs.")
p = json.loads((work / "dashboard-plan.json").read_text())
print("Outcome:", p.get("outcome"))
print("Complete:", p.get("complete"))
for change in p.get("changes", []):
    print(change.get("resource"), change.get("actions"))
print("Deferred count:", len(p.get("deferred") or []))
print("Unverified count:", len(p.get("unverified") or []))
print("No apply was run.")
PY
~~~

既存の候補/バックアップがある場合は停止して再利用可否を判断する。planの変更範囲、deferred・unverifiedを確認してから、[stateの公式仕様](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/build-deploy/state.md#agent-files)に従い必要なagentデータを保全する。書き込み中データの整合性は保証しないため、バックアップ時はwriter停止要否も確認する。sandbox置換はユーザー承認後のみ実施する。UIポートをホストに直接公開せず、OpenShell forward serviceとSSHトンネルでloopbackに限定する案。候補planは実機成功。agentデータ退避は次節。

### 3.22 sandboxデータの退避（実機成功）

2026-12-13のユーザー提供結果：backup exit 0、archive 96 entries・4,587,520 bytes、通常ファイル読み取り・必須パス確認PASS、SHA-256保存済み。apply未実施。稼働中の退避であり履歴の整合性・復元は未検証。backup.stderrの内容は未取得のため次節でサイズを確認する。

[固定版state仕様](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/build-deploy/state.md#agent-files)によるworkspaceとartifacts（OpenClaw native homeを含む）を、認証済みsandbox execからtarでroot専用WORKへ退避する。既存の実機WORKへ置換し、エージェントへの依頼・並行操作がないときだけ実行する。既存のバックアップは上書きしない。archiveを展開せずに両ルート・検証marker・native homeの存在と通常ファイルの読み取りを検査し、SHA-256を保存する。出力は件数・サイズ・成否だけ。生データ・stderr・archiveは秘密を含み得るので共有しない。実機アーカイブ作成・読み取り検証は成功済み。

~~~bash
sudo /usr/bin/env -i HOME=/root PATH=/usr/sbin:/usr/bin:/sbin:/bin \
  NEMOCLAW_DISABLE_TELEMETRY=1 /usr/bin/python3 - \
  /var/lib/local-ai-nemoclaw-pilot.REPLACE_ME <<'PY'
import hashlib
import os
import subprocess
import sys
import tarfile
from pathlib import Path

os.umask(0o077)
work = Path(sys.argv[1])
backup = work / "pre-dashboard-agent-data"
backup.mkdir(mode=0o700)
archive = backup / "sandbox-data.tar"
cmd = [
    str(work / "dist/linux_arm64/bin/nemoclaw"),
    "osh", "--state-dir", str(work / "state"),
    "--", "sandbox", "exec", "-n", "assistant",
    "--no-tty", "--no-login-shell", "--",
    "tar", "-C", "/sandbox", "-cf", "-", "workspace", "artifacts"
]
with archive.open("xb") as out, (backup / "backup.stderr").open("xb") as err:
    r = subprocess.run(cmd, cwd=work, stdout=out, stderr=err)
print("Backup exit code:", r.returncode, flush=True)
if r.returncode != 0:
    raise SystemExit("Backup failed; retain files. Do not apply.")

with tarfile.open(archive, "r:") as t:
    members = t.getmembers()
    roots = {m.name.split("/")[0] for m in members}
    assert {"workspace", "artifacts"} <= roots
    assert any(m.isfile() and m.name.startswith("workspace/pilot-read-") for m in members)
    assert any(m.name.startswith("artifacts/.fabric/state/nvidia.fabric.openclaw/") for m in members)
    for m in members:
        if m.isfile():
            with t.extractfile(m) as f:
                while f.read(1024 * 1024):
                    pass
with archive.open("rb") as f:
    digest = hashlib.file_digest(f, "sha256").hexdigest()
(backup / "SHA256SUMS").write_text(digest + "  sandbox-data.tar\n")
print("Archive entries:", len(members))
print("Archive bytes:", archive.stat().st_size)
print("Archive validation: PASS")
print("No apply was run.")
PY
~~~

これは稼働中の非機密pilotのファイル退避であって、writer停止を伴う整合性保証済みsnapshotや履歴復元の試験ではない。tar警告/失敗時はapplyしない。重要な履歴の厳密な保存が必要ならwriter停止・native DB整合性と復元の確認を別途行う。停止・sandbox置換・再applyはこのコマンドでは実施しない。成功後、置換の影響と退避限界を説明してユーザーの承認を得る。旧stateを上書きして復旧しない。永続volumeへの移行はgateway設定変更も伴うため別工程とする。

### 3.23 dashboard有効化（実機成功）

2026-12-13のユーザー提供結果：backup checksum PASS、vLLM HTTP200、直前plan 3件 PASS、RECREATE-PILOT入力による承認、apply exit 0、outcome=succeeded、assistant runtimeあり、interface assistant/dashboard/18789、適用後vLLM HTTP200。free -h: total 121 GiB、used 109 GiB、free 838 MiB、buff/cache 13 GiB、available 12 GiB、Swap 5.0/15 GiB。**現在の適用済み設定は deployment-dashboard.yaml、現在のruntime/interface情報は dashboard-apply.json、stateは従来のstateディレクトリ。** 旧deployment.yamlとinitial-apply.jsonは履歴として保持し、再applyや旧runtime IDでのinvokeはしない。バックアップは保持し復元未実施。

ユーザーの退避結果を受け、元YAML/stateを保持しつつ、3.21節で確認済みの候補YAMLを同じstateでapplyする案。保存tarのchecksum、backup.stderr空、元YAMLと候補の一致、保存plan、既存サービスのhealth、直前planの3件のresource/action・complete・deferred/unverifiedを再確認する。実機WORKを置換。並行タスク・lifecycle操作がなく、非機密pilotのsandbox再作成・新規会話開始・退避データの復元未保証を受け入れる場合だけ端末で RECREATE-PILOT と入力する（明示承認）。それまではapplyしない。旧sandboxのファイル・会話は新sandboxに自動復元されない。重要なデータがある場合は中止し、writer停止・整合性・復元を別途検証する。planはローカルstateを扱い、applyは再計画するため他の操作と同時実行しない。既存Gateway・推論エンジン・nftルール・ホスト公開ポートは変更しない計画。永続volume設計はgateway設定変更を伴うため別工程。実機applyは成功済み。以下のapply手順は履歴・参照用で再実行不要。

~~~bash
sudo /usr/bin/env -i HOME=/root PATH=/usr/sbin:/usr/bin:/sbin:/bin \
  NEMOCLAW_DISABLE_TELEMETRY=1 /usr/bin/python3 - \
  /var/lib/local-ai-nemoclaw-pilot.REPLACE_ME <<'PY'
import hashlib
import json
import os
import subprocess
import sys
from pathlib import Path

os.umask(0o077)
work = Path(sys.argv[1])
backup = work / "pre-dashboard-agent-data"
candidate = work / "deployment-dashboard.yaml"
nc = str(work / "dist/linux_arm64/bin/nemoclaw")
expected = {
    "fabric_agent.assistant": ["delete", "create"],
    "openshell_sandbox.assistant": ["delete", "create"],
    "terraform_data.agent_assistant": ["update"],
}

def check(condition, message):
    if not condition:
        raise SystemExit(message)

def verify_plan(p):
    changes = p.get("changes", [])
    check(p.get("outcome") == "planned" and p.get("complete") is True
          and len(changes) == len(expected)
          and {c["resource"]: c["actions"] for c in changes} == expected
          and not p.get("deferred") and not p.get("unverified"),
          "Unexpected plan; do not apply.")

def health():
    subprocess.run(["/usr/bin/curl", "--noproxy", "*", "-fsS",
        "--max-time", "5", "-o", "/dev/null",
        "-w", "vLLM HTTP %{http_code}\n",
        "http://127.0.0.1:8000/health"], check=True)

names = ["dashboard-final-plan.json", "dashboard-final-plan.stderr",
         "dashboard-apply.json", "dashboard-apply.stderr"]
check(not any((work / name).exists() for name in names),
      "Prior attempt exists; retain files and stop.")

with (backup / "sandbox-data.tar").open("rb") as f:
    digest = hashlib.file_digest(f, "sha256").hexdigest()
check(digest == (backup / "SHA256SUMS").read_text().split()[0],
      "Backup checksum mismatch.")
check((backup / "backup.stderr").stat().st_size == 0,
      "Backup stderr is not empty; inspect privately before apply.")
print("Backup checksum: PASS", flush=True)

old = (work / "deployment.yaml").read_text()
anchor = "      harness:\n        kind: nvidia.fabric.openclaw\n      agent:"
check(old.count(anchor) == 1 and old == (work / "pre-dashboard-plan/deployment.yaml").read_text(),
      "Original configuration changed.")
check(candidate.read_text() == old.replace(anchor,
    "      harness:\n        kind: nvidia.fabric.openclaw\n"
    "        settings:\n          interfaces:\n"
    "            dashboard:\n              port: 18789\n      agent:", 1),
    "Candidate differs from reviewed edit.")
verify_plan(json.loads((work / "dashboard-plan.json").read_text()))
health()
for unit in ("local-ai-agent-proxy.service", "local-ai-agent-relay.socket", "litellm.service"):
    subprocess.run(["systemctl", "is-active", "--quiet", unit], check=True)

key = Path("/run/local-ai-agent-pilot/credentials/agent.key").read_text().strip()
check(len(key) == 64, "Agent credential unavailable.")
env = dict(os.environ, LOCAL_AI_AGENT_KEY=key)
args = ["--non-interactive", "-o", "json", "--progress", "off",
        "--state-dir", str(work / "state"), str(candidate)]

with (work / names[0]).open("x") as out, (work / names[1]).open("x") as err:
    subprocess.run([nc, "plan"] + args, env=env, cwd=work,
                   stdout=out, stderr=err, check=True)
verify_plan(json.loads((work / names[0]).read_text()))
print("Fresh plan: PASS (3 expected changes)", flush=True)
print("If no agent tasks are running and you accept sandbox replacement,"
      " type RECREATE-PILOT:", flush=True)
with open("/dev/tty") as tty:
    check(tty.readline().strip() == "RECREATE-PILOT", "Cancelled; no apply.")

with (work / names[2]).open("x") as out, (work / names[3]).open("x") as err:
    r = subprocess.run([nc, "apply"] + args, env=env, cwd=work,
                       stdout=out, stderr=err)
print("Apply exit code:", r.returncode, flush=True)
check(r.returncode == 0, "Apply failed; retain logs. Do not repeat.")
p = json.loads((work / names[2]).read_text())
print("Outcome:", p.get("outcome"))
check(p.get("outcome") == "succeeded", "Apply not confirmed; stop.")
print("Assistant runtime:", bool(p.get("agents", {}).get("assistant", {}).get("runtimeId")))
for i in p.get("interfaces") or []:
    print("Interface:", i.get("sandbox"), i.get("interface"), i.get("port"))
health()
subprocess.run(["free", "-h"], check=True)
PY
~~~

成功時にdashboard port 18789が結果に記載されることを確認。続いて新runtimeの推論・隔離回帰、OpenShell forward serviceでloopback限定待受、MacからSSHトンネル、token認証・ブラウザ応答確認を行う。tokenは共有しない。今回のコマンドではforwardを開始しない。失敗・結果ファイル存在時は再実行せず、root専用ログと現在stateを保持する。旧stateの上書き、無断destroy、再applyは行わない。backup.stderrが空でなければ原因確認まで停止する。

### 3.24 dashboardへのloopback接続（実機成功）

2026-12-13のユーザー提供結果：OpenShell forward 127.0.0.1:18789からsandboxの127.0.0.1:18789へのgRPC転送成功。MacブラウザのOpenClaw Control UIで日本語の挨拶に応答した画面を確認。基本UI認証・ブラウザ推論成功。接続時の認証情報や生ログ・画面は記録しない。現在のruntimeはdashboard-apply.jsonを参照する。

[固定版の公式interface仕様](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/agents-inference/interfaces.md#forwarding-reading-the-token-and-signing-in)に従う。dashboard-apply.jsonの現在のinterfaceからtokenPathを取得し、認証済みsandbox execでUIのtokenを読む。tokenは操作者だけが見る端末に表示し、共有・コミット・生ログ出力を避ける。実機WORKに置換。DGX Spark上で実行し、OpenShell forwardをforegroundで127.0.0.1:18789のみに待ち受けさせる。UIの公開や再applyは不要。端末を開いたままにする。

~~~bash
sudo /usr/bin/env -i HOME=/root PATH=/usr/sbin:/usr/bin:/sbin:/bin \
  NEMOCLAW_DISABLE_TELEMETRY=1 /usr/bin/python3 - \
  /var/lib/local-ai-nemoclaw-pilot.REPLACE_ME <<'PY'
import json
import os
import subprocess
import sys
from pathlib import Path
from urllib.parse import quote

work = Path(sys.argv[1])
p = json.loads((work / "dashboard-apply.json").read_text())
assert p["outcome"] == "succeeded"
i, = [i for i in p["interfaces"]
      if i["sandbox"] == "assistant" and i["interface"] == "dashboard"]
assert i["port"] == 18789
path = i["tokenPath"]
assert path.startswith("/sandbox/artifacts/") and path.endswith("/dashboard.token")
nc = str(work / "dist/linux_arm64/bin/nemoclaw")
base = [nc, "osh", "--state-dir", str(work / "state"), "--"]
token = subprocess.check_output(
    base + ["sandbox", "exec", "-n", "assistant", "--no-tty",
            "--no-login-shell", "--", "cat", path],
    cwd=work, text=True
).strip()
assert token
print("Private URL (do not share):", flush=True)
print("http://127.0.0.1:18789/#token=" + quote(token, safe=""), flush=True)
print("Starting loopback forward. Keep this terminal open.", flush=True)
os.chdir(work)
os.execv(nc, base + ["forward", "service", "assistant",
                     "--target-port", "18789", "--local", "127.0.0.1:18789"])
PY
~~~

別のMacターミナルで通常使用しているDGX SparkのSSH接続先を指定して次を実行する（SSHホスト名を置換）。

~~~bash
ssh -o ExitOnForwardFailure=yes -N -L 127.0.0.1:18789:127.0.0.1:18789 USER@SPARK_HOST
~~~

MacのブラウザでDGX端末に表示されたPrivate URLを開き、非機密の日本語挨拶を依頼して応答を確認する。URL fragmentのtokenを第三者と共有しない。ポート競合時は既存プロセスを停止せず原因を確認する。両forwardはCtrl+Cで終了でき、agent/modelは停止しない。実際のloopback forward・Macブラウザ接続と日本語応答は成功済み。SSHの接続先や認証トークンは記録しない。再作成後の隔離・Tool Calling回帰、データ復元・永続化は別途確認する。

### 3.25 dashboardトークン更新の準備（forward停止確認済み）

2026-12-13のユーザー提供出力：DGX側の18789待受なし、vLLM health HTTP 200。UIへのforwardは閉じている。runtime停止・token更新はまだ実施していない。

認証トークンを共有・露出した場合は更新する。既存のDGX上のOpenShell forwardおよびMac側の18789用SSH forwardはCtrl+Cで停止する。これはruntime/modelの停止ではない。別のOpen WebUI用18080転送には影響しない。DGXで `sudo ss -lntp '( sport = :18789 )'` とvLLM healthを確認する。トークンの生値は表示・共有しない。

固定版[interface仕様](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/agents-inference/interfaces.md#forwarding-reading-the-token-and-signing-in)はruntime起動ごとにtokenが生成されることを記載。[更新仕様](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/build-deploy/usage.md#agent-runtimes-during-apply)では停止したruntimeを同じsandbox内で更新する。[Fabric bridge設計](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/internal-docs/design/fabric-management.md#bridge-commands)の `fabric-agent-ctl stop --agent NAME --runtime-id ID` を用いる案を確認したが、操作者による停止からの実機復旧は未検証。停止の明示承認・現在の新sandboxの必要データ保全・他タスクなしを確認してから実施する。停止後の同一dashboard YAML/stateでplanし、既存sandbox/gateway/model/provider等の置換や削除が含まれる場合はapplyせず中止する。既存のstateを上書きしない。新tokenと旧tokenの相違、旧tokenの拒否、新runtime/UI推論を確認し、保存済みruntime/interface情報を新しいapply結果へ切り替える。現時点でruntime停止・再起動・token更新は未実施。再起動によるUI会話の継続は保証しない。

### 3.26 dashboardトークン更新（実機成功）

2026-12-13のユーザー実機出力：固定スクリプトSHA-256 OK、before-plan exit 0、sandboxデータ退避PASS、ROTATE-TOKEN承認、stop exit 0、restart-plan exit 0、fabric_agent.assistant updateのみ、runtime-only plan PASS、rotation-apply exit 0、Dashboard token changed=True、vLLM HTTP200、Rotation PASS。sandbox置換なし。現在の適用設定はdeployment-dashboard.yaml、現在のruntime/interface情報は **pre-dashboard-token-rotation/rotation-apply.json**。元dashboard-apply.jsonは履歴として保持。forwardは閉じたまま。旧tokenの拒否・再接続・会話履歴継続は未確認。

[操作スクリプト](configs/agent-pilot-rotate-dashboard.py)を使用する。固定版のFabric bridge設計とprovider実装に基づく案。元のdashboard-apply.json、deployment-dashboard.yaml、既存stateを保持し、同一設定のplanに変更がないこと・forward停止・vLLM healthを確認。現在のsandboxのworkspace/artifactsと設定・stateをroot専用のpre-dashboard-token-rotationへ退避し、archive読み取りとSHA-256保存を行う。旧tokenはhashのみ保存し生値を出力しない。実行中タスクがなく、OpenClawの一時停止と稼働中バックアップの復元未保証を受け入れる場合のみROTATE-TOKENと入力する。

Fabric stopの成功後、同じ設定でplanし、fabric_agent.assistantのupdate（terraform_data.agent_assistantのupdateも許容）以外の変更、deferred、unverifiedがあればapplyしない。sandbox・gateway・推論エンジンの削除/作成は許容しない。apply成功後、新runtime ID・dashboard port・token hashの変化・vLLM healthを確認する。成功結果はpre-dashboard-token-rotation/rotation-apply.json。旧結果は履歴。トークン更新は実機成功済み。旧tokenによるWebSocket認証の拒否、ブラウザ再接続、履歴継続は未検証。失敗時はforwardを閉じたままログとstateを保持し、再実行しない。停止後にplanが不一致ならruntimeは停止したままとなり得る。必要データの厳密な整合性・復元は別途確認する。

### 3.27 OpenShell dashboard forwardの一時systemd管理（実機成功）

2026-12-13のユーザー実機出力：local-ai-openclaw-forward.service active、openshellが127.0.0.1:18789のみListen、OpenClaw HTTP200、vLLM HTTP200。現boot限りの一時unitで、端末から独立して稼働。新tokenによる認証・推論、旧token拒否、端末終了後の再接続、再起動復旧は未検証。再実行不要。

端末を閉じても接続用プロセスが稼働するよう、既存root専用bundleとstateを使用し、OpenShellの公式forward serviceコマンドをsystemdの一時unitで起動する。現在のsandbox/runtime/modelを停止・変更しない。実機WORKへ置換。18789が空いていることを確認し、loopbackのみで待ち受ける。認証トークンを引数・環境変数・journal・画面に出力しない。unitはこのboot限りで、enableや再起動時の復旧設定はまだ行わない。既存unit名競合の場合は停止し原因確認する。

~~~bash
/bin/bash <<'BASH'
set -euo pipefail
sudo -v
WORK=/var/lib/local-ai-nemoclaw-pilot.REPLACE_ME

if [ -n "$(sudo ss -H -lnt '( sport = :18789 )')" ]; then
  echo 'Port 18789 already in use; stop.'
  exit 1
fi

sudo systemd-run --unit=local-ai-openclaw-forward.service \
  -p Type=exec -p UMask=0077 -p NoNewPrivileges=yes \
  -p "WorkingDirectory=$WORK" \
  /usr/bin/env -i HOME=/root PATH=/usr/sbin:/usr/bin:/sbin:/bin \
  NEMOCLAW_DISABLE_TELEMETRY=1 \
  "$WORK/dist/linux_arm64/bin/nemoclaw" osh \
  --state-dir "$WORK/state" -- forward service assistant \
  --target-port 18789 --local 127.0.0.1:18789

sleep 2
systemctl is-active local-ai-openclaw-forward.service
sudo ss -lntp '( sport = :18789 )'
/usr/bin/curl --noproxy '*' -sS --max-time 5 \
  -o /dev/null -w 'OpenClaw HTTP %{http_code}\n' \
  http://127.0.0.1:18789/
/usr/bin/curl --noproxy '*' -fsS --max-time 5 \
  -o /dev/null -w 'vLLM HTTP %{http_code}\n' \
  http://127.0.0.1:8000/health
BASH
~~~

期待はunit active、待受127.0.0.1:18789のみ、dashboard HTTP応答、vLLM HTTP200。HTTP応答だけではtoken認証や推論を証明しない。実機起動・待受・HTTP確認は成功済み。切戻しは `sudo systemctl stop local-ai-openclaw-forward.service`（forwardのみ停止）。起動・HTTP確認に失敗したら既存unitを再作成せずstatusと必要なjournalを秘密を除いて確認する。次にMacのloopback SSH forwardを背景起動し、新tokenを非共有の私用経路で取得して認証・推論・旧token拒否を検証する。現在のtokenPathはrotation-apply.jsonから選択する。再起動時のguard/credential/unit順序とgateway/runtime復旧は別工程、未検証。

### 3.28 Mac側SSHトンネルと新token再認証（接続確認済み・背景起動未確認）

2026-12-13のユーザー実機結果：新規SSH背景起動は既存18080/18789待受との競合で失敗。既存経路でOpen WebUI画面とOpenClaw認証画面を確認し、新tokenでログイン後に正常に会話できたとの報告あり。旧tokenを明示的に送った拒否試験ではない。SSH接続は新規に作り直さず、現在の待受プロセスを確認する。

既存のMac側18080/18789用forwardがあれば対象だけ終了する（別のSSH接続は停止しない）。Macのターミナルで次を実行し、Open WebUIとOpenClawを1本のSSH接続にまとめる。接続先は通常のSSH接続先を使用し、実機固有の情報を記録しない。

~~~bash
ssh -fN -o ExitOnForwardFailure=yes \
  -L 127.0.0.1:18080:127.0.0.1:8080 \
  -L 127.0.0.1:18789:127.0.0.1:18789 \
  USER@SPARK_HOST
~~~

Macのブラウザから http://127.0.0.1:18080/ と http://127.0.0.1:18789/ へ接続。新tokenが必要な場合、現在のpre-dashboard-token-rotation/rotation-apply.jsonのinterfaceにあるtokenPathを使用し、3.24節の認証済みsandbox execでtokenのみを私用端末に取得する。forwardを重複起動しない。tokenの値を共有・コミットしない。旧tokenが拒否されることと新tokenでの非機密推論を別々に確認する。背景SSHはMacの再起動やネットワーク切断後の自動復旧を設定するものではない。ポート競合や接続エラー時には既存プロセスを無差別に終了しない。新tokenでのUI再認証・会話は確認済み。背景SSHの実体・端末終了後の継続、旧token拒否は未確認。

### 3.29 Mac側の既存SSH待受確認（実機確認済み）

2026-12-13のユーザー実機出力：同一のSSH muxプロセスが127.0.0.1:18789、127.0.0.1:18080、[::1]:18080をListen。PPID=1、TTY=??、STAT=Ss。両forwardがloopback限定で、既存のControlMasterが端末に直接所属せず稼働していることを確認。新規forwardは不要。実機固有のPID、ユーザー名、接続先、ControlPathは記録しない。実際に端末を閉じた後のHTTP再確認、ControlPersistの設定、ネットワーク断・再起動後の復旧は未確認。

Mac上で次を実行し、既存の待受とプロセスの端末所属を確認する。停止・再接続・設定変更は行わない。認証情報やコマンド引数は出力しない。

~~~bash
lsof -nP -iTCP:18080 -iTCP:18789 -sTCP:LISTEN

for pid in $(lsof -t -iTCP:18080 -iTCP:18789 -sTCP:LISTEN | sort -u); do
  ps -p "$pid" -o pid,ppid,tty,stat,comm
done
~~~

SSHの待受が既存の端末に所属していないか、loopback限定かを判定する。TTYなしは端末に直接所属しないことの手掛かりであり、ネットワーク断・Macの再起動後の復旧を保証しない。必要なら対象接続の設定と寿命を追加確認する。既存の接続を無差別に終了しない。

### 3.30 Mac側SSH接続維持設定の確認（実機確認済み）

2026-12-13のユーザー実機出力：ControlMaster auto、ControlPersist 1800、ServerAliveInterval 15、ServerAliveCountMax 6、18080/18789ともHTTP 200。現在のSSH設定ではSSHクライアントセッションがなくなった後の保持時間は30分で、通信断後の自動再接続は設定されていない。keepaliveは応答のない状態をおおむね90秒で検出する。既存masterの起動時設定と実際に端末を閉じた後の継続は未確認。新規転送やSSH設定変更は不要。

Macの端末で以下を実行し、通常使用しているSSH接続先に対する有効設定から、接続共有・アイドル保持時間・keepaliveのみ抽出する。新規SSH接続を開始しない。既存の設定や稼働中masterは変更しない。さらに端末を閉じても両UIへ接続できることを確認する。ssh -Gは現在の設定を表示するため、起動済みmasterが同じ設定で開始したことまでは保証しない。

~~~bash
ssh -G USER@SPARK_HOST 2>/dev/null |
  grep -E '^(controlmaster|controlpersist|serveraliveinterval|serveralivecountmax) '

for port in 18080 18789; do
  /usr/bin/curl --noproxy '*' -sS --max-time 5 \
    -o /dev/null -w "Port $port: HTTP %{http_code}\n" \
    "http://127.0.0.1:$port/"
done
~~~

実際の端末終了後の再接続・Mac側自動再接続は未検証。DGX側は一時unitと/run内の資格情報に依存しており、再起動前にguardをfail-closedで先行起動する永続化設計、必要な資格情報の安全な保全、gateway/runtime復旧手順の確認が必要。再起動・既存サービス停止はまだ実行しない。

### 3.31 DGX再起動復旧に向けた現状確認（実機確認済み）

2026-12-13のユーザー実機出力：docker.service/litellm.service active・enabled、nftables.service inactive・disabled。proxy、relay socket/service、dashboard forwardはすべてactive・transient。qwen38/open-webui/searxngはrunning・restart unless-stopped。WORKはext4、/runはtmpfs。proxy root:root 0644、credential directory root:root 0700、agent/master key root:root 0600。専用guardはlo・宛先・TCP14001・fib saddr type local accept 846 packets/510540 bytesと従来drop 13 packets/780 bytes。NemoClaw管理gatewayのrestart policyは今回未採取。既存nftables.serviceの有効化や全ruleset復元は行わない。

DGXの実機状態を変更せず、既存サービスの起動設定、Docker restart policy、pilotの一時ファイル/資格情報のパーミッションと格納先、専用guardを確認する。実機WORKへ置換。資格情報の内容・環境変数・フルinspectは表示しない。

~~~bash
echo '=== Service startup settings ==='
systemctl show docker.service litellm.service nftables.service \
  local-ai-agent-proxy.service local-ai-agent-relay.socket \
  local-ai-agent-relay.service local-ai-openclaw-forward.service \
  -p Id -p ActiveState -p UnitFileState -p Transient

echo '=== Container restart policies ==='
sudo /usr/bin/docker inspect \
  --format '{{.Name}} restart={{.HostConfig.RestartPolicy.Name}} status={{.State.Status}}{{if .State.Health}} health={{.State.Health.Status}}{{end}}' \
  qwen38 open-webui searxng
for id in $(sudo /usr/bin/docker ps -q --filter 'label=nemoclaw.nvidia.com/uid'); do
  sudo /usr/bin/docker inspect \
    --format 'NemoClaw-managed: restart={{.HostConfig.RestartPolicy.Name}} status={{.State.Status}}' "$id"
done

echo '=== Storage and credential metadata ==='
sudo findmnt -n -o TARGET,FSTYPE -T /var/lib/local-ai-nemoclaw-pilot.REPLACE_ME
findmnt -n -o TARGET,FSTYPE -T /run
sudo stat -c '%A %U:%G %n' \
  /run/local-ai-agent-pilot/agent_proxy.py \
  /run/local-ai-agent-pilot/credentials \
  /run/local-ai-agent-pilot/credentials/{agent,master}.key

echo '=== Pilot firewall ==='
sudo /usr/sbin/nft list table inet local_ai_pilot_guard
~~~

結果を基に、(1) 専用guardをfail-closedでrelayより先に確立し、既存ネットワークルールを変更しない、(2) proxyコードと必要なcredentialを適切に保護された永続領域から提供する（非rootのproxy、LoadCredentialを維持）、(3) 既存Docker/LiteLLM/vLLMの稼働確認を経た上でagent runtimeを同じsandboxで復旧し、破壊的planは拒否する、(4) dashboard forwardをloopback限定で復旧する、という順序を設計する。実際のunit構成、永続credential管理、復旧計画の安全性は未検証。現時点では再起動・サービス停止・firewall変更・永続化の適用は行わない。Mac側の自動再接続は別工程。新sandbox隔離回帰、旧token拒否、バックアップ復元も残作業。

### 3.32 永続領域へのboot素材退避（実機成功）

2026-12-13のユーザー実機結果：proxy SHA-256 OK、Firewall snapshot PASS、agent.key/master.key encrypted round-trip PASS、vLLM HTTP200、Boot assets PASS。systemd-credsはcredential.secretが暗号化媒体上にない旨の警告を出したが、暗号化・復号一致は成功。host key方式の限界として、ディスク全体の取得への保護は保証しない。現在のサービス・ルールは変更していない。boot-assetsはroot専用WORKに保存済み。

既存root専用WORKのboot-assetsを新規作成し、固定版proxyコード・実機の専用guardスナップショット（counter値除去）・一時unit定義を保存する。guardが確認済み2ルールと一致しなければ停止。現行のagent/master credentialを[systemd-creds](https://www.freedesktop.org/software/systemd/man/255/systemd-creds.html)のhost key方式で暗号化し、標準出力を比較処理に直結して復号結果が原本と完全一致することを確認する。平文credentialを新たに永続領域へ保存しない。初回利用時にsystemdがroot専用host keyを生成する場合がある。TPM非依存と同一ホスト再起動時の再現性を優先した選択であり、ディスク全体の取得やroot侵害に対する保護を保証しない。host keyと暗号化ファイルの保全・master key更新時の同期が必要。保存内容はGitに含めず、表示・共有しない。実機WORKを置換する。

~~~bash
sudo /bin/bash <<'BASH'
set -euo pipefail
umask 077

WORK=/var/lib/local-ai-nemoclaw-pilot.REPLACE_ME
R=/run/local-ai-agent-pilot
B="$WORK/boot-assets"

[[ ! -L "$WORK" && $(stat -c '%u:%a' "$WORK") == 0:700 ]]
[[ -x /usr/bin/systemd-creds ]]
[[ $(findmnt -n -o FSTYPE -T "$WORK") == ext4 ]]
[[ ! -L "$R/credentials" && $(stat -c '%u:%a' "$R/credentials") == 0:700 ]]
for key in agent.key master.key; do
  [[ -f "$R/credentials/$key" && ! -L "$R/credentials/$key" ]]
  [[ $(stat -c '%u:%a' "$R/credentials/$key") == 0:600 ]]
  test -s "$R/credentials/$key"
done
[[ ! -L "$R/agent_proxy.py" && $(stat -c '%u:%a' "$R/agent_proxy.py") == 0:644 ]]
mkdir -m 700 "$B"

echo "77f5ece80a2ed9876983687836970afb6343013e52633b79ee34b7a167188a25  $R/agent_proxy.py" | sha256sum -c -
install -m 600 "$R/agent_proxy.py" "$B/agent_proxy.py"
cmp -s "$R/agent_proxy.py" "$B/agent_proxy.py"

/usr/sbin/nft list table inet local_ai_pilot_guard |
  sed -E 's/counter packets [0-9]+ bytes [0-9]+/counter/g' > "$B/guard.nft"
diff -w "$B/guard.nft" - <<'NFT'
table inet local_ai_pilot_guard {
 chain input {
  type filter hook input priority filter - 10; policy accept;
  iifname "lo" ip daddr 172.30.96.1 tcp dport 14001 fib saddr type local counter accept comment "local-ai-pilot-loopback-allow"
  ip daddr 172.30.96.1 tcp dport 14001 counter drop
 }
}
NFT
echo 'Firewall snapshot: PASS'

systemctl cat local-ai-agent-proxy.service \
  local-ai-agent-relay.socket local-ai-agent-relay.service \
  local-ai-openclaw-forward.service > "$B/transient-units.txt"

for key in agent.key master.key; do
  /usr/bin/systemd-creds --with-key=host --name="$key" \
    encrypt "$R/credentials/$key" "$B/$key.cred"
  chmod 600 "$B/$key.cred"
  /usr/bin/systemd-creds --name="$key" --newline=no \
    decrypt "$B/$key.cred" - |
    cmp -s "$R/credentials/$key" -
  echo "$key encrypted round-trip: PASS"
done

/usr/bin/curl --noproxy '*' -fsS --max-time 5 \
  -o /dev/null -w 'vLLM HTTP %{http_code}\n' \
  http://127.0.0.1:8000/health
echo 'Boot assets: PASS'
BASH
~~~

成功しても自動起動は未設定。guard.nftは現行ルールの退避であり、そのまま稼働中のtableへ再ロードしない。次は専用guard・credential復元・proxy・relay・runtime復旧・dashboard forwardを順序制御するunitを設計し、既存ポートとの競合、他のnft tableの保全、破壊的planの拒否を確認する。今回の操作は素材退避と暗号化往復だけで、既存runtime・service・nftルールを変更しない。失敗時は部分成果を保持し再実行せず原因を確認する。上記素材退避は実機成功済み。

### 3.33 専用guard起動unitの導入（実機成功）

2026-12-13のユーザー実機出力：固定installer SHA-256 OK、bash構文確認後に実行、独立namespaceの初回作成・再実行・drift拒否試験PASS、local-ai-pilot-guard.service active/enabled、現行2ルール維持（accept 859 packets/512180 bytes、drop 13 packets/780 bytes）、vLLM HTTP200、Guard boot service PASS。再起動は未実施。

[専用installer](configs/agent-pilot-install-guard.sh)を固定commitから取得し、SHA-256照合・bash -nの後、root権限で実機WORKを引数として実行する。現行のboot-assets/guard.nftと実機の2ルールの一致を確認し、root専用boot-assetsにensure-guard.shとunit原本を新規作成する。helperはtableがない場合だけ排他的なcreate tableとchain/ruleを1トランザクションで作り、存在時はcounterを除いた一致確認のみ。異なる既存tableを上書き・flushしない。独立した一時network namespaceで初回作成・再実行・想定外ルールの拒否の3ケースを確認する（ホストのルールに試験用ruleを追加しない）。namespaceが利用できない場合は中止。systemd-analyze verify後、/etc/systemd/system/local-ai-pilot-guard.serviceを新規導入し、startによる既存guard照合、enable、health確認を実施する。

既存nftables.serviceの起動や既存Docker/SSH/推論サービスの停止・変更は行わない。DefaultDependencies=no、RequiresMountsFor、After=local-fs.target/nftables.service、Before=relay socket/serviceとshutdown.targetを用い、通常のsocketの起動順序と衝突しないよう設計。nftables.serviceは依存として起動しない。ExecStopでguardを消さない。今後の永続relayにはRequires/Afterでguard成功を必須とする。**現段階では既存の一時relayにはこの依存は追加されず、guard unitだけが自動起動対象となる。** 実機のboot順序、再起動後復旧、継続的なrule drift検知は未検証。自動起動を取り消す場合は `sudo systemctl disable local-ai-pilot-guard.service`（guardの削除は不要）。失敗時は途中ファイルを保持し、再実行・再起動はしない。

### 3.34 永続proxy/relay unitの準備（実機成功）

2026-12-13のユーザー実機出力：固定installer SHA-256 OK、bash -n成功、退避proxy照合OK、material active、OpenClaw/vLLM HTTP200、Persistent inference units staged PASS。暗号化credentialのsystemd読込と既存ファイル一致を確認。新proxy/relayはinactive、未enable。旧一時unit・既存推論・UIを維持。/runが空の場合の復元は未検証。

[installer](configs/agent-pilot-stage-inference.sh)を固定commitから取得し、SHA-256とbash構文を確認後、rootで既存WORKを引数に実行する。既存guard・一時unitの稼働、固定proxy、暗号化credentialの保護、現行2ルールを確認。既存proxyの非root User/Groupとvenvを保持する。既存のtransient unitと異なる名前で以下を新規作成する。

- local-ai-pilot-material.service: LoadCredentialEncryptedでagent/masterを復号し、/runに必要なコードとcredentialを復元。既存ファイルは内容・所有者・modeが一致する場合だけ利用し、上書きしない。
- local-ai-pilot-proxy.service: 既存の非root・制限・localhost待受を維持。material、guard、LiteLLMに依存。
- local-ai-pilot-relay.socket/service: 専用IP/port・FreeBind・DynamicUserを維持。guardにBindsTo/After、proxyにRequires/After。socket起動直前にもguardを照合。socketのDefaultDependencies=noでproxyとの起動順序循環を避ける設計。

systemd-analyze verify後に新規unitを配置し、daemon-reload、materialのみ起動する。実systemdの暗号化credential読み込みと既存ファイル一致を確認するが、/runが空の状態の復元とboot順序はまだ未試験。新proxy/relayはinactive、socketはdisabledのまま。現在の一時サービス・エージェント・推論コンテナを止めず、切り替えも行わない。現段階ではguardのみ自動起動対象。新unitが既に存在する場合は中止する。上記準備は実機成功済み。次はタスク終了確認・ユーザー承認後の短時間の推論経路切り替え、401/401/200とlocal-fast、OpenClaw推論の回帰試験、enableを行う。異常時は新サービスを停止し、保存済み一時unit構成での復旧を検討する。rootの並行操作によるguard変更や再起動後runtimeの復旧は別工程。

### 3.35 永続proxy/relayへの切り替え（実機成功）

2026-12-13のユーザー実機出力：固定installer SHA-256・bash構文確認、事前proxy/relay 401/401/200・local-fast、vLLM/OpenClaw HTTP200、明示CUTOVER-INFERENCE承認。切替後もproxy/relayそれぞれ401/401/200・local-fast、新proxy/socket/relay active、vLLM/OpenClaw HTTP200、新socket enabled、Persistent inference cutover PASS。旧一時proxy/relayから永続経路への移行成功。guard/materialは依存関係から起動する。切戻しは発動せず未検証。切替後のブラウザ実推論とOS再起動は未検証。旧切替スクリプトを再実行しない。

[切り替えスクリプト](configs/agent-pilot-cutover-inference.sh)を固定commitから取得し、SHA-256・bash構文を確認してrootでWORKを引数に実行する。現行guard、unit原本との一致、credential復号一致、旧一時unitの稼働、新unit未起動・socket disabled、vLLM/OpenClaw HTTP、proxyとrelayのそれぞれ401/401/200・local-fastを先に確認する。認証情報の値・応答本文は出力しない。旧unit定義をroot専用inference-cutoverに退避し、実行中のagent taskがなく一時的な推論中断を許容する場合のみCUTOVER-INFERENCEと入力する。

旧relay socket/service、旧proxyのみを停止し、14001の空きとguardを確認して新relay.socketを起動する。新proxy/relayのHTTP認証・model catalog、guard、vLLM/OpenClaw HTTP、unit状態が成功した場合のみ新relay.socketをenable。guard/credential material/proxyは依存で起動する。OpenClaw runtime・sandbox・gateway・model・既存UIは停止・再applyしない。失敗・INT/TERM時には新socketをdisable、新unitを停止、guardとportを確認して旧一時unitの再起動・同じ設定での再生成を試みる。guard不一致・port競合・旧unit不整合等では中止する。切り戻し自体も実機未検証で、成功を保証しない。失敗時は再起動せず、途中成果を保持する。新経路でのOpenClaw実推論はブラウザで別途確認する。boot順序、/runからの復元、runtime/forward自動復旧、隔離回帰はまだ未検証。

### 3.36 runtime復旧に向けたpreflight（実機成功）

修正版実機結果：running gateway count 1、127.0.0.1:17681、restart unless-stopped、guard/material/proxy/relay.socket active、plan exit 0、planned、complete=true、deferred/unverified 0、changes空、rotation後とruntime ID一致、Recovery preflight PASS。applyなし。

2026-12-13、永続推論経路切替後のMac OpenClaw UIで日本語会話を確認。UIにmemory search/get、コマンド・ページ取得等のtool操作表示があり、外部通信はEACCESと報告された。ファイル保存はagentの報告であり独立検証ではない。isolated tierの外部通信制限と整合し、天気取得のためにguardを緩和しない。初回preflightはUID labelを持つ全コンテナを数えたため2件で停止。実機一覧で稼働中gateway（loopback 17681公開）と正常終了済みgateway-initialize（exit 0）を確認。二重起動ではない。plan・mkdir・applyより前の停止であり、コンテナを削除・停止する必要はない。修正版は稼働中・同label・gateway名末尾で絞り、loopback portとrestart policyを確認する。

現在の永続推論経路でMacのOpenClaw UIから非機密の短い日本語メッセージを送り、実応答を確認する。HTTP200・catalogだけでは実推論を証明しない。DGXでは現在の管理gateway restart policy、永続unit稼働、現在のdeployment-dashboard.yaml/stateでの変更なしplan、記録済みruntime ID一致を確認する。実機WORKへ置換。planのログはroot専用boot-assets/recovery-preflightに保存し、認証情報・runtime IDは出力しない。新規作成のみで、再実行しない。applyはしない。

~~~bash
sudo /usr/bin/env -i HOME=/root PATH=/usr/sbin:/usr/bin:/sbin:/bin \
  NEMOCLAW_DISABLE_TELEMETRY=1 /usr/bin/python3 - <<'PY'
import json
import os
import subprocess
from pathlib import Path

os.umask(0o077)
work = Path("/var/lib/local-ai-nemoclaw-pilot.REPLACE_ME")
docker = "/usr/bin/docker"
rows = subprocess.check_output(
    [docker, "ps", "--filter", "label=nemoclaw.nvidia.com/uid",
     "--format", "{{.ID}} {{.Names}}"], text=True
).splitlines()
ids = [row.split()[0] for row in rows if row.split()[1].endswith("-gateway")]
print("Running gateway count:", len(ids), flush=True)
assert len(ids) == 1
binding = subprocess.check_output(
    [docker, "port", ids[0], "17681/tcp"], text=True).strip()
print("Gateway port:", binding, flush=True)
assert binding == "127.0.0.1:17681"
restart = subprocess.check_output(
    [docker, "inspect", "--format", "{{.HostConfig.RestartPolicy.Name}}",
     ids[0]], text=True).strip()
print("Gateway restart:", restart, flush=True)
assert restart == "unless-stopped"
subprocess.run(["systemctl", "is-active", "local-ai-pilot-guard.service",
    "local-ai-pilot-material.service", "local-ai-pilot-proxy.service",
    "local-ai-pilot-relay.socket"], check=True)

out = work / "boot-assets/recovery-preflight"
out.mkdir(mode=0o700)
env = dict(os.environ, LOCAL_AI_AGENT_KEY=Path(
    "/run/local-ai-agent-pilot/credentials/agent.key").read_text().strip())
with (out / "plan.json").open("xb") as stdout, (out / "plan.stderr").open("xb") as stderr:
    p = subprocess.run([str(work / "dist/linux_arm64/bin/nemoclaw"),
        "plan", "--non-interactive", "-o", "json", "--progress", "off",
        "--state-dir", str(work / "state"), str(work / "deployment-dashboard.yaml")],
        cwd=work, env=env, stdout=stdout, stderr=stderr)
print("Plan exit:", p.returncode, flush=True)
assert p.returncode == 0
plan = json.loads((out / "plan.json").read_text())
print("Outcome:", plan.get("outcome"))
print("Complete:", plan.get("complete"))
print("Deferred:", len(plan.get("deferred", [])))
print("Unverified:", len(plan.get("unverified", [])))
print("Changes:", [(x["resource"], x["actions"]) for x in plan.get("changes", [])])
old = json.loads((work / "pre-dashboard-token-rotation/rotation-apply.json").read_text())
same = plan.get("agents", {}).get("assistant", {}).get("runtimeId") == old["agents"]["assistant"]["runtimeId"]
print("Same recorded runtime:", same)
assert plan.get("outcome") == "planned" and plan.get("complete") is True
assert not plan.get("changes") and not plan.get("deferred") and not plan.get("unverified")
assert same
print("Recovery preflight: PASS")
PY
~~~

固定版の[host reboot復旧手順](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/build-deploy/usage.md#recovering-after-a-host-reboot)はDocker gatewayの再起動後にplan/applyでruntimeを復旧する。ただしsandbox自体が終了している場合は置換によりファイル・履歴が消失する。[CLI仕様](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/reference/cli.md)ではapplyが独自のchecked planを再計算し、事前planを固定して適用するCLI引数がない。無人applyがsandboxを置換しないことは保証できないため、現時点では自動applyをenableしない。まず事前状態の確認、必要データの保全、boot時のread-only planと復旧可否判定、明示承認付きruntime復旧、loopback forward復旧を設計する。初回再起動は別途承認・保守作業として実施する。管理gateway restart policyはunless-stoppedと実機確認済み。/run消失時のmaterial復元、実boot順序、runtime/forward自動復旧、隔離回帰は未検証。

### 3.37 永続dashboard forwardと再起動前退避（実機成功）

2026-12-13ユーザー実機出力：固定installer SHA-256 OK・bash構文確認、plan changes 0、Dashboard readiness PASS、ENABLE-DASHBOARD承認、Backup archive PASS・sandbox-data.tar SHA-256 OK、local-ai-pilot-dashboard.service active/enabled、127.0.0.1:18789のみListen、OpenClaw/vLLM HTTP200、Persistent dashboard forward PASS。applyなし。現行のYAML/state/rotation apply結果とsandbox archiveをboot-assets/dashboard-unit/pre-rebootへ退避済み。アプリ整合性・別媒体保全・復元・再起動後の動作は未検証。

[installer](configs/agent-pilot-install-dashboard.sh)を固定commitとSHA-256で取得・構文確認後、既存WORKを引数にrootで実行する。現行のguard・永続推論unit・旧forwardを確認。root専用boot-assets/dashboard-unitに読み取りgateと永続local-ai-pilot-dashboard.serviceを準備する。gateは最大480秒の基準health待ち、gateway loopback/restart policy、relay 401/401/200・local-fast、guard一致、変更なし・completeなplan、runtime ID存在を要求する。planのstdout/stderrは毎回root専用ディレクトリに保存。planの変更・未解決・失敗時はforwardを開始せず、apply/destroy/stop runtimeは一切実行しない。HTTP 200でUI到達を検証するが、認証や推論の成功は別途確認する。

現行forwardを維持したままgateを試行し、unit検証後、実行中taskがなく一時的なUI切断を許容する場合のみENABLE-DASHBOARDと入力する。現在のYAML/state/rotation apply結果とworkspace/artifactsをroot専用pre-rebootへ退避し、archive読取とSHA-256を確認してから旧forwardだけを停止し、新forwardをstart/enableする。稼働中tarはアプリ整合性・別媒体保全・復元成功を保証しない。失敗時は新unitのdisable/stopと旧一時forwardの復旧を試みる（未検証）。Qwen/LiteLLM/OpenClaw runtime・sandbox/gateway/guardは変更しない。再起動時にruntimeが停止してplanに変更が出た場合、forwardは開始しないため、公式手順に沿った手動確認・承認付き復旧が必要。復旧後に新unitをstartする。上記forwardの切替とenableは実機成功。再起動と無人runtime applyは未実施。

### 3.38 初回OS再起動の総合検証（実機：基準復旧成功・runtime手動復旧待ち）

2026-12-13の実機出力：通常再起動後、Docker/LiteLLM、guard/material/proxy/relay.socket active、guard 2ルール復元、gateway・sandbox・supervisor・基準3コンテナ起動、Open WebUI HTTP200、relay未認証401。初期化中のQwenはHTTP000からHTTP200へ移行し、最終的にrunning/healthy。dashboardのgateはPlan changes 1、Manual recovery required、failedで安全停止。保存planはcomplete=true、deferred/unverified 0、fabric_agent.assistant updateのみ。apply・sandbox置換なし。初期化中のMemAvailable 46 GiB/Swap 0、vLLM HTTP200時18 GiB/Swap 583 MiB。新経路の実推論・復元・再起動後のMac接続は未確認。

全作業を保存し、OpenClaw・Open WebUI・他サービスに実行中taskがないことを確認。失いたくないデータは必要に応じ別の保護された場所にも保全する。3.37節の退避は同一ホスト内の稼働中archiveであり、復元成功を保証しない。管理者が再起動を明示的に選択でき、DGXのローカルコンソールまたはSSHの再接続手段がある場合だけ `sudo systemctl reboot` を実行する。カーネル・Docker・ネットワーク・モデル設定の変更は行わない。既存コンテナを手動停止するとunless-stoppedによる再起動を妨げるため、手動停止せず通常のsystemd再起動を使用する。

再起動後、DGXにログインし以下を実行する。SSH muxが切断されている場合は既存forwardの復旧と切り分け、Macから `ssh -o ControlMaster=no -o ControlPath=none -o ClearAllForwardings=yes USER@SPARK_HOST` で管理用接続を試みる。秘密・ログ原本は共有しない。

~~~bash
uptime -s

systemctl show docker.service litellm.service \
  local-ai-pilot-guard.service local-ai-pilot-material.service \
  local-ai-pilot-proxy.service local-ai-pilot-relay.socket \
  local-ai-pilot-dashboard.service \
  -p Id -p ActiveState -p SubState -p Result

sudo /usr/bin/docker ps --format 'table {{.Names}}\t{{.Status}}'
sudo /usr/sbin/nft list table inet local_ai_pilot_guard

for endpoint in \
  127.0.0.1:8000/health \
  127.0.0.1:8080/ \
  127.0.0.1:18789/ \
  172.30.96.1:14001/v1/models
do
  /usr/bin/curl --noproxy '*' -sS --max-time 5 \
    -o /dev/null -w "$endpoint HTTP %{http_code}\n" "http://$endpoint"
done

free -h
~~~

基準サービスがactive、既存3コンテナがrunning、guardの2ルールが復元され、vLLM/Open WebUI HTTP200、relayの未認証HTTP401が期待。初期化中のactivating/HTTP000等はロード完了後に再確認し、無条件restartをしない。dashboardは変更なしplanなら起動を試みるが、runtime停止を検知して変更ありplanとなればfailedでも設計どおりの安全停止である。最新のroot専用boot-assets/dashboard-plan-*/plan.jsonの変更概要を確認し、sandbox置換・削除・不明な変更を含む場合はapplyしない。runtime-only updateでも明示承認と現在の退避・状態確認が必要。guardまたはrelayの復旧失敗時は開放・強制起動しない。自動復旧成功を宣言するには別途認証・日本語推論・Tool Callingと隔離の回帰、MacからのUI再接続が必要。初回再起動は実機実施済み。基準復旧・安全停止を確認。runtime手動復旧・バックアップ復元は未実施。

### 3.39 再起動後のruntime手動復旧（実機成功）

2026-12-13実機出力：固定script SHA-256 OK、再起動前archive照合PASS、proxy/relay 401/401/200・local-fast、vLLM HTTP200。before-plan成功・runtime-only update、現在のsandbox archive読取PASS、RECOVER-RUNTIME承認後の再planも同じupdate、apply exit 0、新runtime IDと非空dashboard tokenの存在確認、proxy/relay認証再確認、永続dashboard unit起動・OpenClaw HTTP200、Runtime recovery PASS。現在のapply結果はboot-assets/runtime-recovery-*/recovery-apply.jsonの今回成功したもの。旧rotation-apply.jsonは履歴。applyの結果はruntime-only updateでsandbox置換なし。ただし実ファイル・会話履歴の保持、Mac側再接続、新tokenでの認証と実推論、archiveの復元は別途確認する。

[復旧スクリプト](configs/agent-pilot-recover-runtime.py)を固定commit・SHA-256で取得し、Python構文確認後にroot・最小環境で既存WORKを引数に実行する。3.37節のYAML・archive checksumと現行guard、全依存unit、14001の認証401/401/200・local-fast、vLLM health、dashboard停止を確認する。毎回新規root専用boot-assets/runtime-recovery-*へplan・YAML/state・現時点のworkspace/artifacts archiveを保存し読取とSHA-256を確認する。秘密は出力しない。planはcomplete=true、deferred/unverified/warningsなし、fabric_agent.assistant updateの1件だけ、記録済みprimary runtime IDありの場合のみ許容。RECOVER-RUNTIME承認後にguard/healthと最新planを再確認し、同じruntime ID・変更内容のみならapplyを一度実行する。固定版のapplyはplanを再計算するため事前判定と完全一致する保証はなく、無人運用にはしない。別の管理操作と並行して実行しない。結果もsucceeded・runtime-only update・新runtime ID・dashboard token存在を確認し、既存の永続dashboard unitをstart（そのunit自身の変更なしplanとHTTP gateも必須）。成功時は新recovery-apply.jsonを現在のruntime/interface情報として使用する。新tokenはローカルでのみ取得し、共有しない。失敗時は再実行・destroy・状態上書き・sandbox再作成をせずprivateログを保持する。archiveのアプリ整合性・復元は未検証。上記のruntime手動復旧は実機成功。再実行不要。

### 3.40 再起動後のMac接続・実推論（実機成功）

2026-12-13のユーザー実機報告：MacからOpen WebUIが開き、OpenClawで日本語会話ができ、再起動前の会話履歴が残っていることを確認。DGXの初回再起動・承認付きruntime復旧後のUI/実推論・会話履歴保持は合格。再接続経路の詳細、全workspaceファイルの保持、archive復元、旧token拒否、native Tool Callingおよび隔離回帰は未検証。

Macでlocalhost 18080/18789のHTTPとlsofによるListen状態を確認する。既存接続が使えるなら新規forward不要。両portにListenがなく既存経路が切れていれば、標準SSHで明示loopback forwardを張る。既存port使用中なら原因を確認し、他のSSH muxを無断停止しない。例：

```bash
/usr/bin/ssh -F /dev/null -fN -o ExitOnForwardFailure=yes \
  -o ServerAliveInterval=15 -o ServerAliveCountMax=6 \
  -L 127.0.0.1:18080:127.0.0.1:8080 \
  -L 127.0.0.1:18789:127.0.0.1:18789 USER@SPARK_HOST
```

-F /dev/nullはこの一時接続だけ既存SSH設定の重複forward・muxを回避する。既定のhost key検証を維持する。接続に独自IdentityFile等が必要なら既存設定確認後に調整する。既存の成功したrecovery-apply.jsonからassistant/dashboardのtokenPathをrootで確認し、認証済みnemoclaw osh sandbox exec経由で現在のtokenをローカル取得する。旧tokenを使い回さない。token付きURLは本人のブラウザのみで使い、チャット・GitHub・ログ共有には出さない。OpenClawの新しい短い非機密日本語会話と以前の会話/ファイル保持、Open WebUIの再接続を確認する。上記のUI/日本語会話・会話履歴保持は実機成功。DGXのruntime復旧は承認付き手動のまま。

### 3.41 Mac SSH自動再接続の事前確認（実機確認済み）

既存SSH設定・dotfiles・他のmuxには変更を加えない。Macのユーザー単位LaunchAgentで独立したSSHプロセスを管理し、既存18080/18789のloopbackのみの公開を維持する案。ログイン後の自動起動と切断時再接続を目的とするが、DGXのOpenClaw runtimeを復旧するものではない。Mac側の現行Listen、既存設定を使わない非対話SSH認証、予定label/配置先の競合を先に確認する。USER/SPARK_HOSTを実機値に置換する。

~~~bash
lsof -nP -iTCP:18080 -iTCP:18789 -sTCP:LISTEN

/usr/bin/ssh -F /dev/null -T \
  -o BatchMode=yes -o ConnectTimeout=8 \
  -o StrictHostKeyChecking=yes -o UpdateHostKeys=no \
  -o ControlMaster=no -o ControlPath=none \
  -o ClearAllForwardings=yes -o ForwardAgent=no \
  USER@SPARK_HOST /usr/bin/true
printf 'Noninteractive SSH exit: %s\n' "$?"

if launchctl print "gui/$(id -u)/com.localai.spark-tunnel" >/dev/null 2>&1; then
  echo 'Tunnel LaunchAgent: loaded'
else
  echo 'Tunnel LaunchAgent: not loaded'
fi
if [ -e "$HOME/Library/LaunchAgents/com.localai.spark-tunnel.plist" ] ||
   [ -L "$HOME/Library/LaunchAgents/com.localai.spark-tunnel.plist" ]; then
  echo 'Tunnel plist: exists'
else
  echo 'Tunnel plist: absent'
fi
~~~

SSH exit 0は現在のターミナル環境での無人認証成功を示す。LaunchAgent自身の環境・ログイン後の鍵利用・実再接続は別途検証する。失敗時はhost key確認・既存IdentityFile/agent利用等を調査し、host key検証を無効化したり秘密鍵のパスフレーズを勝手に外したりしない。既存forward使用中は停止せず、独立接続を競合しないportで試してから移行を計画する。予定labelやplistが存在する場合も上書きしない。事前確認は実機実施済み。既存の両portのListenを確認、予定label/plist競合なし。既存設定の有無に関わらず非対話SSHはexit 255で失敗。専用鍵による接続へ進んだ。

### 3.42 Mac SSH自動再接続の正式設定（実機成功）

2026-12-13実機記録。通常のSSH/GitHubは従来のBitwarden SSH Agentを維持する。自動接続用には専用のpassphrase付きEd25519鍵とmacOSキーチェーンを利用。ssh-addはagent refused operationとなったため、IdentityAgent=none、AddKeysToAgent=no、UseKeychain=yesで専用鍵を直接使用する方針に変更した。DGX側のauthorized_keysは既存ファイルを退避して専用公開鍵のみ追記。鍵オプションはrestrict,port-forwarding,permitopen="127.0.0.1:8080",permitopen="127.0.0.1:18789",command="/usr/bin/true"。既存SSHサーバー全体の設定は変更していない。permitopenはlocal forwardingの宛先制限であり、remote forwardingを禁止した証明ではない。負試験・全転送方式の制限は未検証。

専用鍵の対話・非対話認証はexit 0。LaunchAgentの試験（別port 28080/28789）は当初秘密鍵mode 0644で拒否され、0600へ修正。その後strict host key checkingで拒否されたため、既存の信頼できるDGX接続から公開host keyを取得してfingerprintを照合し、専用known_hostsを明示した。試験版はrunning・両HTTP200、対象jobにSIGTERMを送った後も別PID・両HTTP200で再接続成功。秘密鍵のGit追跡・ローカル履歴確認は出力なし、Bitwardenのバックアップからコピーした鍵と元鍵のバイト一致、passphraseによる公開鍵導出・fingerprint一致を確認。秘密鍵が0644になった経緯・他のアクセスや未取得履歴への露出は未確認。

正式版はGit管理外の ~/Library/Application Support/localai-spark-tunnel（0700）へ秘密鍵id_ed25519とknown_hosts（0600）をコピー、cmp一致、対話・非対話認証exit 0。旧秘密鍵の削除は未実施。試験/旧ポートにListenなしを確認してから、~/Library/LaunchAgents/com.localai.spark-tunnel.plist を新規配置・lint OK・enable/bootstrap。既存dotfilesは変更していない。

正式版のProgramArguments要点（USER/SPARK_HOSTと絶対パスは環境ごとに置換）：

- /usr/bin/ssh -F /dev/null -NTn -i <専用秘密鍵絶対パス>
- IdentitiesOnly=yes、IdentityAgent=none、AddKeysToAgent=no、UseKeychain=yes、BatchMode=yes、PreferredAuthentications=publickey
- StrictHostKeyChecking=yes、UserKnownHostsFile（専用known_hostsの引用符付き絶対パス）、GlobalKnownHostsFile=/dev/null、HostKeyAlgorithms=ssh-ed25519、UpdateHostKeys=no
- ForwardAgent=no、ExitOnForwardFailure=yes、ConnectTimeout=8、ServerAliveInterval=15、ServerAliveCountMax=6
- -L 127.0.0.1:18080:127.0.0.1:8080 -L 127.0.0.1:18789:127.0.0.1:18789 USER@SPARK_HOST
- RunAtLoad=true、KeepAlive=true、ThrottleInterval=15、StandardErrorPathは専用ディレクトリ内

実機では正式job running、同一SSHプロセスのIPv4 loopback 18080/18789のみListen、両HTTP200。正式版のログイン時自動起動・鍵/キーチェーン利用は3.43節で実機確認。正式版のプロセス強制終了後の再接続と実ネットワーク断の回復は未検証。DGX側のOpenClaw runtimeは従来どおり承認付き手動復旧。SSH keyやhost key実値、fingerprint、実機ログは記録しない。

### 3.43 Mac再起動後の自動接続確認（実機成功）

2026-12-13実機報告：Mac再起動後の正式jobはrunning・新PID・last exit code (never exited)、同一SSHがIPv4 loopback 18080/18789のみListen、両HTTP200。ログイン時自動起動、専用鍵/キーチェーン認証と両UIのHTTP接続を確認。別portのSIGTERM後再接続試験は既に成功している。正式版の強制終了後再接続・実ネットワーク断、DGX runtimeの無人復旧は未検証・未設定。

作業を保存し、Macのみを通常再起動してログインする。DGXは停止・再起動しない。ログイン後、手動SSHを張る前に次を確認する。手動kickstartも不要。

~~~bash
launchctl print "gui/$(id -u)/com.localai.spark-tunnel" |
  grep -E 'state =|pid =|last exit code ='

lsof -nP -iTCP:18080 -iTCP:18789 -sTCP:LISTEN

for port in 18080 18789; do
  curl --noproxy '*' -sS --max-time 5 \
    -o /dev/null -w "Port $port HTTP %{http_code}\n" \
    "http://127.0.0.1:$port/"
done
~~~

running・両port loopback・HTTP200を確認できれば今回のログイン後自動接続は合格。失敗時は専用SSH stderrログを確認し、host key検証や鍵のpassphraseを無効化しない。旧秘密鍵は新配置とバイト一致・バックアップ・正式jobを確認したうえで、ユーザー承認後に旧コピーだけ整理する。秘密鍵が第三者に取得された可能性がある場合は専用公開鍵の失効・新規鍵発行を検討する。再起動後確認は実機成功。旧コピー整理は未実施。

### 3.44 旧秘密鍵の整理（実機成功）

2026-12-13実機出力：旧・新秘密鍵のcmp一致、新鍵mode 0600、rm -iでユーザーが削除承認。後続の旧秘密鍵不存在確認PASS、Macの18080/18789両HTTP200。Git管理下の旧秘密鍵コピーのみ削除した。DGX公開鍵・新鍵・Bitwardenバックアップは維持。旧公開鍵の整理は不要。過去の露出や旧コピーの完全消去、鍵失効・交換は未検証・未実施。

Git管理下に残る旧秘密鍵だけを対象とする。正式版の鍵・known_hosts・Bitwardenバックアップ・DGXのauthorized_keysは変更しない。旧鍵と新鍵が通常ファイルでsymlinkでないこと、新鍵mode 0600、cmp一致、正式plistのIdentityFile引数が新鍵を指すことを確認したうえで、ユーザーが削除を選択する場合のみrm -iで旧秘密鍵を削除する。公開鍵は秘密でないためそのままでもよい。旧鍵のmode 0644時に第三者へ露出した可能性がある場合はコピー削除だけでなく失効・交換が必要。削除後、正式job・両HTTP200を確認する。旧コピー削除は実機成功。鍵失効は未実施。

### 3.45 現行sandboxの隔離・常駐経路のNative Tool Calling回帰（実機結果）

2026-12-13ユーザー実機出力。Macで誤ってDGX用隔離試験を実行した際はnemoclawのパスが存在せず、試験は不成立。その後通常SSHではPTY allocation request failedとなったが認証鍵は未特定。専用トンネル鍵はshell用でない。標準SSHに-F /dev/null、PubkeyAuthentication=no、IdentityAgent=none、StrictHostKeyChecking=yes、専用known_hostsを指定した管理用パスワード接続でDGXへログインし、hostnameを確認して試験を実施した。既存SSH制限や認証設定は変更していない。

現行sandboxで3.19節相当の非機密host markerとDocker socketの存在確認は両方false。host.openshell.internal経由のvLLM/LiteLLMはENOTFOUND、専用bridge宛先の8000/4000は両方EACCES。末尾healthが当該execの出力にないため別途DGXで確認し、vLLM/OpenClaw HTTP200、MemAvailable 16 GiB、Swap 582 MiB/15 GiB。観測したプロセス・経路で直接アクセスは成立していない。DNS失敗はnetwork policy拒否と同一視しない。全経路・Landlock/seccompの強制・外部通信・別bridgeからの到達不能は未証明。

他の生成処理を避け、DGXのroot専用agent.keyを読み取るPython標準ライブラリのHTTPクライアントで稼働中の172.30.96.1:14001/v1/chat/completionsを利用。設定変更・新規待受なし、秘密は出力しない。model=local-fast、tool_choice=auto、temperature=0、max_tokens=2048、lookup_deviceの必須device_id=TEST-001を持つ合成function toolを提示。1回目HTTP200、tool name/arguments PASS。返却されたtool_call_idを維持したassistantメッセージと、実行の代わりに生成したstatus=online・ランダム16桁hex confirmationのtoolメッセージを送り、2回目HTTP200、回答がconfirmationとonlineを含むことを確認。Tool result used: PASS、Native Tool Calling: PASS。relay→専用認証proxy→LiteLLM→vLLM/Qwenという現用HTTP経路での実モデルfunction往復成功。外部サービス・実端末・実行ツールは使用していない。現行OpenClawによる実ファイル操作・tool trace・全ツール互換性は別途検証。

### 3.46 現行OpenClaw runtimeのファイル読み取り回帰（実機成功）

2026-12-13ユーザー実機出力：最新recovery-apply.jsonのruntime IDを使用し、非機密ランダムmarker作成成功、Fabric/Agent statusともsucceeded、File content matched=True、File-reading test PASS。現行runtimeにおけるファイル取得機能の回帰確認成功。特定native tool ID・trace、全隔離、外部ツール連携、全ファイル保持・archive復元は未検証。

3.18節の非機密ランダムmarker方式を、3.39節で成功した最新recovery-apply.jsonのagents.assistantと現在のstateで繰り返す。古いinitial-apply/rotation-applyのruntime IDは使わない。root専用の新規作業ディレクトリに結果・stderrを保存し、sandbox execで/sandbox/workspace内に一意名の非機密ファイルを上書きせず作成。正解をpromptに含めず、その1ファイルの読み取りのみ依頼してFabric/agent status=succeeded、responseとmarkerの完全一致を確認する。失敗時に再applyや設定変更をせず、秘密を表示しない。実行中の他タスクと重ねない。合格しても特定native tool ID・全隔離・外部ツール連携を証明しない。実機成功済み。テスト結果と非機密markerは必要な確認後に整理できる。

## 4. 模擬試験結果（2026-12-13）

Python実行環境で構文確認と一時pytest 34件を実施し全件PASS。模擬HTTP上流・ASGI経由で認証拒否、経路拒否、モデル・上流変更・不正引数・画像URL拒否、応答フィルタ、上流エラー・redirect、並列拒否、リクエスト上限、loopback限定、JSON/SSE/function toolリクエスト転送を検証。実機既存venvでのimport、ASGI基本認証・JSON・SSE形式はその後確認済み。実際のLLMによるtool選択・結果利用、OpenClawの要求形状、実HTTPの逐次転送、disconnect時の回復・長時間負荷・追加の安全性試験は未検証。模擬テストファイルはリポジトリへ含めない。
