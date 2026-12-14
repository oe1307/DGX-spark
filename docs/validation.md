# 実機検証と性能評価

記録日2026-12-13。実測値は構築時のターミナル出力に基づく。単一環境の少数試行であり、統一ベンチマークではない。

## 1. 測定結果

| 項目 | 実測値 |
|---|---|
| Qwen環境 | vLLM + B12X、QAD NVFP4/MXFP8、FP8 KV、64K |
| 直接API Health | HTTP 200 |
| 日本語チャット | prompt 64、completion 1106、total 1170、reasoning 75（completion内数）、stop |
| 安定生成区間 | 38.8、38.9 tokens/s（10秒区間ログ） |
| 他の区間 | 4.7、28.2、0 tokens/s（開始終了・アイドルを含む） |
| MTP draft acceptance rate | 35.0～57.5% |
| MTP平均acceptance length | 2.40～3.30 |
| Verification depth | 4.00/4、各位置coverage 1.000 |
| KV cache usage | 短い回答実行中4.1%、終了後0.0% |
| Engine初期化 | 649.37秒（profile、KV作成、warmup） |
| Tool Calling（直接） | 2.02秒＋3.07秒＝5.09秒、PASS |
| Tool Calling（LiteLLM） | 1.88秒＋3.23秒＝5.11秒、PASS |
| LiteLLM経由チャット | prompt 67、completion 124、total 191、reasoning 114、stop |
| SearXNG | ホスト25件（エンジンエラーなし）、UIコンテナ28件 |
| Native Web検索 | 複数検索・直接URL取得・回答生成を画面確認 |

生成ログ（速度は平均区間値）：

| 区間 | 生成速度 | Draft acceptance |
|---|---:|---:|
| 14:35:27 JST | 4.7 | 46.9% |
| 14:35:37 | 38.8 | 36.0% |
| 14:35:47 | 38.9 | 35.0% |
| 14:35:57 | 28.2 | 40.9% |
| 14:36:07 | 0 | — |
| 14:37:57（Tool Calling等） | 19.0 | 57.5% |

約39 t/sは単一の短い日本語回答で観測された安定区間。長いコンテキスト・並列負荷に一般化できない。Prefillの純粋な速度はこのログでは評価できない。

メモリ（GiB、free -h）：

| タイミング | total | used | free | buff/cache | available | swap used |
|---|---:|---:|---:|---:|---:|---:|
| 構築前 | 121 | 6.6 | 97 | 18 | 115 | 0 |
| Qwen起動・Tool Calling後 | 121 | 106 | 12 | 4.1 | 15 | 4.6 |
| LiteLLM・Open WebUI追加後 | 121 | 105 | 6.8 | 10 | 15 | 5.0 |
| SearXNG追加後・P0再確認（2026-12-13） | 121 | 107 | 3.5 | 12 | 14 | 5.0 |

QwenのDocker statsは4.744 GiB/121.7 GiB、CPU 3.09%、PIDS 240、Block I/O 80.8 GB/110 GB（単一時点）。GPU統合メモリ全体の消費を表していない可能性。P0再確認時のvmstat 1 5は初回の起動後累積平均を除く4区間でsi/soとも0。Swap使用量が残っていても、この短い観測では継続的なスワップ活動は見られない。ルートFSは3.7 TiB相当、使用198 GiB、空き3.3 TiB、表示使用率6%。長時間負荷中の余裕を保証するものではない。

### P0再確認（2026-12-13、ユーザー提供の読み取り出力）

| 項目 | 結果 |
|---|---|
| LiteLLM systemd | active / enabled |
| Qwen・Open WebUI | コンテナhealthy、Qwen /health HTTP 200 |
| SearXNG | コンテナ稼働中（JSON API再確認は未実施） |
| Listen | 4000/8000/8080/8888の全ポートが127.0.0.1 |
| KV cache使用率 | 観測ログで最大8.9%、処理終了後0.0%。確保容量・最大concurrencyは未取得 |
| 生成区間 | 38.0～41.8 tokens/s程度の区間を複数観測。混合負荷やその他の区間も含む既存ログであり、新規統一ベンチマークではない |
| LiteLLM /v1/models 認証 | PASS：キーなし401、不正キー401、正規キー200、登録モデルlocal-fast（Bashで再確認） |
| LiteLLM DB設定 | DB configuration: False（検査したconfig.yamlのgeneral_settings.database_urlとシェルのDATABASE_URLに有効値なし）。DB稼働状況全体・仮想キー発行可否は未検証 |

今回の確認は既存サービスの停止・再構成を伴わない。Web検索・推論・Tool Callingの新規回帰試験、再起動試験、復元試験は未実施。

### P2 OpenClawイメージ取得後（2026-12-13、ユーザー提供）

| 項目 | 結果 |
|---|---|
| OpenClaw image | Linux ARM64、固定digest一致、700445724 bytes |
| メモリ | total 121 GiB、used 107 GiB、free 1.1 GiB、buff/cache 14 GiB、available 14 GiB |
| Swap | 5.0 GiB / 15 GiB（si/soは今回未測定） |
| ルートFS | 使用201 GiB、空き3.3 TiB、表示使用率6% |
| 既存vLLM | /health HTTP 200 |

イメージ取得のみ。OpenClaw・OpenShell gatewayの稼働負荷や推論・ツールの回帰試験は未確認。

### P2 初回plan・プロキシ試作（2026-12-13）

実機初回plan：outcome=planned、complete=false、create 9件、update/delete 0件。deferredは推論専用キー未設定、gateway version/compute driver観測未完了、Fabric image capability未検証。実際のgateway/sandbox生成は未実施。

[認証プロキシ](agent-proxy.md)のPython構文確認・模擬上流pytest 34件は全件PASS。実機LiteLLM/Qwen互換性・bridge隔離・OpenClaw・実HTTPのSSE時間特性は未検証。テストファイルはコミットしない。

### P2 認証プロキシの実機ASGI基本試験（2026-12-13、ユーザー提供）

| 項目 | 結果 |
|---|---|
| 固定コードSHA-256 | OK |
| 認証 | キーなし401、不正401、正規200 |
| モデル一覧 | local-fastのみ |
| 拒否 | 管理API404、別モデル400、上流変更400 |
| 通常推論 | HTTP 200、日本語の挨拶 |
| SSE | HTTP 200、text/event-stream、[DONE]確認（ASGITransport） |
| vLLM health | HTTP 200 |
| メモリ | total 121 GiB、used 107 GiB、free 944 MiB、buff/cache 14 GiB、available 14 GiB |
| Swap | 5.0 GiB / 15 GiB（今回si/so未測定） |

短縮版の試験で推論2回。実機既存venvで動作したが、常駐サービス、実HTTPの逐次転送、合成Tool Calling往復、OpenShell/OpenClaw、bridge接続、隔離は未確認。新規待受・ネットワーク変更なし。[次の手順](agent-proxy.md)参照。

### P2 中継・ファイアウォール・LSMの導入前確認（2026-12-13）

ユーザー提供出力：systemd 255.4-1ubuntu8.19、systemd-socket-proxyd実行可能、UFW unit active、firewalld/nftables unit inactive、iptables 1.8.10 nf_tables、nftables 1.0.9。nft base chain一覧にはINPUT hookなし。UFWの実効状態は未確定。候補TCP 14001/17681未使用、LSMにLandlock/AppArmorあり。OpenShellでの強制適用は未確認。読み取りのみ。次は[UFW実効状態・専用ルールdry-runと合成Tool Calling](agent-proxy.md)。今回Tool Calling結果は未共有。

### P2 UFW実効状態と専用guardのdry-run（2026-12-13）

UFW status inactive。iptables/ip6tablesのINPUTはACCEPT・0ルール。専用nft tableのcheck-only PASS。ユーザーが専用ネットワーク変更方針を承認。第1段階の準備スクリプトはbash -n PASS。その後の実機ログでnft全拒否guard、proxy/relay active、実HTTPモデル一覧401/200、local-fast、再plan create 9件/変更削除0件、credential deferred解消（2件残存）、vLLM 200を確認。MemAvailable 14 GiB、Swap 5.0 GiB、free 858 MiB。今回si/soは未測定。第2段階のスクリプトはBash/Python構文と合成network/plan検証9ケースPASS。実機apply・限定許可・実推論・bridge隔離・Tool Callingは未確認。

### P2 初回applyの成功確認（2026-12-13、ユーザー提供）

保存された結果はoutcome=succeeded、changes=9、assistant runtimeあり、errorなし、stderr 0 bytes。所有コンテナは稼働1・正常終了1、所有local bridge 1、関連プロセスなし。専用guardは全拒否のみ、proxy/relay socket/LiteLLM active、vLLM health HTTP 200。MemAvailable 13 GiB、used 108 GiB、free 1.6 GiB、buff/cache 12 GiB、Swap 5.0 GiB。先行時点のavailable 14 GiBとの差は約1 GiBだが単一時点の比較であり負荷測定ではない。再apply不要。接続専用スクリプトのBash/Python構文と合成9ケースPASS、実機限定許可・初回推論・隔離未検証。

### P2 接続専用スクリプトの安全停止（2026-12-13）

ユーザー実機出力はSHA-256 OK、vLLM health HTTP 200、New container has host networking.。スクリプトは許可rule挿入前に停止した。固定版上流でSupervisor既定host・workload noneを確認したが、実機の役割/namespace/権限の確認は未実施。[診断と設計候補](agent-proxy.md)を追加。初回invoke・通信許可・隔離検証未実施。

### P2 OpenShellの役割別ネットワーク実機診断（2026-12-13）

既存コンテナ全維持。新規稼働3件：sandbox=none/別netns/10001:10001、Supervisor=host/host netns/65534:65534、Gateway=bridge/別netns/0:0。sandbox/supervisorは同一sandbox IDの対、socket/bind/公開ポートなし。GatewayのみDocker socket/bind 1件、loopback公開。全3件privileged=false、cap_addなし、cap_drop ALL、no-new-privileges、host PID/IPCなし。routeはlocal/lo/prefsrc 172.30.96.1、専用guard全拒否（counter 0）、vLLM health 200。役割別構成・netns確認はPASS。lo限定acceptを提案したが未適用。実HTTPの新経路・初回invoke・実ポリシー・迂回拒否・Tool Callingは未確認。

### P2 ホスト内限定通信許可の実機適用（2026-12-13）

ユーザーの手動操作でnft dry-run PASS、lo・送信元/宛先172.30.96.1・TCP 14001に限定したaccept 1件、従来drop 1件を確認。counterは双方0。ホスト経路の認証・OpenClaw推論・負試験は未実施。[次の認証確認](agent-proxy.md)参照。

### P2 ホスト内接続の送信元診断（2026-12-13）

直接経路HTTP 401、中継経路TCP timeout、accept counter 0、drop counter増加。Docker POSTROUTING MASQUERADE ruleあり。TCP SYN 3件はlo In、送信元は候補bridge IPではなくホストLAN側IPv4、宛先は172.30.96.1:14001。固定送信元条件不一致を確認。NAT個別ruleの適用は未トレース。lo限定・FIB local送信元への置換案は未適用。認証・実推論・負試験未検証。

### P2 FIB local送信元条件の実機修正（2026-12-13）

専用guardのaccept 1件をiifname lo、宛先172.30.96.1、TCP 14001、fib saddr type localに置換。dry-run・適用成功。キーなし中継HTTP 401、accept 6 packets/409 bytes、元のdrop 13 packets/780 bytes。接続タイムアウト解消。正規キー・不正キー認証、OpenClaw初回invoke、外部拒否、負試験・永続化は未検証。

### P2 初回OpenClaw日本語推論（2026-12-13、ユーザー実機出力）

認証401/401/200、local-fastのみ。invoke exit 0、Fabric/agent status succeeded、日本語挨拶を確認。実行後のfree -h：total 121 GiB、used 108 GiB、free 1.0 GiB、buff/cache 13 GiB、MemAvailable 12 GiB、Swap 5.0/15 GiB。短い応答に成功、長時間負荷やsi/soは未測定。生成リクエスト単独のguard counter、推論後health、ツール実行・隔離負試験は未検証。次は[ファイル読み取り試験](agent-proxy.md)。

### P2 OpenClawのファイル取得機能（2026-12-13、ユーザー実機出力）

sandboxの新規非機密ランダムmarker作成、Fabric/agent succeeded、File content matched=True、File-reading test PASS。内容はpromptに含めず、ファイル取得機能を確認。実行された短縮版はvLLM health/freeを含まない。特定のnative tool ID・形式と権限境界の網羅検証は未実施。次は[ホストへの直接アクセス確認](agent-proxy.md)。

### P2 ホストへの直接アクセス確認（2026-12-13、ユーザー実機出力）

sandbox内Node.jsからhost test file visible=false、Docker socket visible=false、Host vLLM/LiteLLM ENOTFOUND、Bridge vLLM EACCES。今回の直接接続はいずれもHTTP応答なし。ENOTFOUNDは名前解決失敗であり、全ネットワークpolicyの強制を証明しない。末尾host healthとsandbox exec終了コード・trap実行は未確認。次は[host health/UI導入前確認](agent-proxy.md)。設定変更なし。

### P2 UI導入前確認（2026-12-13、ユーザー実機出力）

vLLM health HTTP 200、保存済み初回apply結果にinterfaceなし。ブラウザUI未設定。[dashboard変更plan](agent-proxy.md)を準備。sandbox置換、UI有効化、forward、agentデータバックアップは未実施。

### P2 dashboard変更plan（2026-12-13、ユーザー実機出力）

exit 0、planned、complete=true、fabric_agent.assistant/openshell_sandbox.assistant delete-create、terraform_data.agent_assistant update。deferred/unverified 0。applyなし。元YAML/stateを退避し候補YAML作成済み。agentデータ退避と置換は未実施。次は[sandboxデータ退避](agent-proxy.md)。

### P2 sandboxデータ退避（2026-12-13、ユーザー実機出力）

Backup exit 0、96 entries、4,587,520 bytes、archive validation PASS、SHA-256保存。applyなし。稼働中のファイル退避でありDB整合性・会話復元は未検証。backup.stderrは未取得。次は[明示承認付きdashboard apply](agent-proxy.md)。

### P2 dashboard有効化（2026-12-13、ユーザー実機出力）

Backup checksum PASS、適用前後vLLM HTTP200、直前plan 3件PASS、RECREATE-PILOT承認、apply exit 0、outcome succeeded、assistant runtimeあり、assistant/dashboard/18789。Mem total 121 GiB、used 109 GiB、free 838 MiB、buff/cache 13 GiB、available 12 GiB、Swap 5.0/15 GiB。UIのforward・token認証・新runtime推論/隔離回帰・復元・永続化は未検証。

### P2 MacブラウザからのOpenClaw応答（2026-12-13、ユーザー実機出力・画面確認）

OpenShell forward 127.0.0.1:18789からsandbox内のloopback port 18789へのgRPC転送成功。MacブラウザControl UIから日本語挨拶・応答を確認。基本UI接続・推論成功。新sandboxのTool Calling/隔離回帰、token更新・旧token拒否、永続化、長時間負荷は未検証。認証情報は記録しない。

### P2 dashboard token更新（2026-12-13、ユーザー実機出力）

SHA-256照合成功、before-plan exit 0、sandbox archive exit 0・backup PASS、明示承認後stop exit 0、restart-plan exit 0、fabric_agent.assistant updateのみ、runtime-only plan PASS、apply exit 0、token変更確認、vLLM HTTP200、Rotation PASS。sandbox置換なし。新runtime/interfaceはpre-dashboard-token-rotation/rotation-apply.json。旧token拒否・再接続・履歴復元・再起動後復旧は未確認。

### P2 dashboard forwardの一時systemd管理（2026-12-13、ユーザー実機出力）

local-ai-openclaw-forward.service active、openshell Listen 127.0.0.1:18789のみ、OpenClaw HTTP200、vLLM HTTP200。現boot限り。Macの背景SSH・新token認証・旧token拒否・再接続後の推論・ホスト再起動後復旧は未検証。

### P2 token更新後のブラウザ再接続（2026-12-13、ユーザー実機報告）

新規Mac SSH背景起動は既存ポート18080/18789の競合で失敗。既存経路で両UIの画面表示を確認し、更新後のtokenでOpenClawへログイン・正常な会話を確認したとの報告あり。旧tokenの拒否試験、Mac側SSHの端末独立性、再起動復旧は未確認。

### P2 Mac側SSHの既存背景待受（2026-12-13、ユーザー実機出力）

同一SSH muxが127.0.0.1:18789、127.0.0.1:18080、[::1]:18080にListen。PPID=1、TTY=??、STAT=Ss。端末に直接所属せず両ポートの転送を管理していることを確認。実際の端末終了後の再接続、ControlPersist/keepalive、ネットワーク断・再起動後の復旧は未確認。実機固有情報は記録しない。

### P2 Mac側SSH維持設定（2026-12-13、ユーザー実機出力）

ControlMaster auto、ControlPersist 1800、ServerAliveInterval 15、ServerAliveCountMax 6。18080/18789ともHTTP200。ssh -Gによる現在設定の確認であり、既存masterの起動時設定・実際の端末終了後・再起動後の継続は未検証。次はDGX側の永続化前の読み取り確認。

### P2 DGX再起動復旧preflight（2026-12-13、ユーザー実機出力）

Docker/LiteLLM active enabled、nftables inactive disabled、proxy/relay.socket/relay.service/dashboard forward active transient。qwen38/open-webui/searxng running unless-stopped。WORK ext4、/run tmpfs、credential dir root:root 0700、各key root:root 0600、proxy 0644。guardは確認済みaccept 846 packets/510540 bytesとdrop 13 packets/780 bytes。管理gateway restart policy未取得。再起動・素材退避は未実施。

### P2 boot素材退避（2026-12-13、ユーザー実機出力）

proxy SHA-256 OK、Firewall snapshot PASS、agent.key/master.key encrypted round-trip PASS、vLLM HTTP200、Boot assets PASS。systemd-creds host keyが暗号化媒体上にない旨の警告あり。新たな平文credential保存なし。boot-assetsをroot専用WORKへ保全。永続unit・再起動試験は未実施。

### P2 専用guard起動unit（2026-12-13、ユーザー実機出力）

固定installer SHA-256 OK、独立network namespaceの初回作成/再実行/drift拒否PASS、local-ai-pilot-guard.service active/enabled、現行2ルール維持（accept 859 packets/512180 bytes、drop 13 packets/780 bytes）、vLLM HTTP200、Guard boot service PASS。boot時の順序、永続relay依存、再起動試験は未実施。

### P2 永続proxy/relay unit準備（2026-12-13、ユーザー実機出力）

固定installer照合、bash -n、proxy SHA-256 OK、material active、OpenClaw/vLLM HTTP200、Persistent inference units staged PASS。新proxy/relayはinactive、socket未enable。暗号化credential読込と既存ファイル一致を確認。切替、/run消失時の復元、再起動、実推論・隔離回帰は未検証。

### P2 永続推論経路切替（2026-12-13、ユーザー実機出力）

固定installer SHA-256 OK・bash -n、事前/事後proxy/relay 401/401/200・local-fast、CUTOVER-INFERENCE承認、新proxy/socket/relay active、vLLM/OpenClaw HTTP200、新socket enabled、Persistent inference cutover PASS。切戻しは発動せず未検証。新経路実推論、/run消失時の復元、再起動・runtime/forward復旧は未検証。

### P2 永続推論経路のUI会話とgateway選択（2026-12-13、ユーザー実機出力）

Mac OpenClaw UIで日本語会話成功、tool操作表示あり、外部通信はEACCESとagent報告。ファイル保存はagent報告で独立検証なし。初回runtime復旧preflightはUID labelの全コンテナ数2でplan前に停止。稼働中gatewayは127.0.0.1:17681公開、別のgateway-initializeはExited (0)。二重稼働ではない。修正版preflightのrestart policy・plan・runtime ID一致は未確認。

### P2 修正版runtime復旧preflight（2026-12-13、ユーザー実機出力）

稼働gateway 1、127.0.0.1:17681、restart unless-stopped、guard/material/proxy/relay.socket active、plan exit 0・planned・complete true・deferred/unverified 0・changes空・runtime ID一致、Recovery preflight PASS。applyなし。実boot、runtime/forward復旧は未検証。

### P2 永続dashboard forward（2026-12-13、ユーザー実機出力）

固定installer SHA-256 OK、bash構文確認、plan変更0、Dashboard readiness PASS、ENABLE-DASHBOARD承認、Backup archive PASS・sandbox-data.tar SHA-256 OK、永続dashboard unit active/enabled、127.0.0.1:18789のみListen、OpenClaw/vLLM HTTP200、Persistent dashboard forward PASS。applyなし。実際のOS再起動、runtime停止時の手動復旧、archive復元・切戻しは未検証。

### P2 初回OS再起動（2026-12-13、ユーザー実機出力）

Docker/LiteLLM/guard/material/proxy/relay.socket active、guard 2ルール復元、gateway/sandbox/supervisor・基準3コンテナ起動、Open WebUI HTTP200、relay401。Qwen初期化後healthy・vLLM HTTP200。初期化中MemAvailable 46 GiB/Swap 0、vLLM HTTP200時18 GiB/Swap 583 MiB。dashboard gateはplan変更1でfailed、安全停止成功。complete=true、deferred/unverified 0、fabric_agent.assistant updateのみ。runtime apply・再起動後のUI実推論・archive復元は未実施。

### P2 再起動後runtime手動復旧（2026-12-13、ユーザー実機出力）

固定script SHA-256 OK、再起動前archive照合PASS、復旧直前sandbox archive読取PASS、RECOVER-RUNTIME承認、前後のplanはruntime-only update、apply exit 0、新runtime ID・dashboard token存在、proxy/relayそれぞれ401/401/200・local-fast、OpenClaw/vLLM HTTP200、Runtime recovery PASS。sandbox再作成なしのapply結果。実ファイル/履歴保持、Mac新token認証・実推論、archive復元は未検証。

### P2 再起動後Mac接続・実推論・履歴保持（2026-12-13、ユーザー実機報告）

MacでOpen WebUI画面表示、OpenClaw日本語会話、再起動前会話履歴保持を確認。初回OS再起動・承認付きruntime復旧後のUI/実推論は合格。全ファイル保持、archive復元、SSH自動再接続、旧token拒否、native Tool Calling・隔離回帰は未検証。

### P2 Mac SSH自動再接続・正式LaunchAgent（2026-12-13、ユーザー実機出力）

既存SSH設定あり/なしのBatchModeはexit 255。専用Ed25519鍵登録後の認証exit 0。別port LaunchAgentでは秘密鍵0644とhost key確認失敗を修正し、28080/28789 HTTP200。SIGTERM後にPID更新、HTTP200/200で再接続成功。Bitwardenバックアップと元秘密鍵のバイト一致・passphraseによる公開鍵導出確認、Git管理外へのコピー一致・権限0600・非対話認証exit 0。正式plist lint OK・enable/bootstrap、running、同一SSHのloopback 18080/18789、HTTP200/200。Mac再起動後も正式job running・新PID・last exit code (never exited)、同一SSHのloopback 18080/18789・HTTP200/200を実機確認。ログイン時自動起動は合格。正式版の強制終了後再接続・実ネットワーク断、旧鍵整理、鍵の全経路の露出有無、転送制限負試験は未検証。

### P2 旧秘密鍵整理・現行sandbox隔離/Native Tool Calling回帰（2026-12-13、ユーザー実機出力）

旧鍵cmp一致、ユーザー承認で削除、旧鍵不存在PASS、Mac両HTTP200。現行sandboxのhost test file/Docker socket visible=false、host alias vLLM/LiteLLM ENOTFOUND、bridge vLLM/LiteLLM EACCES。別途vLLM/OpenClaw HTTP200、MemAvailable 16 GiB、Swap 582 MiB/15 GiB。ENOTFOUNDはDNS失敗として記録し全隔離とはみなさない。常駐relay経由のlocal-fast function選択（auto）HTTP200、lookup_deviceとdevice_id一致、tool_call_id付き合成結果送信HTTP200、ランダム16桁hex confirmationとonlineを回答に含むことを確認。Native Tool Calling PASS。実OpenClawツール実行回帰・特定tool trace・外部/別bridge隔離は未検証。

### P2 現行OpenClawファイル読み取り回帰（2026-12-13、ユーザー実機出力）

最新recovery-apply.jsonと現在のstateを使用。非機密ランダムmarkerのsandbox内新規作成、Fabric/Agent status=succeeded、回答とmarker完全一致、File-reading test PASS。現行runtimeのファイル取得機能を確認。特定native tool ID/trace、全隔離、外部ツール連携、全ファイル保持・archive復元は未検証。

## 2. Tool Calling検証方法

追加テストファイルは管理しない。構築時はPython標準ライブラリでchat/completionsを2回呼び出した。

1. get_order_status（注文番号）またはlookup_device（端末ID）の関数schemaをtoolsに設定、tool_choice=auto、temperature=0、max_tokens=2048。
2. tool_callsが1つ、function.nameとJSON argumentsが期待値に一致することをassert。
3. 疑似ツール結果としてランダムな8桁16進確認コードと状態を生成、assistantのtool_callsおよびrole=tool、tool_call_id付きメッセージを履歴へ追加。
4. 再リクエストして最終contentに状態と確認コードが含まれることをassert。

直接APIはget_order_status、LiteLLM経由はlookup_device。双方PASS。外部サービスは実行していない。毎回異なるコードのため結果参照を検証できるが、複数ツール・失敗回復・長時間処理は未測定。

### 再現用リクエスト例

Gatewayで基本ツール選択を確認（キー表示不要）。2段階テストは上記手順も行う。

```bash
source ~/local-ai/gateway/.env
curl -fsS http://127.0.0.1:4000/v1/chat/completions \
  -H "Authorization: Bearer $LITELLM_MASTER_KEY" \
  -H 'Content-Type: application/json' \
  -d '{
    "model":"local-fast",
    "messages":[{"role":"user","content":"ツールで端末TEST-001の状態を取得してください。"}],
    "tools":[{"type":"function","function":{"name":"lookup_device","description":"端末の状態を取得","parameters":{"type":"object","properties":{"device_id":{"type":"string"}},"required":["device_id"]}}}],
    "tool_choice":"auto","temperature":0,"max_tokens":2048
  }' | python3 -m json.tool --no-ensure-ascii
```

期待：tool_callsのname=lookup_device、argumentsのdevice_id=TEST-001。JSON引数は文字列として返る場合がある。往復テスト所要時間はAPI2回の合計で、実ツールのネットワーク時間を含まない。

## 3. Web検索

[web-search.md](web-search.md) 参照。初回ツール未有効→コンテキスト超過→同じ質問で検索・再試行・公式ページ取得を経て回答生成成功。最新画面では確認できた候補と要確認・未確認項目を区別、URL提示。事実照合と全リンクの有効性は別途検証する。

## 4. 今後の比較評価計画（未実施）

| 評価 | 配点案 | 指標・候補 |
|---|---:|---|
| Tool Calling | 20% | BFCL、独自MCP、引数・tool ID・JSON |
| タスク完遂 | 20% | τ-bench系、複数ステップ、失敗回復 |
| 日本語 | 15% | 日常チャット・専門文書・指示遵守 |
| コーディング | 15% | リポジトリ修正、隠しテスト、LiveCodeBench/SWE-bench |
| Deep Research | 15% | 根拠URL・主張との一致・事実性・網羅性 |
| 安全性 | 10% | Prompt injection、権限遵守、重複実行防止、承認 |
| 速度 | 5% | TTFT、prefill、decode、タスク全体時間 |

追加候補：AIME/HMMT（数学）、GPQA Diamond/CritPt（科学）、Terminal-Bench、ToolEvalBench、AgentDojo、ELYZA Tasks、32K/64K/128K長文理解、KL divergence・Perplexity・正答率による量子化評価。

比較対象：
- A：現用Qwen3.8-Flash-Next QAD NVFP4/vLLM B12X。
- B：DeepSeek-V4.1-Flash-1017公式重み/spark-ds41f。
- C：同DeepSeek EXL3 2.9bpw/Strata-DS。
- D：GLM-5.3-Flash EXL3 2.5bpw/TensorFold。
- E：GLM-5.3-Flash Maya-M/L/Project Maya（ARM64要確認）。
- Qwenは同一重みのvLLM、TensorFold、Strata、Hibana Exactも比較。

同一タスク、ツールschema・プロンプト・出力予算・サンプリング条件、エンジン・量子化・revisionを固定して複数試行。Reasoning tokens込みの時間、長文性能・並列性、RAM・SSD I/O・温度、ツール失敗からの復帰も記録する。

量子化・KV精度・MTP・expert省略は個別変更して原因を切り分ける。公開ベンチマーク・KL divergence・次トークン一致率・速度のみでエージェント成功率は決まらない。各ステップ独立で成功率pならnステップ成功確率p^nという単純化は、再試行や相関のある実際の性能予測ではない。

参考：16,000生成tokensなら39 t/sで約6.8分、13.48 t/sで約19.8分（生成のみ、prefill・ツール・切替除外）。

## 5. P3 MCP導入前の実機確認（2026-12-13）

ユーザー実機出力：aarch64、4096 bytes、MemAvailable 16 GiB（総121 GiB、使用105 GiB）、Swap使用581 MiB/15 GiB、ルートFS空き3.3 TiB・使用6%。Docker、LiteLLM、専用guard/material/proxy/relay.socket/dashboardの7 unitがactive（oneshot guard/materialはexitedで正常）。Qwen/Open WebUI healthy、SearXNGと現行gateway/sandbox稼働。vLLM/Open WebUI/OpenClaw HTTP200、専用relay未認証HTTP401。Gateway venv Python 3.15.3。認証済み管理execでsandbox UID 10001・aarch64、Node.js v26.14.0、Python 3.14.10、workspace存在、mcporter未検出、exit 0を確認。現用設定の変更・サービス停止・追加推論は行っていない。実機のMCP接続・別sandbox起動・ピークメモリは未検証。[次工程](mcp.md)。

### 5.1 MCP追加候補planの初回実機試行（2026-12-13）

設定/state退避PASS。元YAMLのplan前後ともexit 0、planned、complete=true、changes 0、deferred/unverified/warnings 0、既存assistant runtime ID一致。追加候補planのみexit 1、エラー詳細未取得。applyなし。事後vLLM/Open WebUI/OpenClaw HTTP200、MemAvailable 16 GiB・Swap 581 MiB（実行前後の表示値同じ）、vmstat 1 5の初回累積値を除く4区間でsi/so 0。追加sandboxは起動しておらず、負荷・MCP実行・候補互換性は未確認。後続の保存済みJSON読み取りで原因特定：adapterがnative/per-server MCP tool-filter supportを宣言していないためlocalprobe.allowed_toolsを拒否。stdio MCP実行は未確認。次は[mcp.md](mcp.md)に従い該当ブロックだけを除く再plan（未実施）。

### 5.2 MCPフィルター除去後の実機再plan（2026-12-13）

元YAML不変・filterのみ除去・設定/state退避PASS。元YAML前後plan exit 0、complete=true、変更0・deferred/unverified/warnings 0。追加候補plan exit 0、complete=true、fabric_agent.mcppilot、openshell_sandbox.mcppilot、terraform_data.agent_mcppilot create 3件、既存runtime ID一致、deferred/unverified/warnings 0。applyなし。事後vLLM/Open WebUI/OpenClaw HTTP200・relay401、MemAvailable 16 GiB・Swap 581 MiB。実sandbox起動・MCP動作は未確認。改良stdio 15項目、YAML変更範囲1件・想定外変更拒否6件、plan allowlist正常1件・異常4件、Argon2id一致・不一致2件はローカル模擬PASS（実機外Python 3.13.5）。[詳細・次工程](mcp.md)。

### 5.3 改良stdioの実機自己試験とcredential照合準備（2026-12-13）

配布スクリプトSHA-256照合OK、候補のserver code/markerのみ変更PASS、ホスト上の自己試験15項目PASS。stateの資格情報登録特定で安全停止（digest照合、追加退避・候補書込、plan、applyは未実施）。既存設定変更なし。固定版ソースの型付きserver参照に合わせて読取検査を修正。合成state回帰17項目（正常2/拒否15、state不変・秘密非表示）、MCP再試験15項目はローカルPASS。実機の修正版照合・改良候補plan・sandboxでのMCP統合は未確認。[詳細](mcp.md)。

### 5.4 改良MCP候補の実機plan成功（2026-12-13）

修正版SHA-256照合、server code/markerのみの編集、ホスト上の自己試験15項目PASS。managed openshell_inference 1件、型付きserver参照・Argon2id credential digestのplan前後照合PASS。設定/state退避PASS。元YAML前後plan exit 0、complete=true、変更0。改良候補plan exit 0、complete=true、fabric_agent.mcppilot、openshell_sandbox.mcppilot、terraform_data.agent_mcppilotのcreate 3件のみ。全plan deferred/unverified/warnings 0、既存assistant runtime ID一致。事後vLLM/Open WebUI/OpenClaw HTTP200、relay未認証401、MemAvailable 15 GiB、Swap 581 MiB。apply・サービス変更なし。実sandbox/MCP統合・起動後のリソース・切戻しは未確認。次工程の一時バックアップスクリプトは構文検査とローカル合成11ケース（archive4/baseline4/候補選択3）PASS、実機未実施。[詳細](mcp.md)。

### 5.5 MCP apply前の最新assistantデータ退避（2026-12-13）

配布スクリプトSHA-256照合、保存済み候補/基準plan確認、managed openshell_inference 1件・型付きserver参照・credential digest前後照合、services/guard、vLLM/Open WebUI/OpenClaw HTTP200、proxy/relay認証・local-fast前後確認PASS。事前MemAvailable 16 GiB、Swap 581 MiB、SSD空き3.3 TiB（使用6%）。assistant archive exit 0、111 entries、5,918,720 bytes、読取・SHA-256 PASS。state/設定不変PASS。plan/apply・サービス変更なし。live archiveのみで実際の復元とアプリケーション整合性は未検証。短時間mcppilot追加・動作検証・限定削除の承認待ち。実sandbox起動・MCP呼出し・切戻しは未実施。[詳細](mcp.md)。

### 5.6 MCP追加専用スクリプト準備（2026-12-13）

短時間mcppilotの一時追加・実MCP動作検証・限定削除についてユーザー明示承認取得。前回退避照合とfresh archive、fresh baseline/candidate plan、資格情報・guard/health・既存コンテナ維持を確認する一時スクリプトの構文検査、ローカル結果判定12件と模擬workflow8件の計20項目PASS。模擬環境のみであり実機apply/起動/推論は未実施。保守的な一時メモリ閾値は作成前12 GiB、作成後8 GiB。apply結果が想定外なら自動再実行・削除・state上書きなし。[詳細](mcp.md)。

### 5.7 mcppilot一時追加の実機成功（2026-12-13）

スクリプトSHA-256・前回バックアップ照合・fresh baseline変更0、直前archive 111 entries/5,918,720 bytes読取/SHA-256 PASS。直前planおよびapply（exit 0、succeeded）はfabric_agent.mcppilot、openshell_sandbox.mcppilot、terraform_data.agent_mcppilotの3 createのみ。deferred/unverified/warnings 0。既存assistant runtime/コンテナID維持、candidate-after変更0、credential/guard/health 200/200/200、proxy/relay認証とlocal-fast PASS。MemAvailable 15.98→14.50 GiB、Swap 581 MiB、vmstat初回累積値を除く4区間si/so 0。差1.48 GiBは観測前後差であり単一sandbox厳密測定ではない。mcppilot稼働中、実MCP・限定削除・archive復元未確認。実呼出し一時スクリプト構文・合成20ケースPASS（trace解析11、探索3、応答5、対象固定1）。native JSONL実機形式と全inventoryは未検証。[詳細](mcp.md)。

### 5.8 合成MCP実機試験・回答照合成功（2026-12-13）

スクリプトSHA-256、事前credential/guard/health/Proxy・Relay認証・catalog PASS、MemAvailable 15.07 GiB。mcppilot invoke exit 0、Fabric/Agent succeeded、marker matched True、MCP unavailable False。native trace前後ファイル0件・prompt/paired calls 0件、呼出し証跡未確認。事後credential digest・guard・3サービスHTTP200 PASS、Proxy catalog FAIL（正規キーHTTPコード未表示、未認証/不正キー401検査通過）。Relay、事後コンテナID、free/vmstat、最終summary未到達。実MCPの完全合格・全inventory・隔離は未確認。読み取り診断用一時スクリプト構文・ローカル22ケースPASS（loopback HTTP5、catalog flow6、trace pairing7、filesystem fixture4）。実機診断・限定削除は未実施。再invoke・apply・再起動をしない。[詳細](mcp.md)。

### 5.9 MCP事後読み取り診断・既存推論経路再確認（2026-12-13）

スクリプトSHA-256照合、保存済みFabric/Agent succeeded・marker一致・unavailable報告なし、credential/guard/3サービスHTTP200、Proxy/Relay未認証401・不正キー401・正常キー初回200/local-fastのみPASS。過去catalogアクセスjournal集計空で前回失敗コード・原因不明。native trace lookup exit 0、retained root 1・temporary root 0・process path 0、files/invalid rows/prompt/matching calls/paired calls/unexpected calls 0、trace未確認。state/config/container identities unchanged PASS。MemAvailable 14 GiB・Swap 581 MiB。再推論/plan/apply/削除/再起動なし。実MCP独立証跡、全inventory/隔離は未確認。限定削除用一時スクリプトの構文検査とローカル25ケース（delete判定10/state7/container7/baseline1）PASS、実機delete plan/apply/切戻しは未実施。[詳細](mcp.md)。

### 5.10 mcppilot限定削除・元構成復帰（2026-12-13）

配布スクリプトSHA-256、保存済み試験記録・managed binding・sandbox/supervisor対・credential/guard/認証/catalog・HTTP health、candidate-before変更0 PASS。最新assistant archive 111 entries/5,949,440 bytes、読取/SHA-256 PASS。remove-planとapply（exit 0、succeeded）はfabric_agent.mcppilot/openshell_sandbox.mcppilot/terraform_data.agent_mcppilotのdelete 3件のみ、deferred/unverified/warnings 0。既存managed binding・assistant runtime ID・既存コンテナID維持、mcppilot対のみ削除。baseline-after exit 0、planned、変更0、deferred/unverified/warnings 0。credential/guard、HTTP200/200/200、Proxy/Relay 401/401/200・local-fastのみPASS。MemAvailable 14.89→15.90 GiB（追加直前15.98 GiBに近い）、Swap 581 MiB、vmstat初回累積値を除く4区間si/so 0。追加前後差は観測値でありsandbox固有の厳密測定ではない。再推論・サービス再起動・OS再起動/restoreなし。ブラウザの過去会話・短文応答、MCP独立trace、全inventory/隔離、archiveアプリ整合性・restoreは未確認。[詳細](mcp.md)。

### 5.11 限定削除後のブラウザ回帰とSearXNG事前確認（2026-12-13）

ユーザー実機報告でOpenClaw Dashboardの既存会話表示・新規メッセージへの正常応答PASS。SearXNGトップページHTTP200。一般ユーザーのDocker socket permission deniedによりinspect/port/image inspectの再確認は失敗、image ID未取得に伴うNo such imageも発生。SearXNGの稼働コンテナ・binding・image ID/digestの最新採取は未完了。sudoで読取のみ再確認する。権限変更・再起動・外部検索なし。MCP独立trace・archive実restore等は未確認のまま。[詳細](mcp.md)。

### 5.12 SearXNG非検索事前確認と検索許可コア（2026-12-13）

sudoによるDocker読取実機PASS：running、8080/tcp→127.0.0.1:8888のみ、image ID/RepoDigestはversions.md記録値一致。先のHTTP200と合わせ非検索事前確認完了。権限・設定・image変更、外部検索なし。実機外Python標準ライブラリの合成上流で検索許可・結果整形コア14件のunittestを実行、全PASS。事前許可なし/異なるquery/未知tool/余分な引数/bool・範囲外limit/制御・過長query拒否、正常結果上限、二重使用/上流失敗後再使用拒否、URL形式除外、audit本文なし、4並列時上流1回。完全MCP・HTTP transport・固定実上流client・永続audit/許可・credential・実機連携は未実装/未検証。試験コードはコミットせず、公開検索語の外部送信は明示許可待ち。[詳細](mcp.md)。

### 5.13 SearXNG JSON API実機再確認と検索仲介試作（2026-12-13）

承認済み固定公開検索語 SearXNG documentation、loopback GET 1回。curl exit 0、HTTP200、Content-Type application/json、query一致 True、results 29、unresponsive engines 0、PASS。検索品質・新規外部取得の完全な検証ではない。承認済み試験終了。MCP 2025-06-18限定Streamable HTTP候補、SQLite永続承認消費・audit・固定上流を実機外で実装し、Python3.13.5/Starlette0.50.0/httpx0.28.1、ASGITransport/MockTransportのみでunittest 35件PASS。初回の1件はテスト側不正Unicodeエンコードerror、修正後全35件PASS。DB再open/app再作成、4並列/4スレッドの一回消費、認証/HTTP/RPC/上流拒否・audit障害等を確認。実listener・実上流・外部検索なし、実機venv・native MCP・独立認証経路・恒常運用・クラッシュ耐久性未検証。候補/試験コードはGit管理外。[詳細](mcp.md)。

### 5.14 検索仲介の実機オフライン試験・wire試験準備（2026-12-13）

ユーザー実機結果：仲介/試験ファイルのSHA-256一致、既存Gateway venvでASGITransport/MockTransportの35件すべてPASS、1.888秒。asyncio debug slow task 0.143秒の診断は試験失敗ではない。追加install・外部検索・listenerなし。実機外の追加wire試験では一時loopback Uvicornと合成HTTP上流を使用し7判定群PASS（Starlette 0.50.0/httpx 0.28.1/Uvicorn 0.48.0/h11 0.16.0）。4並列中上流GET1回、audit対応、listener/app再作成・DB再open、redirect拒否と失敗後再使用拒否を含む。実機wire、実SearXNGへの仲介経由接続、OpenClaw、独立UID/資格情報/network grant/恒常化・クラッシュ耐久性は未検証。[詳細](mcp.md)。

### 5.15 検索仲介の実機loopback wire試験成功（2026-12-13）

ユーザー実機結果：check_search_mcp_wire.pyのSHA-256一致、既存Gateway venv、Starlette 1.10.0/httpx 0.29.0/Uvicorn 0.56.0/h11 0.16.0。7判定群PASS（認証/Host/Origin、MCP lifecycle・単一tool・GET拒否、未承認・不一致拒否、4並列中合成GET1回、上流前commitとaudit ID対応、listener/app再生成・DB再openで使用済み拒否、redirect拒否と失敗後再使用拒否）。一時listener閉鎖。実機オフライン35件と合わせ仲介試作単体の試験完了。実SearXNGへの仲介経由検索、OpenClaw実接続、独立UID/credential/network/恒常service、OS再起動や電源断の耐久性は未検証。次は独立service用読取事前確認。[詳細](mcp.md)。

### 5.16 検索仲介の独立service preflight（2026-12-13）

ユーザー実機結果：OS Python3.12.3、venv/ensurepip moduleあり、主要4ライブラリ未導入。既存venv Python3.15.3、主要9依存のversionとRequires-Pythonを採取し3.12と整合。systemd255 (255.4-1ubuntu8.19)、14002 TCP listenなし、候補unit not-found/inactive、files user/groupなし、候補3ディレクトリ不存在。MemAvailable約15 GiB、Swap581 MiB。OS Python3.12実動作・全依存・wheel可用性は未確認。実機外で専用依存stagingスクリプト構文・合成wheel判定9件PASS。PyPI download/一時venv導入/35+7回帰は実機未実施。既存サービス・OS package・設定変更なし。[詳細](mcp.md)。

### 5.17 Python 3.12専用依存staging成功（2026-12-13）

ユーザー実機結果：stagingスクリプト/3コードSHA-256一致、OS Python3.12.3一時venv、PyPI wheel 10件（固定9件＋typing-extensions 4.16.0、全py3-none-any）、hash manifest/lock作成・offline require-hashes install・pip check・10版一致PASS。ASGI35/35（1.305秒）、loopback wire7/7、一時listener閉鎖、staging PASS。追加の実検索、OS package/既存Gateway/service/user/firewall変更なし。実機外host-only launcher構文・make_appの4判定PASS、ExecStart置換unitのsystemd257構文verify exit 0。実機systemd255起動・credential・独立UID/隔離・実検索・OpenClaw接続・恒常運用は未検証。取得物hashの実値確認と専用service導入の明示承認が次工程。[詳細](mcp.md)。

### 5.18 固定wheel再照合とhost-only導入準備（2026-12-13）

ユーザー実機結果：取得済み10 wheelすべてmanifest SHA-256照合OK、全hash lock採取。導入用一時スクリプトに10 hashと既存broker/launcher/unit hashを固定。実機外で構文、合成bundle判定10件、venv所有権/リンク2件、transient衝突/異常停止2件、loopback実HTTP・audit照合1件の計15件PASS。初回HTTP client名衝突修正、SQLite接続明示close。実機の新規user/venv/credential/unit作成・systemd255制限強制・一時起動/停止は未実施。IP egress/独立sandbox/実検索/恒常化未確認。既存実機変更なし。承認済み範囲は新規host-only導入と一時検証・停止のみ。[詳細](mcp.md)。

### 5.19 host-only導入途中停止・再開準備（2026-12-13）

実機ユーザー報告：配布SHA-256、固定10 wheel/lock/manifest/broker、既存事前credential/guard/4サービスHTTP200・Proxy/Relay401/401/200/local-fast、MemAvailable15.90 GiB PASS。専用UID・offline build/root所有venv・独立暗号化credential往復PASS。コード実行順序上unit配置/verify/daemon-reload/inactive確認を通過、bind-check exit1で停止。本体start/MCP/audit/事後snapshot未到達。systemd v255公式仕様でanyは正ポートのみと確認、旧port0拒否前提は誤り。実機ログ未確認で直接原因は未確定。元ログ一致・immutable file照合・fixed positive port再試験・既承認の一時起動/停止に限定する再開用スクリプトを構文/ローカル16件検証PASS。実機未実施。初回baselineはメモリ内のみのため再開前後の新snapshotを比較。IP egress/port0全面制限・OpenClaw接続・実検索未検証。[詳細](mcp.md)。

### 5.20 host-only固定port再試験停止（2026-12-13）

ユーザー実機結果：再開スクリプトSHA-256一致、旧port-zero assertion一致、固定wheel/broker/launcher/unit・sealed venv、専用account/credential・inactive/empty state、既存事前credential/guard/4サービス200・Proxy/Relay401/401/200/local-fast PASS、MemAvailable15.83 GiB。bind-recheck.service exit1、本体start/MCP/audit/事後snapshot未到達。固定14003拒否・14002許可・IPv6拒否の失敗箇所は未取得。BPF強制の有無未確定。次は保存resume.log・該当probe journal・本体停止状態の読取のみ。再実行/変更/削除なし。[詳細](mcp.md)。

### 5.21 host-only固定port拒否の強制失敗確認（2026-12-13）

ユーザー実機のresume.log/journalでRuntimeError: Fixed positive port 14003 was not deniedを確認。非root transientの127.0.0.1:14003 bindが成功し、後続14002許可/IPv6拒否は未到達。本体MainPID0、loaded/inactive/static、14002非listen。cgroup2fs。固定port制限は当該probeで強制されなかった。ビルド時BPF_FRAMEWORK非対応・kernel/link等の直接原因は未確定。旧port0失敗を試験方法だけに帰した説明を訂正。次はPID1 Features・限定unit property・kernel BPF config・関連managerログの読取。IP egress、本体起動、OpenClaw連携、実検索未検証。代替socket activation/PrivateNetwork案は未実装・未承認。設定変更・再実行なし。[詳細](mcp.md)。

### 5.22 BPF設定確認とsocket activation代替試作（2026-12-13）

ユーザー実機読取：PID1 Version255.4-1ubuntu8.19、現unitのIP/SocketBind/AF制限property反映・NeedDaemonReload=no、kernel CONFIG_BPF/BPF_SYSCALL/BPF_JIT/CGROUP_BPF/DEBUG_INFO_BTF=y、Featuresは省略でBPF_FRAMEWORK符号未取得、関連journalは旧probeの起動記録。直接原因未確定。実機外Python3.13.5/Uvicorn0.48.0でsocket activation launcherの9判定PASS：単一listener/metadata/FD検証、不制限時停止、子processに実seccompを適用してAF_INET/AF_INET6の新規socket作成を拒否しながら継承loopback listenerでMCP auth/lifecycle/tool/未承認拒否/audit2件照合。fork DeprecationWarningあり。ExecStart置換の候補2unitをsystemd257 verify exit0。実機systemd255、PrivateNetwork/UID制限、実接続・恒常化は未検証。専用unit差替え/socket追加は別承認。既存実機設定変更なし。[詳細](mcp.md)。

### 5.23 socket activation切替の限定承認・準備（2026-12-13）

ユーザー明示承認：専用unit退避/差替え、socket activation/PrivateNetwork変更、一時起動/検証/停止。既存推論系/kernel/firewall/外部検索/NemoClaw applyは対象外。実機外で切替スクリプト構文・合成判定22件PASS（旧ログ、埋込みhash/制限、Features、衝突、停止、退避差替え、合成workflow）、継承FD/seccomp実通信9件再試験PASS（fork DeprecationWarningあり）。実機systemd255への適用・PrivateNetwork/seccomp/UID強制・事後比較未実施、BPF_FRAMEWORK符号は実機切替時に採取予定。既存UID/venv/credential・旧ログ保全、root-only baseline保存、両unit停止を条件にする。実検索/恒常運用/OpenShell接続未検証。[詳細](mcp.md)。

### 5.24 socket activation実機成功・専用UNIX socket egress試作（2026-12-13）

ユーザー実機結果：-BPF_FRAMEWORK、切替SHA-256一致、旧失敗証跡/immutable files/専用credential/旧unit退避、実機verify。単一loopback listener・専用UID/GID/capabilityなし/NoNewPrivs、別net namespace(loのみ)・seccomp・新規INET拒否・activation FD、MCP auth401/401・Host/Origin/単一tool/未承認拒否、private DB approval0/denied2/request ID、journalキー/合成query非混入、両unit停止未enable/port閉鎖、専用immutable filesと既存fresh baseline前後比較PASS、4サービス200/Proxy・Relay401/401/200/local-fast維持。MemAvailable15.95→15.89 GiB。host-only実機試験完了、実上流なし。実機外固定egress仲介9件PASS（ASGI/MockTransport、実UDSと子seccompの組合せで両Store消費/再利用拒否、合成上流のみ、同一OS UID）。実機別UID/permission/launcher/unit、egressプロセスOS宛先制限、実検索、OpenShell接続、恒常化未検証。次は限定承認とegress導入手順。[詳細](mcp.md)。

### 5.25 限定egress実機試験の承認・準備（2026-12-13）

新規専用UID/UDS/service/audit DB、MCP一時変更、mock合格後の公開query SearXNG documentation 一回の実検索・外部送信、停止/host-only復元をユーザー明示承認。実機外で追加11件PASS（固定transport制約/実版mock注入、実loopback TCPとUDS連結/両audit/replay、ログ漏洩拒否、unit/hash、停止順/起動失敗、mock失敗で実phase未到達、復元/active拒否）。既存egress9件再試験PASS、ExecStart置換した両phaseの4 unit systemd257 verify exit0。実機別UID/permission/systemd255/実検索/復元は未実施。mock egressもPrivateNetwork/AF_UNIX限定、実phaseのみegressのhost IPv4を許可（OS宛先制限未証明）、MCP隔離維持。各phase別DB/承認・実試行marker・no retry・元DB保全・停止/旧unit復元・既存比較を条件とする。[詳細](mcp.md)。

### 5.26 実SearXNG一回検索とhost-only復元成功・次期revision試作（2026-12-13）

ユーザー実機：配布SHA-256、-BPF_FRAMEWORK、host-only proof/元audit/停止/固定wheel/venv、別UID/state/unit、mock/realの両phaseでMCP隔離/認証/未許可UDS peer拒否・未承認拒否、独立approval2件消費・上流試行1回ずつ・MCP request ID照合、mock1件/real5件 PASS。exact host-only復元・egress units退避・全listener閉鎖・元audit/既存fresh baseline前後比較PASS、4サービス200/Proxy・Relay401/401/200 local-fast維持、MemAvailable15.95→15.83 GiB。承認済み実検索一回終了。検索品質/各検索エンジンの新規取得・egress OS宛先制限・全面AF_UNIX隔離・恒常化は未検証。OpenShell固定版既定revision2025-11-25とbroker2025-06-18の不整合を確認。実機外3.13.5/Starlette0.50.0/httpx0.28.1/Uvicorn0.48.0/h110.16.0で別revision一時コピー、35+7+5=47件PASS（task禁止、合成上流のみ、元hash不変、非root）。実機3.12新revision・OpenShell policy・native client接続未検証。新規HCL workspace/ネットワーク/資源作成未承認。[詳細](mcp.md)。

### 5.27 MCP 2025-11-25候補の実機回帰（2026-12-13）

ユーザー実機結果：配布SHA-256、元3 source/test hash、候補SHA-256 44523ba259f73077811288de19e4cd5dd6a42345efefbf05b7603e28d7c306fe 一致。専用Python3.12.3、Starlette1.10.0/httpx0.29.0/Uvicorn0.56.0/h110.16.0、ASGI 35/35（1.218秒）、合成上流実HTTP 7/7、revision固有5/5（0.133秒）、計47/47 PASS。元ファイル不変、一時listener/ファイル閉鎖、外部検索なし。専用venv追加installや実機配置差替えなし。OpenShell既定2025-11-25に合わせた限定候補の実機単体検証完了。実際のOpenShell policy・OpenClaw client、MCP全面準拠、恒常運用は未検証。[詳細](mcp.md)。

### 5.28 独立HCL前提の読取とoffline schema準備（2026-12-13）

ユーザー実機：bundle manifest Version0.1.0/OpenTofu1.13.10（OpenShell項目なし）、libexec/tofu root0700、openshell/fabric provider各0.1.0/linux_arm64存在。候補bridge IPv4/24とlocal route、14004非listen、MCP両unit inactive/static、独立nft table名非競合、MemAvailable15 GiB、swap581MiB。接続/許可は未検証。offline schema/validate用スクリプトのPython構文・合成7件PASS（schema正/欠損・nested field、mock workflow/cleanup、init失敗停止）。実機外にOpenTofu/providerなし、実HCL schema/validateは未実施。別net namespace/一時project/固定mirror/dummy inputsのみ、既存state/credential参照・plan/apply/外部検索・ネットワーク設定変更なし。[詳細](mcp.md)。

### 5.29 offline schema初回停止（2026-12-13）

ユーザー実機：配布SHA-256、別net namespace/loのみ、固定bundle、OpenTofu実行版1.13.10、mirror-only init/lock PASS。両provider getProviderSchema応答失敗で停止。schema判定/validate/事後hash比較未到達、実機一時領域残留は未観測。固定版tf-provider共通実装の127.0.0.1 TCP gRPC待ち受けを確認。元スクリプトはloの存在のみ確認しUP/TCP可用性未検査。lo DOWNが有力候補だが初回link状態/個別pluginログ未取得で直接原因未確定。次は別namespace内のloだけ有効化し内部TCPを検証してから元スクリプトを一度再試験する。実機未実施、外部interface追加・隔離解除・plan/apply/既存state/ホスト設定変更なし。[詳細](mcp.md)。

### 5.30 独立HCL schema/validate再試験成功（2026-12-13）

ユーザー実機：配布SHA-256一致、新規namespace lo up前127.0.0.1 TCP Errno101 Network is unreachable、lo up後内部TCP PASS、別namespace/loのみ・root所有固定bundle・OpenTofu1.13.10・mirror-only init/一時lock PASS。openshell_api.mcp.rules、fabric_agent.mcp.servers.custom_headers等、workspace/sandbox identity/provider attachment schema PASS、dummy HCL validate valid=True/errors0/warnings0。元bundle hash不変・一時project削除PASS。前回RPC応答失敗のlo無効説を強く支持。実gateway/SDK state/credential/plan/apply/外部通信なし。実接続・所有権/削除・native client/TLSは未検証。固定版additional CAがglobal gateway startup設定であることをソース確認。合成HTTP例外/独立planは未承認。[詳細](mcp.md)。

### 5.31 独立live plan限定承認・準備（2026-12-13）

ユーザー承認：合成HTTP例外設計、現用gatewayの管理方式による読取、独立HCL project/planのみ。固定managed Docker gatewayのloopback/認証不要local管理をソース確認、実機照合は未実施。既存キーを読まず、別14004 MCP/14005合成推論、独立5 createのみの候補。実機外Python構文と合成12件PASS（graph、create-only/不許可差分/遅延/owner/版/credential/gateway ref/旧network除外/コマンド拒否）。今回のHCL JSONの実validate・live plan・実機既存状態比較未実施。host networkで固定providerのローカルgateway/engine情報のみ読む設計、OS egress隔離なし。保存plan review専用、apply/サービス/guard変更・実検索は対象外。[詳細](mcp.md)。

## 6. リモートアクセス（2026-12-14、ユーザー提供の実機ログ・ChatGPTの実機検証）

| 試験 | 結果 |
|---|---|
| フォアグラウンド起動・初回認証 | PASS：Device ready / Online、Chrome取得完了 |
| クライアントからの読み取り専用ツール実行（常駐化前） | PASS：ディレクトリ一覧・読み取り専用コマンドの応答 |
| systemdユーザーunitとlinger | PASS：enableのsymlink作成、Linger=yes、npxプロセス起動 |
| 初回systemd接続 | FAIL：npm UNABLE_TO_GET_ISSUER_CERT_LOCALLY、15秒後の再起動を確認 |
| CA drop-in追加後の再試験 | PASS：npm取得、ローカルMCPとRemote MCPへ接続、保存済みセッション復元、Device ready / Status: Online |
| systemdの再確認・バージョン | PASS：active/enabled/Linger=yes、CA設定維持、Node.js 26.15.0、npm 11.21.3、実行版0.3.6 |
| 常駐化後の読み取り専用ツール | PASS：13:58:48 JSTにOnline、hostname / uptime / uname -m 実行・対象端末・aarch64を確認。端末切断の有無は未確認 |
| ホスト側アクセス制限の設定読取 | 確認済み：許可・拒否リストの設定。実効性・ChatGPT側の承認は未検証、詳細は非公開 |
| vLLM内部APIへのRemote接続 | PASS：127.0.0.1:8000/health HTTP200、/v1/models のモデルID nvidia/Qwen3.8-Flash-Next-FP4-Local、max_model_len=65536 |
| Remote経由vLLM実推論（日本語） | API応答取得PASS（exit 0）。1回、非ストリーミング、temperature 0.2、max_tokens 3072、Remoteプロセス実行時間78.24秒、prompt 67 / completion 3072 / total 3139 / reasoning 859（completion内数）。finish_reason=length、まとめの途中で終了し回答完結は未達。定性比較のみ、詳細は [再現手順](remote-access/desktop-commander.md) |
| OS再起動・端末切断・ログアウト後の接続 | 未検証 |
| GUI操作、実効権限・通信先の監査、既存LLMサービスの回帰 | 未検証 |

根本的な証明書不一致の原因、2変数の個別効果、npmパッケージのintegrityと配布中の最新版は未取得。[詳細・再試験手順](remote-access/desktop-commander.md)。
