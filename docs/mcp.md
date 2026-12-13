# P3 MCP・外部ツール連携

2026-12-13（JST）。現行assistantは非機密pilotとして稼働確認済み。[handoff.md](handoff.md)、[agent-proxy.md](agent-proxy.md)を参照。MCP本体は未導入。

## 1. 実機事前確認（PASS）

- vLLM/Open WebUI/OpenClaw HTTP200、専用relay未認証401。Docker/LiteLLMおよび専用guard/material/proxy/relay/dashboardの7 unit active。基準コンテナ3件は稼働、Qwen/Open WebUI healthy。
- MemAvailable 16 GiB、Swap 581 MiB/15 GiB、SSD空き3.3 TiB。追加sandboxの負荷余裕は未検証。
- 認証済みsandbox exec exit 0、UID 10001、aarch64、workspace存在。Node.js v26.14.0、Python 3.14.10（/opt/fabric/bin/python3）、OpenClaw/npm実行ファイルあり、mcporterはPATH上で未検出。Gateway venv Python 3.15.3。

## 2. 固定版の仕様と試験方針

[NemoClaw v0.1.0のMCP設定](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/agents-inference/agents.md#configuring-mcp-servers)ではagent.mcp.serversのstdioのurlはsandbox内実行ファイル、argsは引数。固定版[Fabric OpenClaw adapter実装](https://github.com/NVIDIA/NeMo-Fabric/blob/1b200fa125a43168538a234be079c8510d75ccfb/adapters/python/openclaw/src/nemo_fabric_adapters/openclaw/adapter.py)の_mcp_configはstdio command/argsとallowed_toolsをnative toolFilter.includeに変換するコードを含む。一方、同revisionの[adapter descriptor](https://github.com/NVIDIA/NeMo-Fabric/blob/1b200fa125a43168538a234be079c8510d75ccfb/adapters/python/openclaw/openclaw.fabric-adapter.json)はconfig.acceptsにmcpを含むが、MCPツールフィルターのサポートを宣言していない。実機の互換性検査でもallowed_toolsが拒否された（3節）。変換コードの存在と正式な設定サポートを区別する。認証、実際のツール発見・実行は別途検証が必要。

初回は現行固定imageにあるPython標準ライブラリのみを使う限定stdio合成ツール（probe_status、TEST-001限定、非機密の照合値を応答）を候補とする。ネットワーク、外部API、ファイル操作、追加依存、追加GPU・モデルを必要としない。試験用の最小JSON-RPC実装は本番用MCP SDK代替ではない。2026-12-13、提示したplan用コードそのものをローカルPython 3.13.5で再検査。initialize、tools/list、正しいtools/call、引数拒否、未知ツール拒否、非対応method拒否、pingの7項目はPASS。初期化前tools/list拒否はFAIL（初期化状態を管理していない）。以前の8項目PASSとの記載を訂正する。固定応答のため、実ツール使用の独立した照合には予測不能な確認値やtraceが別途必要。JSON文字列として埋め込んだPythonコードのPyYAML往復はローカルPASSだが、NemoClawの候補YAML全体の解析成功は未確認。実機・OpenClaw統合・完全なMCP仕様適合は未検証。一時試験コードはコミットしない。

## 3. 候補plan（実機試行・失敗、既存基準維持）

既存deployment-dashboard.yamlとstateをroot専用領域で退避し、現在の変更なしplanを確認。元のassistant、gateway、provider、モデル、認証、image、ネットワーク設定を保持したまま、追加候補sandboxのみ（名前mcppilot案、CPU 2/メモリ4Gi上限、isolated、dashboardなし、同じlocal-fast、単一stdio tool）を別YAMLとして作成。認証キーは既存のroot専用credentialからプロセス環境にだけ渡す。候補planのresource/actionとcomplete/deferred/unverified/warningsを確認、既存assistantのruntime ID一致を確認し、元YAMLでの変更なしplanを再確認する。planはローカルstateに触れるため、他のlifecycle操作と並行しない。生YAML/state/plan/stderrは非公開。apply・destroy・サービス停止・image取得・firewall変更は実施しない。

実機結果（2026-12-13）：設定/state退避PASS、元YAML baseline exit 0・planned・complete=true・変更なし・deferred/unverified/warnings 0。mcppilot追加候補planはexit 1（後続の保存済みJSON診断でMCP per-server tool-filter非対応と判明）。finallyで元YAMLを再planしexit 0、planned、complete=true、変更なし、deferred/unverified/warnings 0、既存assistant runtime ID一致を確認。applyなし。事後vLLM/Open WebUI/OpenClaw HTTP200、MemAvailable 16 GiB・Swap 581 MiB、vmstat初回累積値を除く4区間si/so 0。現用構成の維持確認成功。追加候補のcreate-only性・互換性は未確認。初回試行後は原因特定まで再plan・apply・state復元・サービス再起動を保留した。

保存済みcandidate.jsonの読み取り診断（2026-12-13）：outcome=failed、OpenTofu Resource postcondition failed、sandbox/mcppilotのadapter/nvidia.fabric.openclaw compatibility rejected。対象はspec.sandboxes[mcppilot].agent.mcp.servers.localprobe.allowed_toolsであり、adapterがnative/per-server MCP tool-filter supportを宣言していないことが明示された。YAML解析から互換性検査まで到達しているがstdioの実行成功は未確認。

次は一要素のみを変更する再plan。初回失敗の候補と元YAMLバックアップを照合し、追加sandboxの末尾にあるallowed_toolsブロックだけを取り除いた別候補を作る。合成stdioサーバー自身がprobe_statusのみを公開し、TEST-001以外の引数と未知toolを拒否するため、この非機密単一toolのplan試験ではサーバー側の制限を利用する。汎用MCPサーバーへの適用やフィルターの強制を保証するものではない。フィルター宣言の改変、強制apply、image更新、ネットワーク緩和は行わない。候補編集のローカル模擬試験は正常変換1件・意図しない変更拒否5件PASS。実機再planは未実施。既存YAML前後plan・runtime ID・healthを再確認する。初期化状態管理と独立照合値の修正はapply前の別工程に分離する。raw logsやstateは公開しない。

重要：現行[dashboard installer](configs/agent-pilot-install-dashboard.sh)の起動gateはdeployment-dashboard.yamlと現行stateの変更なしplanを必須とし、[runtime復旧](configs/agent-pilot-recover-runtime.py)は旧YAMLのバイト一致・単一assistant runtime updateを前提とする。同一deploymentへsandboxを追加applyすると旧YAMLでは削除等が計画され、dashboardの再起動や復旧が安全停止する可能性がある。候補planがcreateのみでも適用可とは判断しない。別deployment案との比較、正本YAML・gate・復旧・退避・切戻しの設計を整合させ、明示承認を得てから次工程へ進む。別deploymentでも既存gatewayや共有providerの管理・認証境界を確認する。

## 4. 合格条件と次段階（未実施）

新規sandboxのtool inventoryに許可された1 toolのみが現れ、実モデルが正しい引数で選択し、promptに含めない照合値を回答することを確認する。可能な場合はnative tool traceも照合し、単なる回答成功をMCP実行成功としない。未許可tool/引数の拒否、既存assistantのUI/ファイル保持と推論health、free/vmstat、sandbox隔離を確認。結果が不明・失敗の場合は新規変更を重ねずログとstateを保持する。次は限定SearXNG仲介、MCP method/toolの強制、Playwrightと権限・外部送信承認を検討する。
