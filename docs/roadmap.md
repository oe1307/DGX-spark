# 今後の構築ロードマップ

通常推論、チャットUI、API Gateway、Native Tool Calling、Open WebUI Web検索に加え、NemoClaw/OpenClawの非機密pilot、再起動後の手動runtime復旧、Mac自動接続、現行runtimeのファイル読み取り・限定隔離回帰は実機確認済み。次はMCP/Playwright。以下は未導入の計画を含む。

## 1. 次の作業

- [x] DGX Spark標準Docker/CUDA確認、ZeroBrew PATH問題回避
- [x] Qwen + vLLM B12X、Compose化、64K動作確認
- [x] LiteLLM / Open WebUI連携・永続化・自動起動設定
- [x] LiteLLM経由Tool Calling往復テスト
- [x] SearXNG、Native Web検索、コンテキスト超過後の回答再テスト
- [ ] 最終Web検索設定値、画像・長文、メモリ・Swap、バージョン記録、再起動総合確認
- [x] NemoClaw/OpenClaw（非機密pilot）：基本推論・限定隔離・再起動後手動復旧・Mac自動接続・現行ファイル読み取り確認
- [ ] Hermes Agent比較（候補として維持）
- [ ] MCP・Playwright・隔離コード実行、権限制御・承認
- [ ] DeepSeek公式重み + spark-ds41f、モデル排他制御
- [ ] RAG、長期記憶、Deep Research、並列実行
- [ ] 量子化・KV cache・エンジンの統一比較

**当面保留：Mac向けOpenCode。** 2026-12-13のユーザー判断により、直近のコーディング需要がないためインストール・接続を見送る。既存手順・テンプレートは保存し、需要発生時に再検討する。汎用エージェントの導入をOpenCodeの完了に依存させない。

## 2. エージェントと共通ツール

| 役割 | 採用候補 |
|---|---|
| 汎用個人AI | NVIDIA NemoClaw / OpenClaw（OpenShell sandbox） |
| 個人AI比較 | Hermes Agent（永続記憶・スキル） |
| コーディング | OpenCode（当面保留） |
| 調査・状態機械 | LangGraph |
| 定型自動化 | n8n（候補） |
| MCP | GitHub、Filesystem、Googleサービス、ブラウザ等 |
| Browser | Playwright、DOM操作優先、GUI画像入力は必要時 |
| Search | SearXNG、必要に応じBrave等 |
| Document | Docling、PyMuPDF |
| 計算 | Python、NumPy/SciPy/SymPy |
| 論文 | arXiv、Crossref、Semantic Scholar |
| Memory | SQLite（会話・状態）＋Qdrant（知識検索） |
| Retrieval | BGE-M3 + BGE-reranker-v2-m3、Dense/Sparse混合検索 |

OpenCodeの以下は将来再開時の参考案（当面実施しない）。OpenCodeはGatewayの`http://127.0.0.1:4000/v1`、`local-fast`を利用（別ホストなら認証付きSSH転送等）。カスタムOpenAI互換provider、tools対応、64K context、最大出力初期案16384。V2.5.1を初期候補とする[準備手順とV2テンプレート](opencode.md)を整備済み（実機未適用）。初回は隔離した別クライアントを推奨し、非管理キーと読み取り専用ツールの検証から開始する。設定schemaはインストール版で確認。キーは環境変数等で提供し実値は記録しない。コードエージェントの作業ディレクトリ・テスト・Git操作を限定。

次の導入検討対象はNemoClaw/OpenClaw。[v0.1.0 Agent Configs方式](nemoclaw.md)のCLIと同梱OpenShell 0.1.10は実機導入・配布元検証済み。OpenClawの固定digest ARM64イメージ取得・ネットワーク確認済み。次は管理者専用bundleでplanのみ実行し、推論接続保護と隔離を設計する（gateway・sandbox・proxy未構築）。旧v0の一括インストーラーではなく固定版bundleとplan/apply方式を候補とする。NemoClawはOpenShellで隔離、既存推論APIを選択。Express Installで不要なモデルを重複取得しない。OpenAI互換、local-fast、Chat Completions APIを優先し、sandboxからGatewayへの経路を設定。以前の調査ではNEMOCLAW_VLLM_PORT=4000が候補だったが現行のオンボーディング・OpenShell手順を確認する。ホストの127.0.0.1とsandbox内の127.0.0.1は同一とは限らない。LiteLLM /v1/models の認証は確認済みだが、検査対象のDB設定はなし。専用の非管理認証・隔離・メモリ余裕は導入前に確認し、既存Gatewayの変更や再起動を要する案は事前に相談する。OpenCodeのためだけのDB追加は行わない。

参考：[NemoClaw Spark guide](https://build.nvidia.com/spark/nemoclaw/overview)、[Hermes Agent Spark guide](https://build.nvidia.com/spark/hermes-agent/instructions)、[OpenCode providers](https://opencode.ai/ja/docs/providers/)、[LangGraph](https://docs.langchain.com/oss/python/langgraph/overview)。

### P3：MCPの段階導入（次の作業・提案）

固定版の[NemoClaw v0.1.0のMCP設定](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/agents-inference/agents.md#configuring-mcp-servers)では、agent.mcp.serversからOpenClaw/HermesにstdioまたはStreamable HTTPの既存MCPサーバーを接続できる。stdioでは実行ファイルと依存物がsandbox内に必要。MCPサーバーをNemoClaw自身が準備するわけではない。HTTP接続時は[公式例](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/examples/features/mcp.yaml)のように必要な宛先・MCP method/toolだけenforcement: enforceで許可する。固定版の[更新仕様](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/build-deploy/usage.md)ではpublic Fabric設定変更に伴うsandbox置換に注意。

初回は外部送信・新たなネットワークgrant・外部APIキーを必要としないstdio方式を候補とする。現在のsandboxでNode.js v26.14.0、Python 3.14.10、非root UID、workspace、既存healthを確認済み（[MCP事前確認](mcp.md)）。標準ライブラリのみの非機密合成stdioツールを候補とし、別sandbox案を作る。追加メモリ余裕と新規sandbox用の設定・state/退避を確認し、planで既存assistant/gateway等の削除・置換がないことを確認する。現用agentの会話を保持するため、既存assistantのMCP設定を直接applyしない。明示承認前にsandbox作成・変更しない。候補planの実機初回試行はexit 1。元YAMLでの前後planは変更なし・runtime ID一致、既存health維持、applyなし。保存済みエラー診断で原因特定：固定版adapterのper-server MCP tool-filter非対応（localprobe.allowed_tools）。[フィルター除去後の実機再plan](mcp.md)はcreate 3件のみ・complete=true・既存前後plan変更0/runtime ID一致・health維持でPASS。改良stdioとcredential照合のローカル模擬PASS、改良候補の実機ホスト自己試験15項目PASS、credential登録特定で安全停止。固定版server型付き参照への修正版は合成state回帰17項目・MCP再試験15項目PASS。修正版実機PASS：credential digest前後一致、自己試験15項目、3 create限定、元YAML前後変更0・runtime ID一致、既存health維持、applyなし。最新assistantデータ退避・事前確認は実機PASS（archive 111 entries・5,918,720 bytes、読取/SHA-256、credential digest前後、services/guard/認証・health、state/設定不変）。plan/applyなし、復元・アプリケーション整合性未検証。短時間mcppilot一時追加・検証・限定削除の明示承認取得（2026-12-13）。追加専用スクリプト実機PASS：fresh backup/plan/credential照合、3 createのみ、既存runtime/コンテナID維持、candidate-after変更0、health維持、MemAvailable 15.98→14.50 GiB。mcppilot一時稼働を確認（後続で削除済み）。合成MCP実試験：invoke exit 0・Fabric/Agent成功・marker一致・unavailable報告なし、native trace前後ファイル0件、事後credential/guard/health PASSだがProxy catalog失敗で停止。読み取り診断実機PASS：Proxy/Relay 401/401/200・local-fast、既存health/credential/guard・state/config/container ID不変、前回catalog失敗再現せず原因不明。native traceはfiles/prompt/paired calls 0で未確認と確定、再invokeなし。承認済み[限定削除](mcp.md)実機PASS：remove-plan/apply delete 3件限定、元YAML変更0、既存runtime/managed/container ID維持、pilot対のみ削除、credential/guard/認証/health PASS、MemAvailable 14.89→15.90 GiB、Swap 581 MiB。一時試験終了。既存ブラウザ会話表示・新規応答回帰PASS（ユーザー実機報告）、SearXNGトップHTTP200。Docker socket権限不足後sudo読取再確認PASS：running・127.0.0.1:8888のみ・image ID/RepoDigest一致。権限変更・外部検索なし。検索専用仲介の許可/結果整形コア合成14件PASS、MCP/HTTP本体・実上流・永続audit等未実装。承認済み固定公開検索語 `SearXNG documentation` のJSON API実機PASS（HTTP200・JSON・query一致・29件・unresponsive 0）、1回の試験終了。検索仲介のMCP 2025-06-18限定ASGI/SQLite承認・audit/固定上流候補を実装、ASGITransport/MockTransportで35件PASS、実機未導入。既存venvでのオフライン実機35/35 PASS（1.888秒、SHA-256一致）。実機外loopback wire 7判定群PASS（合成HTTP上流、一時listener/DB、4並列中1回、audit照合、DB再open/redirect拒否）。実機wire 7/7 PASS（SHA-256一致、Starlette1.10.0/httpx0.29.0/Uvicorn0.56.0/h11 0.16.0、一時listener閉鎖）。仲介単体試験完了。独立service preflight実機PASS：OS Python3.12.3、主要9依存Requires-Python整合、systemd255、14002/候補unit/user/path競合なし、MemAvailable約15 GiB。通常ユーザーのPyPI wheel取得・一時Python3.12.3 venv・10版hash lock/offline install/pip check・35/35（1.305秒）・7/7実機PASS。typing-extensions4.16.0追加。新規専用UID/venv/credentialとloopback host-only service（実上流無効、未enable、一時起動後停止）は2026-12-13に明示承認取得、専用環境/ unit配置済み、本体未起動。10 wheel hash再照合OK・lock具体値採取、固定hash/専用UID・offline build/独立credential・host-only一時起動/拒否/audit/停止・既存環境不変確認スクリプトを準備、構文・ローカル15件PASS。初回実機は専用UID/offline venv/root所有化・独立暗号化credential・unit配置までPASS、bind-check exit1で本体start前停止。元ファイル保全。systemd v255のport0負試験前提誤りに対応した条件付き再開スクリプト16件PASS、実機では旧assertion一致・専用環境/credential保全・既存事前health PASS、MemAvailable15.83 GiB。固定port bind-recheck exit1で再停止、本体未起動・事後比較未到達。保存ログで固定14003 bind成功による拒否assertionを確認、後続14002/IPv6未到達。本体inactive/static/PID0、14002非listen、cgroup2fs。旧port0原因説明訂正、BPF強制失敗の直接原因未確定。PID1制限property反映・kernel BPF関連5項目y、Features省略でBPF_FRAMEWORK未取得。省略なし確認へ。代替socket activation+PrivateNetwork/AF_UNIX限定を試作（厳密FD受領、実seccomp併用9件PASS、候補2unit構文verify PASS）。専用unit退避/差替え・socket追加・PrivateNetwork変更・一時起動/検証/停止は明示承認済み。切替スクリプト準備、旧ログ/hash照合・既存venv/UID/credential再利用・退避・root-only baseline保存・namespace/seccomp/audit・両unit停止、切替22件＋継承FD/seccomp9件再試験PASS。実機切替PASS：-BPF_FRAMEWORK、旧unit退避/実verify、loopback/UID/caps/NoNewPrivs/PrivateNetwork(loのみ)/Seccomp/新規INET拒否/MCP拒否/audit2・両unit停止未enable/port閉鎖・既存fresh baseline比較PASS、MemAvailable15.95→15.89 GiB。host-only完了。次はPrivateNetwork/AF_UNIX限定維持の専用UNIX socketと独立固定egress仲介（実機外9件PASS、実UDS/子seccomp/二重Store・合成上流のみ）。実機別UID/permission、egressプロセスOS宛先制限、実検索未検証。新規egress環境/MCP一時差替え/mock合格後の公開query SearXNG documentation 一回・外部送信・停止/host-only復帰を明示承認。追加11件＋既存9件再試験PASS、両phase unit構文verify PASS。実機egress PASS：mock1件/real5件、両phase専用UID/UDS拒否・MCP隔離・両approval消費・各上流1回・監査、元host-only復元・egress退避/全listener閉鎖・元audit/既存baseline比較PASS、MemAvailable15.95→15.83 GiB。承認済み実検索終了、再実行なし。実egress OS宛先制限未証明。次は別HCL workspace/stateで認証付きMCP enforce（既存YAML/state非移行）、既定2025-11-25対broker2025-06-18不整合の解消。一時コピー47件ローカルおよび専用3.12.3実機PASS（35/35 1.218秒、7/7、5/5 0.133秒、元3 hash/候補hash一致、元不変・一時listener閉鎖、実検索なし）。新revision未配置。実機前提読取PASS：bundle0.1.0/OpenTofu1.13.10・同梱openshell/fabric0.1.0 ARM64、bridge割当/local route、14004/独立guard名非競合、専用両unit inactive/static、MemAvailable15 GiB。別net namespace/固定mirrorのみ/一時dummy HCLの初回実機は配布hash/実行版1.13.10・init/lock PASS、両provider getProviderSchema応答失敗で停止。固定版127.0.0.1 TCP gRPC、lo UP/TCP未確認が有力候補（直接原因未確定）。実機再試験PASS（lo up前TCP Errno101・後PASS、両schema/validate valid=True/errors0/warnings0、bundle hash不変・一時project削除、既存変更なし）。固定版追加CAはglobal gateway起動時設定で再起動/影響sandbox stop/startが必要。既存gateway保全のため合成・使い捨て鍵のみの短時間HTTP例外候補、別14004/lo-local guard・MCP隔離維持（Supervisor単独識別不可）。合成HTTP例外設計・現用gateway読取/独立HCL planのみ明示承認。固定managed Docker gatewayのlocal管理方式を実config照合、既存key不使用、14004合成MCP＋14005合成推論fixture候補、独立owner/generation/5 create-only・root-only project/固定mirror・前後比較のplanスクリプト準備（構文/合成12件PASS、実機未実施）。apply/guard/listener/実検索は対象外。実検索・恒常TLS要件維持、別guard/Host/TLS/所有権・実native client未検証、新規資源/network/実検索は別承認。再実行/設定緩和なし。IP egress/port0全面制限/実接続は未検証。既存サービス変更/firewall変更/外部検索/NemoClaw applyは範囲外。launcher合成4判定・unit構文verify PASS、実機起動・隔離未検証。Host/relay整合と認証付きMCP grant、単発approval/audit/session上限・恒常化は未解決。追加外部検索・network grantは別途承認。短時間の使い捨てsandbox試験を候補とし、切戻し・dashboard gateの予期しない再起動リスクを説明し承認を得る。現在のdashboard gate・runtime復旧が現行YAML/stateを前提とするため、同一deploymentでsandboxを追加する場合は旧手順が新sandboxの削除を計画しないよう運用設計を先に整合させる。

次段階は[既存SearXNGへの検索専用仲介](mcp.md)（設計候補、固定上流・単一tool・独立資格情報と実行証跡、最初は模擬上流、検索文字列は外部に送信されるため非機密・限定許可用途から）、MCP method/tool制限と拒否試験、恒常運用の起動gate/復旧整合、Playwrightの隔離・送信/書き込み承認設計。一般egressやホストのDocker/sudoを解放しない。実機でSDK/adapter互換性を確認して進める。

## 3. 高精度モデル

### DeepSeek-V4.1-Flash-1017 / spark-ds41f

[モデル比較](model-research.md)の公式重み版を最優先候補。ただしカーネル・GPUモジュール変更は危険度が高い。現用4KiBを維持し、復旧イメージ・バックアップ・別カーネル起動手段・SSHアクセスを確保。現用ドライバとの互換性、64KiB化後のQwen/B12Xを検証。

当時のリリース向け導入案（未実行。上流setupに従う必要があり完全インストーラーではない）：

```bash
mkdir -p ~/local-ai/inference/deepseek
cd ~/local-ai/inference/deepseek
git clone https://github.com/christopherowen/spark-ds41f.git
cd spark-ds41f
git checkout spark-ds41f-1209
# 当時の調査revision。配布元と互換性を再確認してから取得
hf download deepseek-ai/DeepSeek-V4.1-Flash-1017 \
  --revision 1bae0e1088993b9b82de08f59de5be5a34e42170
```

setupで64KiB kernel、Memory Saver、SSH、node map、configを整備後：

```bash
bin/spark site shape tp1 --apply
bin/spark doctor
bin/spark build prepare
bin/spark --cluster-config config/cluster.json build image --apply
bin/spark --cluster-config config/cluster.json cluster sync --apply
bin/spark --cluster-config config/cluster.json cluster start --apply
bin/spark --cluster-config config/cluster.json doctor --live
bin/spark bench
```

[setupリリース固定リンク](https://github.com/christopherowen/spark-ds41f/blob/spark-ds41f-1209/docs/setup.md)

初期は公式checkpoint、expert省略なし、標準steering、context 64K、同時1、Reasoning High/Max、検証付きspeculative decoding想定。設定とAPI形式、モデル名は上流仕様・実機/v1/modelsを確認。RAM・SSD I/O・OOM・GPUドライバを監視。公開レシピ最小MemAvailable約4 GiBでは、UI・ブラウザ・Embedding等は必要に応じ停止・別PCへ配置する。

### Model Manager

大規模モデルは排他起動。LiteLLMにlocal-deep追加だけでは排他管理にならない。リクエスト単位ではなくタスク単位で切替（長時間エージェントを中断しない）。

```mermaid
flowchart TD
    A["現在のモデル稼働中"] --> B["処理完了・状態保存・新規受付停止"]
    B --> C["停止・メモリ解放確認"]
    C --> D["別モデル起動"]
    D --> E{"health / models / 試験推論"}
    E -->|成功| F["タスク再開"]
    E -->|失敗| G["停止・ログ・旧モデルへ復旧"]
```

実装案：systemd・Docker、flock排他、/proc/meminfo、PID、/v1/models、health・試験推論、journald。modelctl switch qwen/deepseek、status、stopは新規CLI案で未実装。自動再起動による二重起動も防ぐ。まず手動切替で時間・余裕を測る。エージェントにDocker socket/sudoを渡さず承認済みモデルの切替要求だけ許可。

Gateway設定案（現用configには存在しない。実際のmodel ID/port確認後）：

```yaml
# model_listへの追加案
- model_name: local-deep
  litellm_params:
    model: openai/deepseek-v4.1-flash
    api_base: http://127.0.0.1:8000/v1
    api_key: local
    timeout: 3600
```

同じ8000番を排他利用する場合は要求モデルと稼働モデルの一致を確認。KV cacheは引き継がず履歴、ツール結果、作業状態、根拠を外部保存して再入力する。

## 4. Deep ResearchとRAG

質問分析 → 計画・検索 → ソース取得 → 関連部分抽出・重複排除 → 根拠評価 → 不足時再検索 → 独立レビュー → 引用付き回答。Qwenで探索、難しい統合・検証はDeepSeek候補。検索・取得上限、トークン予算、終了条件を設定。

会話状態はSQLite等、長期記憶・知識はQdrant。BGE-M3・Rerankerは当初CPU上で必要時に実行し、GPU共有メモリを圧迫しない。原文ID・引用位置・取得日を保存し出典へ結び付ける。記憶の書き込みはユーザー設定と機密性に合わせ制御。

用途別ツール（コーディング＝Git/FS/テスト、研究＝Web/PDF/計算、個人AI＝メール/カレンダー/メモ、PC操作＝ブラウザDOM/必要時画像）。外部送信・変更・削除・Git push等は承認制。

## 5. ディスク計画と運用基準

公称4 TBの予算案（必要容量・現在使用量ではない）：

| 用途 | 予算 GB |
|---|---:|
| DeepSeek公式重み/変換 | 650 |
| DeepSeek EXL3/Strata-DS | 700 |
| Qwen/比較量子化 | 300 |
| GLM/TensorFold | 250 |
| Maya/その他実験 | 600 |
| OS/Docker/RAG/logs | 500 |
| 更新・作業用空き | 1000 |

公称GBとGiB/TiBは異なる。初期空き3.5 TiBから構築で消費済み。df/duで確認。複数revisionの重複にも注意。

通常チャット・Web検索・一般コーディング・ツール連携はQwen、複雑な設計・バグ解析・数学科学・高度調査統合・独立レビューはDeepSeek候補。速度と正答率の優劣は実機評価で決める。GLM/Strata/Maya等は比較対象として保持。

[validation.md](validation.md) に従いコンテキスト長・並列数を段階的に増やす。現64KでWeb検索成功だが、長時間エージェントには要約・コンテキスト管理と失敗回復が必須。
