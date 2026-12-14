# 構築・設定変更履歴

時刻はJST。2026-12-13以降の構築ログと既存ドキュメントを元に、作業順序で再構成した履歴。正確な時刻や実機確認がない情報は補わない。Gitの変更履歴と実機の変更履歴は区別する。

## 2026-12-14：再起動後診断の準備（Gitのみ）

- [読み取り専用診断](../scripts/post_reboot_check.py) と [回帰テスト](../tests/test_post_reboot_check.py)、[運用手順](operations.md) を追加。起動猶予、停止・異常、判定不能、dashboardの要確認を区別。秘密情報やログ原文を出力しない定型出力。
- 実機外でPython構文確認・模擬単体テスト10件PASS。実機への配置・実行、再起動、設定変更、パッケージ導入、推論・外部検索なし。OS再起動後の診断結果は未確認。

## 2026-12-14：リモートアクセス

| 時刻・段階 | 変更・結果（ユーザー実機ログ） |
|---|---|
| 12:59–13:06 | 公式LinuxインストーラーでRemote Desktop Commander起動、デバイス認証、Online。Chrome取得完了、deprecated警告あり |
| 13:07 | 認証済みクライアントからディレクトリ参照・読み取り専用コマンド実行に成功 |
| 13:21 | 一般ユーザーのsystemd unit作成、enable、`Linger=yes`。初回npxプロセス起動 |
| 13:22–13:24 | npmレジストリのTLS証明書エラー `UNABLE_TO_GET_ISSUER_CERT_LOCALLY`。15秒後の再起動を確認し手動停止 |
| 13:25 | CA関連の2環境変数をdrop-inに追加。daemon-reload、restart。npm取得・ローカルMCP接続・Remote MCP接続、保存済みセッション復元、Online成功 |

| 13:58 | ChatGPTプラグインでOnline・常駐化後の読み取り専用コマンド実行PASS（端末切断の有無は未確認） |
| 再確認 | ユーザー提供のactive/enabled/Linger=yes、unit/CA drop-in、Node.js 26.15.0、npm 11.21.3、npm実行版0.3.6、ホスト側許可・拒否リストを確認 |
| vLLM接続 | Remote経由でloopback health HTTP200、モデルIDと65536 tokensの上限確認。設定変更・サービス再起動なし |
| Remote経由推論 | 量子コンパイラの最適化課題に関する日本語質問をvLLMへ1回送信。応答取得・exit 0、78.24秒、prompt 67 / completion 3072 / reasoning 859、finish_reason=length。回答末尾は未完、GPT-6.2と定性比較。再試行・設定変更・導入・再起動なし |

OS再起動・ログアウト・端末切断後の再接続、GUI操作、既存LLM全体の回帰、権限の強制・ChatGPT側の承認設定は未検証。個人情報・ログ原本は掲載しない。[再現手順](remote-access/desktop-commander.md)。

## 2026-12-13

| 段階 | 変更・結果 |
|---|---|
| 設計・比較調査 | DGX Spark 1台、精度優先、通常Qwenと高精度DeepSeek候補の方針を選定 |
| ホスト確認 | Ubuntu、GB10、4 KiB kernel、128 GB公称メモリ、4 TB SSD、GPUドライバを確認 |
| Docker障害切り分け | ZeroBrewのPodmanがdockerコマンドとして優先されnewuidmapエラー。標準/usr/bin/dockerとCDIを使用しCUDAコンテナ内nvidia-smi成功 |
| vLLMイメージ取得・初期化 | nightly-20261015取得、digest記録。pythonではなくpython3を利用しCUDAテンソル演算確認。モデル取得・B12Xカーネル起動 |
| 推論確認 | localhost:8000。初期化中の接続拒否後にhealth 200、日本語推論、Reasoning分離成功。直接Tool Calling往復PASS（5.09秒）、安定生成約39 t/s |
| 推論永続化 | Qwenを対話コンテナからComposeへ移行。64K・FP8 KV・MTP 4を維持 |
| API Gateway・UI | LiteLLMをホストvenvで起動しlocal-fast登録、Open WebUIをhost networkingで接続。日本語チャット・Reasoning経由確認 |
| LiteLLMサービス化 | 15:13頃、systemd active/enabled、/v1/modelsで正常確認 |
| UI永続化 | Open WebUIの1.12 GBバックアップ採取、既存volumeを参照するComposeへ移行、旧コンテナを退避。移行後UI動作確認 |
| 自動起動設定 | Qwenのrestart policyをunless-stoppedに変更しinspectで確認。WebUIとSearXNGもunless-stopped |
| Gateway Tool Calling | lookup_deviceの引数生成と疑似結果の利用に成功（1.88秒＋3.23秒） |
| SearXNG | JSON検索API有効化、Compose起動。ホスト25件、WebUIコンテナ28件の取得を確認 |
| Web検索の設定 | 15:21頃、UIから検索ツールが利用不可と表示。モデルのグローバル・機能・デフォルト・組み込みWeb検索設定を調整 |
| コンテキスト超過 | 15:27頃、複数検索・ページ取得は成功するが65,536 tokensを超過。検索件数・取得文字数等を制限する対策を提案 |
| Web検索再検証 | 15:45頃、同一質問の新規チャットで検索、空結果からの再試行、公式ページ取得、根拠URL付き最終回答の生成に成功。最終保存設定値・引用の厳密な照合は未確認 |
| GitHub引き継ぎ記録 | READMEとdocs 8ファイルを整備（commit a605b4a）。実機の設定・調査・ログ由来の結果・ロードマップを記録 |
| GitHub追加整備 | AGENTS.md、.gitignore、handoff、versions、decisions、security、changelog、設定テンプレートを追加。ドキュメント整備のみで実機変更はない |
| P0/P1引き継ぎ・OpenCode準備 | 公式V2設定・v2.5.1 release assetのdigestを確認。認証・隔離の前提、読み取り専用設定例、段階検証を[opencode.md](opencode.md)に追加。JSON構文と追加リンクの静的確認のみ。実機アクセスなし、既存サービス変更なし、インストール・認証分離・動作検証は未実施 |
| P0実機再確認 | ユーザーの読み取りログから4サービス稼働・localhost待受・vLLM health 200、MemAvailable 14 GiB、Swap 5 GiB（4区間si/so 0）、SSD空き3.3 TiB、稼働イメージID/RepoDigest、LiteLLM 1.113.4、Open WebUI 0.14.0、シェルPython 3.15.3を記録。HFキャッシュrevision候補採取、稼働revision・KV確保容量は未確定。Mac Darwin arm64・OpenCode PATH未検出。zshのpath変数による認証確認失敗を特定、再確認手順を明示。サービス設定・実機インストール変更なし |
| LiteLLM認証再確認・OpenCode保留 | /v1/modelsはキーなし401、不正キー401、正規キー200、local-fast。検査対象のDB設定なし。ユーザー判断で直近のMacコーディング需要がないためOpenCodeの導入を保留し、手順・テンプレートは再開用に保存。次の導入検討対象は汎用エージェント。DB追加、Gateway変更・再起動、実機インストールは行わない |
| P2 NemoClaw導入前確認 | ユーザー提供出力でLinux aarch64/glibc 2.39/4 KiB、標準Docker 29.6.2、一般ユーザーのDocker socket permission denied、gh 2.106.1未認証、NemoClaw/OpenShell/OpenClaw PATH未検出、MemAvailable 14 GiB、SSD空き3.3 TiBを記録。v0.1.0 bundle（OpenShell 0.1.10同梱）の[固定版導入手順](nemoclaw.md)を追加。CLI展開、認証、sandbox構築は未実施。Docker権限・既存サービス変更なし |
| P2 固定版CLI導入 | ユーザー提供の実機結果：NemoClaw v0.1.0 / OpenShell 0.1.10のversion確認、SHA-256照合2回およびSHA256SUMS・ARM64 archiveのGitHub attestation検証成功（v0.1.0公式workflow）。CLI展開済み。次のOpenClawイメージ取得・ネットワーク確認・接続設計を[nemoclaw.md](nemoclaw.md)に追加。Docker権限、既存サービス設定の変更なし。gateway・sandbox・推論接続未構築 |
| P2 OpenClawイメージ取得 | 固定digest Linux ARM64イメージ取得成功（700445724 bytes）。MemAvailable 14 GiB、Swap 5.0 GiB、SSD空き3.3 TiB、vLLM health 200。提示されたDocker network・main route・Listenに専用CIDR候補172.30.96.0/24、gateway port 17681との競合なし。管理者専用bundleの再検証・planのみの候補手順を[nemoclaw.md](nemoclaw.md)に追加。proxy・network・gateway・sandboxは未構築、plan未実行。既存サービス設定変更なし |
| P2 初回plan・認証プロキシ試作 | 実機planはoutcome=planned、complete=false、create 9件、update/delete 0件、deferred 3件（キー、gateway互換性、Fabric capability）。既存stateを保持。localhost専用の[認証プロキシ](agent-proxy.md)を作成し、別環境の模擬HTTP上流・ASGIテスト34件PASS、実機未適用。実機一時試験手順を追加。ネットワーク変更、Gateway再起動、applyは未実施 |
| P2 プロキシ実機基本試験 | ユーザー提供のログで固定コードSHA-256、キーなし/不正401、正規200、local-fast、管理API404、別モデル/上流変更400、JSON/SSE200、日本語応答、vLLM health200を確認。MemAvailable 14 GiB、Swap 5.0 GiB。ASGI短縮版でありTool Calling往復・実HTTP逐次転送は未検証。既存コードは変更せず、[合成ツール往復・systemd/firewall確認と中継案](agent-proxy.md)を追記。常駐化・ネットワーク変更・apply未実施 |
| P2 中継導入前確認 | systemd 255、socket-proxydあり、候補TCP 14001/17681未使用、Landlock/AppArmor LSM一覧存在。UFW unit activeだがnft INPUT hook未検出のため実効状態は未確定。[UFW実効確認・限定遮断のdry-runと変更・切戻し案](agent-proxy.md)を追加。Tool Calling往復結果未共有。firewall・ネットワーク・常駐化・apply未実施 |
| P2 UFW実効確認・ネットワーク方針承認 | UFW status inactive、IPv4/IPv6 INPUT ACCEPT・0ルール、nft dry-run PASS。ユーザーが専用guard方式を承認。第1段階の[準備スクリプト](configs/agent-pilot-prepare.sh)を追加（bash -n PASS、実機未実行）。既存stateのバックアップ、専用全拒否、非rootプロキシ・FreeBind中継、専用キー再planを準備。既存UFW/Docker/Gateway変更、bridge許可、apply未実施 |
| P2 第1段階実機成功 | スクリプト/プロキシSHA-256 OK、専用guard作成、非root proxy・FreeBind relay active、実HTTP 401/200・local-fast、再plan create 9件のみ・credential deferred解消（gateway/Fabricの2件残存）、vLLM 200、MemAvailable 14 GiB、Swap 5.0 GiB。公式仕様上applyは推論を行わないため、全拒否でapply後に所有bridgeを照合して限定許可する[第2段階スクリプト](configs/agent-pilot-apply.sh)を準備（Bash/Python構文・合成9ケースPASS）。実機apply・限定許可・隔離試験は未実施 |
| P2 初回apply重複防止停止 | ユーザー提供出力：固定スクリプトSHA-256 OK、既存initial-apply.json検出によりPrior apply detectedで停止。今回の新規apply・許可追加なし。先行applyの成否やリソースは未確認。既存stateを保持した[読み取り診断と復旧判断](agent-proxy.md)を追記 |
| P2 初回apply成功確認 | 既存結果succeeded・9件・assistant runtimeあり、errorなし、stderr 0 bytes、所有bridgeあり、全拒否guard維持、proxy/relay/LiteLLM active、vLLM health200、MemAvailable 13 GiB、Swap 5.0 GiB。再apply不要。許可未追加の原因は未確定。[接続専用スクリプト](configs/agent-pilot-connect.sh)（Bash/Python構文・合成9ケースPASS）と初回invoke手順を追加。実機限定許可・推論・隔離は未検証 |
| P2 接続専用スクリプト停止 | 固定コードSHA-256 OK、vLLM health200、新規コンテナhost networking検査で許可追加前に停止。上流固定版Docker driverのSupervisor既定host/workload noneを確認。実機の役割・namespace・権限・local routeの[読み取り診断](agent-proxy.md)を追加。既存設定・スクリプト変更なし。経路変更は診断とユーザー確認後 |
| P2 OpenShell役割別診断 | 実機でsandbox=none/別netns/UID10001、Supervisor=host/UID65534、Gateway=bridge/loopback公開・管理socketあり、全3件非privileged/cap_drop ALL/no-new-privileges、sandbox/supervisor socket/bindなし、既存コンテナ維持、local route lo/prefsrc 172.30.96.1、guard全拒否、vLLM 200を確認。[lo限定accept案と実行時承認・認証試験](agent-proxy.md)を追記。実機変更・invoke・負試験未実施 |
| P2 ホスト内限定通信許可 | ユーザーがnft dry-run後にlo・送信元/宛先・TCP 14001限定accept 1件を手動適用、従来drop維持（双方counter 0）。実際の認証通信は未検証。[設定済み経路の認証試験](agent-proxy.md)を追記。再apply・ルール再追加不要 |
| P2 ホスト内接続タイムアウト | 設定済み経路のキーなしHTTP試験でTCP connect timeout。認証未到達、後続試験未実施。設定変更なしの[直接・中継経路の比較診断](agent-proxy.md)を追加。原因未確定 |
| P2 guard遮断の確認 | 直接経路HTTP401、中継TCP timeout、accept 0→0/drop 7→10 packets。現行許可条件への不一致を確認。Docker NATによる送信元変換は未確認。[NAT・TCP SYN診断](agent-proxy.md)を追加。実機設定変更なし |
| P2 実送信元IP不一致 | TCP SYN捕捉3件でlo In・ホストLAN側IPv4を送信元とすることを確認、Docker MASQUERADE ruleあり。固定送信元条件不一致が原因。[lo限定・FIB local送信元のreplace案](agent-proxy.md)を追加。実機修正・通信認証は未実施 |
| P2 FIB local条件の実機修正 | 対象acceptを置換し、キーなしHTTP401、accept 6 packets/409 bytes、従来drop維持を確認。TCP timeout解消。[認証確認・初回invoke](agent-proxy.md)が次工程。正規キー認証・エージェント実推論・隔離負試験未実施 |
| P2 OpenClaw初回推論成功 | 専用endpoint認証401/401/200、local-fastのみ、invoke exit 0、Fabric/agent succeeded、日本語応答、MemAvailable 12 GiB、Swap 5.0 GiB。基本推論成立。次は[ファイル読み取り試験](agent-proxy.md)、隔離の負試験、永続化。既存設定変更なし |
| P2 OpenClawファイル読み取り成功 | Fabric/agent succeeded、非機密ランダムmarkerの内容完全一致。ファイル取得実機能PASS。短縮版でhealth/free未採取。次は[ホストへの直接アクセス確認](agent-proxy.md)。設定変更なし、隔離の網羅検証未実施 |
| P2 直接アクセス試験 | host test file/Docker socket不可視、host vLLM/LiteLLM ENOTFOUND、bridge vLLM EACCES。host health末尾出力未取得。全隔離未証明。[UI導入前確認](agent-proxy.md)を追加。dashboard有効化によるsandbox置換に備え、既存データ保全・plan・承認を先行。設定変更なし |
| P2 UI導入前確認 | host vLLM HTTP200、保存済みinterfaceなし。[dashboard変更plan](agent-proxy.md)を準備。既存YAML/stateを保全し候補YAMLにport 18789を追加する案。実機plan・agentデータ保全・applyは未実施 |
| P2 dashboard変更plan成功 | complete=true、agent/sandbox delete-createと管理情報updateの3件、deferred/unverified 0。元YAML/state退避済み、applyなし。[sandboxデータ退避](agent-proxy.md)を準備。退避・復元・置換は未実施 |
| P2 sandboxデータ退避成功 | exit 0、96 entries、4,587,520 bytes、読み取り検証PASS、SHA-256保存。会話復元未検証、applyなし。[明示承認付きdashboard apply](agent-proxy.md)を準備。実機置換・UI接続は未実施 |
| P2 dashboard有効化成功 | 退避checksumと直前plan確認、RECREATE-PILOT承認後apply succeeded、dashboard 18789、vLLM HTTP200、MemAvailable 12 GiB、Swap 5.0 GiB。現在の設定・結果はdeployment-dashboard.yaml/dashboard-apply.json。[loopback/SSH接続](agent-proxy.md)が次工程。UI実推論・新sandbox回帰・復元未確認 |
| P2 MacブラウザUI応答成功 | OpenShell loopback forward成功、Macブラウザで日本語応答確認。基本ローカルAIエージェント環境成立。次は[トークン更新準備](agent-proxy.md)、新sandboxの隔離回帰と永続化。認証情報・画面・生ログなし |
| P2 dashboard forward停止確認 | 18789待受なし、vLLM HTTP200。[runtime更新スクリプト案](configs/agent-pilot-rotate-dashboard.py)を準備。退避・承認・update限定planでtoken更新を試みる。実機停止/更新/旧token拒否は未実施 |
| P2 dashboard token更新成功 | backup PASS、承認後stop、fabric_agent.assistant updateのみ、apply exit 0、token変更確認、vLLM HTTP200。sandbox置換なし。次は[一時systemd forward](agent-proxy.md)。旧token拒否・再接続・再起動復旧未検証 |
| P2 dashboard forward背景起動成功 | 一時systemd unit active、127.0.0.1:18789のみ、OpenClaw/vLLM HTTP200。次は[Mac SSH背景起動](agent-proxy.md)と新token再接続。再起動復旧未検証 |
| P2 token更新後のUI会話成功 | 既存SSH経路で両UI表示、新tokenでOpenClawログイン・会話成功。新規背景SSHはポート競合で失敗。[既存SSH待受確認](agent-proxy.md)を次工程に設定。旧token拒否・端末終了後の接続・再起動復旧未検証 |
| P2 Mac既存SSHの背景待受確認 | 同一mux、PPID=1、TTYなし、18080/18789ともloopback限定。新規forward不要。次は[接続維持設定と端末終了後の確認](agent-proxy.md)。再起動復旧未検証 |
| P2 Mac SSH維持設定確認 | auto/1800/15/6、両UI HTTP200。現在の設定のみ確認、自動再接続は未設定。次は[DGX再起動復旧の現状確認](agent-proxy.md)。実機変更なし |
| P2 DGX永続化preflight | Docker/LiteLLM enabled、基準3コンテナ unless-stopped。pilot 4 unit transient、/run tmpfs、credential 0600、guard 2ルール。次は[boot素材退避](agent-proxy.md)とsystemd-creds host暗号化往復。実機永続化・再起動未実施 |
| P2 boot素材退避成功 | proxy SHA-256、guard、agent/master暗号化往復、vLLM HTTP200すべてPASS。host key非暗号化媒体警告あり。[専用guard起動unit](agent-proxy.md)を準備。現行ルール・サービス変更なし、永続unit・再起動未実施 |
| P2 専用guard起動unit成功 | 独立namespace試験PASS、active/enabled、従来guard維持、vLLM HTTP200。次は[永続proxy/relay unit準備](agent-proxy.md)。切替・再起動未実施 |
| P2 永続推論unit準備成功 | material active、暗号化credential読込・一致、OpenClaw/vLLM HTTP200。新proxy/relayはinactive、未enable。[承認付き切替スクリプト](configs/agent-pilot-cutover-inference.sh)を準備。切替・切戻し・再起動未実施 |
| P2 永続推論経路切替成功 | 事前/事後認証401/401/200・local-fast、明示承認、新3 unit active、socket enabled、vLLM/OpenClaw HTTP200。次は[runtime復旧preflight](agent-proxy.md)。切戻し・実推論・再起動未検証 |
| P2 新経路UI会話とgateway特定 | 日本語会話成功、外部通信拒否報告あり。初回preflightは正常終了済みinitializeを含め2件を数えたため停止。稼働gatewayに絞る修正版を準備。plan/apply・実機設定変更なし |
| P2 runtime復旧preflight成功 | 稼働gateway 1、loopback 17681、unless-stopped、4 unit active、変更なしplan・runtime ID一致。次は[永続dashboard forwardと再起動前退避](agent-proxy.md)。無人applyは設定せず、再起動未実施 |
| P2 永続dashboard forward成功 | plan変更0、承認・archive読取/sha256 PASS、active/enabled、loopback 18789、OpenClaw/vLLM HTTP200。applyなし。次は[初回OS再起動総合検証](agent-proxy.md)。runtime停止時は手動復旧、再起動・復元未検証 |
| P2 初回OS再起動 | 基準サービス・guard/material/proxy/relay/gateway/sandbox復旧、Qwen healthy、Open WebUI 200・relay401。dashboardはruntime-only update検出で安全停止。次は[承認付きruntime復旧](agent-proxy.md)。apply・実推論・復元未実施 |
| P2 再起動後runtime手動復旧成功 | archive照合/読取・明示承認、runtime-only update、新runtime/token存在、proxy/relay認証PASS、OpenClaw/vLLM HTTP200。次は[再起動後Mac接続・実推論](agent-proxy.md)。履歴保持、archive復元、自動再接続未検証 |
| P2 再起動後Mac接続・実推論成功 | Open WebUI画面・OpenClaw日本語会話・再起動前会話履歴保持を実機報告で確認。次は[Mac SSH自動再接続preflight](agent-proxy.md)。全ファイル保持・archive復元・自動再接続・隔離回帰未検証 |
| P2 Mac SSH自動再接続・正式移行 | 専用鍵、host key固定、別portのSIGTERM再接続PASS、Bitwardenバックアップ照合、Git管理外の鍵、正式job running・loopback 18080/18789・HTTP200。次は[Mac再起動後確認](agent-proxy.md)。旧鍵整理・ログイン後自動起動未検証 |
| P2 Mac再起動後の自動接続成功 | 正式job running・新PID・loopback 18080/18789・両HTTP200。ログイン時自動起動PASS。次は[旧秘密鍵の整理](agent-proxy.md)。正式版の強制終了・実ネットワーク断の回復、旧鍵整理は未検証 |
| P2 旧鍵整理・現行隔離/Native Tool Calling回帰 | 旧鍵不存在PASS・Mac両HTTP200。host marker/socket不可視、host alias ENOTFOUND、bridge両API EACCES、別途health200。常駐relay経由の実モデルfunction選択・合成結果利用PASS。次は[現行OpenClawファイル読み取り回帰](agent-proxy.md)。全隔離・実ツール回帰は未検証 |
| P2 現行OpenClawファイル読み取り回帰 | 最新runtime、Fabric/Agent succeeded、非機密marker完全一致、実機PASS。次は[P3 MCP接続準備](roadmap.md)。特定tool trace・全隔離・外部連携は未検証 |

| P3 MCP事前確認 | 実機7 unit active、基準health 200/200/200・relay401、MemAvailable 16 GiB・Swap 581 MiB、sandbox exec PASS・非root・Node.js 26.14.0・Python 3.14.10、Gateway Python 3.15.3。固定版MCP仕様照合、標準ライブラリ合成stdio案を準備（後続再検査で7項目PASS・初期化前拒否FAIL、以前の8項目PASS記載を訂正）。次は[別sandbox候補plan](mcp.md)。実機MCP/plan/apply未実施、現行サービス変更なし |
| P3 MCP追加候補plan失敗・基準維持 | 退避PASS、既存前後plan変更0件・complete=true・runtime ID一致、候補のみexit 1・原因未取得。applyなし、3サービスHTTP200、MemAvailable 16 GiB・Swap 581 MiB、vmstat後続4区間si/so 0。提示コード再検査で7項目PASS・初期化前拒否FAIL。次は[保存済みplanエラー確認](mcp.md) |
| P3 MCP候補plan失敗原因特定 | 保存済みJSONの読み取りでOpenTofu postcondition failed、固定版OpenClaw adapterのper-server MCP tool-filter非対応・localprobe.allowed_tools拒否を確認。descriptorも照合。次はallowed_toolsだけを除く別候補再plan、合成サーバー自体の単一tool制限を利用。編集模擬6件PASS。実機再plan・apply・サービス変更なし |
| P3 MCP修正版plan成功 | filterのみ除去、3件create限定・complete=true・deferred/unverified/warnings 0、既存前後plan変更0・runtime ID一致、3サービス200/relay401・MemAvailable 16 GiB・Swap 581 MiB。applyなし。改良stdio 15項目、候補差分1+拒否6、plan 1+拒否4、Argon2id照合2項目ローカルPASS。次は[改良候補準備・実機照合](mcp.md)。短時間pilotの切戻し方針は候補、承認・実機実行未実施 |
| P3 改良stdio実機自己試験成功・credential特定で安全停止 | SHA-256/候補編集/15項目自己試験PASS、登録特定で停止、digest照合/新規退避/plan/applyなし。固定版server型付き参照に合わせて読取処理を修正、合成state回帰17項目・MCP15項目ローカルPASS。次は[修正版の実機照合・改良候補plan](mcp.md)（未実施） |
| P3 改良MCP候補の実機plan成功 | SHA-256/候補編集/15項目自己試験/型付きserver/credential digest前後一致/設定・state退避PASS。候補3 createのみ・全plan complete=true、deferred/unverified/warnings 0、元YAML前後変更0・既存runtime ID一致。3サービス200・relay401、MemAvailable 15 GiB・Swap 581 MiB。applyなし。次は[最新データ退避・明示承認](mcp.md)。一時バックアップスクリプト構文・合成11ケースPASS、実機未実施 |
| P3 最新assistantデータ退避成功 | スクリプトSHA-256、保存済みplan、credential digest前後、services/guard、3サービスHTTP200、proxy/relay認証・local-fast、設定/state不変PASS。archive exit 0・111 entries・5,918,720 bytes・読取/SHA-256 PASS。MemAvailable 16 GiB・Swap 581 MiB・SSD空き3.3 TiB。plan/applyなし、復元・アプリ整合性未検証。次は[明示承認・短時間MCP実機試験](mcp.md) |
| P3 一時MCP実機試験を承認 | ユーザーがmcppilot一時追加・実MCP試験・限定削除とdashboard安全停止/apply再planの残存リスクを了承。既存assistant置換・モデル変更・network緩和は対象外。追加専用一時スクリプト構文・ローカル20項目PASS（結果判定12・模擬workflow8）、前12/後8 GiBの暫定閾値、異常時停止・自動retry/削除なし。実機applyは未実施 |
| P3 mcppilot一時追加成功 | fresh backup/plan/credential・guard/health PASS、apply exit 0/succeeded・3 createのみ、既存assistant runtime/コンテナID維持、candidate-after変更0、認証/catalog PASS。MemAvailable 15.98→14.50 GiB、Swap 581 MiB、vmstat後続4区間si/so 0。次は[実MCP試験](mcp.md)（未実施、試験スクリプト合成20ケースPASS）。限定削除未実施、試験中は再起動/dashboard再起動を避ける |
| P3 実MCP回答照合成功・事後確認停止 | invoke exit 0、Fabric/Agent succeeded、marker一致、unavailable報告なし。native trace前後0ファイル、事後credential/guard/3サービス200、Proxy catalog FAIL（正規キーHTTPコード未取得）、Relay/メモリ/コンテナID事後確認未到達。次は[読み取り診断](mcp.md)（一時state探索・HTTPコード、ローカル22ケースPASS、実機未実施）。再invoke/applyなし、限定削除未実施 |
| P3 既存推論経路再確認成功・限定削除準備 | 保存済みmarker一致、credential/guard/3サービス200、Proxy/Relay 401/401/200・local-fast、state/config/container ID不変。前回catalog失敗再現せず原因不明、native trace 0ファイル・未確認。MemAvailable 14 GiB/Swap 581 MiB。再invoke/plan/applyなし。次は[限定削除](mcp.md)（一時スクリプト構文・判定25件PASS、実機未実施） |
| P3 mcppilot限定削除成功・一時試験終了 | 直前archive 111 entries/5,949,440 bytes・読取/SHA-256、remove-plan/apply exit 0・succeeded・delete 3件のみ、既存managed/runtime/コンテナID維持・pilot対のみ消失、元YAML変更0・credential/guard/health/認証/catalog PASS。MemAvailable 14.89→15.90 GiB・Swap 581 MiB・vmstat後続4区間si/so 0。native trace/実restore/ブラウザ会話回帰未確認。次は[検索専用MCP設計](mcp.md)・非検索health、実機未導入 |
| P3 既存OpenClawブラウザ回帰PASS・検索事前確認 | 過去会話表示・新規応答成功（ユーザー実機報告）、SearXNGトップHTTP200。Docker socket権限不足で稼働状態/port/image ID/digestの再取得未完了。sudoによる読取再確認へ。権限変更・外部検索なし。[詳細](mcp.md) |
| P3 SearXNG非検索事前確認完了・許可コア模擬試験 | sudo読取でrunning、127.0.0.1:8888のみ、image ID/RepoDigest記録値一致、先のHTTP200。外部検索・権限変更・image更新なし。完全一致の事前許可/一回消費/引数・結果制限/auditコアの合成14件PASS、MCP/HTTP実装・実上流・永続audit等は未検証。JSON再確認は公開検索語の外部送信承認待ち。[詳細](mcp.md) |
| P3 JSON検索再確認の限定許可取得 | `SearXNG documentation` の実機JSON API検証・外部送信をユーザー承認。固定queryのloopback GET 1回、時間/サイズ上限・集計出力・再試行なしの手順を提示。実機結果は未取得、設定変更なし、恒常検索やnetwork grantの承認ではない。[詳細](mcp.md) |
| P3 SearXNG JSON API再確認成功・検索仲介試作 | 承認済み固定query1回、curl exit 0・HTTP200・application/json・query一致・29件・unresponsive 0。MCP 2025-06-18限定ASGI/SQLite承認・audit/固定上流clientを試作、実機外オフラインunittest 35件PASS。実HTTP/native連携・実機依存/認証・network grant・service化は未検証。次は既存venvのオフライン試験。候補・試験コードはGit管理外。[詳細](mcp.md) |
| P3 検索仲介の実機オフライン試験成功・wire試験準備 | 両SHA-256一致、既存Gateway venvで35/35 PASS（1.888秒）。実機外loopback実TCP/HTTPの7判定群PASS、合成上流・一時listener/DBのみ。実機wire・OpenClaw接続・実検索・恒常化未実施。次は[wire試験](mcp.md)。一時試験コードはGit管理外 |
| P3 検索仲介の実機wire試験成功・独立service設計 | SHA-256一致、Starlette 1.10.0/httpx 0.29.0/Uvicorn 0.56.0/h11 0.16.0、7判定群PASS、一時listener閉鎖。既存サービス変更・外部検索なし。独立UID/管理者所有venv・loopback限定・独立credential/DBを候補化、Host/relayと認証付きMCP grantの整合未検証。次は[読取事前確認](mcp.md)、service未導入 |
| P3 独立service preflight成功・専用依存staging準備 | OS Python3.12.3/venv/ensurepip、主要9依存のRequires-Python整合、systemd255、14002/候補unit/user/path競合なし、MemAvailable約15 GiB/Swap581 MiB。通常ユーザーの新規一時venv・PyPI wheel限定取得・9版固定と全解決版hash lock・offline install/35+7回帰を準備（構文・合成wheel判定9件PASS）。実機stage/恒常service未実施、ユーザー実行による限定了承・恒常化は別承認。[詳細](mcp.md) |
| P3 Python3.12依存staging成功・host-only service準備 | 10 wheel取得/hash lock/offline導入・pip check・10版一致、35/35（1.305秒）・7/7 PASS、typing-extensions4.16.0追加。既存設定・実検索変更なし。候補launcherの合成4判定、unit構文verify PASS。実上流を無効化した一時serviceは未承認/未適用。次はwheel hash確認・新規専用serviceの明示承認。[詳細](mcp.md) |
| P3 独立host-only serviceの限定導入承認 | 専用user/venv/credential/新規unit作成、loopback限定一時起動・検証・停止をユーザー明示承認。既存サービス変更/firewall変更/外部検索/NemoClaw applyは範囲外。wheel hash/lock具体値の共有待ち、実機導入なし。[詳細](mcp.md) |
| P3 固定wheel照合完了・host-only導入準備 | 10件のSHA-256照合成功、全hash lock採取。承認済みの専用user/venv/credential/unit、一時起動と停止用スクリプト作成、構文・ローカル15件PASS（固定bundle10・venv2・transient2・HTTP/audit1）。実機適用未実施、既存サービス変更・firewall・実検索・NemoClaw操作なし。[詳細](mcp.md) |
| P3 host-only専用環境導入成功・bind事前試験停止 | 固定10 hash/既存事前health・credential/guard PASS、MemAvailable15.90 GiB、専用UID・offline venv/root所有化・独立暗号化credential・unit配置/verify成功、bind-check exit1。本体未起動、事後snapshotなし。systemd v255のanyは正ポートのみ、旧port0負試験の誤りを確認（実機ログ未照合）。固定port再開専用スクリプト16件PASS、実機未実施。再install/削除なし。[詳細](mcp.md) |
| P3 host-only固定port再試験停止 | 旧port0 assertion一致・専用wheel/venv/unit/credential保全・既存事前health/guard/認証PASS、MemAvailable15.83 GiB。固定port bind-recheck exit1、本体未起動・事後比較未到達。直接原因未確認、次は保存resume.log/専用probe journalの限定読取。再実行・削除・設定緩和なし。[詳細](mcp.md) |
| P3 固定port制限の強制失敗確認 | 保存ログで14003 bind成功による拒否assertionと確定、後続14002/IPv6未到達。本体loaded/inactive/static/PID0、14002非listen、cgroup2fs。旧port0原因の説明訂正、固定版BPF実装を確認。原因は未確定、PID1 Features/kernel config/関連ログを読取確認へ。設定緩和・再起動・再試行なし。[詳細](mcp.md) |
| P3 BPF設定確認・socket activation代替試作 | PID1 version/制限property・kernel BPF関連5項目y、Features省略でBPF_FRAMEWORK未確定。継承loopback FD+PrivateNetwork/AF_UNIX限定案、実seccomp併用ローカル9件PASS、候補2unit構文verify PASS。実機隔離/起動未検証、専用unit差替え/socket追加は別承認。[詳細](mcp.md) |
| P3 socket activation限定変更承認・切替準備 | 専用unit退避/差替え・socket追加・PrivateNetwork・一時起動/検証/停止の明示承認。既存venv/UID/credential再利用、旧ログ/hash照合・退避、新baseline保存、namespace/seccomp/認証/audit・両unit停止検査スクリプト。構文・切替22件＋継承FD/seccomp9件再試験PASS、実機未適用。[詳細](mcp.md) |
| P3 socket activation実機成功・限定egress試作 | -BPF_FRAMEWORKでsocket bind制限ビルド時非対応確認。専用unit差替え、loopback/UID/net namespace/seccomp/MCP拒否/audit/両unit停止・既存baseline比較PASS、MemAvailable15.95→15.89 GiB。実上流無効のhost-only完了。別UID/専用UNIX socket/独立approvalの固定egress試作9件PASS（実UDS/子seccomp・合成上流）。実機egress/実検索/恒常化未承認・未実施。[詳細](mcp.md) |
| P3 限定egress導入・公開query一回の実検索承認 | 新規別UID/専用UDS/監査DB・MCP限定一時変更・mock合格後の固定query一回と外部送信・host-only復帰を承認。導入/二段階試験/停止・復元スクリプト、追加11件＋既存9件再試験、mock/real unit構文verify PASS。実機未実施。実egress OS宛先制限・恒常化未証明。[詳細](mcp.md) |
| P3 実検索MCP経由1回成功・host-only復元・次期revision候補 | mock1件/real5件、両phase独立承認消費/各上流試行1回・監査/UDS別UID拒否・MCP隔離PASS。元unit/audit復元、全listener閉鎖、既存baseline比較PASS、MemAvailable15.95→15.83 GiB。実検索承認消費済み。固定OpenShell既定2025-11-25とbroker2025-06-18差を確認、別HCL workspace/認証MCP rule候補、revision一時コピー47件PASS。実機新revision/接続未検証、別承認。[詳細](mcp.md) |
| P3 MCP 2025-11-25候補の実機回帰成功 | 配布/元3 hash・候補hash一致、専用Python3.12.3/固定依存で35+7+5=47件PASS（合成上流、task禁止）、一時ファイル/listener閉鎖・元不変、実検索なし。新revision未配置。次はbundle/mirror/bridge/候補portの読取確認と独立HCL/schema設計。[詳細](mcp.md) |
| P3 独立HCL前提読取・offline schema準備 | bundle0.1.0/OpenTofu1.13.10（root0700）、openshell/fabric provider0.1.0 ARM64、候補bridge割当/14004非listen/独立guard名非競合、専用両unit停止、MemAvailable15 GiB。別net namespace・mirror限定・dummy HCL schema/validate用スクリプト構文/合成7件PASS。実provider検証未実施、plan/apply/既存変更なし。[詳細](mcp.md) |
| P3 offline schemaのprovider応答失敗 | 配布hash/別namespace/固定bundle・OpenTofu実行版1.13.10・mirror-only init/lock PASS、両provider getProviderSchema応答失敗で停止。固定版は127.0.0.1 TCP gRPC、lo UP/TCP未確認が有力原因（未確定）。別namespace内のみlo有効化・TCP確認後に同じスクリプトで再試験予定。plan/apply/ホスト設定変更なし。[詳細](mcp.md) |
| P3 独立HCL schema/validate実機成功 | 別namespace lo up前TCP Errno101・後PASS、固定1.13.10/両provider schema/MCP rules/custom_headers/独立ref・validate valid=True errors0 warnings0、元bundle不変/一時project削除PASS。追加CAはgateway起動時のglobal設定と確認。次は使い捨て鍵・合成のみのHTTP例外候補と独立plan承認（実検索TLS要件維持、apply/network変更未承認）。[詳細](mcp.md) |
| P3 独立live plan限定承認・準備 | 合成HTTP例外設計・既存gateway読取・独立planの承認。固定managed gatewayのlocal管理方式を実config照合する案、既存key不使用の14004合成MCP/14005模擬推論、固定owner/generationの5 create限定、元状態前後比較。構文/合成12件PASS、実機未実施。apply/guard/service/実検索は対象外。[詳細](mcp.md) |

詳細な確認値は [versions.md](versions.md) と [validation.md](validation.md)、未完了作業は [handoff.md](handoff.md) を参照。

## 追記方法

日付、対象、変更前後、理由、設定・バージョン、検証結果、残課題を記載する。複数回の試行や障害があった場合は最終結果だけでなく原因・復旧方法を記録する。実機変更とドキュメント変更を混同しない。必要に応じてGitHubのコミット、詳細文書へリンクする。秘密・個人情報は記載しない。
