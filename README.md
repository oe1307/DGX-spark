# DGX Spark

NVIDIA DGX Spark 1台の構築・検証・運用記録。ローカルLLMとAIエージェント基盤に加え、リモートアクセスやホスト運用の手順を管理する。

## ローカルLLM・AIエージェント基盤

日常チャット、Web調査、コーディング、個人アシスタント、PC操作、業務自動化を対象とし、将来的に通常モデルと高精度モデルをタスク単位で切り替える。

**2026-12-13時点：通常モデル・チャット・Native Tool Calling・Web検索まで実機で動作確認済み。高精度モデルと専用エージェントは未導入。**

## 現在の構成

| 項目 | 採用構成 |
|---|---|
| ハードウェア | DGX Spark（GB10、128 GB統合メモリ、4 TB NVMe） |
| LLM | [Qwen3.8-Flash-Next-FP4-Local](https://huggingface.co/nvidia/Qwen3.8-Flash-Next-FP4-Local) |
| 推論エンジン | vLLM + B12X（Docker Compose） |
| 量子化 | NVIDIA QAD NVFP4 / MXFP8、FP8 KV cache |
| コンテキスト | 65,536 tokens（64K）、最大2シーケンス、MTP 4 tokens |
| API Gateway | LiteLLM Proxy（systemd）、モデル名 `local-fast` |
| UI | Open WebUI（Docker Compose） |
| Web検索 | SearXNG（Docker Compose）、Native Function Calling |
| 接続 | localhost限定、リモートPCからSSHポート転送 |

```mermaid
flowchart TD
    Client["ブラウザ / APIクライアント"] -->|SSHトンネル| UI["Open WebUI :8080"]
    UI --> Gateway["LiteLLM :4000 / local-fast"]
    Gateway --> Engine["vLLM + B12X :8000"]
    Engine --> Model["Qwen3.8-Flash-Next QAD NVFP4"]
    UI --> Search["SearXNG :8888"]
    Search --> Web["外部検索エンジン"]
    UI --> Pages["Webページ取得"]
```

### 実装済みの機能

- 日本語チャット、Reasoningと最終回答の分離、OpenAI互換API。
- Native Tool Calling（vLLM直接・LiteLLM経由ともに往復テスト成功）。
- 複数回のWeb検索、ページ取得、根拠URLを含む回答。
- 永続データ、サービス自動起動設定、ローカル認証。
- 実測：単一回答の安定生成区間で約39 tokens/s、稼働時の利用可能メモリ約15 GiB。

モデル品質の統一ベンチマーク、長時間の負荷試験、OS再起動後の総合検証は未実施。外部検索は完全オフラインではない。

## 今後の構成

| 用途 | 候補 | 状態 |
|---|---|---|
| 高精度推論 | DeepSeek-V4.1-Flash-1017 + spark-ds41f（公式混合精度重み） | 未導入・ホスト互換性要確認 |
| 代替モデル | GLM-5.3-Flash + TensorFold、Strata-DS、Project Maya等 | 比較予定 |
| コーディング | OpenCode | 当面保留（Macでの需要が生じたら再検討） |
| 汎用エージェント | NemoClaw / OpenClaw、Hermes Agent | 未導入 |
| 調査・外部ツール | LangGraph、MCP、Playwright、RAG | 未導入 |

## リモートアクセス・ホスト運用

- [Remote Desktop Commander：導入・systemd常駐化・TLS証明書エラー対処](docs/remote-access/desktop-commander.md) — 2026-12-14実機で保存済みセッション復元・Online確認済み。OS再起動後の再接続は未検証。ローカルLLMとは独立した外部MCP経路。
- [日常運用・障害対応](docs/operations.md)
- [セキュリティ・権限・信頼境界](docs/security.md)

## ローカルLLMのドキュメント

- [構成・環境・引き継ぎ時点](docs/architecture.md)
- [Qwen推論環境の構築・再現](docs/inference.md)
- [LiteLLM・Open WebUIの構築](docs/gateway-webui.md)
- [SearXNG・Native Web検索・コンテキスト管理](docs/web-search.md)
- [日常運用・障害対応・バックアップ](docs/operations.md)
- [実機検証・性能評価](docs/validation.md)
- [モデル・推論エンジンの比較調査](docs/model-research.md)
- [今後のエージェント基盤・ロードマップ](docs/roadmap.md)

共通の引き継ぎは [docs/handoff.md](docs/handoff.md)、変更履歴は [docs/changelog.md](docs/changelog.md)、設定テンプレートは [docs/configs/guide.md](docs/configs/guide.md) を参照。

このリポジトリは構築記録・引き継ぎ資料を管理する。実機の設定ファイル、秘密鍵、モデル重み、会話履歴、ログ原本は収録しない。設定例は実機で動作した構成を元にしたもので、環境固有値は置換が必要。
