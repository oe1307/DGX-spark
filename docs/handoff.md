# 作業引き継ぎ

最終記録日：2026-12-13（JST）。このファイルは直近の再開地点を管理する。長期的な予定は [roadmap.md](roadmap.md)、履歴は [changelog.md](changelog.md) を参照。現時点の記録と実際のホスト状態は作業開始時に照合する。

## 1. 目標と現在地

DGX Spark 1台で高精度なローカルLLMと全用途対応エージェントを構築する。精度優先・導入難易度不問。通常モデルと高精度モデルをタスク単位で切り替える方針。現在は通常推論、チャット、Native Tool Calling、Native Web検索まで動作した段階。

| 項目 | 最終確認・状態 |
|---|---|
| Qwen / vLLM B12X | 実機動作確認済み。64K、FP8 KV、2 sequences、MTP 4、gpu-memory-utilization 0.8 |
| Qwen Docker Compose | 移行済み、イメージdigest固定、restart unless-stopped |
| LiteLLM | systemd active/enabled確認、local-fast、Reasoning・Tool Calling正常 |
| Open WebUI | Compose化、既存volumeを再利用、UIから回答確認。移行時バックアップ1.12 GB |
| SearXNG | Compose稼働、ホスト・UIコンテナからJSON取得成功 |
| Native Web検索 | 検索、再検索、URL取得、情報源付き最終回答の生成成功 |
| コンテキスト管理 | 64K上限超過の後、同一質問の新規チャットで最終回答に成功。最終保存設定は未採取 |
| OpenCode / NemoClaw / Hermes | 未導入 |
| DeepSeek / Strata / TensorFold / Project Maya | 未導入。比較・高精度候補 |
| MCP / Playwright / 独自RAG / LangGraph | 未導入 |
| 再起動・復旧試験 | 自動起動設定済み。OS再起動後の総合試験、バックアップ復元試験は未実施 |

現在の設定例は [configs/guide.md](configs/guide.md)、全体構成は [architecture.md](architecture.md)。テンプレートは参考であり、実機へ自動適用されたものではない。

## 2. 現在のサービスとアクセス

| サービス | 接続先 | ホストの管理場所 |
|---|---|---|
| Qwen vLLM | 127.0.0.1:8000 | ~/local-ai/inference/qwen/compose.yaml、qwen38 |
| LiteLLM | 127.0.0.1:4000/v1 | ~/local-ai/gateway/config.yaml、.venv、.env、litellm.service |
| Open WebUI | 127.0.0.1:8080 | ~/local-ai/webui/compose.yaml、open-webui volume |
| SearXNG | 127.0.0.1:8888/search | ~/local-ai/search/searxng/compose.yaml、config/settings.yml、.env |

クライアント例：SSHでローカル18080番をSparkの8080番へ転送し、ブラウザでlocalhost:18080を開く。ユーザー名、ホスト名、APIキーは安全なローカル環境で確認する。

```bash
ssh -N -L 18080:127.0.0.1:8080 USER@SPARK_HOST
```

## 3. 直近の結果・注意点

- Gateway経由のTool Calling：引数生成1.88秒、最終回答3.23秒、合計5.11秒でPASS。実ツールの外部通信は含まない。
- 通常の短い日本語回答の安定生成区間：約38.9 tokens/s。モデル初期化649.37秒（全ダウンロード時間ではない）。
- 2026-12-13 P0再確認（ユーザー実機出力）：LiteLLM active/enabled、Qwen/Open WebUI healthy、SearXNG稼働、4ポートは127.0.0.1、vLLM health 200。SearXNG追加後のMemAvailable 14 GiB、Swap 5.0 GiB、vmstatの初回累積値を除く4区間でsi/so 0、SSD空き3.3 TiB。新規の負荷試験ではない。[validation.md](validation.md)参照。
- Web検索の初回はモデルにツールが渡らず、グローバル・モデル・チャット設定の調整後に成功。複数検索で25ソースを収集した際にContextWindowExceededError。検索結果数3、URL取得6000文字等を対策として提案し、最終画面では同じ質問で根拠URL付き回答が生成された。適用された数値の全項目と引用事実性は別途確認する。
- LiteLLM 1.113.4、Open WebUI 0.14.0、3コンテナの稼働イメージID/RepoDigest、シェルPython 3.15.3を採取済み。[versions.md](versions.md)参照。HF snapshot候補は `b9ce18a6887e18c089fdea8509a33e63429a3300`（唯一のsnapshotとrefs/mainが一致）、稼働中revisionの確定・固定、B12X独立版、Gateway venv Python版、KV cache確保容量は未取得。
- ZeroBrewのPodmanがdockerを隠しているため、ホストでは必ず標準の/usr/bin/dockerを使用する。現用の4 KiBカーネル、GPUドライバ、Swap設定は当面変更しない。
- 旧UIコンテナopen-webui-before-composeと1.12 GBバックアップは記録時点で退避されていた。旧新のコンテナを同じvolumeで同時起動しない。UIのセッション用秘密鍵の永続化も確認する。

## 4. 次に行うこと

### P0：基準環境の再確認と不足データの採取

- [x] サービス稼働、4ポートのlocalhost待受、vLLM healthを再確認（2026-12-13）。
- [ ] LiteLLMの認証付きlocal-fast確認、キーなし/不正キー拒否、DB設定有無、SearXNG JSON APIの再確認。zshの特殊変数pathをループ変数にしたため一時的にPATHを上書きした。新規SSHセッションから [opencode.md](opencode.md) の認証確認を実行。
- [x] 稼働イメージID/RepoDigest、LiteLLM/Open WebUI版、シェルPython版を採取し [versions.md](versions.md) に記録。
- [ ] HF稼働revision、B12X独立版、Gateway venv Python版を追加確認。
- [ ] Web検索の最終保存値、Function Calling設定、不要ツールの有効状態をUIで確認して [web-search.md](web-search.md) に反映する。
- [x] free、vmstat、SSD容量、KV cache使用率ログを取得し [validation.md](validation.md) に追記。
- [ ] KV cache確保容量・最大concurrencyの初期化ログを確認。
- [ ] OS再起動テストとバックアップ復元テストを別の保守作業として計画する。実行中の処理を保存し、ユーザーの確認を得てから行う。

```bash
systemctl is-active litellm
systemctl is-enabled litellm
sudo /usr/bin/docker ps
ss -lntp | grep -E ':(4000|8000|8080|8888)\b'
curl -sS -o /dev/null -w 'vLLM HTTP %{http_code}\n' http://127.0.0.1:8000/health
free -h
vmstat 1 5
df -h /
```

### P1：OpenCode

2026-12-13引き継ぎ再開：公式V2仕様とv2.5.1の配布情報を確認し、[導入準備・P0認証確認・段階検証](opencode.md) と [読み取り専用テンプレート](configs/opencode.v2.json) を整備。初回は隔離したクライアント側を推奨する案。ユーザー提供のP0ログを一部採取済み。クライアントMacはDarwin arm64、OpenCodeはPATH上で未検出。固定版の専用ディレクトリへの展開・版確認は認証分離前に実施可能だが、非管理キー発行可否、隔離実行環境、設定・Tool Callingの動作は未確認。現用Gatewayのマスターキーをエージェントへ配布せず、非管理キーと隔離の確認後に接続する。P0の未確認項目とP1の実機検証は未完了。

- [ ] 初回実行はMacを候補とし、固定版の展開・バージョン確認、専用ユーザー/VM等の隔離を確認。公式V2互換プロバイダー設定例は準備済み。
- [ ] local-fastに接続。Sparkからは127.0.0.1:4000/v1、別ホストからは認証付きSSHトンネル等を利用する。キーはローカル環境変数等で提供。
- [ ] まず読み取り専用のリポジトリ調査、次に隔離作業ディレクトリの小さな編集・テスト、差分レビュー、Tool Calling往復で検証する。
- [ ] shellや外部書き込み権限を必要な範囲に限定し、READMEの扱い・テストコードの管理等は [AGENTS.md](../AGENTS.md) に従う。
- [ ] 実際に導入できた版・設定・検証結果と障害を記録する。

### P2以降

NemoClaw/OpenClawとOpenShell → MCP/Playwright → 高精度モデル（DeepSeek公式重みとspark-ds41f） → モデル排他管理 → 独自RAG・Deep Research。高精度モデルのホスト要件は未検証で、現在の4 KiBカーネルを無断で変更しない。[roadmap.md](roadmap.md) を参照する。

## 5. 引き継ぎ更新ルール

新しい作業終了時に、日付、変更したサービス、実機確認の結果、未確認点、次の一手を更新する。実機情報が取れない場合は未取得のままとし、提案を適用済みと記録しない。バージョン・技術判断・時系列履歴は対応する文書に分離し、重複した記述が古くならないようにする。
