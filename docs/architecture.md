# 構成と引き継ぎ時点

記録日：2026-12-13（JST）。根拠は構築時の提供されたターミナル出力、Open WebUI画面、これまでのモデル調査・設計議論。実機確認と推奨値・未検証の計画を区別する。公開用にホスト名、OSユーザー名、固有ID、実際の検索テーマ等を一般化した。

## 要件と設計方針

- DGX Sparkは1台、SSDは4 TB。導入難易度は問わず、精度優先。
- 用途：日本語チャット、コーディング、Deep Research、個人AI・PC操作、MCP・外部サービス・業務自動化のすべて。
- 通常利用と高精度モデルを使い分ける。許容速度、最終コンテキスト長、画像入力の必須性、ネット接続条件、並列数は未確定。初期は単一ユーザー・1～2シーケンス。
- 推論とエージェントをOpenAI互換APIで分離し、モデルを交換可能にする。大規模モデルを同時に常駐させない。
- 重み・KVキャッシュ・GPUメモリに加え、OSとサービスのRAM余裕を維持する。
- 画像入力はモデル側の候補能力であり、実際の画像処理は未テスト。LLM推論はローカルだがWeb検索は外部通信を伴う。

## ハードウェアとOS

| 項目 | 実機ログの値 |
|---|---|
| GPU | NVIDIA GB10、compute capability 12.1 |
| CPU | ARM64 / aarch64、20 CPU（Docker報告） |
| 統合メモリ | 公称128 GB、Linux 121 GiB、Docker報告121.7 GiB |
| ストレージ | NVMe公称4 TB、ルート約3.7 TiB、構築前空き約3.5 TiB（使用57 GiB） |
| OS | Ubuntu 24.04.5 LTS、DGX release package 7.6.0 |
| OTA meta | dgx-spark-ota-update-meta 26.09.3 |
| カーネル | 7.0.0-1027-nvidia |
| ページサイズ | 4096 bytes（4 KiB） |
| GPUドライバ | 580.196.07、nvidia-smi CUDA 13.0 |
| Docker Engine / CLI | 29.6.2、aarch64、systemdでactive/enabled |
| Docker Compose / Buildx | 5.2.0 / 0.35.0 |
| containerd.io | 2.2.5 |
| NVIDIA Container Toolkit | 1.20.2、CDIでGPUを認識 |
| Dockerストレージ | overlayfs / containerd snapshotter、/var/lib/docker |
| Swap | 15 GiB、構築前未使用 |
| デスクトップ | GNOME/Xorg稼働、GPU温度36～38℃（初期確認時） |

公称メモリ帯域273 GB/s、FP4演算性能1 PFLOPS、ConnectX-7接続200 Gbpsは前回調査で参照した仕様であり実測ではない。[NVIDIA hardware overview](https://docs.nvidia.com/dgx/dgx-spark/hardware.html)

## 稼働サービス

| サービス | アドレス | 管理・永続化 |
|---|---|---|
| Qwen vLLM（qwen38） | 127.0.0.1:8000 | Compose、restart unless-stopped、ホストキャッシュ |
| LiteLLM | 127.0.0.1:4000/v1 | systemd litellm.service、enabled、.env |
| Open WebUI（open-webui） | 127.0.0.1:8080 | Compose、restart unless-stopped、external volume open-webui |
| SearXNG（searxng） | 127.0.0.1:8888/search | Compose、restart unless-stopped、設定・キャッシュ永続化 |
| クライアント | localhost:18080（Mac例） | SSHポートフォワーディング |

Open WebUIとQwenはhost networking、SearXNGはbridge networking＋127.0.0.1:8888→8080。LiteLLMはホストのPython仮想環境。Qwenの内部モデルIDは `nvidia/Qwen3.8-Flash-Next-FP4-Local`、LiteLLM側の公開名は `local-fast`。LiteLLMのBearerキーはローカルで管理する。

## リモートアクセス（2026-12-14追記）

ローカルLLMの推論・UI・sandboxとは独立した管理経路として、Remote Desktop Commanderを一般ユーザー権限で導入。DGX Spark側から外部Remote MCPへTLS接続し、認証済みクライアントからローカルMCPの操作を行う。systemdユーザーサービス `desktop-commander.service`、enable、lingerを設定。UbuntuのCA証明書をNode.jsへ追加して起動成功・保存済みセッション復元・Onlineを確認した。OS再起動後の接続・GUI操作・既存サービスの回帰は未検証。ローカルAPIの公開やsandbox設定の変更は今回の記録にない。[構築・運用手順](remote-access/desktop-commander.md) / [セキュリティ](security.md)。

## 実機ディレクトリ

以下はホスト上の配置。リポジトリのファイル構造とは別である。

```text
~/local-ai/
├── inference/
│   └── qwen/
│       ├── compose.yaml
│       └── compose.yaml.bak
├── gateway/
│   ├── .venv/
│   ├── .env
│   ├── config.yaml
│   └── requirements.lock.txt
├── webui/
│   └── compose.yaml
├── search/
│   └── searxng/
│       ├── compose.yaml
│       ├── .env
│       └── config/settings.yml
├── backups/
│   └── open-webui-XXXXXX/
├── logs/
│   ├── qwen38-first-startup.log
│   └── qwen38-first-inspect.json
├── agents/
├── benchmarks/
└── data/
```

- モデル・コンパイルキャッシュ：`~/.cache/huggingface`、`~/.cache/vllm`、`~/.cache/flashinfer`、`~/.cache/b12x`、`~/.triton`。
- Docker named volume `open-webui`、SearXNGのCompose管理volume `searxng_searxng-data`。
- systemd unit：`/etc/systemd/system/litellm.service`。
- 旧Open WebUIコンテナ `open-webui-before-compose` は停止状態で退避（削除実績なし）。同じvolumeを二重に書き込ませない。

## 進捗

| 項目 | 状態 |
|---|---|
| Docker・CUDA・PyTorch・B12X | 確認済み |
| Qwen 64K・日本語推論・Reasoning | 確認済み |
| vLLM直接およびLiteLLM経由のTool Calling | 確認済み |
| Qwen・Open WebUI・SearXNGのCompose化 | 完了 |
| LiteLLMのsystemd化、各サービス自動起動設定 | 設定済み（再起動総合テストは未実施） |
| Open WebUIのデータ移行 | 既存volume再利用、UI動作確認、バックアップ1.12 GB |
| SearXNG JSON検索 | ホスト25件、Open WebUIコンテナ28件 |
| Native Web検索・ページ取得・URL付き回答 | 画面で確認済み |
| 64Kコンテキストの長文検索対策 | 初回上限超過後、同じ質問で回答生成に成功。最終保存設定の全項目は未採取 |
| Gateway経由の画像入力、長文・並列・長時間運用 | 未検証 |
| NemoClaw / OpenShell CLI | v0.1.0 / 0.1.10導入済み、配布元検証成功。gateway・assistant sandbox稼働、承認付き再起動後runtime復旧確認済み |
| OpenClaw | 専用推論relay・dashboard・Mac SSHトンネル・日本語推論・ファイル読取回帰確認済み。[詳細](agent-proxy.md) |
| MCP | 合成stdio用mcppilot一時追加・回答照合・限定削除成功、native trace未確認。独立検索MCPはsocket activation/PrivateNetwork/AF_UNIX限定の実機試験、別UID/専用UDS・二重承認によるSearXNG実検索1回（5件）・host-only復元成功。専用unit/socket停止・未enable、egress units退避。OpenShell検索接続・恒常運用未導入。[詳細](mcp.md) |
| OpenCode、Hermes、RAG、DeepSeek | OpenCode保留、その他未導入 |

## 次の担当者へ

まず [operations.md](operations.md) の現状確認を実行し、動作構成・バージョンを採取する。検索結果の品質や64Kの長時間安定性は [validation.md](validation.md) で評価する。Mac向けOpenCodeは直近の需要がないため当面保留。P0の残項目を確認し、次は [roadmap.md](roadmap.md) の検索専用MCP・Playwright連携の設計と段階的検証へ進む。既存assistantを維持し、恒常構成は起動gate・復旧と整合させる。DeepSeek用の64 KiBカーネルやGPUモジュールへの変更は未実施であり、安易に変更しない。

## 引き継ぎ・管理用ドキュメント

- [AGENTS.md](../AGENTS.md)：AIエージェント向け作業方針。
- [handoff.md](handoff.md)：直近の状態と次の作業。
- [versions.md](versions.md)：バージョン・digest・revisionと採取手順。
- [decisions.md](decisions.md)：技術選定・設計判断。
- [security.md](security.md)：認証・権限・信頼境界。
- [changelog.md](changelog.md)：構築・変更の時系列履歴。
- [configs/guide.md](configs/guide.md)：公開用設定テンプレートと利用方法。
