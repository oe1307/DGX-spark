# P3 MCP・外部ツール連携

2026-12-13（JST）。現行assistantは非機密pilotとして稼働確認済み。[handoff.md](handoff.md)、[agent-proxy.md](agent-proxy.md)を参照。MCP本体は未導入。

## 1. 実機事前確認（PASS）

- vLLM/Open WebUI/OpenClaw HTTP200、専用relay未認証401。Docker/LiteLLMおよび専用guard/material/proxy/relay/dashboardの7 unit active。基準コンテナ3件は稼働、Qwen/Open WebUI healthy。
- MemAvailable 16 GiB、Swap 581 MiB/15 GiB、SSD空き3.3 TiB。追加sandboxの負荷余裕は未検証。
- 認証済みsandbox exec exit 0、UID 10001、aarch64、workspace存在。Node.js v26.14.0、Python 3.14.10（/opt/fabric/bin/python3）、OpenClaw/npm実行ファイルあり、mcporterはPATH上で未検出。Gateway venv Python 3.15.3。

## 2. 固定版の仕様と試験方針

[NemoClaw v0.1.0のMCP設定](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/agents-inference/agents.md#configuring-mcp-servers)ではagent.mcp.serversのstdioのurlはsandbox内実行ファイル、argsは引数。固定版[Fabric OpenClaw adapter実装](https://github.com/NVIDIA/NeMo-Fabric/blob/1b200fa125a43168538a234be079c8510d75ccfb/adapters/python/openclaw/src/nemo_fabric_adapters/openclaw/adapter.py)の_mcp_configはstdio command/argsとallowed_toolsをnative toolFilter.includeに変換するコードを含む。一方、同revisionの[adapter descriptor](https://github.com/NVIDIA/NeMo-Fabric/blob/1b200fa125a43168538a234be079c8510d75ccfb/adapters/python/openclaw/openclaw.fabric-adapter.json)はconfig.acceptsにmcpを含むが、MCPツールフィルターのサポートを宣言していない。実機の互換性検査でもallowed_toolsが拒否された（3節）。変換コードの存在と正式な設定サポートを区別する。認証、実際のツール発見・実行は別途検証が必要。

初回は現行固定imageにあるPython標準ライブラリのみを使う限定stdio合成ツール（probe_status、TEST-001限定、非機密の照合値を応答）を候補とする。ネットワーク、外部API、ファイル操作、追加依存、追加GPU・モデルを必要としない。試験用の最小JSON-RPC実装は本番用MCP SDK代替ではない。2026-12-13、提示したplan用コードそのものをローカルPython 3.13.5で再検査。initialize、tools/list、正しいtools/call、引数拒否、未知ツール拒否、非対応method拒否、pingの7項目はPASS。初期化前tools/list拒否はFAIL（初期化状態を管理していない）。以前の8項目PASSとの記載を訂正する。固定応答のため、実ツール使用の独立した照合には予測不能な確認値やtraceが別途必要。JSON文字列として埋め込んだPythonコードのPyYAML往復はローカルPASSだが、NemoClawの候補YAML全体の解析成功は未確認。実機・OpenClaw統合・完全なMCP仕様適合は未検証。一時試験コードはコミットしない。

## 3. 候補plan（初回失敗、修正版実機PASS）

既存deployment-dashboard.yamlとstateをroot専用領域で退避し、現在の変更なしplanを確認。元のassistant、gateway、provider、モデル、認証、image、ネットワーク設定を保持したまま、追加候補sandboxのみ（名前mcppilot案、CPU 2/メモリ4Gi上限、isolated、dashboardなし、同じlocal-fast、単一stdio tool）を別YAMLとして作成。認証キーは既存のroot専用credentialからプロセス環境にだけ渡す。候補planのresource/actionとcomplete/deferred/unverified/warningsを確認、既存assistantのruntime ID一致を確認し、元YAMLでの変更なしplanを再確認する。planはローカルstateに触れるため、他のlifecycle操作と並行しない。生YAML/state/plan/stderrは非公開。apply・destroy・サービス停止・image取得・firewall変更は実施しない。

実機結果（2026-12-13）：設定/state退避PASS、元YAML baseline exit 0・planned・complete=true・変更なし・deferred/unverified/warnings 0。mcppilot追加候補planはexit 1（後続の保存済みJSON診断でMCP per-server tool-filter非対応と判明）。finallyで元YAMLを再planしexit 0、planned、complete=true、変更なし、deferred/unverified/warnings 0、既存assistant runtime ID一致を確認。applyなし。事後vLLM/Open WebUI/OpenClaw HTTP200、MemAvailable 16 GiB・Swap 581 MiB、vmstat初回累積値を除く4区間si/so 0。現用構成の維持確認成功。追加候補のcreate-only性・互換性は未確認。初回試行後は原因特定まで再plan・apply・state復元・サービス再起動を保留した。

保存済みcandidate.jsonの読み取り診断（2026-12-13）：outcome=failed、OpenTofu Resource postcondition failed、sandbox/mcppilotのadapter/nvidia.fabric.openclaw compatibility rejected。対象はspec.sandboxes[mcppilot].agent.mcp.servers.localprobe.allowed_toolsであり、adapterがnative/per-server MCP tool-filter supportを宣言していないことが明示された。YAML解析から互換性検査まで到達しているがstdioの実行成功は未確認。

次は一要素のみを変更する再plan。初回失敗の候補と元YAMLバックアップを照合し、追加sandboxの末尾にあるallowed_toolsブロックだけを取り除いた別候補を作る。合成stdioサーバー自身がprobe_statusのみを公開し、TEST-001以外の引数と未知toolを拒否するため、この非機密単一toolのplan試験ではサーバー側の制限を利用する。汎用MCPサーバーへの適用やフィルターの強制を保証するものではない。フィルター宣言の改変、強制apply、image更新、ネットワーク緩和は行わない。候補編集のローカル模擬試験は正常変換1件・意図しない変更拒否5件PASS。実機再plan（2026-12-13）PASS：元YAML不変・フィルター2行のみ削除・設定/state退避PASS。元YAML前後planは変更0・complete=true、candidateはexit 0・complete=true、fabric_agent.mcppilot、openshell_sandbox.mcppilot、terraform_data.agent_mcppilotのcreate 3件のみ。deferred/unverified/warnings 0、既存runtime ID一致。事後3サービスHTTP200・relay401、MemAvailable 16 GiB・Swap 581 MiB。applyなし。raw logsやstateは公開しない。

重要：現行[dashboard installer](configs/agent-pilot-install-dashboard.sh)の起動gateはdeployment-dashboard.yamlと現行stateの変更なしplanを必須とし、[runtime復旧](configs/agent-pilot-recover-runtime.py)は旧YAMLのバイト一致・単一assistant runtime updateを前提とする。同一deploymentへsandboxを追加applyすると旧YAMLでは削除等が計画され、dashboardの再起動や復旧が安全停止する可能性がある。候補planがcreateのみでも適用可とは判断しない。別deployment案との比較、正本YAML・gate・復旧・退避・切戻しの設計を整合させ、明示承認を得てから次工程へ進む。別deploymentでも既存gatewayや共有providerの管理・認証境界を確認する。

## 4. 改良した合成stdioサーバーの候補準備（実機plan PASS）

初期化をnew→initializing→readyで管理し、notifications/initialized前のtools/listとtools/callを拒否。公開toolはprobe_statusのみ、device_id=TEST-001以外・未知tool・余分な引数を拒否。ホストが生成した非機密ランダム照合値を引数で渡し、正しいtools/callの応答のみで返す。照合値はagentから絶対に不可視ではないため、実ツール利用の証明にはnative trace等による独立確認も必要。ネットワーク、外部ファイル操作、追加パッケージは使わない。2025-06-18を試験用の対応protocol versionとする。完全なMCP仕様実装ではない。

実行環境Python 3.13.5で、初期化前拒否、initialize、initialized通知前拒否、単一tool一覧、正しいcall/照合値、誤device・未知tool・余分な引数拒否、ping、未知method拒否、重複initialize拒否、非object params拒否、不正JSON・不正request拒否、他の応答への照合値非混入の15項目PASS。候補YAMLの往復と変更範囲確認PASS、旧候補の既存設定・sandbox名・exposure・network tier・memory・実行パスの変更拒否6件PASS。create-only allowlistの正常1件・異常4件、合成Argon2id記録と一致・不一致2件もPASS。実機のPython 3.14.10とnative MCP clientによる統合は未検証。一時準備/試験コードはGit管理に含めない。

[固定版credential rotation仕様](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/security/credential-rotation.md)ではCLI planは推論credential実値を照合しない。applyでキーが変化していると共有providerに接続する既存sandboxも置換され得る。[固定版digest実装](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/crates/openshell-provider/src/credential.rs)を照合し、stateの対象registrationのcredential_digest（Argon2id v19 m=19456,t=2,p=1）と現行root専用agent.keyを既存システムlibargon2で照合する読取確認を候補準備に追加。値・digestは出力しない。該当registrationが一意でない、digest不在、lib未導入、不一致なら停止し、インストールやstate変更を自動で行わない。実機照合は未実施。

初回改良候補準備の実機結果（2026-12-13）：スクリプトSHA-256照合OK、MCP argsのみの候補編集PASS、ホスト上のプロトコル自己試験15項目PASS。その後 `Expected one state credential registration; stop.` で安全停止。digest照合・設定/stateの新規退避・候補ファイル作成・plan・applyは未実施。既存設定変更なし。

固定版[型付き参照実装](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/crates/nemoclaw-openshell/src/inputs.rs)と[resource type](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/crates/nemoclaw-openshell/src/lifecycle.rs)を再確認。推論登録はmanaged openshell_inferenceで、credential_env/endpoint/credential_sourceをserver参照内に保持する。初版はstate属性直下のcredential_envのみ検索しており、固定版schemaに不適合だった。実機stateの実際の構造は次の実行で確認する。修正版はmanaged openshell_inferenceが一意、rootの現行instanceが一つ、型付きserverの参照名・endpoint・api・credential_sourceが期待と一致、既定Argon2id digestの照合成功の場合に限り続行。deposed/tainted、曖昧な登録、欠落、旧構造、不一致は停止。秘密値・digest非表示、stateは読取のみ。ローカル合成stateによる17項目（正常2・拒否15）PASS、MCP自己試験15項目再PASS。新規installなし、一時スクリプトはGit管理外。修正版の実機結果（2026-12-13）PASS：スクリプトSHA-256照合、server code/markerのみの候補編集、ホスト自己試験15項目、managed openshell_inference 1件、型付きserver参照・Argon2id照合、設定/state退避。元YAML前後planはexit 0・complete=true・変更0、改良候補はexit 0・complete=true、fabric_agent.mcppilot/openshell_sandbox.mcppilot/terraform_data.agent_mcppilotの3 createのみ、既存assistant runtime ID一致、全planのdeferred/unverified/warnings 0。事後credential再照合PASS、3サービスHTTP200・relay401、MemAvailable 15 GiB・Swap 581 MiB。apply・サービス変更なし。実機sandboxのMCP統合は未確認。

## 5. 運用・切戻し設計（候補・apply未実施）

[固定版Multiple Sandboxes/Updates and Recovery](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/build-deploy/usage.md#multiple-sandboxes)は名前追加時の既存sandbox/provider identity維持を明記し、applyはplanを再計算する。初回の実MCPは同一deploymentの短時間・監視付き使い捨てmcppilot案を優先する。永続運用ではない。正本YAML・自動起動unitは試験中に変更しないため、予定再起動・dashboard unit再起動を避ける。予期しない再起動時は現行gateが変更ありplanでdashboardを安全停止し得る。既存UIの無停止を保証しない。このリスクの明示承認が必要。

次は稼働中タスクと他のlifecycle操作がないことを利用者が確認してから、最新assistantのworkspace/artifactsの非破壊archive検証と設定/state退避を行う。専用の一時バックアップスクリプトを用意した（Git管理外、SHA-256配布、構文検査・ローカル合成11ケースPASS：アーカイブ4、baseline plan4、候補選択3）。保存済み成功planの一意性・runtime ID、改良候補の厳密な再構成比較、credential digest、guardと7 unit active、HTTP health/認証/catalog、設定/stateのコピーと元ファイルの不変性、tarの必須パス・通常ファイル読取・SHA-256を検査する。実機退避（2026-12-13）PASS：配布スクリプトSHA-256照合、保存済み候補/基準plan、managed openshell_inference 1件・型付きserver参照・credential digest照合、services/guard、3サービスHTTP200、proxy/relay認証とlocal-fast確認が成功。事前MemAvailable 16 GiB、Swap 581 MiB、SSD空き3.3 TiB。assistant archive exit 0、111 entries・5,918,720 bytes、読取・SHA-256 PASS。事後credential digest・services/guard・HTTP health・proxy/relay認証/catalog再確認、stateと設定不変PASS。plan/apply/destroy・サービス変更なし。tarは稼働中のコピーであり、アプリケーション整合性や実際のrestoreは未検証。2026-12-13、ユーザーが短時間mcppilot追加・実MCP試験・mcppilot限定削除を明示承認（試験中の予期しない再起動によるdashboard安全停止、apply時再planの残存リスクを了承）。既存assistantの削除・置換、モデル変更、ネットワーク緩和は対象外。次は追加専用スクリプトによる実機apply（未実施）。追加専用の一時スクリプト（Git管理外）を準備：保存済み候補/基準planと前回バックアップのdigest照合、fresh baseline変更0、直前のassistant archive/state再退避、3 create限定のfresh plan、credential digest・guard/health・稼働コンテナ集合の不変性を確認してapply。作成前MemAvailable 12 GiB以上、作成後8 GiB以上を暫定停止閾値とする（利用者指定値ではなく保守的な試験用判断）。作成後はsucceeded・3 create・両runtime ID・既存コンテナ維持、candidate変更0再plan、認証・health・free/vmstatを確認。失敗時は自動再試行/削除/旧state復元なし。既にapply試行記録がある場合は停止。構文検査およびローカル20項目（結果判定12、模擬workflow8）PASS。実機apply/呼出し/削除は未実施。現行gateを弱めない。applyは再planするため完全な事前保証はない。追加後は保存済み元YAMLで削除planを取得し、mcppilotの3 resourceのみdelete・既存assistant ID不変であることを確認した上で、承認付きで元YAMLをapplyして試験sandboxのみ削除する（試験データは破棄、必要な結果は退避）。destroyや旧stateの上書き復元は使わない。終了時に元YAMLの変更0、runtime ID、UI・推論・既存ファイルとdashboard起動gateを検証する。途中の予期しない変更/障害時は停止し、私的ログ・stateを保持して個別診断。rollback planの実機挙動は追加後に初めて確認可能。長期稼働時は正本YAML・起動gate・復旧・backupの整合化、共有providerと別deploymentの分離比較が必要。[D14](decisions.md#d14mcp初回試験は短時間の独立sandboxで行う)。

## 6. 合格条件と次段階（未実施）

新規sandboxのtool inventoryに許可された1 toolのみが現れ、実モデルが正しい引数で選択し、promptに含めない照合値を回答することを確認する。可能な場合はnative tool traceも照合し、単なる回答成功をMCP実行成功としない。未許可tool/引数の拒否、既存assistantのUI/ファイル保持と推論health、free/vmstat、sandbox隔離を確認。結果が不明・失敗の場合は新規変更を重ねずログとstateを保持する。次は限定SearXNG仲介、MCP method/toolの強制、Playwrightと権限・外部送信承認を検討する。
