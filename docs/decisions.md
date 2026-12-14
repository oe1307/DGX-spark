# 技術選定・設計判断

2026-12-13時点の設計判断（ADR相当）を記録する。採用・延期・比較候補は実機での検証状況とは別。関連する実測は [validation.md](validation.md)、詳細な候補は [model-research.md](model-research.md)。

## D01：DGX Spark 1台、精度優先

**状態：採用。** 公称128 GB統合メモリ、4 TB SSDという制約の下で、通常モデル・高精度モデルの使い分けを目指す。クラウド推論や追加GPUを前提としない。導入の容易さより精度、ツール完遂能力、再現性を優先する。速度・並列・画像要件は実用途で決める。

見直し条件：利用要件やハードウェア条件の変更、実タスクで明確な性能不足が確認された場合。

## D02：通常モデルにQwen3.8-Flash-Next

**状態：採用・実機確認済み。** QAD NVFP4の量子化品質に関する公開報告、GB10向けレシピ、Tool Calling、速度とメモリのバランスから選定。実機で約39 t/sの安定生成区間、日本語、Reasoning、単純な往復Tool Calling、Web検索を確認した。

代替：GLM-5.3-Flash、DeepSeek、より小型・高bitモデル。公開評価条件が異なるため最終的な品質順位は未確定。統一ベンチマーク後に見直す。

## D03：vLLM + B12Xを基準、QAD NVFP4とFP8 KV

**状態：採用。** NVIDIAの公開レシピに沿い専用NVFP4/MXFP8/GDNカーネルを利用。API互換性、Reasoning・Tool Calling parser、MTPを重視し、イメージdigestを固定。一般的なOllama構成より導入手順が複雑でも、今回のモデル・専用カーネルに合わせる。

代替：Strata、TensorFold、Hibana Exact、llama.cpp等は未検証・比較候補。近似expert省略や極端な低bitは精度優先方針から慎重に評価する。FP8 KV、prefill activation量子化、投機的デコードは重み量子化とは独立に評価し、精度が高いと決めつけない。

## D04：64Kコンテキストと2シーケンス

**状態：初期運用値として採用。** 公開レシピより小さい上限でメモリ余裕と起動安定性を確保。実機でWeb検索が累積し64Kを超えたため、ページ長・検索結果数・検索ラウンドの制御を先に行う。

代替：128K・256K、BF16 KV cache。モデルが長文に対応しても実機のKV容量・メモリと回答品質が保証されないので、別途長文・負荷試験後に段階変更する。

## D05：LiteLLMをAPI Gatewayにする

**状態：採用・systemd化済み。** Open WebUI、OpenCode、汎用エージェントから同じOpenAI互換APIと論理モデル名local-fastを利用し、推論エンジンとの依存を減らす。ReasoningとTool Callingの往復を確認済み。

代替：クライアントがvLLMへ直接接続する構成は単純だが、将来のモデル切替や認証管理が分散する。LiteLLMにモデル名を追加するだけではモデル排他起動にならない。認証キーを役割別に分離する仕組みは未導入。

## D06：Open WebUIとSearXNG

**状態：採用・実機確認済み。** Open WebUIはチャット、組み込みツール、Native Function Calling、引用表示に利用。SearXNGは外部検索エンジンを利用するセルフホスト検索API。検索ツールの設定漏れと64K超過を経験したため、グローバル・モデル・チャット設定、ツール結果量を管理する。

代替：専用エージェントの検索、外部検索API、ブラウザ操作は追加用途で検討する。SearXNGは完全オフラインではない。検索成功とソースの事実性は別途評価する。

## D07：Compose、systemd、localhost

**状態：採用・設定済み。** 推論・UI・検索はコンテナの再現性と永続volumeを重視してCompose、LiteLLMは独立venvとsystemdを使用する。標準Dockerを絶対パスで呼ぶ。既存のUIデータを再利用し、全サービスをlocalhost限定にする。リモートはSSHトンネル。

代替：すべて単一Compose、Podman、直接ホスト公開は現段階で採用しない。Podman対応は別検証が必要。ホストネットワークの利便性と隔離低下は [security.md](security.md) に記録。OS再起動後の総合確認は未実施。

## D08：高精度モデルはDeepSeek公式重みを第一候補、導入は延期

**状態：候補選定・未導入。** spark-ds41fの公式混合精度重み・SSD expert offloadは再量子化を避ける方針に合う。公開測定では速度は通常モデルより遅く、メモリ余裕も少ない。現用の4 KiB kernelに対し64 KiBページや専用UVM/DKMS等の要件があるため、現行ドライバ・Qwenとの互換性と復旧手順を確認してから導入する。

代替：Strata-DSのEXL3または公式重み、GLM/TensorFold、Project Mayaのより高bit設定。ARM64対応、expert省略、実際の精度とSSD I/Oを比較する。高精度第一候補は公開情報からの判断であり、実機でQwenより高精度と確認したわけではない。

## D09：モデルを排他起動しタスク単位で切り替える

**状態：方針採用・管理機構未実装。** 大規模LLMの同時常駐を避ける。タスク完了・状態保存、旧モデル停止、メモリ解放、新モデル起動、health/model ID/試験推論、再開の順序とする。

代替：リクエストごとの自動切替や複数モデル常駐はロード時間と統合メモリ制約から当面見送る。systemd・Docker・排他ロック等で実装し、失敗時の復旧を確認する。エージェントにはDockerやsystemdの無制限な権限を渡さない。

## D10：エージェント・調査・記憶を推論から分離

**状態：計画。** コーディングはOpenCode、汎用AIはNemoClaw/OpenClaw（Hermesを比較）、専用調査はLangGraph、外部連携はMCP、ブラウザはPlaywrightを候補とする。すべてを単一エージェントで賄うより用途別にツールと権限を管理する。記憶・タスク状態は外部DBに保存し、モデル変更で失わないようにする。Qdrant、BGE-M3、Reranker等は未導入。

導入順序・評価方法は [roadmap.md](roadmap.md)、[handoff.md](handoff.md) に従う。

## D11：Mac向けOpenCodeを当面保留

**状態：保留（2026-12-13、ユーザー判断）。** Macでのコーディング需要が直近ではないため、OpenCodeの導入・接続・検証を行わない。D10の用途別エージェント設計と将来のコーディング候補は維持し、[準備済み手順](opencode.md)・テンプレートは再開用に保存する。次の導入検討対象は汎用エージェント（NemoClaw/OpenClaw、Hermes比較）。P0の残項目と認証・隔離設計を優先する。

実機のLiteLLM /v1/models 認証は正常（[validation.md](validation.md)）。検査対象のDB設定はない。OpenCodeのためだけのDB追加、現用Gatewayの変更・再起動は行わない。専用の非管理認証は汎用エージェントの要件を確認して別途設計する。既存の推論・チャット・検索環境を維持する。

見直し条件：Mac等でローカルLLMを利用する具体的なコーディング需要が生じた場合。再開時に実行場所・バージョン・権限・隔離を確認する。

## D12：既存LiteLLMを変更しない推論専用認証の試作

**状態：試作の実機ASGI基本試験PASS、常駐化・bridge接続未適用（2026-12-13）。** 検査対象のDB設定がない現用LiteLLMの再起動・DB追加を避けるため、[独立認証プロキシ](agent-proxy.md)を試作。固定上流、固定モデル、許可されたAPIとテキスト・function toolのみ、出力・並列制限を設け、管理者キーをエージェントに渡さない。localhostでの試験のみを先行する。bridge側の公開範囲、TLS、認証情報の保管、OpenShell隔離は別途設計し、実機のネットワーク変更前に確認する。

実機ASGI基本試験では認証・拒否・日本語JSON・SSE形式PASS。合成Tool Calling往復と実HTTPは未確認。既存localhost実装を維持したsystemd socket中継を次の候補とする。中継で接続元情報が失われるため、ホストfirewallで専用bridgeの接続元制限を先に確立する。起動順序、通信保護、隔離、rollbackを検証し、ネットワーク変更前にユーザー確認を行う。

2026-12-13、UFW status inactive、IPv4/IPv6 INPUT ACCEPT・0ルール、nft dry-run PASS。ユーザーが専用nft table・初期全拒否・専用bridgeのみ許可・既存サービス維持の方針を承認。まず全拒否guardと一時systemd unitを構築する[準備スクリプト](configs/agent-pilot-prepare.sh)を追加（実機実行成功）。プロキシは既存Gateway運用ユーザーで非root実行、relayはDynamicUser、一時秘密はLoadCredential。再planのcredential deferred解消。固定版公式仕様でapplyは推論呼出しを行わないため、全拒否でapplyを先行し、所有bridge・実IP・公開ポートを検証してから許可する[第2段階スクリプト](configs/agent-pilot-apply.sh)を準備。実機applyは成功済み、guardは全拒否維持と診断。再applyせず[接続専用スクリプト](configs/agent-pilot-connect.sh)で保存済みbaselineと所有bridgeの検証後に限定許可のみ追加する。接続専用スクリプトはhost networking検出で停止。公式固定版はSupervisor既定host、workload none。役割別検証が必要であり、単純なhost禁止解除はしない。実機でsandbox=none、Supervisor=host、Gateway=bridge、local route lo/prefsrc 172.30.96.1、全拒否guardを確認したため、専用endpointにloかつ送信元/宛先IPを限定するacceptを1件追加する案に絞る。2026-12-13、ユーザーが手動でlo限定acceptを1件適用し、既存bridge/LAN等からのdropを維持したことを確認。送信元不一致によるTCP timeoutのため、lo・専用宛先・TCP 14001を維持しつつ送信元をfib saddr type localで判定するよう対象acceptだけ置換。実機でキーなしHTTP 401、従来drop維持を確認。その後、専用endpointで401/401/200、local-fast、初回OpenClaw日本語推論成功を確認。外部拒否、実ツール利用、隔離強制と永続化は未検証。再apply不要。別UIDの完全な分離、TLS、実接続・隔離は未確認。

代替はLiteLLMのDB/仮想キー追加や認証機構の見直し。長期運用時の保守負担、機能互換性、認証分離を比較する。

## 新規判断を記録するとき

決定ID、日付、状態（採用・候補・保留・廃止）、背景と制約、候補、選定理由、実測・出典、影響とリスク、見直し条件を記述する。過去の判断は理由なく消さず、必要に応じて後続の決定に置き換える。

## D13：MacのSSHトンネルは専用LaunchAgent・専用鍵で管理

**状態：採用・正式設定およびMac再起動後の自動接続を実機確認済み。** 通常のSSHはBitwarden SSH Agentを維持し、自動接続はGit管理外のpassphrase付き専用Ed25519鍵、macOSキーチェーン、専用known_hosts、strict checkingを使う。既存SSH設定・muxに依存しない。別portでSIGTERM後再接続を確認してから、正式版でloopback 18080/18789・両HTTP200を確認した。ユーザーログイン時起動・再接続はLaunchAgentで管理し、DGX側のruntime無人applyとは分離する。

代替：手動SSH、共有mux、Bitwarden Agent依存、自動接続用にパスフレーズなしの鍵。既存SSH設定への影響や保管庫ロック中の認証、秘密鍵保護の観点から今回の方針を選択。Mac再起動後の無人認証・両HTTP200は実機確認済み。旧秘密鍵整理・実ネットワーク断回復・転送制限負試験は未検証。[手順・実機記録](agent-proxy.md)。

## D14：MCP初回試験は短時間の独立sandboxで行う

**状態：初回一時試験で採用・終了（2026-12-13、承認付き一時追加/限定削除apply PASS、実MCP回答照合PASS・native trace未確認・事後Proxy/Relay再確認PASS、元YAML変更0・既存runtime/コンテナID維持）。** 現行assistantの履歴・ファイル・推論と隔離を維持するため、同一deploymentの名前が異なる使い捨てmcppilotを優先。既存image、local-fast、provider、isolated policyを再利用し、単一合成stdio toolのみ公開。固定版adapterはper-server tool filter非対応なのでサーバー自身がtool/引数を制限する。任意の外部MCPへの適用は不可。[mcp.md](mcp.md)参照。

代替：既存assistantにMCP設定追加（置換・履歴喪失リスク）、別managed gateway/deployment（追加資源・network/relay/認証境界の再設計）、既存gatewayをexternalとして別deployment利用（認証・workspace/provider ownership未検証）。短時間の同一deployment pilotは最小差分だが、試験中は旧正本YAMLとstateが一致せず、予期せぬ再起動時にdashboard gateが安全停止し得る。明示承認、最新archive、credential digest照合、直前plan、元YAMLでmcppilotのみdeleteの切戻しを条件とする。gateの緩和・無人applyは禁止。長期運用は正本YAMLと復旧手順の整合化又は別deploymentの安全な分離を比較し、別途判断する。

## D15：検索専用MCPは固定上流の仲介で検証する

**状態：候補（2026-12-13、SearXNG JSON再確認PASS、MCP限定ASGI/SQLite試作の実機オフライン35件・loopback wire 7判定群PASS、service未導入・構成変更未承認）。** 現用SearXNGと推論系を変更せず、独立の検索専用仲介（単一search_web、固定上流、引数/サイズ/回数/時間制限、独立資格情報・実行証跡）を第一候補とする。先に模擬上流で拒否と応答を確認。直接SearXNGへの広いRESTアクセスや汎用egressは採らない。外部検索には非機密・限定用途の明示許可が必要。固定版のstreamable-http/network method/tool制限と認証の実機互換性は未確認、stdio案も比較する。恒常sandboxは既存assistantを置換しない案を検討し、正本YAML・gate・復旧・credential ownershipを整合させる。ネットワーク・サービス・sandboxの変更は別途承認。[設計候補](mcp.md)。

## D16：検索仲介の恒常化は独立UID・管理者所有実行環境から検討する

**状態：host-onlyの限定導入承認済み・専用環境配置済み（2026-12-13、bind事前試験停止・本体未起動）。** 実機単体試験は既存Gateway venvで成功したが、新サービスはホーム配下venv/既存推論キーを流用せず、専用非ログインUID・root所有venv/コード・private DB・独立credentialを候補とする。最初はloopback限定、承認を作らないhost-only検証。MCP用別ネットワーク経路はHost検査・認証付きMCP強制・TLS/guardを設計後、別承認。代替は既存ユーザーvenvでの恒常化（信頼境界混同）、専用コンテナ（image/build/network等の追加管理）、別deployment（ownership/資源/復旧の検証が必要）。読取preflight実機PASS：OS Python3.12.3・主要9依存Requires-Python整合、systemd255、port/名前競合なし。OS Python3.12を使う候補とし、まず通常ユーザーが了承して一時venvに固定版wheelを導入・hash lockと互換性試験を行う。既存venv流用やrootでの直接downloadは避ける。実機PyPI wheel10件取得・hash lock/offline一時venv・3.12.3で35/35・7/7 PASS。次は実上流を強制拒否するhost-only launcherと独立unit（未enable、一時起動後停止）で認証・権限・audit確認を候補化。新規専用user/venv/credential/unit作成とloopback限定一時起動・検証・停止は明示承認済み。取得済み10 wheelのhash再照合・lock取得PASS。固定hashによる専用UIDのネットワーク隔離build・root所有venv・独立credential・host-only一時起動/検証/停止のスクリプトを準備（ローカル15件PASS）。初回実機の専用UID/venv/credential/unit配置までPASS、旧port0を使うbind-check exit1で停止。正ポートに限るsystemd v255仕様を確認し、保存ログ一致時だけ固定port再試験・一時起動/停止へ進む再開案（16件PASS）。実機再開で旧assertion一致・専用環境保全・既存事前health PASS、固定port bind-recheck exit1で再停止。本体未起動・事後比較なし。保存ログで固定14003 bind成功による拒否assertionと確定。本体inactive/static/PID0、14002非listen、cgroup2fs。旧port0失敗を試験方法だけに帰した説明を訂正。probeの固定port強制失敗を確認したが直接原因未確定。PID1 property反映、kernel BPF関連5項目y、Features省略でBPF_FRAMEWORK未取得、直接原因未確定。本体のsystemd強制・IP egress・恒常管理・実接続は未確認。既存サービス変更/firewall変更/外部検索/NemoClaw applyは承認範囲外。[詳細](mcp.md)。

## D17：host-only検索MCPのBPF依存をsocket activationと名前空間分離で代替する

**状態：host-only実機採用・限定試験完了（2026-12-13、両unit停止・未enable）。** 固定正port拒否がprobeで強制されず、現用kernel/systemd更新を避ける。hostの127.0.0.1:14002 listenerをsystemd socket unitから単一FDとして渡し、専用serviceはPrivateNetwork=yes・RestrictAddressFamilies=AF_UNIXと起動時のIPv4/IPv6 socket作成拒否確認を要求。既存venv/UID/credential・resource制限・実上流無効・未enableを維持。代替の単純な制限削除は採らない。実機外の実seccomp+継承FD通信でMCP拒否/auditを確認したが実機namespace/seccomp/systemd連携は未検証。filesystem上のAF_UNIX socketの可視性は別途考慮。旧専用unit退避・専用unit差替え/socket追加・PrivateNetwork・一時起動/検証/停止は明示承認済み。既存venv/UID/credential再利用・旧ログ/hash照合・root-only新baseline保存・namespace/実seccomp/認証/audit・両unit停止を条件とする切替スクリプト準備。socketを先に止め再activationを防ぐ。実機切替PASS、-BPF_FRAMEWORKでsocket bind制限のビルド時非対応確認。専用UID・loopback・別net namespace(loのみ)・seccomp/INET拒否・MCP拒否/audit/両unit停止・既存fresh baseline前後比較PASS。BPF全機能の非対応を意味しない。実SearXNGやOpenShellへの限定経路は別設計/承認。[詳細](mcp.md)。

## D18：実上流への接続は専用UNIX socketと独立検索egress仲介を候補とする

**状態：限定pilot実機成功・host-only復元済み（2026-12-13、実検索承認消費済み）。** host-onlyで実証したPrivateNetwork/AF_UNIX限定・loopback activationを保ち、MCPプロセスの新規INET socket作成を解禁しない。別非ログインUID・private DB・permission限定UNIX socketの固定検索egress仲介で、固定SearXNG宛先/GET/search/完全一致query/一回消費/audit/応答制限を二重化する。既存broker本体とSearXNGを変更せず、汎用TCP転送/REST公開は採らない。別仲介自体はhost networkを使うためOSレベル宛先制限は未証明、filesystem AF_UNIXの全面隔離も未証明。最初は限定pilotのみ。実機別UID/permission/launcher/unitは未検証。先に模擬上流、次に別承認された公開query一回、両unit停止・元host-only復帰・DB証跡保全・既存環境比較。新規egress環境・mock合格後の公開query SearXNG documentation 一回と外部送信・停止/host-only復帰は明示承認済み。mockは両service PrivateNetwork/AF_UNIX、実phaseはegressのみhost IPv4許可、二段階別DB・実試行marker/no retry・停止/旧unit復元/監査保全を条件にする。実機mock1件/real5件、各phase両approval消費・上流一回・UDS別UID拒否/MCP隔離/監査PASS、元host-only復元、全listener閉鎖・元audit/既存fresh baseline前後比較PASS。証跡/専用UID/DB保全、実検索承認消費済み。OpenShell連携/恒常化は別設計・承認。[詳細](mcp.md)。

## D19：認証付き検索MCP接続は独立HCL workspaceと固定版revision整合から検討する

**状態：限定設計・独立plan承認済み（2026-12-13、実機revision47件/静的schema成功、live plan未実施、接続未承認）。** 固定NemoClaw YAML kind:apiはfull REST ruleでMCP allowlistが狭められないため、公式openshell_api.mcpのexact endpoint/method/tool policyとgateway credential置換を第一候補。現用gatewayは外部参照、新workspace/別state、新規限定登録のみを設計し、既存SDK stateやassistantを移行/編集しない。SDK外HCLはpending-creation保護等を自前で担保し、新規資源のownership/plan/teardownを先に検証する。固定OpenShell既定revision2025-11-25に合わせた限定broker候補（一時コピー・task禁止・47件PASS）、元2025-06-18実機構成は保全。新revisionの実機単体47件PASS、未配置。実OpenShell policy経由/既存native client互換性、別bridge listener/guard/厳密Host/TLS信頼・実egressのOS宛先制限は未検証。既存guardや推論登録変更・広いREST/証明書検証無効化は採らない。bundle0.1.0/OpenTofu1.13.10、同梱openshell/fabric0.1.0 ARM64、bridge/候補14004/guard名の読取確認済み。独立一時project・別net namespace・mirror限定・dummy HCLの静的schema/validate（合成7件PASS）、初回実機でOpenTofu1.13.10/init PASS、両provider getProviderSchema応答失敗。固定版127.0.0.1 TCP gRPCのため、lo UP/TCP未確認が有力候補（未確定）。実機再試験PASS：lo up前TCP Errno101・後PASS、両schema/validate errors0/warnings0、元bundle不変・一時project削除。固定版additional CAはgateway global startup設定のため、既存gateway再起動を避ける。短期HTTP合成例外pilot候補（使い捨て鍵、別14004/lo-local guard、Supervisor単独識別不可、MCP制限・PrivateNetwork維持）。合成HTTP例外の設計、現用gatewayの読取/独立planのみ明示承認済み。固定managed gatewayのloopback/認証不要local管理設定を実configと照合、異なれば停止。既存key不使用のため別14005合成推論fixtureを候補に追加。固定owner/generation、5 create-onlyのroot-only独立planスクリプト（合成12件PASS）を準備。実効policy/所有権・live plan・実機前後比較は未検証。apply/guard/listener作成・実検索・恒常運用は別承認、TLS要件と既存状態保全は維持。[詳細](mcp.md)。

## D20：外部リモート操作は独立したsystemdユーザーサービスで管理する

**状態：採用・起動とOnline確認済み（2026-12-14）。** 端末に依存するフォアグラウンド起動を一般ユーザーのsystemd unitへ移行。enableとlinger、15秒の再起動待機を採用。tmuxは端末切断への対策になるがOS起動時の自動開始やサービス管理は別途必要なため、常駐用途ではsystemdを選定。npmのCAエラーはOS CAを利用するdrop-inで解消し、TLS検証無効化は採らない。`@latest` 依存は実機構成を保全しつつ、将来の固定版・専用ローカル配置を検討する。外部MCPはローカル推論やsandboxとは独立した信頼境界で、無制限sudo・秘密アクセスを許可しない。OS再起動後の自動接続、GUI、既存LLM回帰は未検証。[詳細](remote-access/desktop-commander.md)。
