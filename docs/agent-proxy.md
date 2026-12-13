# 推論専用認証プロキシ（P2 pilot）

2026-12-13。**試作コード・模擬上流で34件のテスト成功、DGX Spark実機未適用。** 現在の [agent_proxy.py](configs/agent_proxy.py) はlocalhost専用。OpenShell sandboxからの接続はまだできない。既存Gatewayを変更せず認証分離するための段階的検証とする。

## 1. 制限・試作の理由

現在のLiteLLMはマスターキー認証で、検査対象のDB設定はなし。別インスタンスやPostgreSQL、既存Gateway再起動を避けるため、小さな認証プロキシを試作した。これは独立したLiteLLM仮想キーではない。信頼されたプロキシが上流キーを保持し、別のランダムBearerキーを受け付ける。

- upstreamは127.0.0.1:4000固定、モデルはlocal-fast固定、HTTPリダイレクト・環境プロキシ・任意ヘッダ転送は無効。
- GET /v1/models と POST /v1/chat/completions のみ。管理API、他モデル、任意upstream、extra_body、metadata、画像URL、未知のリクエスト項目を拒否。テキスト・function toolのみ。
- SSEとJSON応答、Tool Calling用のリクエスト形式を扱う。1プロセス1リクエスト、入力2 MiB、出力8 MiB、最大出力4096 tokens（初回案）、上流読み取りinactivity timeout 300秒、接続5秒、入力読み取り15秒。上流エラーの本文や任意ヘッダは転送しない。
- 127.0.0.1だけで待ち受け、接続元も127.0.0.1に限定、forwarded headerを信頼しない。実運用のbridge側待受・TLS/接続元制御は未実装。ASGIアプリのチェックは実際のネットワーク隔離やOS sandboxの代替ではない。
- 実機Gatewayの既存venvで利用可能なライブラリだけを用いる案。追加インストール・更新は行わず、互換性がなければ止める。

## 2. DGX Sparkでの一時検証（未実施）

管理ユーザーの通常シェルで実行。公開リポジトリのコードは固定commitから取得してSHA-256を照合する。以下のSOURCE_REFはこのファイルを含む確認済みcommitに置き換える。通常のGitHub認証やローカルcheckoutが必要な場合は管理者が行う。秘密や生ログを共有しない。

~~~bash
/bin/bash <<'BASH'
set -eu
set +x
umask 077

SOURCE_REF=REPLACE_WITH_VERIFIED_COMMIT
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

## 3. 後続のネットワーク構築（未実施・事前確認が必要）

現状のplanは9件create、complete:false。対象のbridge 172.30.96.0/24はまだ未作成で172.30.96.1へのbindは通常失敗する。NemoClaw所有予定のネットワークを別途手動作成しない。候補は、専用IPへの限定待受とbootstrapのためのFreeBind等、ホストファイアウォールの接続元・インターフェース制限、独立した非管理キー、専用の非rootサービス、root管理下の状態と秘密の配布を組み合わせる方法。管理CLIとsandboxには必要な認証情報だけを渡し、gh・SSH等は渡さない。既存LiteLLMのmaster keyはプロキシのみが持つ。bridge上のHTTPを用いる場合は平文通信リスクの評価、他のネットワークからの拒否・鍵の独立性の実測が必要。HTTPSの場合はOpenShellの証明書信頼方法も確認する。

本試作はbridge接続・サービス永続化・TLSを実装しない。実機の試験、ネットワーク変更の影響と復旧案を確認し、ユーザーに確認後に進む。既存デプロイUID、YAML、stateを保持し、新しいplanで差分を確認する。まだapplyしない。

## 4. 模擬試験結果（2026-12-13）

Python実行環境で構文確認と一時pytest 34件を実施し全件PASS。模擬HTTP上流・ASGI経由で認証拒否、経路拒否、モデル・上流変更・不正引数・画像URL拒否、応答フィルタ、上流エラー・redirect、並列拒否、リクエスト上限、loopback限定、JSON/SSE/function toolリクエスト転送を検証。実際のLLMによるtool選択・結果利用、実機依存ライブラリ・OpenClawの要求形状、実HTTPの逐次転送、disconnect時の回復・長時間負荷・追加の安全性試験は未検証。模擬テストファイルはリポジトリへ含めない。
