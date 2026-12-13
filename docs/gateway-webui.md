# LiteLLMとOpen WebUI

[構成](architecture.md) | [推論](inference.md) | [Web検索](web-search.md)

LiteLLMはホストの仮想環境＋systemd、Open WebUIはDocker Composeで稼働。

## 1. LiteLLM

```bash
mkdir -p ~/local-ai/gateway
cd ~/local-ai/gateway
python3 -m venv .venv
.venv/bin/python -m pip install 'litellm[proxy]'
.venv/bin/python -m pip freeze > requirements.lock.txt
```

既存仮想環境があれば再インストール不要。実機venvのLiteLLM 1.113.4を [versions.md](versions.md) に記録。requirements.lock.txtの内容は未採取。`config.yaml`：

```yaml
model_list:
  - model_name: local-fast
    litellm_params:
      model: openai/nvidia/Qwen3.8-Flash-Next-FP4-Local
      api_base: http://127.0.0.1:8000/v1
      api_key: local
      timeout: 1800
general_settings:
  master_key: os.environ/LITELLM_MASTER_KEY
```

DeepSeek未導入のためlocal-deepは未登録。LiteLLM単体でエンジンの起動・停止は制御できない。

APIキーの生成（新規時のみ）：

```bash
(
  umask 077
  test -e .env || printf 'LITELLM_MASTER_KEY=sk-%s\n' "$(openssl rand -hex 32)" > .env
)
chmod 600 .env
```

キーは `~/local-ai/gateway/.env` に保存。ローカルで確認する必要があれば `source ~/local-ai/gateway/.env; echo "$LITELLM_MASTER_KEY"`。ログ・スクリーンショット・Git・他人への共有に含めない。原則キーを表示せず認証確認。

### 初期の手動起動（現在はsystemd）

```bash
cd ~/local-ai/gateway
set -a
source .env
set +a
.venv/bin/litellm --config config.yaml --host 127.0.0.1 --port 4000
```

### systemd

既存の手動LiteLLMをCtrl+Cで停止し、4000番ポートが解放されてから切り替える。`/etc/systemd/system/litellm.service` テンプレート（USER_NAME、USER_GROUP、USER_HOMEを実際の値に置換）：

```ini
[Unit]
Description=LiteLLM Local API Gateway
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=USER_NAME
Group=USER_GROUP
WorkingDirectory=USER_HOME/local-ai/gateway
EnvironmentFile=USER_HOME/local-ai/gateway/.env
Environment=PYTHONUNBUFFERED=1
ExecStart=USER_HOME/local-ai/gateway/.venv/bin/litellm --config USER_HOME/local-ai/gateway/config.yaml --host 127.0.0.1 --port 4000
Restart=on-failure
RestartSec=5
TimeoutStopSec=60

[Install]
WantedBy=multi-user.target
```

```bash
sudo systemd-analyze verify /etc/systemd/system/litellm.service
ss -lntp | grep ':4000'
sudo systemctl daemon-reload
sudo systemctl enable --now litellm
sudo systemctl status litellm --no-pager
```

実機ではactive、enabled、/v1/models取得成功。activeでもAPI初期化完了とは限らない。

```bash
source ~/local-ai/gateway/.env
curl -fsS http://127.0.0.1:4000/v1/models \
  -H "Authorization: Bearer $LITELLM_MASTER_KEY" | python3 -m json.tool
curl -fsS http://127.0.0.1:4000/v1/chat/completions \
  -H "Authorization: Bearer $LITELLM_MASTER_KEY" \
  -H 'Content-Type: application/json' \
  -d '{"model":"local-fast","messages":[{"role":"user","content":"日本語で簡潔に自己紹介してください。"}],"max_tokens":512}' \
  | python3 -m json.tool --no-ensure-ascii
```

成功時にlocal-fast、日本語content、reasoning_content（元のreasoningがprovider_specific_fieldsにも存在）、stop終了を確認。owned_by=openaiはOpenAI互換provider表記で、クラウド推論送信を示さない。max_input_tokens/max_output_tokens=65536は各々を同時に使える意味ではなく、入力＋出力がモデル上限内に収まる必要がある。

## 2. Open WebUI

初回は `ghcr.io/open-webui/open-webui:main` を取得、`docker run -d --name open-webui --network host`、環境変数HOST=127.0.0.1、PORT=8080、ENABLE_OLLAMA_API=false、OPENAI_API_BASE_URL=http://127.0.0.1:4000/v1、`-v open-webui:/app/backend/data` で起動。GPU割当なし。

現在は動作したイメージをローカルタグで固定し、同一named volumeを再利用するCompose運用。移行手順：

```bash
sudo /usr/bin/docker inspect open-webui \
  --format '{{range .Mounts}}{{println .Type .Name .Destination}}{{end}}'
sudo /usr/bin/docker inspect open-webui --format '{{.HostConfig.NetworkMode}}'
mkdir -p ~/local-ai/webui ~/local-ai/backups
cd ~/local-ai/webui
IMAGE_ID=$(sudo /usr/bin/docker inspect --format '{{.Image}}' open-webui)
sudo /usr/bin/docker image tag "$IMAGE_ID" local/open-webui:spark-verified
```

実機はvolume open-webui /app/backend/data、network host。新規ホストにはvolumeとローカルタグがないため新規volume・イメージ取得とタグ付け、またはバックアップ復元が必要。

`~/local-ai/webui/compose.yaml`：

```yaml
services:
  open-webui:
    image: local/open-webui:spark-verified
    container_name: open-webui
    restart: unless-stopped
    network_mode: host
    environment:
      HOST: "127.0.0.1"
      PORT: "8080"
      ENABLE_OLLAMA_API: "false"
      OPENAI_API_BASE_URL: "http://127.0.0.1:4000/v1"
    volumes:
      - open-webui:/app/backend/data
    logging:
      driver: json-file
      options:
        max-size: "20m"
        max-file: "3"
volumes:
  open-webui:
    external: true
    name: open-webui
```

```bash
sudo /usr/bin/docker compose config --quiet
BACKUP_DIR=$(mktemp -d "$HOME/local-ai/backups/open-webui-XXXXXX")
sudo /usr/bin/docker stop open-webui
sudo /usr/bin/docker cp open-webui:/app/backend/data/. "$BACKUP_DIR/"
# バックアップ成功を確認してから実行
sudo /usr/bin/docker rename open-webui open-webui-before-compose
sudo /usr/bin/docker compose up -d --pull never
sudo /usr/bin/docker compose ps
sudo /usr/bin/docker compose logs --tail 30
```

実機では1.12 GBバックアップ、移行成功。旧コンテナは停止したまま保管。初期ログでWEBUI_SECRET_KEYの新規生成が表示されたためセッション秘密鍵の永続化は別途確認する。実機APIのversion 0.14.0、上流RepoDigestとimage IDは [versions.md](versions.md) に採取済み。既存Composeへの変更は未実施。

ロールバック（必要時のみ、新旧同時起動不可）：

```bash
cd ~/local-ai/webui
sudo /usr/bin/docker compose down
sudo /usr/bin/docker rename open-webui-before-compose open-webui
sudo /usr/bin/docker start open-webui
```

データ形式が変わっていればバックアップから復元。`down -v` やvolume削除を不用意に行わない。

### リモートアクセス

クライアント（Mac等）：

```bash
ssh -N -L 18080:127.0.0.1:8080 USER@SPARK_HOST
```

ブラウザで http://localhost:18080 を開く。ホスト名が解決しない場合はSSH接続先を置換。インターネットへ公開しない。

### Connections設定

管理者パネル → 設定 → 接続 → OpenAI互換接続の編集。

| 項目 | 値 |
|---|---|
| 接続タイプ | 外部（OpenAI互換） |
| URL | http://127.0.0.1:4000/v1 |
| 認証 | Bearer |
| APIキー | LiteLLMのキー（実値は収録しない） |
| APIの種類 | チャット補完 |
| Cookieを転送 | OFF推奨 |
| ヘッダー・パススルー・Prefix ID・タグ | 空欄 |
| プロバイダー | デフォルト |
| モデルID | 空欄（/v1/modelsから取得） |
| Ollama | OFF |

元画面ではCookie転送ONのためOFFを推奨したが最終保存状態は未採取。127.0.0.1が機能するのはhost networkingを使用するため。bridgeに変更するときは接続経路を見直す。

新規チャットでlocal-fastを選択、日本語回答を確認済み。Reasoning、メモリ・ナレッジ等のツール利用表示、ユーザーへの追加質問UIを画面で確認。長期記憶の実際の保存・検索精度は未検証。Web検索は [web-search.md](web-search.md) 参照。

初期個人利用ではLiteLLMマスターキーをUIで使用。2026-12-13に /v1/models のキーなし401、不正キー401、正規キー200、local-fastを実機確認した。検査対象のDB設定はなし（詳細は [validation.md](validation.md)）。エージェント用の非管理認証は未導入。Mac向けOpenCodeは保留のため、そのためだけのDB追加やGateway設定変更を行わず、汎用エージェントの導入時に認証方式・DB要件を確認する。

参考：[LiteLLM OpenAI互換](https://docs.litellm.ai/docs/providers/openai_compatible)、[Open WebUI Quick Start](https://docs.openwebui.com/getting-started/quick-start/)
