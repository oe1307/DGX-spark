# 設定テンプレートの使用方法

このディレクトリは、2026-12-13以降の構築記録にある設定例を独立ファイル化したもの。元のMarkdownに掲載されている構成を抽出し、秘密情報・ホスト固有パスは変数またはプレースホルダーで表現している。実機から直接エクスポートしたファイルではなく、テンプレート自体の実機適用・構文検証は未実施。稼働中の環境にはそのまま上書きしない。

| ファイル | ホストでの配置先 | 備考 |
|---|---|---|
| [qwen.compose.yaml](qwen.compose.yaml) | ~/local-ai/inference/qwen/compose.yaml | イメージdigest固定、HOST_HOME必須 |
| [litellm.config.yaml](litellm.config.yaml) | ~/local-ai/gateway/config.yaml | local-fast、マスターキーは環境変数 |
| [litellm.service](litellm.service) | /etc/systemd/system/litellm.service | USER_NAME、USER_GROUP、USER_HOMEを置換 |
| [webui.compose.yaml](webui.compose.yaml) | ~/local-ai/webui/compose.yaml | 既存ローカルimage tagとexternal volume |
| [searxng.compose.yaml](searxng.compose.yaml) | ~/local-ai/search/searxng/compose.yaml | secretを.envで設定 |
| [searxng.settings.yml](searxng.settings.yml) | ~/local-ai/search/searxng/config/settings.yml | JSON検索有効 |
| [.env.example](.env.example) | 下記の個別.env作成時の参照 | 実際のキーを含まない説明用 |
| [opencode.v2.json](opencode.v2.json) | 新規の専用検証workspace/opencode.json | 当面保留・再開用。V2、P0・非管理キー・隔離確認後のみ使用。既存設定を上書きしない。[導入手順](../opencode.md) |
| [agent_proxy.py](agent_proxy.py) | 一時検証ディレクトリ（[試験手順](../agent-proxy.md)） | localhost専用試作・実機ASGI基本試験PASS、常駐化未適用。既存Gatewayの設定を変更しない |
| [agent-pilot-prepare.sh](agent-pilot-prepare.sh) | 管理者が通常ユーザーから既存pilot WORKを引数に実行 | 承認済み専用guard・一時unit・再plan。実機第1段階成功。[手順・切戻し](../agent-proxy.md) |
| [agent-pilot-apply.sh](agent-pilot-apply.sh) | 通常ユーザーから既存pilot WORKを引数に実行 | 第2段階：全拒否applyと所有bridge限定許可。構文・合成9ケース確認、実機apply成功、許可未追加。[手順・切戻し](../agent-proxy.md) |
| [agent-pilot-connect.sh](agent-pilot-connect.sh) | 通常ユーザーから既存pilot WORKを引数に実行 | 成功済みapplyの続行専用、限定許可のみ、構文・合成9ケースPASS、実機host networking検出で停止、3.11節診断優先（再実行しない）。[手順](../agent-proxy.md) |

| [agent-pilot-install-guard.sh](agent-pilot-install-guard.sh) | 既存root専用WORKを引数にrootで実行 | boot-assets保存済み環境に専用guard unitを新規導入。独立namespace試験とunit検証を含む。実機導入PASS、再起動未検証。[3.33節](../agent-proxy.md) |

| [agent-pilot-stage-inference.sh](agent-pilot-stage-inference.sh) | 既存root専用WORKを引数にrootで実行 | 永続proxy/relayを別名で準備。systemd verify・暗号化credential読込を確認、新proxy/relayは未起動。実機準備PASS、切替未実施。[3.34節](../agent-proxy.md) |

| [agent-pilot-cutover-inference.sh](agent-pilot-cutover-inference.sh) | 既存root専用WORKを引数にrootで実行 | 永続unit準備成功後のみ。明示承認後に旧proxy/relayを切替、認証・guard・health確認、enable、失敗時に条件付き切戻し。実機切替PASS、切戻し・再起動未検証。[3.35節](../agent-proxy.md) |

| [agent-pilot-install-dashboard.sh](agent-pilot-install-dashboard.sh) | 既存root専用WORKを引数にrootで実行 | 永続dashboard forwardを変更なしplanで制御。承認後にデータ退避とforwardのみ切替。実機切替・enable PASS、再起動/復元未検証。[3.37節](../agent-proxy.md) |

| [agent-pilot-recover-runtime.py](agent-pilot-recover-runtime.py) | 既存root専用WORKを引数にrootで実行 | 再起動後のruntime-only updateに限定した承認付き復旧。退避・最新plan・結果検証・dashboard起動。無人apply不可。実機復旧PASS、archive復元・再起動後UI実推論未検証。[3.39節](../agent-proxy.md) |

| [remote-access/desktop-commander.service](remote-access/desktop-commander.service) | ~/.config/systemd/user/desktop-commander.service | ZeroBrewのNode.js/npxを使うユーザーunit、enable・linger。元の構成は実機Online確認済み。テンプレート直接適用は未検証 |
| [remote-access/desktop-commander.service.d/override.conf](remote-access/desktop-commander.service.d/override.conf) | ~/.config/systemd/user/desktop-commander.service.d/override.conf | OS CAを使用。2変数の実機適用後に接続成功。既存drop-inを上書きしない |

## 1. 適用時の注意

現在の実機では既に全サービスが動作している。設定の見直しや新しいホストでの再現時だけ使用する。まず [handoff.md](../handoff.md)、[operations.md](../operations.md)、[versions.md](../versions.md) を参照し、現在のファイルとの差分を確認する。

リポジトリ内で直接Composeを起動せず、従来のホストディレクトリへ配置する。Composeのプロジェクト名、相対パス、volume名が変わると意図しないコンテナやデータ領域を作る可能性がある。現在のコンテナやvolume名を確認し、停止が必要な場合はタスク終了とバックアップを先に行う。旧UIコンテナとの二重起動を避ける。

- Qwen：`HOST_HOME` を実際のホームの絶対パスに設定し、sudo実行時に/rootを誤って参照しない。新規ホストではキャッシュディレクトリと固定digestのイメージを準備する。[推論手順](../inference.md)
- Remote Desktop Commander：一般ユーザーのunit。`command -v node` と `command -v npx` で実際のパスを確認し、CAファイルを確認。既存unit・drop-inを保全し、`systemd-analyze --user verify`、daemon-reload、enable/lingerとOnline確認を行う。実際の手順・停止・リスクは [Remote Desktop Commander](../remote-access/desktop-commander.md)。
- LiteLLM：仮想環境、既存.env、正しいホストユーザーとグループを確認する。テンプレートのUSER_NAME/USER_GROUP/USER_HOMEを全て置換し、systemd unitはsystemd-analyze verifyで確認。[Gateway手順](../gateway-webui.md)
- Open WebUI：実機のローカルタグlocal/open-webui:spark-verifiedとnamed volume open-webuiを参照するため、新規ホストでは厳密なイメージ参照の取得、タグ付け、volume作成またはバックアップ復元が必要。`external: true` を外して意図せず空volumeへ移行しない。
- SearXNG：config/settings.ymlの場所と.envを確認する。latestは構築時の指定で、再現用のdigest固定は未実施。起動前に [versions.md](../versions.md) で確認する。

## 2. .envと秘密情報

.env.exampleは3つのディレクトリで使う変数を列挙した説明用。1つのファイルを全サービスへコピーするものではない。現用.envは絶対に上書きせず、サービス別に必要な変数だけを保存する。

| 配置 | 変数 |
|---|---|
| ~/local-ai/inference/qwen/.env | HOST_HOME（実機の絶対パス） |
| ~/local-ai/gateway/.env | LITELLM_MASTER_KEY（既存の値、または新規時生成） |
| ~/local-ai/search/searxng/.env | SEARXNG_SECRET（既存の値、または新規時生成） |

新規構築時のみ、次のように作成できる。ディレクトリはあらかじめ作成しておく。既存ファイルには触れず、必要な変数がなければ安全に確認・追記する。

```bash
(
  umask 077
  test -e "$HOME/local-ai/inference/qwen/.env" ||
    printf 'HOST_HOME=%s\n' "$HOME" > "$HOME/local-ai/inference/qwen/.env"
  test -e "$HOME/local-ai/gateway/.env" ||
    printf 'LITELLM_MASTER_KEY=sk-%s\n' "$(openssl rand -hex 32)" > "$HOME/local-ai/gateway/.env"
  test -e "$HOME/local-ai/search/searxng/.env" ||
    printf 'SEARXNG_SECRET=%s\n' "$(openssl rand -hex 32)" > "$HOME/local-ai/search/searxng/.env"
)
chmod 600 ~/local-ai/gateway/.env ~/local-ai/search/searxng/.env
```

実際の.env、展開済み設定、キーはGitHubへ追加しない。[security.md](../security.md) を参照する。

## 3. 適用・検証

各ディレクトリでバックアップ・差分確認後、秘密が展開された設定を出力しないように、構文の確認には以下を使う。

```bash
cd ~/local-ai/inference/qwen
sudo /usr/bin/docker compose config --quiet
cd ~/local-ai/webui
sudo /usr/bin/docker compose config --quiet
cd ~/local-ai/search/searxng
sudo /usr/bin/docker compose config --quiet
sudo systemd-analyze verify /etc/systemd/system/litellm.service
```

これはホストに配置した設定の構文確認例であり、まだ実行していない場合は検証済みと記録しない。実行中の構成に差分がある場合も自動で適用せず、意図した変更か確認する。

起動・停止・ロールバックは [inference.md](../inference.md)、[gateway-webui.md](../gateway-webui.md)、[web-search.md](../web-search.md) の各手順を参照する。health、日本語推論、Gateway経由のTool Calling、Web検索まで回帰確認する。

Open WebUIの管理画面に保存されるBearerキー、モデル機能設定・Native Web検索の最終設定等は、これらのComposeファイルだけでは再現されない。UIの既存volumeや安全なバックアップを復元し、必要に応じて管理画面を設定する。

## 4. 更新ルール

設定変更のたびに現用テンプレートと該当ドキュメントを整合させる。確認済みrevision・digestは [versions.md](../versions.md)、理由は [decisions.md](../decisions.md)、実機の変更履歴は [changelog.md](../changelog.md) へ記録する。
