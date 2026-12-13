# P3 MCP・外部ツール連携

2026-12-13（JST）。現行assistantは非機密pilotとして稼働確認済み。[handoff.md](handoff.md)、[agent-proxy.md](agent-proxy.md)を参照。短時間試験用mcppilotを追加済み（2026-12-13）、実MCP呼出しの回答照合・事後Proxy/Relay再確認・限定削除は実機PASS。native traceは未確認。正本YAMLとstateは元のassistant構成に復帰済み。試験中の再起動制約は解除するが、通常の再起動後runtime復旧手順は維持する。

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

## 5. 運用・切戻し設計（一時追加apply実機成功、切戻し未実施）

[固定版Multiple Sandboxes/Updates and Recovery](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/build-deploy/usage.md#multiple-sandboxes)は名前追加時の既存sandbox/provider identity維持を明記し、applyはplanを再計算する。初回の実MCPは同一deploymentの短時間・監視付き使い捨てmcppilot案を優先する。永続運用ではない。正本YAML・自動起動unitは試験中に変更しないため、予定再起動・dashboard unit再起動を避ける。予期しない再起動時は現行gateが変更ありplanでdashboardを安全停止し得る。既存UIの無停止を保証しない。このリスクの明示承認が必要。

次は稼働中タスクと他のlifecycle操作がないことを利用者が確認してから、最新assistantのworkspace/artifactsの非破壊archive検証と設定/state退避を行う。専用の一時バックアップスクリプトを用意した（Git管理外、SHA-256配布、構文検査・ローカル合成11ケースPASS：アーカイブ4、baseline plan4、候補選択3）。保存済み成功planの一意性・runtime ID、改良候補の厳密な再構成比較、credential digest、guardと7 unit active、HTTP health/認証/catalog、設定/stateのコピーと元ファイルの不変性、tarの必須パス・通常ファイル読取・SHA-256を検査する。実機退避（2026-12-13）PASS：配布スクリプトSHA-256照合、保存済み候補/基準plan、managed openshell_inference 1件・型付きserver参照・credential digest照合、services/guard、3サービスHTTP200、proxy/relay認証とlocal-fast確認が成功。事前MemAvailable 16 GiB、Swap 581 MiB、SSD空き3.3 TiB。assistant archive exit 0、111 entries・5,918,720 bytes、読取・SHA-256 PASS。事後credential digest・services/guard・HTTP health・proxy/relay認証/catalog再確認、stateと設定不変PASS。plan/apply/destroy・サービス変更なし。tarは稼働中のコピーであり、アプリケーション整合性や実際のrestoreは未検証。2026-12-13、ユーザーが短時間mcppilot追加・実MCP試験・mcppilot限定削除を明示承認（試験中の予期しない再起動によるdashboard安全停止、apply時再planの残存リスクを了承）。既存assistantの削除・置換、モデル変更、ネットワーク緩和は対象外。追加専用スクリプトを実機実行し成功（下記）。追加専用の一時スクリプト（Git管理外）を準備：保存済み候補/基準planと前回バックアップのdigest照合、fresh baseline変更0、直前のassistant archive/state再退避、3 create限定のfresh plan、credential digest・guard/health・稼働コンテナ集合の不変性を確認してapply。作成前MemAvailable 12 GiB以上、作成後8 GiB以上を暫定停止閾値とする（利用者指定値ではなく保守的な試験用判断）。作成後はsucceeded・3 create・両runtime ID・既存コンテナ維持、candidate変更0再plan、認証・health・free/vmstatを確認。失敗時は自動再試行/削除/旧state復元なし。既にapply試行記録がある場合は停止。構文検査およびローカル20項目（結果判定12、模擬workflow8）PASS。2026-12-13実機追加成功：配布スクリプトSHA-256・前回退避照合・fresh baseline変更0・fresh archive 111 entries/5,918,720 bytes読取/SHA-256 PASS・直前3 create限定plan・credential/guard/health/認証/catalog PASS。apply exit 0/outcome=succeeded、fabric_agent.mcppilot/openshell_sandbox.mcppilot/terraform_data.agent_mcppilotの3 createのみ、deferred/unverified/warnings 0、既存assistant runtime IDと既存コンテナID維持。candidate-after変更0、両runtime確認・credential/guard/health/認証/catalog PASS。MemAvailable起動直前15.98 GiB→事後14.50 GiB（差1.48 GiB、追加sandbox単独の厳密計測ではない）、Swap 581 MiB、vmstat初回累積値を除く4区間si/so 0。追加時点では実推論/MCP/切戻し未実施（後続の実MCP試験結果は6節）。現行gateを弱めない。applyは再planするため完全な事前保証はない。追加後は保存済み元YAMLで削除planを取得し、mcppilotの3 resourceのみdelete・既存assistant ID不変であることを確認した上で、承認付きで元YAMLをapplyして試験sandboxのみ削除する（試験データは破棄、必要な結果は退避）。destroyや旧stateの上書き復元は使わない。終了時に元YAMLの変更0、runtime ID、UI・推論・既存ファイルとdashboard起動gateを検証する。途中の予期しない変更/障害時は停止し、私的ログ・stateを保持して個別診断。rollback planの実機挙動は追加後に初めて確認可能。長期稼働時は正本YAML・起動gate・復旧・backupの整合化、共有providerと別deploymentの分離比較が必要。[D14](decisions.md#d14mcp初回試験は短時間の独立sandboxで行う)。

## 6. 実MCP呼び出しの試験（回答照合PASS、既存経路再確認PASS、trace未確認）

新規sandboxのtool inventoryに許可された1 toolのみが現れ、実モデルが正しい引数で選択し、promptに含めない照合値を回答することを確認する。可能な場合はnative tool traceも照合し、単なる回答成功をMCP実行成功としない。未許可tool/引数の拒否、既存assistantのUI/ファイル保持と推論health、free/vmstat、sandbox隔離を確認。結果が不明・失敗の場合は新規変更を重ねずログとstateを保持する。次は限定SearXNG仲介、MCP method/toolの強制、Playwrightと権限・外部送信承認を検討する。

2026-12-13、[固定版OpenClaw adapter](https://github.com/NVIDIA/NeMo-Fabric/blob/1b200fa125a43168538a234be079c8510d75ccfb/adapters/python/openclaw/src/nemo_fabric_adapters/openclaw/adapter.py)と[native session処理](https://github.com/NVIDIA/NeMo-Fabric/blob/1b200fa125a43168538a234be079c8510d75ccfb/adapters/python/openclaw/src/nemo_fabric_adapters/openclaw/sessions.py)および既存の[ファイル読み取り回帰](agent-proxy.md)を参照し、一時試験スクリプトを準備。成功済みcreate記録・候補・archive・credential/guard/healthを照合し、mcppilotだけを最新runtime IDでfabric-agent-ctl invokeする。合成promptは一意の試験識別子、probe_status/device_id=TEST-001を指定し、正解markerは含めない。他ツール利用禁止を指示するが強制的な全tool権限制限ではない。Fabric/agent成功・回答marker完全一致・MCP unavailable診断なしを確認。専用sandboxのnative state内agents/*/sessions/*.jsonlのみを読み、同じ試験prompt後のtoolCallと対応するtoolResultのID・tool名・引数・markerを照合。生履歴は表示・転送せず件数と合成tool名のみ集計。native JSONLの実機形式/保存場所が異なる場合は証跡未確認とする。unavailable診断がないことのみではMCP利用成功を証明しない。完全なtool inventory、未許可toolの実統合拒否、全隔離は未確認。スクリプト構文・合成20ケース（trace解析11、ファイル探索3、応答判定5、対象sandbox固定1）PASS。実機試験の実行結果は以下。plan/apply/削除は行わず、state・設定・稼働コンテナID・認証/health・メモリの事後確認、失敗時ログ保持・自動再試行なし。試験結果を確認後、承認済みのmcppilot限定削除planに進む。

### 6.1 実機結果・読み取り診断（2026-12-13）

配布スクリプトSHA-256、事前credential digest・services/guard・3サービスHTTP200・Proxy/Relay認証/catalog PASS、MemAvailable 15.07 GiB。invoke exit 0、Fabric/Agent succeeded、promptに含めないmarker完全一致、MCP unavailable報告なし。native trace前後とも探索ファイル0件・prompt/paired calls 0件で呼出し証跡未確認。事後credential digest・services/guard・3サービスHTTP200 PASS。その後Proxy catalog検査で安全停止（コード上、未認証・不正キー401検査は通過したが、正規キーのHTTPステータス/内容は未表示）。Relay事後確認、コンテナIDの事後確認、free/vmstat、最終test-summary書込は未到達。state/configの事後digestチェックはcredential検査前に通過。MCP回答照合は成功だが実呼出しの独立確認・全inventory・負試験・全隔離・既存推論経路の事後正常性は未確認。再invoke・再apply・再起動はしない。

原因候補：固定版[OpenClaw retention仕様](https://github.com/NVIDIA/NeMo-Fabric/blob/1b200fa125a43168538a234be079c8510d75ccfb/docs/integrations/harness/openclaw/openclaw.mdx)ではkeep_state未指定時に一時stateを使用。mcppilot設定にはkeep_state指定がなく、前回の永続state限定探索では履歴を発見できなかった可能性が高い。実機パス未確認。現行[Proxy実装](configs/agent_proxy.py)は認証済みGET /v1/modelsとPOST /v1/chat/completionsで共通の単一要求gateを使用し、競合時429、上流等の異常時502を返す。終了直後の競合は仮説であり、今回の失敗コードは未取得。

次は読み取り診断スクリプト（Git管理外）で、保存済みinvoke・候補・archive・credential/guard/サービスを照合し、過去のProxyモデル一覧アクセスのステータスをjournalから集計（生ログ非表示）、Proxy/Relayの認証HTTPコード・local-fast一致を確認する。429の場合のみ最大3回（間隔2/5秒）の限定GET再確認、他の失敗は再試行しない。既存経路が正常な場合のみ、mcppilot内の限定された一時state候補・同UIDのOpenClawプロセスのOPENCLAW_STATE_DIRからnative sessionを探索し、前回promptの既知prefixと一意な試験識別子形式、tool名/引数/ID/markerを照合する。前回の完全なpromptはホストに保存していないためprefixと24桁hex識別子を使用し、実機履歴形式未確認。生履歴・プロセス環境・秘密値は出力しない。構文検査とローカル22ケースPASS（loopback HTTP5、catalog判定/再試行6、trace対応7、filesystem fixture4）、実機診断未実施。証跡が取得できない場合も再推論はせず未確認と記録し、既存推論経路の健全性を確認後、承認済み限定削除を優先する。mcppilot稼働中、再起動/dashboard再起動を避ける。

### 6.2 既存推論経路の再確認と試験結果の確定（2026-12-13）

診断スクリプトSHA-256照合、保存済みFabric/Agent succeeded・marker一致・MCP unavailable報告なしを再確認。credential digest・services/guard、vLLM/WebUI/OpenClaw HTTP200、Proxy/Relayとも未認証401・不正キー401・正規キー初回200・local-fastのみでPASS。直前のProxy catalog失敗は再現せず、過去journal集計は空だったため当時のHTTPコードと原因は特定できなかった。単一要求gate競合による429は仮説のまま。mcppilot trace探索はexit 0、retained root 1・temporary root 0・process path 0、files/invalid rows/prompt matches/matching calls/paired calls/unexpected calls 0。native tool call/resultの証跡は未確認。照合値の一致は機能成功を支持するが、実MCP呼出しの独立確認・全tool inventory・全隔離は未確認と確定。state/config/container ID不変PASS、MemAvailable 14 GiB・Swap 581 MiB。再invoke・plan・apply・削除・サービス再起動なし。追加調査のための構成変更は行わず、承認済みの短時間試験を終了する。

## 7. mcppilot限定削除（実機PASS）

既承認の範囲で元YAMLへのapplyを行う一時スクリプトを準備（Git管理外）。[固定版Multiple Sandboxes/Updates and Recovery](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/build-deploy/usage.md#multiple-sandboxes)に従う。create記録・保存済みinvoke/diagnostic・候補の再構成比較・旧archive/credentialを照合。現行OpenTofu stateの全root managed resource IDが追加前の退避とmcppilot 3件だけの差であることを確認し、[固定版OpenShell Docker driver](https://github.com/ai-openshell/openshell/blob/152c59d3178039e3fbb4a5595f9fff7216a6be92/crates/openshell-driver-docker/src/lib.rs)の管理ラベルでassistant/mcppilotのsandbox/supervisor各2コンテナをstateのsandbox IDと対応させる。想定外の構造・ID・ラベル・追加リソースは停止。guard/health/認証/catalog、MemAvailable 8 GiB以上、候補のfresh変更0 plan・両runtime ID一致を確認。最新assistant workspace/artifacts archiveと設定/stateを再退避し、元YAMLのバイト一致コピーでfresh delete planを取得。fabric_agent.mcppilot、openshell_sandbox.mcppilot、terraform_data.agent_mcppilotのdelete 3件だけ、既存assistant runtime ID不変、complete=true、deferred/unverified/warnings 0の場合に限りapply。applyが再planするリスクは承認済み。対象外の変更や異常時は自動再試行、destroy、旧state上書き、サービス再起動なし。合成試験結果はhostのroot専用領域に保持し、一時sandbox内のデータは破棄する。

適用後はsucceeded/同じdelete 3件、全managed resource IDが追加前と一致、mcppilotの2コンテナのみ消失（停止中を含むDocker container ID比較）、既存assistant/コンテナ維持、元のdeployment-dashboard.yamlによる変更0 plan、credential/guard/HTTP health/Proxy/Relay認証・catalog・メモリを確認。構文検査とローカル判定25ケース（delete plan/apply 10、state 7、container 7、baseline 1）PASS。実機のdelete plan形式、state/ラベル一致、apply/切戻しは未検証。元YAMLのplanは起動gateの条件確認であり、実際のdashboard再起動・復元・会話回帰は別途確認。試験完了までは再起動を避ける。永続MCP追加は運用整合性とnative traceの検証方法を再設計する。

### 7.1 実機切戻し結果（2026-12-13）

配布スクリプトSHA-256、保存済みcreate/invoke/diagnostic照合、全managed bindingの追加前との差がmcppilot 3件のみ、assistant/mcppilotの管理ラベルとsandbox/supervisor対、credential digest・services/guard・認証/catalog・3サービスHTTP200 PASS。candidate-before変更0、最新assistant archive 111 entries・5,949,440 bytes、読取/SHA-256 PASS。元YAML remove-planはfabric_agent.mcppilot、openshell_sandbox.mcppilot、terraform_data.agent_mcppilotのdelete 3件のみ、deferred/unverified/warnings 0、既存assistant runtime ID不変。承認付きapply exit 0・outcome=succeeded、同じdelete 3件のみ、deferred/unverified/warnings 0。mcppilotのコンテナ対だけ消失、既存managed binding・runtime ID・コンテナID維持。baseline-after exit 0・planned・変更0、deferred/unverified/warnings 0、credential digest・services/guard・HTTP200/200/200・Proxy/Relay 401/401/200・local-fastのみPASS。MemAvailable 14.89→15.90 GiB、Swap 581 MiB、vmstat初回累積値を除く4区間si/so 0。起動直前15.98 GiBに近い水準へ戻った（観測差であり厳密な個別メモリ測定ではない）。再推論・サービス再起動・実際の復元/OS再起動なし。既存Macブラウザの過去会話・新規応答は後続のユーザー実機報告でPASS（8.1節）。初回合成MCP試験は終了し、恒常的なMCPは未導入。native trace・全inventory・隔離の網羅的検証、live archiveのアプリ整合性・restore、前回Proxy catalog失敗原因は未確認として残す。

## 8. 次工程：検索専用MCP（試作済み・未導入）

既存のSearXNG（loopback 8888、JSON検索、Open WebUIで利用済み）をそのまま再利用する。第一候補はホスト上の独立した検索専用MCP仲介と、隔離sandboxからその固定endpointだけへのアクセス。既存推論ProxyやSearXNGの公開範囲を広げない。stdio方式の別案も比較する。固定版の[streamable-http MCP例](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/examples/features/mcp.yaml)はmethod/tool指定のnetwork grantを示すが、実機adapter・認証・enforcementの組合せは未確認。API integrationによる広いREST許可を併設してMCP制限を無効化しない。既存推論providerやfirewall変更は行わず、新規限定経路も設計・負試験・ユーザー承認後にのみ実機導入する。

- 仲介は固定上流の検索APIにのみ接続。単一search_web tool、型・長さ・結果件数・応答サイズ・時間・並行数の上限、任意URL/host/port指定・redirect・ファイル操作・任意コマンド拒否。詳細値は仮の設計で別途評価。独立資格情報・アクセス制限を設計し、既存モデルキーは流用しない。
- 外部検索は検索語が外部検索エンジンに送信される。最初は外部通信しない模擬上流でprotocol/拒否/結果整形を試験し、非機密の実検索はユーザーが明示的に許可した範囲のみ。秘密・内部資料・個人情報の送信禁止。承認をモデルの自己申告だけに依存させない。取得結果は非信頼データであり命令として実行しない。
- native traceが取得できなかった教訓から、仲介自身の実行記録（要求識別子・method/tool・成功/拒否・件数・所要時間等、検索語本文・資格情報・応答本文を保存しない）を独立証跡にする。sandboxから改変できない場所に保管する。照合値と実行記録の対応を確認し、native inventory/traceも可能な範囲で独立検証する。
- 恒常運用は既存assistantの置換を避ける。別名sandboxを正本構成に組み入れる案と別deploymentを比較し、共有provider ownership、credential、起動gate、runtime復旧、backup/切戻しを先に整合させる。無人applyやgate緩和なし。新しい構成の作成・変更は別途承認が必要。

次の実機確認はMacの既存会話表示・非機密短文応答と、SearXNGコンテナ稼働・loopback公開・image ID/digest・トップページのHTTP health（外部検索なし）。既存JSON検索の再確認には非機密検索語を外部へ送信するため別途許可を得る。仲介実装・network grant・恒常sandboxは未実施。

### 8.1 ブラウザ回帰確認・SearXNG事前確認（2026-12-13）

ユーザー実機報告：OpenClaw Dashboardで以前の会話履歴表示と新規メッセージへの正常応答を確認。限定削除後のブラウザ回帰PASS。SearXNGトップページはHTTP200。一般ユーザーによるDocker inspect/port/image inspectはDocker socketのpermission denied、後続image指定も空で失敗したため、稼働コンテナ・port binding・image ID/digestの再採取は未完了。Docker権限や設定は変更しない。sudo /usr/bin/docker --host unix:///var/run/docker.sockによる読取専用inspect/port/image inspectに修正して再確認する。image IDの取得失敗時は後続のimage inspectを行わない。外部検索は実施していない。sudoによる再採取実機PASS：Status=running、8080/tcp→127.0.0.1:8888のみ、image IDおよびRepoDigestは[versions.md](versions.md)の採取値と一致。先のHTTP200と合わせ非検索事前確認PASS。権限変更・image更新・外部検索なし。JSON検索再確認は当時未実施。その後2026-12-13、ユーザーから `SearXNG documentation` を検索語とするJSON API実機検証・外部検索エンジンへの送信の明示許可を取得。許可範囲はこの固定検索語の試験であり、一般検索・network grant・恒常sandboxの承認ではない。

### 8.2 検索専用仲介の認証・許可コア模擬試験（2026-12-13）

[固定版NemoClawのMCP設定](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/agents-inference/agents.md#configuring-mcp-servers)はOpenClawのHTTP custom_headersとcredential placeholder利用を説明する。[key-authenticated APIs](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/agents-inference/agents.md#key-authenticated-apis)ではYAML kind: apiがendpoint subtreeの全RESTアクセスを許可し、別のsandbox MCP allowlistを追加してもそのREST ruleを絞れない。これらを併設して強制制限済みとは判断しない。固定版HCLのcredential付きMCP allowlist案を比較し、仲介自体でもmethod/tool/引数を制限する。認証・network grantの実機設定は未実施。

実検索の初回試験用に操作者が事前許可した検索語との完全一致・一回限りの消費（上流失敗時も消費し、自動再試行なし）を候補とした。モデルが承認を自己申告しても許可しない。暫定値はquery 1–128文字（制御系Unicode文字拒否）、整数limit 1–5、引数query/limitのみ、タイトル160文字・抜粋400文字、結果URL2048文字上限、http(s)のみ、userinfo拒否。検索結果URLは返却用であり仲介から取得しない。制限値は初回模擬試験用の設計判断で、恒常設定ではない。

実機外Python標準ライブラリ、ネットワークを使わない合成上流のインメモリ試作で14件のunittestを実際に実行し全PASS（未承認、異なるquery、未知tool、余分な引数、bool limit、範囲外limit、制御文字、過長query、正常callと結果上限、二重使用、上流失敗後再使用拒否、URL形式除外、auditへのquery/URL非混入、4並列時1回のみ上流呼出し）。auditはrequest ID、tool、outcome、countのみ。テスト・一時試作コードはコミットしない。これは許可・結果整形のコアのみで、実MCP/HTTP transport、実上流clientの固定接続・redirect拒否・byte上限・timeout、独立credential、耐久性ある承認消費と改変防止audit、全セキュリティ境界、実機統合は未実装/未検証。次は非機密固定検索語のJSON API実機確認（明示許可後）と仲介の実装・追加模擬試験。

### 8.3 JSON API実機検証（2026-12-13、PASS）

上記の明示許可を受け、利用者がDGX Spark上で実行する固定queryの読み取り検証コマンドを提示。既存loopbackのhttp://127.0.0.1:8888/searchにGETを1回、q=SearXNG documentation、format=jsonを指定。curlのユーザー設定・proxy経由・redirect追従を使わず、接続5秒・全体60秒・2 MiB上限、再試行なし。HTTP status/content-type・JSON results件数・query一致・unresponsive engine数のみを表示し、生検索結果は表示しない。sudo・設定変更・インストール・再起動なし。HTTP200・query一致・非空resultsを確認する。ユーザー実機結果：curl exit 0、HTTP200、Content-Type application/json、query一致True、results 29件、unresponsive engines 0、SearXNG JSON search API PASS。固定公開検索語の承認済み1回の試験は終了。検索APIの応答は新規外部取得や検索結果品質の完全な証明ではない。追加の外部検索は行わない。

### 8.4 Streamable HTTP検索仲介の試作・オフライン試験（2026-12-13）

[MCP 2025-06-18 transport](https://github.com/modelcontextprotocol/modelcontextprotocol/blob/main/docs/specification/2025-06-18/basic/transports.mdx)、[lifecycle](https://github.com/modelcontextprotocol/modelcontextprotocol/blob/main/docs/specification/2025-06-18/basic/lifecycle.mdx)、[tools](https://github.com/modelcontextprotocol/modelcontextprotocol/blob/main/docs/specification/2025-06-18/server/tools.mdx)を参照。実機未導入の候補モジュール search_mcp.py を作成。既存環境のStarlette/httpxを使う案とし、追加installなし。ASGI app factoryのみで、listener・service・承認自動作成・実機設定変更はない。初回候補はloopback Hostのみに限定し、単一/mcp、独立64桁hex Bearer、Origin付き要求拒否、Host照合、JSON POST/initialize/initialized/ping/tools/list/tools/call、session DELETE、GET 405（SSEなし）、最大8セッション。2025-06-18への限定実装で、全MCP仕様やOpenClaw native互換性を保証しない。

操作者専用0700ディレクトリ内の0600 SQLite DBに1回分の承認（正確なqueryのSHA-256、暫定TTL既定300秒/最大600秒）を別途作る。承認作成のHTTP endpointは持たない。query一致時にBEGIN IMMEDIATEで承認消費とaudit startを同時commitしてから上流へ送る。失敗・キャンセルでも承認を戻さない。auditはrequest ID、固定tool/invalid、outcome、count、開始/終了時刻のみ。最大256行で拒否、完了時のDB失敗は結果を返さず、異常終了時のstartedは実行完了を証明しない。query digestは推測可能な検索語の秘匿を保証しない。ホスト所有者・rootによる改変耐性、複数ユーザー分離、電源断・クラッシュ耐久性は未検証。運用時はsandboxにDBと本物の資格情報を渡さない設計を別途検証する。

上流clientは固定 http://127.0.0.1:8888/search にquery/format=jsonのみのGETを1回、trust_env=false、redirectなし、接続5秒・全体60秒、2 MiB上限、identity encoding・JSON・query照合。結果は最大5件、title 160・snippet 400・URL 2048文字、HTTP(S)形式・userinfo等の除外と重複除去。URLは取得しない。結果は非信頼データ。MCP要求16 KiB/受信5秒上限。すべて試験用の暫定値。実上流SearXNGのログには検索語が残り得るため、仲介auditに本文を記録しないことと外部/上流の秘匿を区別する。HTTPサーバーのaccess log無効化・負荷制限・独立UID・認証経路・ネットワーク制限/TLS・恒常化/復旧は未実装。

実機外Python 3.13.5、Starlette 0.50.0、httpx 0.28.1で構文確認とcheck_search_mcp.pyのunittest 35件を実行、全PASS。httpx.ASGITransport + MockTransportのみ使用、socket listener/実上流/外部検索なし。認証・Host/Origin・path・header/body・JSON・session lifecycle/capacity・単一tool・引数制限・承認なし/不一致/期限/再使用/DB再openとapp再作成・4並列とDB4スレッドの一回消費・private DB/容量・事前/事後audit障害・上流redirect/timeout/応答サイズ/形式/query不一致/URL除外・audit本文非混入を確認。初回はテスト側の不正Unicode JSONエンコードで1件error、ASCIIエスケープに修正して全35件PASS。上流の実HTTP・MCPクライアント接続・実機環境は未試験。次は既存Gateway venvを読み取り利用し同じオフライン試験をDGX上で実行（依存不足ならinstallせず停止）。候補モジュールと一時テストコードは現段階ではGitに含めない。

配布時SHA-256：
- search_mcp.py: 49b31009ae3e5d5d6956af5dbb750a00c0ac9c1b7752875ba54a5e11c5619550
- check_search_mcp.py: 04200e9de65b95a603ed5ec563e3681d8cb15faf569143fede48d447633a5070

既存assistantの変更、network grant、次回の外部検索は今回の承認範囲外。実機オフライン結果と次工程は以下。

### 8.5 実機オフライン試験・loopback HTTP試験準備（2026-12-13）

ユーザー実機結果：search_mcp.py/check_search_mcp.pyのSHA-256一致、既存Gateway venvを使ったASGITransport/MockTransportの全35件PASS（1.888秒）。asyncio debugのslow task診断（0.143秒）が1件出たがテストはok、失敗/errorなし。依存追加・外部検索・listenerなし。個別依存バージョンは次の試験で採取する。

次は同一仲介ソースのHTTP wire試験。実機外にcheck_search_mcp_wire.pyを作成し実行、7つの判定群PASS（Starlette 0.50.0、httpx 0.28.1、Uvicorn 0.48.0、h11 0.16.0）。仲介のSHA-256を固定照合し、同一プロセス内の試験専用モジュールのUPSTREAMのみを一時的に合成HTTPサーバーへ置換。合成上流とUvicornは127.0.0.1のOS割当ポートのみを使い、既存8888や外部ホストには接続しない。上流のredirect先も合成サーバー内の別pathだけ。非機密fixtureと一時キー・DBを用いる。実TCP経由の認証/Host/Origin拒否、MCP initialize/initialized/単一tool/GET拒否、未承認/不一致拒否、4並列中1回だけ合成上流GET・結果上限、上流前commitと応答request IDに対応するaudit、listener/app再生成とDB再open後の再使用拒否、redirect非追従と失敗時の許可消費を確認。セッション終了も確認済み。終了時listener閉鎖・一時DBを削除。これは同一プロセス内の再生成であり、OS再起動・プロセスクラッシュ・電源断耐久性の確認ではない。実機wire試験もユーザー実行結果PASS：配布SHA-256一致、Starlette 1.10.0、httpx 0.29.0、Uvicorn 0.56.0、h11 0.16.0。7判定群すべてPASS、一時listener閉鎖。sudo・install・service設定・恒常待受・外部検索なし。SHA-256: b5e08b15de4ef4a7df9aade1566b450ae0af18c56d8b0b952640c05e2719d746。一時試験コードはGit管理外。独立実行UID/認証経路/credentialとnetwork grantの整合、SearXNGへの仲介経由の実検索、OpenClaw接続、恒常service化は未検証。次は独立service設計と実行環境の事前確認。

### 8.6 独立service化と限定接続の設計（候補・2026-12-13、実機未適用）

既存Gateway venvでオフライン35件・実HTTP7判定群の実機PASSを得たため、これ以上同じ模擬試験を繰り返さずservice化を検討する。既存のLiteLLM/OpenClaw/SearXNG、推論relay・guard・正本YAML/stateは変更しない。検証済みsearch_mcp.pyのSHA-256は8.4節のまま。候補ソースはまだGit管理外。

1. 独立実行境界：管理者所有の /opt/local-ai-search-mcp 内に専用コード・venv（検証済み版の依存関係を基準にPython互換性、配布元、ARM64 wheelとhashを確認）、静的な非ログイン専用UID/GID local-ai-search-mcp、0700 state directory /var/lib/local-ai-search-mcp、0600 DB、独立の暗号化systemd credentialを候補とする。既存のホーム配下ZeroBrew/Gateway venvを新サービスの恒常実行基盤として流用しない（専用UIDからの読取権限・所有者による変更可能性と信頼境界の混同を避ける）。OS標準Python版、venv/ensurepip有無（存在だけではvenv作成成功を保証しない）、現venvの主要依存Requires-Pythonを読み取り確認する。依存取得/install、新規user・unit・ディレクトリ作成はまだ行わない。
2. 最初のserviceは127.0.0.1:14002候補のみにbindし、Uvicorn 1 worker、proxy headers/access log無効、負荷・FD・memory制限、NoNewPrivileges・ProtectSystem=strict・ProtectHome=true・PrivateDevices/PrivateTmp・書込先の限定、AF_INET/AF_UNIXとloopbackのみのIP制限を検討する。候補名・portの競合を確認し、systemd機能の実際の強制と既存servicesの健全性を負試験する。loopback許可はport単位の制限ではないため、強いegress制限は別途設計。service内の固定上流はlocalhost:8888/searchのみ。初回host-only段階は承認を作らず、認証・tools/list・未承認拒否・ログ非混入を検証し、実検索はしない。
3. 資格情報・承認：既存推論キーと分離し、serviceはcredentialファイルから読む。承認は管理者が対象UIDで行う専用ローカル操作のみとし、HTTPから承認を作らない。DB同一UIDのプロセス侵害に対する改変耐性はない。DBは単一approval、audit上限256、session上限8かつ現試作では期限回収なし。使用済み承認の再発行、DB/auditの保全・安全なローテーション、session回収は恒常運用前の残課題。まず単発のpilotに限定する。
4. OpenClaw接続：固定版[認証付きMCP HCL例](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/examples/features/travel-team/hcl/registrations.tf)はopenshell_apiのmcp.rulesにmethod/toolを設定しcredential置換を行う。[実績](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/examples/features/travel-team/hcl/README.md#booking-authentication)はHermesと模擬MCPであり現行OpenClaw/ローカルIP/認証経路の実証ではない。YAML kind: apiの広いREST grantをMCP allowlistと併設して制限済みと扱わない。現試作valid_hostはloopback IPv4だけを受理し、TCP relayはHTTP Hostを書き換えないため、既存14001 relayの単純流用は不可。別の固定endpoint/厳密なHost検査、credential置換・method/tool強制、transport/TLSと専用guardの設計が必要。現正本YAMLへのHCL直接混入や別deploymentからの共有provider無断変更は行わない。独立serviceのhost-only検証後に限定経路・新規試験sandboxを別承認する。
5. 事前確認は /usr/bin/python3 と既存venvのメタデータ、systemd版、候補port 14002のLISTEN、候補unit/user/group/pathの存在、free -hのみ。機密値、全環境変数、raw configは出力しない。追加install・user作成・service起動・network/guard変更・外部検索なし。実機確認結果を受けて、必要な依存調達方法・正確なservice案・切戻し（新規unitだけ停止しDB/auditを保持）を提示し承認を得る。実機preflightの結果は8.7節。service制限の強制・Python実行互換性は未確認。

### 8.7 独立service preflight・専用依存の準備（2026-12-13）

ユーザー実機出力：OS /usr/bin/python3 は3.12.3、venv/ensurepip moduleあり（venv作成自体は未確認）、starlette/httpx/uvicorn/h11未導入。Gateway venvはPython 3.15.3、starlette 1.10.0 (>=3.11)、httpx 0.29.0 (>=3.10)、uvicorn 0.56.0 (>=3.11)、h11 0.16.0 (>=3.8)、anyio 4.16.0 (>=3.10)、httpcore 1.0.9 (>=3.8)、certifi 2026.11.20 (>=3.7)、idna 3.22 (>=3.10)、click 8.5.1 (>=3.10)。主要9依存のRequires-Pythonは3.12と整合するが、全依存解決・対応wheel公開・実行互換性は未確認。systemd 255 (255.4-1ubuntu8.19)、候補14002のTCP listenなし、候補unit not-found/inactive、filesの専用user/groupなし、候補3ディレクトリ不存在。MemAvailable 約15 GiB、Swap 581 MiB。preflight PASS、構成変更なし。

候補D16のOS Python 3.12専用venv案を具体化する。いきなりroot権限で恒常環境を作らず、利用者がPyPI取得と一時venvでのインストールを了承して通常ユーザーで実行する準備スクリプト stage_search_mcp_deps.py を作成（SHA-256: 4028bb7aa21a03bdaca908df6c06f855506ca694be4b9fbca61b8f7bec8e9f3c）。既存3コードのSHA-256一致を要求し、作業ディレクトリ内の新規0700 stagingにコピー、/usr/bin/python3 3.12で一時venv作成。明示的実行引数PREPARE-SEARCH-MCP-WHEELSを要求、sudo拒否。環境を限定しpip設定/キャッシュを使用せず、公式PyPI index指定、9依存の上記version完全固定、wheelのみ、ソースbuild禁止、再試行0、タイムアウトあり。Python 3.12固有の追加推移依存はresolverで選定するため事前固定されない。取得wheelのmetadata/name/version・重複・サイズ・固定9件の一致を確認し、全解決版と取得物SHA-256のrequirements.lock.txt / wheelhouse.SHA256SUMSを保存。これは取得物のローカルhash照合であり独立した配布元署名検証ではない。downloadされたwheelは通常ユーザー権限で実行する依存コードとして信頼が必要。ネットワーク制限を強制するsandboxではない。

一時venvにno-index/no-deps/require-hashesで全wheelを導入、pip check、解決版一致、同じASGI35件・loopback wire7判定群を実施。wheelhouse・3コードの最終hash照合。成功時もstageを保持し、venv自体は恒常環境へ移動・流用しない。後続でwheelhouseのhashと依存を精査し、別承認によりroot所有の専用venvを作成する。途中失敗時は停止してstageを保存、自動再試行・不足パッケージの自動追加なし。既存Gateway venv、OSパッケージ、ユーザー/サービス、ネットワーク/guard、SearXNG、正本YAML/stateは変更しない。外部通信は依存の取得に限り、追加の外部検索は行わない。実機外で構文検査と合成wheel metadata/manifest判定9件PASS（全pin一致・追加推移依存・欠落・版違い・重複・非wheel・曖昧metadata・不正version・symlink拒否）。スクリプトは一時検証用でGit管理外。後続実機結果は8.8節。恒常service導入は別途承認。

### 8.8 Python 3.12依存staging成功・host-only service準備（2026-12-13）

ユーザー実機結果：stage_search_mcp_deps.py SHA-256一致、3コード照合PASS、OS Python 3.12.3の一時venv作成、PyPIのbinary wheel取得成功。固定9版に typing-extensions 4.16.0 が追加され、全10件 py3-none-any wheel、hash manifest/lock生成、no-index/require-hashes install成功、pip checkでbroken requirementsなし、10版一致。ASGI/MockTransport 35/35 PASS（1.305秒）、loopback wire 7/7 PASS、一時listener閉鎖、staging PASS。既存Gateway・OS package・user/service/firewall・実検索の変更なし。一時venv自体は再配置しない。wheel/lockの実際のSHA-256値は報告されていないため、恒常用へのコピー前に操作者がwheelhouse.SHA256SUMSをsha256sum -cで再照合し、requirements.lock.txtとmanifestを共有する（公開パッケージ名・版・hashのみ、資格情報なし）。取得物のhashは独立した署名・真正性の証明ではない。依存コードを実行する信頼判断が別途必要。

独立serviceの初回は既存SearXNGへの接続をまだ有効化しない。候補run_search_mcp_host_only.pyは専用非root UID、systemd STATE_DIRECTORY、独立credential file、root所有・非group/world書込・broker SHA-256照合を要求する。private DBがなければ初期化し、approval tableが空でなければ起動拒否。ASGI appのupstream_transportに全要求を拒否するMockTransportを固定するため、起動後に誤ってapprovalを作った場合でも実上流へ接続せず、許可は消費・upstream_failedとして記録する。host-only pilot専用で、実検索対応への変更は別工程。Uvicornは127.0.0.1:14002、1 worker、h11、WebSocketなし、proxy headers/access log/server headerなし、concurrency/backlog/keepalive制限。例外内容を出さず起動失敗を通知する。現行brokerのsession/audit上限と回収課題は維持。

候補local-ai-search-mcp.serviceは専用非ログインUID/GID、root所有 /opt/local-ai-search-mcp の専用venv/コード、StateDirectoryMode=0700、UMask=0077、LoadCredentialEncryptedで既存推論キーと分離したcredential、ProtectSystem=strict/ProtectHome/PrivateDevices/PrivateTmp/NoNewPrivileges/空capability/AF_INET・AF_UNIXのみ、IPAddressDeny=any/Allow=127.0.0.1/32、SocketBindDeny=any/Allow=ipv4:tcp:14002を設定する案。MemoryMax 256M、CPUQuota 50%、TasksMax 32、LimitNOFILE 256、Restart=no、[Install]なし（自動起動しない）。値は初回pilotの暫定判断。IP/SocketBind制限はsystemd/cgroup BPFの強制が実機で有効か確認が必要であり、loopbackのport単位egress制限は提供しない。実機外Python3.13.5でlauncher構文とmake_appの4判定PASS（lifecycle/単一tool、未承認拒否、起動後approval誤作成時の上流遮断、approval存在時再初期化拒否）。systemd 257でExecStartを/usr/bin/trueに置換したunit構文verify exit 0。実際の専用UID・credential復号・unit起動/隔離・systemd255互換性は未検証。

候補ファイルSHA-256：
- run_search_mcp_host_only.py: 2276dfb2ba0cb7f2a7b9df4f76af3645bbc83ab89fbcd62458535b4218dc63
- local-ai-search-mcp.service: e6e195e68180f3d270973d71c4bef0d78de3f871424bda989c1c2ec6ec7658bb

次の承認範囲候補：取得済み10 wheelの安全なコピーとhash lock照合、専用UID/GIDと新規ディレクトリ作成、OS Python3.12の新規専用venvをofflineで作成・非root権限で依存導入/確認後root所有化、独立の暗号化credential生成、新規unit配置とdaemon-reload、host-onlyの一時起動・認証/単一tool/未承認拒否/audit/権限・既存health確認、試験後停止（未enable）。既存サービスの停止/再起動・設定変更、外部通信、ネットワーク/guard変更、NemoClaw plan/apply、実検索は対象外。異常時は新規サービスだけ停止し、作成済みの専用ファイル・DBを保全して自動削除/再試行しない。既存状態・候補名/portを変更直前に再確認する。具体的な導入スクリプトはhash確認と明示承認後に準備。候補/試験コードはGit管理外。2026-12-13、上記の専用user・venv・credential・新規systemd serviceの作成、およびloopback限定の一時起動・検証・停止についてユーザーの明示承認を取得。既存サービス変更、firewall変更、外部検索、NemoClaw applyは承認範囲外。同範囲での再承認は不要。取得済み10 wheelのmanifest再照合とlockの具体的hashは後続ユーザー報告でPASS。固定hashによる導入スクリプトを準備した（8.9節）。候補launcher/unitは実機外で前回記録のSHA-256と一致を再確認。後続で専用環境・unit配置まで実機成功、bind事前試験で停止、本体起動なし（8.10節）。

### 8.9 固定wheel再照合・承認済みhost-only導入スクリプト（2026-12-13）

ユーザー実機結果：wheelhouse.SHA256SUMSに対する10件すべてOK、以下のlockを採取した。取得済みwheelの同一性確認であり、独立した配布元署名や脆弱性の網羅検証ではない。

~~~text
anyio==4.16.0 --hash=sha256:c66ae634e0b8228396b801741beb3294326d4b6102f7bba4041c0dfb58c29026
certifi==2026.11.20 --hash=sha256:7422df25243767b9877031a2248cb14d09ddac9beee846f4cef3d5c9191d488f
click==8.5.1 --hash=sha256:8bb5376d2006950386f8c6427613334a2acadc5f559cb80e638d00b4df957e37
h11==0.16.0 --hash=sha256:63cf8bbe7522de3bf65932fda1d9c2772064ffb3dae62d55932da54b31cb6c86
httpcore==1.0.9 --hash=sha256:2d400746a40668fc9dec9810239072b40b4484b640a8c38fd654a024c7a1bf55
httpx==0.29.0 --hash=sha256:6734dcf742ced6e8018e45d3f9f7728975b6b3e1085a24f3e2c056069d858bd1
idna==3.22 --hash=sha256:31a31af1332d71003834bba75d6ace36b5c68932a27e803d745d3fb0e78988e4
starlette==1.10.0 --hash=sha256:478c0ab3b4ced6e82719849c118fa406f0278a3499c1a898cd15cd31bdc38ce4
typing-extensions==4.16.0 --hash=sha256:481caa481374e813c1b176ada14e97f1f67a4539ce9cfeb3f350d78d6370c2e8
uvicorn==0.56.0 --hash=sha256:978b4f27e7959078085df9213cc290aa1e3eb03de47dbee9dc3522dbd861827d
~~~

承認済み専用導入スクリプト install_search_mcp_host_only.py（SHA-256: cc3fa5b10eab16614d0f7f5024ee6e864b97c63449502d9c425e720ce2d48dce）を作成。root・OS Python3.12・明示引数 INSTALL-SEARCH-MCP-HOST-ONLY を要求。staging/manifest/lock・wheel inventoryと全固定hash、broker hash、埋込みlauncher/unit hashを永続変更前に照合し、通常ユーザー所有0700ディレクトリ・正規ファイル・リンク/過剰権限を検査。取得済み10 wheelだけをroot所有の専用領域へコピーする。既存root-private WORKのstate/config・推論credential digest・既存7 unitのactive/InvocationID・全Docker container ID・保存guard・4サービスHTTP・Proxy/Relay認証/catalogを前後比較。名前/配置先/portの非競合、systemd255、既存systemd host credential key、空きメモリ8 GiB以上を確認。既存モデルやNemoClawのplan/applyは呼ばない。

新規静的非ログインUID/GIDを作成し、専用の一時build unit（PrivateNetwork、AF_UNIXのみ、ProtectHome/ProtectSystem、書込先venv限定）で非rootのままOS Python3.12 venv --copies、no-index/no-deps/require-hashes install、pip checkと10版/import確認を行う。終了後に専用venvをroot所有・非group/world書込に固定する。wheelインストール後のPythonコードはrootでは実行しない。独立の64桁hex credentialは既存host keyでsystemd-creds encrypt/decrypt往復し、平文を表示・ファイル・argv保存しない。新規unitのみ配置し実際のsystemd-analyze verify、daemon-reload、未enableを確認。専用の一時bind-check unitで同じSocketBind規則の下で別port拒否・14002 bind成功・IPv6 socket拒否を検査する（対象serviceとは別cgroupで、実際のIP egress強制の証明ではない）。実上流を固定MockTransportで遮断するhost-only serviceを一時起動し、127.0.0.1:14002だけのlisten、専用UID/GID、CapEff/CapBnd=0、NoNewPrivs=1、unit制限値、401/401、Host/Origin拒否、MCP初期化・単一tool・GET/未知tool拒否、未承認合成query拒否、session終了、0700 state/0600 DB、approval 0・denied audit 2件とrequest ID一致、query/credentialのDB・専用journal非混入を検査する。finallyで新規serviceのみ停止し、inactive/未enable/PID0/port閉鎖、既存環境不変・health・DB再確認。成功時 /etc/local-ai-search-mcp/host-only-confirmed.json に限定結果を保存。失敗時自動再試行・上書き・削除なし、専用ファイルとroot-only install.log/DBを保持。SIGKILL等の強制終了時はfinallyが動かないため専用unitだけ停止確認する。既存サービス変更・firewall変更・実検索・NemoClaw操作なし。

実機外で構文と15ケースPASS：固定bundle判定10件（正常・hash/lock/manifest差・余分なwheel・symlink/hardlink・所有者/mode）、venv固定/不正link2件、transient衝突/失敗停止2件、loopback実HTTPのMCP拒否とaudit照合1件。初回のHTTP client名衝突を修正し、SQLite接続を明示closeして全15件PASS。合成bundleと試験用HTTPのみ、実機wheel/OS Python3.12/systemd255での新規user/venv作成・credential・unit起動/停止/制限強制は未実施。IP egress強制とsandbox連携、長期運用/復旧は未確認。スクリプトは一時検証用でGit管理外。次はユーザーが承認済み範囲で配布スクリプトをSHA-256照合後、stagingと既存WORKを指定して実行する。

### 8.10 host-only導入の途中停止・ポート0試験修正（2026-12-13）

ユーザー実機結果：install_search_mcp_host_only.pyのSHA-256一致、固定10 wheel/lock/manifest/broker照合PASS、MemAvailable 15.90 GiB、候補名/port/OS Python/host credential key、既存inference credential digest、services/guard、vLLM/WebUI/OpenClaw/SearXNG HTTP200、Proxy/Relay 401/401/200・local-fast PASS。root所有wheel/source snapshot、専用非rootの一時build service成功、offline専用venv・root所有化、独立暗号化credential往復PASS。元コードの実行順序から、続くunit配置・実機systemd-analyze verify/daemon-reload・未enable/inactive確認・14002空き確認までは通過。local-ai-search-mcp-bind-check.service exit 1で停止。provision()の戻り前なので本体service start・MCP/audit検査・事後snapshot・確認ファイル生成は未到達。専用UID/GID・venv・credential・unitは保持、再install/削除/enable/既存サービス操作をしない。初回の既存環境snapshotはプロセス内のみのため、初回実行前後のID等の比較完了を主張しない。

前回PROBE_CODEは負試験にbind(('127.0.0.1',0))を使っていた。[systemd v255のresource-control公式仕様](https://github.com/systemd/systemd/blob/v255/man/systemd.resource-control.xml)ではSocketBindAllow/SocketBindDenyのポート指定は1–65535、anyも正のポート値のみが対象で、一致しない場合allow。したがって動的ポート0を拒否する前提は誤り。制限が正常でも旧probeがRuntimeError: SocketBindDeny not enforcedを発生させ得る。今回のexit 1の直接原因は保存済みprobeログ未確認のため未確定であり、BPF制限が無効と断定しない。固定の正ポートに変更するが、port 0経由のbindまで禁止できると主張しない。IP egressは別検証。

再開専用の resume_search_mcp_host_only.py（SHA-256: e0f8f6c154fce7cfea29f4f5f12e9829a0c3a032ec359a4d739e3bedc8cab6ed）を作成。既存unit/source/wheel/lock/manifest/credential・venv全treeのroot所有/モード/hashを再照合、元のinstall.log末尾の一意なbind-check区画に上記RuntimeErrorの行があり本体start未記録の場合にだけ進む。異なるエラー時は本体起動せず停止。元のinactive/static unit・drop-inなし・daemon reload不要、専用UID/GID、14002/14003非listen、state/確認・再開済みmarkerなし、旧transient unit収集済みを要求。初回のbaselineは失われているため、既存state/config/credential・Docker inventory・unit InvocationID・healthのfresh snapshotを再開前に採取して再開前後を比較する。root専用attempt markerと別resume.logを作成し、新規bind-recheck transient unitで固定14003のbind拒否（EPERM/EACCES）、14002許可、IPv6 socket拒否を検証。listen/外部送信なし。元unitや隔離設定は変更せず、合格後のみ既承認の本体一時起動・MCP認証/単一tool/未承認拒否/audit・権限制限検証、finally停止、inactive/port閉鎖・既存環境と専用immutable files再照合・確認ファイル作成。元install.log、venv、暗号化credentialを再作成しない。失敗時自動再試行なし、強制終了時は新規unitのみ停止確認。構文とローカル16件PASS（元ログ判定4、固定port指定1、root file/hash/link/hardlink3、inactive/drop-in/port判定2、合成workflow6）。実機保存ログ確認・修正版bind・本体起動/停止は未実施。別原因や新たな失敗の場合は保全した限定ログのみ調べる。承認済み範囲内、既存サービス変更/firewall/実検索/NemoClaw操作なし。

### 8.11 固定ポート再試験の停止（2026-12-13）

ユーザー実機結果：resume_search_mcp_host_only.pyのSHA-256一致。保存済み旧port-zero assertion一致、固定wheel/broker/launcher/unit・sealed venv照合、専用account/credential・inactive unit・state不存在、MemAvailable 15.83 GiB、既存credential digest・services/guard、vLLM/WebUI/OpenClaw/SearXNG HTTP200、Proxy/Relay 401/401/200・local-fast PASS。旧probeの停止はport0の拒否assertionだったと確認できたが、これだけではBPF強制の有無を確定できない。新規local-ai-search-mcp-bind-recheck.service exit 1で再停止。コード順序上、本体start・MCP/audit試験・事後snapshot・host-only-confirmed.json作成は未到達。host-only-resume-attempt.jsonとresume.logは作成済み。再開前の健全性は確認したが事後の同一性比較は未完了。

続く読取診断で、root-onlyの /etc/local-ai-search-mcp/resume.log のbind-recheck区画、当該transient unitの限定journal、本体状態を採取した（8.12節）。固定14003拒否、14002許可、IPv6 socket拒否のどこで失敗したかを特定する。transient unitはcollect後not-foundでも異常とは限らない。本体のinactive/PID0/未enable、14002の非listenも確認する。原因未確定のためBPF非対応・port衝突等の推測で設定を緩和しない。既存service、firewall、kernel、NemoClaw、credential、wheel/venv、ログ/markerは変更・削除しない。本体の起動は正の固定port制限等を検証してから判断する。外部検索なし。今回追加の修正スクリプトなし。

### 8.12 固定ポート制限の強制失敗を確認（2026-12-13）

ユーザー実機の保存resume.log/journal：RuntimeError: Fixed positive port 14003 was not denied。専用非rootのtransient bind-recheckで127.0.0.1:14003へのbindが成功してしまったため最初の負試験で停止。14002許可およびIPv6 socket拒否の試験は未到達。検索MCP本体 MainPID=0、LoadState=loaded、ActiveState=inactive、UnitFileState=static、14002 TCP listenなし。cgroup filesystem=cgroup2fs。実際の固定ポート拒否が当該probeで強制されていないことを確認した。原因はまだ未確定で、本体のIP egressや他の制限の強制有無はこの結果から判断しない。元のresumeスクリプトSHA-256一致を実機外で再確認し、transient()がSocketBindDeny=any/SocketBindAllow=ipv4:tcp:14002を指定していることを確認した。保存ログは実際のD-Bus propertyやBPF attachを証明しない。

旧port0 assertionは失敗箇所が判明しただけで、旧試験方法だけが原因だったとは確定できない。8.10節の「正常でも旧probeが失敗する」との説明はマニュアルの正ポート記述からの仮説であった。[systemd v255 BPF bind実装](https://github.com/systemd/systemd/blob/v255/src/core/bpf/socket_bind/socket-bind.bpf.c)ではnr_ports==0をwildcardとして照合するため、文書の記載だけから実際のport0拒否/許可を断定しない。今回の正ポート負試験によって旧説明を訂正する。

[固定版bpf-socket-bind.c](https://github.com/systemd/systemd/blob/v255/src/core/bpf-socket-bind.c#L116-L135)ではcgroup BPF、cgroup_sock_addrプログラム型、準備・link可否を検査し、[BPF_FRAMEWORKなしの実装](https://github.com/systemd/systemd/blob/v255/src/core/bpf-socket-bind.c#L227-L239)ではsupported=false/EOPNOTSUPP。[cgroup.c](https://github.com/systemd/systemd/blob/v255/src/core/cgroup.c#L1528-L1534)ではinstall結果をvoid扱い。cgroup v2やunit構文verifyだけでは制限強制を保証しない。次は稼働PID1のVersion/Features、現行unitの限定property（SocketBindAllow/Deny、IPAddressAllow/Deny、RestrictAddressFamilies、NeedDaemonReload等）、kernel CONFIG_BPF/BPF_SYSCALL/CGROUP_BPF等、PID1の関連BPF診断ログを読取確認。bpftool feature probe、BPF program load、sysctl変更、再起動、unit起動、daemon-reloadはしない。ビルド時非対応かkernel/link等の問題かを切り分ける。実機ログに秘密値を出さない。

既存systemd/kernelを変更せずに隔離する代替として、systemd socket activationでhostの127.0.0.1:14002 listenerを渡し、serviceはPrivateNetwork=yesでネットワークnamespaceを分離し、実検索無効を維持する案を検討する。別socket unitとlauncher/サービス変更、受け渡しFD/namespace・負試験が必要で未実装/未承認。将来の実上流への限定接続は別設計・別承認。現時点では専用環境とログ/attempt markerを保持し、本体停止・未enableを維持。port制限の緩和、kernel/systemd/firewall変更、実検索、NemoClaw操作は行わない。

### 8.13 kernel BPF設定・PID1 property確認とsocket activation代替試作（2026-12-13）

ユーザー実機の読取結果：稼働systemd Version=255.4-1ubuntu8.19、Featuresは端末幅で途中省略されBPF_FRAMEWORKの符号未取得。現unitはIPAddressAllow=127.0.0.1/32、IPAddressDeny=::/0 0.0.0.0/0、SocketBindAllow=ipv4:tcp14002（systemctl表示形式）、SocketBindDeny=any、RestrictAddressFamilies=AF_INET AF_UNIX、NeedDaemonReload=no。kernel configのCONFIG_BPF/BPF_SYSCALL/BPF_JIT/CGROUP_BPF/DEBUG_INFO_BTFはいずれもy。限定PID1 journal出力は旧probeの起動記録で、BPF強制失敗の直接原因は未確定。次は systemctl --no-pager --full show -p Features --value | tr ' ' '\n' | grep -E '^[+-]BPF_FRAMEWORK$' により省略なしで符号だけ確認する。kernel config/propertyの確認は実際の強制を保証しない。

BPFに依存しないhost-only案を実機外で試作。公式[systemd.socket v255](https://github.com/systemd/systemd/blob/v255/man/systemd.socket.xml)および[systemd.exec v255](https://github.com/systemd/systemd/blob/v255/man/systemd.exec.xml)は、host側socket activationとPrivateNetworkの組合せ、およびRestrictAddressFamiliesが新規socket syscallを対象とし継承済みsocketに影響しないことを説明している。候補socket unit（127.0.0.1:14002、Accept=no、FileDescriptorName=search-mcp-listener）と専用service差替え候補（BindsTo/After/Sockets、PrivateNetwork=yes、RestrictAddressFamilies=AF_UNIX）を準備。従来BPF依存のIPAddress/SocketBind規則を名前空間分離と新規INET socket拒否へ置き換える案で、無条件に制限を削除するのではない。専用UID、root所有venv、resource制限、暗号化credential、実上流MockTransport拒否、未enableを維持。新launcherはLISTEN_PID/FDS/FDNAMES一致と単一FD3、AF_INET/TCP、listen状態、正確な127.0.0.1:14002を検査し環境変数削除・FD非継承化。新規IPv4/IPv6 socketを作れないことを毎回起動時に負試験し、失敗時はMCPアプリ起動前に停止。Uvicornは受け渡されたlistenerだけで動作しbindへのfallbackなし。実上流は引き続き固定MockTransportで拒否。

実機外Python3.13.5/Uvicorn0.48.0で9判定PASS（正FD、PID/count/name/port/family/非listen拒否、新規INET許可時停止、実TCP継承FDと子processの実seccompフィルタ併用でAF_INET/AF_INET6のsocket作成を拒否しながらMCP認証/初期化/単一tool/未承認拒否/audit2件照合）。試験のforkにDeprecationWarningが出たが9件PASS。child専用seccompであり実機systemd/namespace強制・専用UIDの証明ではない。ExecStartのみ/usr/bin/trueに置換した候補2 unitのsystemd257 verify exit0。候補SHA-256：
- run_search_mcp_socket_only.py: 02ec060caea04c4cd09e1a70b912086702a0f9b753e37b76ae501c91db1e3ee4
- local-ai-search-mcp.service（socket版候補）: e026047fbad5d99c25b20e4c92e62bb46976ef5af1d501dd15711ce7da8db39f
- local-ai-search-mcp.socket（候補）: a8268550759247de7c0667c40c45417d05b90d3cd0b09dc1fbc8389c5ce16a50

実機変更は当時未承認/未実施。後続で専用unitの退避・差替え、socket activation/PrivateNetworkへの変更、一時起動/検証/停止の明示承認取得（8.14節）。実機適用前に旧unitのhash付き退避、socketの競合なし、専用immutable files/credential/既存baseline再確認、unit verify、daemon-reload。起動後はrootからhost/PIDのnet namespace相違・service側loのみ・新規INET拒否・hostの単一loopback listener・UID/capability/認証/auditを確認し、socketを先に停止して再activationを防ぎserviceも停止、双方未enable/PID0/非listenと既存環境の事後比較を確認する案。失敗時は新規unitだけ停止して旧ファイルと証跡保持。AF_UNIXのファイルシステム上のsocketはnamespaceだけでは不可視にならないため完全なホスト隔離とは主張しない。将来の固定SearXNG上流接続・OpenShell連携は別設計/承認。kernel/systemd更新、既存推論系/firewall変更、実検索、NemoClaw applyなし。候補コード・試験コードはGit管理外。

### 8.14 socket activationへの限定変更承認・切替スクリプト準備（2026-12-13）

ユーザーの明示承認：検索MCP専用unitの退避・差替え、socket activation/PrivateNetworkによる隔離方式への変更、一時起動・検証・停止。既存推論サービス、カーネル、firewall、外部検索、NemoClaw applyは対象外。BPF_FRAMEWORKの符号はまだ未取得だが、正portの拒否が強制されない事実に基づくBPF非依存の代替であり、直接原因の確定を待たずに進む。稼働PID1 Featuresの符号は切替時に省略なしで取得する（診断のみ、符号は切替条件としない）。

一時導入スクリプト switch_search_mcp_socket_only.py（SHA-256: bcb499f2b51ca93e4c3841814825624c02dda6a9d4ac66a70a447494e755f4f6）を準備。8.13の候補3ファイルを固定hash付きで埋込み、既存venv/UID/credential/broker/10 wheelを再利用する。root・OS Python3.12・明示引数 SWITCH-SEARCH-MCP-SOCKET-ONLY、元の2回の失敗ログ/attempt marker一致、旧unit inactive/static/PID0・drop-inなし・新socket未配置/非listen、既存専用stateなし、immutable files/credential照合を要求する。既存state/config/inference credential・Docker inventory・既存7 unitのInvocationID・guard/healthを新規baselineとして採取し、root-only socket-only-baseline.jsonに保存する（ホスト識別情報を含むため共有しない）。旧unitをroot-only host-only-original.serviceにhash照合付きで保存し、旧launcher/ログ/markerは変更しない。新launcher/socket unitを新規作成し、専用serviceファイルだけatomic replace。両unitの実機verify・daemon-reload・inactive/未enableを確認し、既存環境の変化があれば起動前に停止。

socket→serviceの順で一時起動。hostの単一127.0.0.1:14002 listener、実プロセスUID/GID・capability・NoNewPrivs、PrivateNetwork/AF_UNIX限定property、PID1と異なるnet namespace・そのnamespaceのinterfaceがloのみ、Seccomp=2、当該InvocationID journalのlauncher成功行（単一FD受領・新規IPv4/IPv6 socket拒否の起動時検査後）を照合。MCP auth/lifecycle/単一tool/未承認検索拒否、approval 0・denied audit 2件/request ID対応、DB権限を検査する。実検索は引き続きMockTransportで強制拒否。起動を試みた場合はfinallyでsocketを先に停止、serviceも停止する（socket停止失敗・例外でもservice停止を試行）。双方inactive/未enable/PID0/port閉鎖、immutable files・過去ログ・DB/journal本文非混入・既存環境baseline再照合。成功時socket-only-confirmed.jsonを作成。途中失敗は自動再試行/削除/旧方式起動なし、退避unitとroot-only socket-only.log/attempt/baseline・DBを保全。強制killや電源断等でfinally未実行の場合は利用者が新socket→新serviceのみ停止し状態確認する。旧unitの復元が必要なら停止状態と退避hashを確認して別途行う。既存推論系の停止/再起動・network grant/guard/firewall変更・追加install・credential再生成・外部検索・NemoClaw操作なし。

実機外で構文と22件の切替判定試験PASS（旧ログ4、候補hash/制限内容1、Features抽出1、socket衝突2、inactive判定1、停止順/失敗/割込3、旧unit退避/差替え1、合成workflow9）。8.13の継承FD/seccomp実通信9件も再実行PASS（fork DeprecationWarningあり）。切替判定は合成状態・一時ディレクトリ・mock systemd呼出。実機systemd255でのunit差替え/起動、namespace/seccomp強制、事後比較は未実施。BPF直接原因・filesystem上のAF_UNIX socket全面隔離、OpenShell接続・実SearXNG検索・恒常運用は未確認。候補/一時検証コードはGit管理外。次はユーザーによる配布スクリプトSHA-256照合と承認済み実機実行。

### 8.15 socket activationによるhost-only実機検証成功（2026-12-13）

ユーザー実機結果：稼働PID1のFeaturesに -BPF_FRAMEWORK を確認。固定版systemdのBPF socket bind制限のビルド時非対応（8.12節参照）が確定した。カーネルBPF全般の非対応を意味せず、別のBPF機能やIP egress制限の強制有無は未確認。切替スクリプトSHA-256一致、旧port-zero/fixed-port失敗証跡、固定10 wheel/broker/launchers/unit・sealed venv、専用account・独立credential一致。旧unit退避、差替えservice/socket unit実機verify/daemon-reload・未enable PASS。単一127.0.0.1:14002 listener、専用UID/GID、capabilityなし・NoNewPrivs、独立net namespace（loのみ）・Seccomp・起動時の新規INET socket拒否・activation FD PASS。MCP auth 401/401、Host/Origin拒否、initialize/単一tool、GET/未知tool/未承認検索拒否PASS。private DB、approval 0、denied audit 2行/request ID一致、専用journalにキー・合成queryなし。両unit停止/未enable/port閉鎖PASS。専用immutable filesと既存環境のfresh socket-switch baseline比較PASS、前後のcredential digest/guard/4サービス200/Proxy・Relay 401/401/200・local-fast維持。MemAvailable15.95→15.89 GiB（システム全体の値、service単体消費ではない）。既存venv/credential再生成・firewall変更・実検索・NemoClaw操作・既存service再起動なし。root-only socket-only-confirmed.json・baseline・ログと旧unit退避、private DBを保全。新unit/socketは配置済み・停止・未enable。元の実上流無効launcherにより誤承認でも外部送信不可。host-only段階完了、実SearXNG接続、OpenShell経路、恒常運用/再起動復旧は未検証。

### 8.16 次工程：専用UNIXソケットと固定検索egress仲介（候補・実機未適用）

現在のMCP serviceのPrivateNetwork/AF_UNIX限定とloopback activation listenerを維持したまま、別の専用egress仲介を介して既存127.0.0.1:8888/searchへ接続する候補。MCPの新規INET socket禁止は解除しない。既存のSearXNG、推論系、guard/firewallを変更しない。MCPが使用するHTTPXのUnix domain socket transportをoperator固定pathに限定し、単純な全REST/TCP転送ではなく独立の上流仲介に固定GET /search、q/format=jsonのみを公開する。UNIX socketは管理者所有ディレクトリと専用groupのpermissionでMCPの専用UIDだけに限定する案（rootなど特権者を除く）。egress仲介は別の非ログインUID、専用private DB・管理者所有コード、同じsealed venvの読み取り利用、access log無効・資源制限を候補とする。ホストネットワークにいるegressプロセスが利用する固定SearXNG宛先はアプリケーションレベルの制約であり、egressプロセス侵害時のOSレベル宛先制限は未解決。filesystem上の他のAF_UNIX socketへのアクセスも網羅的隔離未検証。強いegress制限が必要な恒常運用は別途設計・承認（firewall等）。単発pilotの候補に限定。

実機外で search_mcp_egress.py（SHA-256: 47eeccc98444f20f41bb3896eef018b5dcd1209740581d0c53a34c76861d3098）を試作。起動/配備機能なし、明示注入されたtransportが必要でデフォルト実上流なし。MCP側は既存brokerのupstream_transport注入を活用、broker本体は変更不要。別仲介はHTTP method/raw path/Host/Origin/Authorization/body-related headers/accept/query長・重複/余剰引数/format/valid_queryを検査し、独立のStoreで完全一致approvalをI/O前に一回消費・audit commitする。既存broker.search_upstreamで固定宛先への新規GETを組立（入力header/URLを転送しない）、redirectなし、時間/応答サイズ/JSON制限とquery照合、最大5件・title/snippet/URL制限、失敗時消費維持、監査失敗時応答拒否。MCPとegressの両方で承認が必要（承認設定の原子性は未保証、片側失敗は再送せず消費済みを保全）。別DB/別IDのため両層の監査を独立確認する。両層timeoutの整合・停止時の処理、実行UID/Unix socket permission/launcher/systemd unit・実機導入手順は残課題。

実機外9件PASS（ASGI/MockTransportで未承認、query不一致と4並列1回、余剰path/method/param/header拒否、redirect・消費維持、応答query不一致、audit前/後失敗、明示transport要求、実UNIX socket+子processの実seccompで新規INET拒否を維持しMCP ASGI経由の結果・両Store消費・再利用拒否）。実UNIX socketは一時ディレクトリの合成上流だけ、MCP childはASGITransport、独立Storeだが試験は同一OS UID、実際の別UID/systemd/permission・実SearXNG・外部検索なし。9件の試験コードと候補はGit管理外。

次の限定承認候補：新規egress専用UID/UNIX socket/service/private DBとMCP専用launcher/unitの一時差替え、先に模擬上流で通信/permission/二重承認拒否・隔離を検証、成功後に公開query「SearXNG documentation」を両DBに一回限り期限付き承認し固定実上流へMCP経由1回だけ送信（上流エンジンへの送信を含む、再試行なし）。既存service/firewall/kernel/推論系/NemoClaw構成は変更しない。各unit停止、元host-only unit復元とproof/DB保全・既存環境比較を条件とする。手順と起動コードの実装は未完了、実機未承認/未実施。実検索承認は以前の直接JSON試験から流用しない。OpenClaw接続・OpenShell認証/限定grantはこのhost-only end-to-end成功後の別工程。
