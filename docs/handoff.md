# 作業引き継ぎ

最終記録日：ローカルLLM・エージェント 2026-12-13、リモートアクセス 2026-12-14（JST）。このファイルは直近の再開地点を管理する。長期的な予定は [roadmap.md](roadmap.md)、履歴は [changelog.md](changelog.md) を参照。現時点の記録と実際のホスト状態は作業開始時に照合する。

## リモートアクセスの現在地（2026-12-14）

- Remote Desktop Commander：ユーザー実機で初回認証と読み取り専用ツールの実行を確認。systemdユーザーサービス `desktop-commander.service` をenable、`Linger=yes` を確認。Node.js 26.15.0（ZeroBrew）、npm 11.21.3、Remote表示版・稼働npmパッケージ版とも0.3.6（起動ログ対応package.json）。`@latest` は維持。
- 初回サービス起動のnpm `UNABLE_TO_GET_ISSUER_CERT_LOCALLY` は `NODE_USE_SYSTEM_CA=1` と `NODE_EXTRA_CA_CERTS=/etc/ssl/certs/ca-certificates.crt` のdrop-in追加後に解消。保存済みセッション復元、Remote MCP接続、Onlineをログで確認。
- ユーザー提供の再確認でactive/enabled/Linger=yes、unitとCA設定維持、実行版確認。ChatGPTのプラグインで常駐化後Online、13:58:48 JSTに `hostname; uptime; uname -m` 実行PASS。vLLM health HTTP200、モデルID `nvidia/Qwen3.8-Flash-Next-FP4-Local` / max_model_len 65536 をRemote経由で確認。さらに同日のRemote経由vLLM chat completions単発試験で日本語応答を取得（exit 0、78.24秒、prompt 67 / completion 3072 / reasoning 859、finish_reason=length）。API推論はPASS、最終まとめは出力上限で未完。端末切断・ログアウト・OS再起動後の再接続、GUI操作、既存LLM全体の回帰は未検証。既存推論・agentのタスクと復旧手順を確認するまで再起動しない。
- 外部クライアントから一般ユーザー権限で操作できる独立経路。sandbox隔離の代替ではない。ユーザー提供のホスト側設定で許可・拒否リストを確認済みだが、最小権限と実効的な制限・ChatGPT側の承認設定は要確認。詳細な権限設定や機密ログは公開しない。詳細は [Remote Desktop Commander](remote-access/desktop-commander.md)。

### 再起動後の一括診断（2026-12-14）

読み取り専用の [診断スクリプト](../scripts/post_reboot_check.py) と [回帰テスト](../tests/test_post_reboot_check.py) を追加。Desktop Commander、Docker、vLLM、LiteLLM、Open WebUI、SearXNG、loopback listenを一括確認し、任意でNemoClaw pilot/OpenClawの状態も検査する。起動猶予内のWAITとFAIL、権限不足等のUNKNOWN、dashboard安全停止の可能性（REVIEW）を分離する。実機外で構文・模擬10件PASS。実機変更・再起動・診断実行なし。次の通常メンテナンス時は [運用手順](operations.md) に従い通常ユーザーで実行する。正規キーでのGateway疎通、実推論、外部検索、外部クライアント接続は別途検証。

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
| OpenCode | 未導入・当面保留（Macでのコーディング需要が直近ではない） |
| NemoClaw / OpenShell | CLI v0.1.0 / 0.1.10導入済み、公式checksum・attestation検証成功。gateway・sandbox稼働、承認付き再起動後復旧確認済み |
| OpenClaw | 固定digest Linux ARM64イメージ、現行sandbox・UI・日本語推論・ファイル読み取り確認済み |
| Hermes | 未導入（比較候補） |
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
- LiteLLM認証再確認（2026-12-13、ユーザー提供結果）：/v1/models はキーなし401、不正キー401、正規キー200、登録モデルlocal-fast。検査したconfig.yamlのgeneral_settings.database_urlとシェルのDATABASE_URLはいずれも有効な値なし（DB configuration: False）。全APIの認証・仮想キーの利用可否は未検証。OpenCodeのためだけのDB追加は行わない。
- Web検索の初回はモデルにツールが渡らず、グローバル・モデル・チャット設定の調整後に成功。複数検索で25ソースを収集した際にContextWindowExceededError。検索結果数3、URL取得6000文字等を対策として提案し、最終画面では同じ質問で根拠URL付き回答が生成された。適用された数値の全項目と引用事実性は別途確認する。
- LiteLLM 1.113.4、Open WebUI 0.14.0、3コンテナの稼働イメージID/RepoDigest、シェルPython 3.15.3を採取済み。[versions.md](versions.md)参照。HF snapshot候補は `b9ce18a6887e18c089fdea8509a33e63429a3300`（唯一のsnapshotとrefs/mainが一致）、稼働中revisionの確定・固定、B12X独立版、KV cache確保容量は未取得。Gateway venv Python 3.15.3はP3事前確認で採取済み。
- ZeroBrewのPodmanがdockerを隠しているため、ホストでは必ず標準の/usr/bin/dockerを使用する。現用の4 KiBカーネル、GPUドライバ、Swap設定は当面変更しない。
- 旧UIコンテナopen-webui-before-composeと1.12 GBバックアップは記録時点で退避されていた。旧新のコンテナを同じvolumeで同時起動しない。UIのセッション用秘密鍵の永続化も確認する。

## 4. 次に行うこと

### P0：基準環境の再確認と不足データの採取

- [x] サービス稼働、4ポートのlocalhost待受、vLLM healthを再確認（2026-12-13）。
- [x] LiteLLM /v1/modelsの認証付きlocal-fast確認、キーなし/不正キー拒否、検査対象のDB設定有無を再確認。[validation.md](validation.md) 参照。以前のzshのpath変数によるエラーはBash手順で回避。
- [x] SearXNG JSON APIの再確認（2026-12-13、承認済み固定公開検索語、HTTP200/application/json・query一致・29件・unresponsive engines 0）。
- [x] 稼働イメージID/RepoDigest、LiteLLM/Open WebUI版、シェルPython版を採取し [versions.md](versions.md) に記録。
- [x] Gateway venv Python 3.15.3を追加確認（2026-12-13）。
- [ ] HF稼働revision、B12X独立版を追加確認。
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

### P1：OpenCode（当面保留）

2026-12-13のユーザー判断：Macでのコーディング需要は直近ではないため、MacへのOpenCodeインストール・SSHトンネル設定・接続・検証は実施しない。OpenCode自体や将来のコーディング機能を計画から削除するものではない。準備済みの [導入手順](opencode.md) と [V2テンプレート](configs/opencode.v2.json) は再開用に保存する。導入先・固定版・認証・隔離は再開時に再確認する。現用Gatewayのマスターキーをエージェントへ配布しない。

### P2：汎用エージェント（基本推論成功・機能と隔離の検証中）

2026-12-13、NemoClaw/OpenClawから既存local-fastへの初回日本語推論成功。専用endpoint認証401/401/200、Fabric/agentともsucceeded、MemAvailable 12 GiB、Swap 5.0 GiB。現時点は非機密pilot。再apply・接続ルール再変更は不要。続くファイル読み取り試験でもFabric/agent succeeded、内容完全一致を確認。ホストへの直接アクセス試験ではテストファイル・Docker socket不可視、host aliasの内部APIはENOTFOUND、bridge vLLMはEACCES。後続の確認でhost vLLM HTTP 200、保存済みinterfaceなしを確認。dashboard変更planはcomplete=true、agent/sandbox delete-create、管理情報updateの3件のみ、deferred/unverified 0。sandboxデータ退避は96 entries、4,587,520 bytes、読み取り検証PASS。dashboard applyは明示承認後に成功、assistant/dashboard/18789、vLLM HTTP200、MemAvailable 12 GiB、Swap 5.0 GiB。現在の設定はdeployment-dashboard.yaml、現在のruntime/interfaceはboot-assets/runtime-recovery-*/recovery-apply.jsonの今回成功した結果（rotation-apply.json・dashboard-apply.jsonは履歴）。旧YAML/初回結果は履歴のみ。dashboard接続（3.24節）実機成功。Macブラウザから日本語応答確認。18789 forward停止後、token更新（3.26節）実機成功：退避PASS、承認済みstop、fabric_agent.assistant updateのみ、token変更確認、vLLM HTTP200。forwardの一時systemd管理（3.27節）実機成功：active、127.0.0.1:18789のみ待受、OpenClaw/vLLM HTTP200。新規Mac SSH背景起動はポート競合で未成立。既存経路で両UIの画面表示と新tokenでのOpenClaw会話成功を確認。既存SSH待受確認（3.29節）で単一mux、PPID=1、TTYなし、両ポートloopback限定を実機確認。Mac SSH設定はControlMaster auto、ControlPersist 1800、ServerAliveInterval 15、ServerAliveCountMax 6、両UI HTTP200。DGX現状確認（3.31節）でDocker/LiteLLM enabled、基準3コンテナ unless-stopped、nftables inactive/disabled、pilot 4 unit transient、/run tmpfs、credential 0600、guard 2ルールを実機確認。boot素材退避（3.32節）はproxy照合・guard保存・両credential暗号化往復・vLLM HTTP200すべて成功。host key非暗号化媒体警告あり。専用guard起動unit（3.33節）は独立namespace試験PASS、active/enabled、従来guard維持、vLLM HTTP200。永続proxy/relay unit準備（3.34節）はmaterial active、暗号化credential読込・一致、OpenClaw/vLLM HTTP200、staged PASS。新proxy/relay inactive、socket未enable。永続推論経路への切替（3.35節）は実機PASS：承認済み、proxy/relay 401/401/200・local-fast、新3 unit active、socket enabled、vLLM/OpenClaw HTTP200。新経路のMac OpenClaw日本語会話は実機成功、外部通信拒否報告はisolated tierと整合。runtime復旧preflightの初回はlabelで全コンテナを数えて2件となりplan前に停止。稼働gatewayと正常終了済みinitializeを確認し、修正版preflight（3.36節）は1 gateway、loopback 17681、unless-stopped、全4 unit active、plan変更なし・deferred/unverified 0・runtime ID一致で実機PASS。永続dashboard forward（3.37節）はplan変更0、承認済み、archive読取/sha256 PASS、active/enabled、127.0.0.1:18789、OpenClaw/vLLM HTTP200、実機PASS。初回OS再起動（3.38節）は基準サービス・guard/material/proxy/relay・gateway/sandbox起動、Qwen healthy、Open WebUI HTTP200、relay401、dashboard gate安全停止（plan変更1、fabric_agent.assistant updateのみ、deferred/unverified 0）を実機確認。runtime手動復旧（3.39節）は再起動前archive照合、現在のarchive読取、承認、前後のruntime-only plan/apply、新runtime・token存在、proxy/relay 401/401/200、OpenClaw/vLLM HTTP200、実機PASS。再起動後Mac接続・実推論（3.40節）はOpen WebUI画面・OpenClaw日本語会話・再起動前会話履歴保持をユーザー実機報告で確認。Mac SSH自動再接続（3.41–3.42節）は専用鍵・認証、host key固定、別port試験のSIGTERM後再接続、Bitwardenバックアップ照合、Git管理外へコピー、正式LaunchAgent running・loopback 18080/18789・HTTP200を実機確認。Mac再起動後（3.43節）も正式job running・新PID・loopback 18080/18789・HTTP200を実機確認。旧秘密鍵整理（3.44節）はcmp一致・削除承認・不存在確認・Mac両HTTP200を実機確認。現行sandbox隔離/Native Tool Calling（3.45節）はhost marker/socket不可視、host alias ENOTFOUND、bridge vLLM/LiteLLM EACCES、別途vLLM/OpenClaw HTTP200・MemAvailable 16 GiB・Swap 582 MiB。稼働relay経由の実モデルfunction選択/引数/ID付き合成結果利用が両HTTP200でPASS。現行OpenClawファイル読み取り回帰（3.46節）は最新runtimeでFabric/Agent succeeded、非機密marker完全一致、実機PASS。次は[P3 MCP接続の準備](roadmap.md)。無人applyなし。全ファイル保持、archive復元、旧token拒否、外部・別bridge隔離、特定tool traceは残作業。

P0の残項目を確認しながら、Mac向けOpenCodeを前提とせず、DGX Spark側のNemoClaw/OpenClawとOpenShellを第一候補として現行の公式手順・ARM64対応・メモリ余裕・既存Docker/CDIとの互換性を確認する。Hermesは比較候補として維持する。

2026-12-13の実機導入前確認：Linux aarch64、glibc 2.39、4 KiB、標準Docker 29.6.2、通常ユーザーのDocker socket接続はpermission denied、gh 2.106.1は未認証、NemoClaw/OpenShell/OpenClawはPATH上で未検出。MemAvailable 14 GiB、SSD空き3.3 TiB。NemoClaw v0.1.0（Agent Configs）と同梱OpenShell 0.1.10を候補とし、[導入前確認・固定版CLIの導入手順](nemoclaw.md) を整備。Docker権限や既存サービスは変更しない。

- [x] CLI導入前のOS・glibc・コマンド・Docker権限・資源確認。
- [x] 固定版CLI bundle展開、公式checksumと両ファイルのattestation検証、NemoClaw 0.1.0 / OpenShell 0.1.10のversion確認（2026-12-13）。
- [x] OpenClaw固定digest Linux ARM64イメージ取得、ネットワーク・Listen・資源確認、vLLM health 200（2026-12-13）。
- [x] 管理者専用bundleと初回plan（2026-12-13）。outcome=planned、complete=false、create 9件のみ、deferred 3件（推論キー、gateway互換性、Fabric capabilities）。既存deployment/stateを保持する。[詳細](nemoclaw.md)。
- [x] 推論専用プロキシの実機ASGI基本試験（2026-12-13）：認証・拒否・local-fast・日本語JSON・SSE形式PASS、vLLM health 200。模擬34件PASS。常駐サービス未適用。
- [x] systemd/firewall/LSMの基本読み取り確認（2026-12-13）：systemd 255、socket-proxydあり、14001/17681未使用、Landlock/AppArmor LSM一覧存在。UFW unit activeだがnft INPUT hook未検出、実効状態は未確定。
- [x] UFW実効状態inactive、IPv4/IPv6 INPUT ACCEPT・0ルール、専用nft dry-run PASS（2026-12-13）。ユーザーが第4節の専用ネットワーク変更方針を承認済み。
- [x] 第1段階（2026-12-13）：専用全拒否guard、非root proxy、FreeBind relay socket起動、実HTTPモデル一覧401/200、専用キー再planでcredential deferred解消。create 9件・変更削除0件・既知2deferred。vLLM health 200、MemAvailable 14 GiB、Swap 5.0 GiB。bridge未生成・全拒否維持。
- [x] 第2段階初回apply成功確認（2026-12-13）。保存結果succeeded、changes 9、assistant runtimeあり、errorなし、所有コンテナ稼働1・正常終了1、local bridge 1、guard全拒否維持、proxy/relay/LiteLLM active、vLLM health 200、MemAvailable 13 GiB、Swap 5.0 GiB。重複apply不要。許可未追加の原因は未確定。
- [ ] 接続専用スクリプト実機呼出し（2026-12-13）：SHA-256 OK、vLLM 200、`New container has host networking.` で許可追加前に停止。OpenShell公式固定版はSupervisor既定host・workload none。旧検査は役割分離を考慮していなかった。その後の実機診断でsandbox=none/別netns・UID 10001、Supervisor=host/UID 65534、Gateway=bridge/loopback公開・管理socketあり、sandbox/supervisorにsocket/bindなし、全コンテナ非privileged/cap_drop ALL/no-new-privileges、既存コンテナ維持、route local/lo/prefsrc 172.30.96.1、全拒否guard、vLLM 200を確認。
- 2026-12-13、ユーザーが手動でlo限定accept 1件を適用し、従来drop 1件維持を確認（双方counter 0）。一括適用手順は再実行不要。再apply不要。
- [x] ホスト内経路の認証確認（3.13節）：最初のTCP connectがタイムアウト、HTTP認証未到達。3.14節診断で直接HTTP401、中継TCP timeout、accept 0→0、drop 7→10を確認。現在の許可条件に不一致。3.15節の実機捕捉でlo InのTCP SYN 3件の送信元がホストLAN側IPv4へ変わっていることを確認。Docker MASQUERADE ruleも存在（個別適用までは未確認）。3.16節の修正を実機適用済み。lo・専用宛先・ポート・fib saddr type localのaccept 1件、従来drop残存、HTTP401、accept 6 packets/409 bytesを確認。TCP timeout解消。その後キーなし401、不正401、正規200、local-fastのみを実機確認。再apply・ルール再変更不要。
- [x] OpenClaw初回invoke（2026-12-13）：exit 0、Fabric/agent succeeded、日本語応答、MemAvailable 12 GiB、Swap 5.0 GiB。
- [x] OpenClawファイル読み取り試験（3.18節、2026-12-13）：sandboxの非機密ランダムmarkerの内容完全一致、Fabric/agent succeeded。短縮版のためhealth/free未採取。native tool ID・隔離負試験は未確認。
- [ ] ホストへの直接アクセス確認（3.19節）：実機Node.jsからhost test file/Docker socketともvisible=false、host vLLM/LiteLLM ENOTFOUND、bridge vLLM EACCES。host側health出力と終了コードは未確認。今回の経路の結果であり隔離全体は未検証。
- [x] UI導入前確認（3.20節）：host vLLM HTTP 200、保存済みinterfaceなし。
- [x] dashboard変更plan（3.21節）：元YAML/stateを退避、別候補YAMLでplan成功、complete=true、変更3件、deferred/unverified 0。applyなし。
- [x] sandboxデータ退避（3.22節）：exit 0、96 entries、4,587,520 bytes、archive validation PASS、SHA-256保存。稼働中の退避で履歴整合性・復元未保証。backup.stderr未確認。
- [x] dashboard apply（3.23節）：checksum・直前plan確認、RECREATE-PILOT承認、exit 0、succeeded、assistant runtime、dashboard 18789、vLLM 200、available 12 GiB、Swap 5.0 GiB。
- [x] dashboard接続（3.24節）：OpenShell loopback forward成功、Macブラウザで非機密日本語応答確認。
- [x] dashboardトークン更新の準備（3.25節）：18789待受なし、vLLM HTTP200。
- [x] dashboardトークン更新（3.26節）：backup PASS、承認、runtime stop、fabric_agent.assistant updateのみ、token変更確認、vLLM HTTP200。sandbox置換なし。
- [x] forwardの一時systemd管理（3.27節）：active、127.0.0.1:18789のみ、OpenClaw/vLLM HTTP200。現boot限り。
- [x] 新tokenでのUI再接続（3.28節）：既存経路からログイン・会話成功。新規背景SSHはポート競合で未成立。
- [x] 既存Mac SSH待受確認（3.29節）：同一muxが18080/18789をloopbackでListen、PPID=1、TTYなし。端末に直接所属しない。
- [x] Mac側SSH接続維持設定確認（3.30節）：auto/1800/15/6、両UI HTTP200。既存masterの起動時設定、端末終了後の継続・自動再接続は未確認。
- [x] DGX再起動復旧の現状確認（3.31節）：Docker/LiteLLM enabled、基準3コンテナ unless-stopped、pilot 4 unit transient、/run tmpfs、credential root 0600、guard 2ルール。管理gateway restart policy未採取。
- [x] boot素材退避（3.32節）：proxy/guard PASS、agent/masterの暗号化往復PASS、vLLM HTTP200。host key非暗号化媒体警告。boot-assets保存済み。
- [x] 専用guard起動unit（3.33節）：固定installer照合、独立namespace試験PASS、active/enabled、従来guard維持、vLLM HTTP200。
- [x] 永続proxy/relay unit準備（3.34節）：material active、暗号化credential読込と一致、OpenClaw/vLLM HTTP200、staged PASS。新proxy/relayはinactive、未enable。
- [x] 永続推論経路への切替（3.35節）：事前/事後401/401/200・local-fast、明示承認、新3 unit active、socket enabled、vLLM/OpenClaw HTTP200、切替PASS。
- [x] 新経路のOpenClaw UI日本語会話：実機成功、外部通信拒否報告あり。ファイル保存・全隔離は独立検証していない。
- [x] runtime復旧preflight（3.36節）：稼働gateway 1、loopback 17681、unless-stopped、4 unit active、plan変更なし・deferred/unverified 0・runtime ID一致、実機PASS。
- [x] 永続dashboard forwardと再起動前退避（3.37節）：plan変更0、承認、archive読取/sha256 PASS、active/enabled、loopback 18789、両HTTP200。applyなし。
- [x] 初回OS再起動（3.38節）：基準/guard/material/proxy/relay/gateway/sandboxの復旧、Qwen healthy、Open WebUI 200・relay401。dashboardはruntime-only update検出で安全停止。無人applyなし。
- [x] runtime手動復旧（3.39節）：再起動前archive照合、現在の退避、承認付きruntime-only apply、新runtime/token存在、proxy/relay認証PASS、OpenClaw/vLLM HTTP200。
- [x] 再起動後Mac接続・実推論（3.40節）：Open WebUI画面、OpenClaw日本語会話、以前の会話履歴保持を実機報告で確認。
- [x] Mac SSH自動再接続の構築（3.41–3.42節）：専用鍵・固定host key、別port試験の再接続PASS、Git管理外の鍵へ移行、正式job running・loopback 18080/18789・HTTP200。
- [x] Mac再起動後の自動接続確認（3.43節）：正式job running・新PID・loopback 18080/18789・両HTTP200。
- [x] 旧秘密鍵の整理（3.44節）：cmp一致、承認付き削除、旧鍵不存在PASS、Mac両HTTP200。過去露出は未確認。
- [x] 現行sandbox隔離・常駐Native Tool Calling回帰（3.45節）：host marker/socket不可視、host alias ENOTFOUND、bridge両API EACCES、別途health200、実モデルfunction往復PASS。全隔離の保証ではない。
- [x] 現行OpenClawファイル読み取り回帰（3.46節）：最新runtime ID、Fabric/Agent succeeded、非機密markerと回答完全一致、PASS。特定tool trace・外部接続・全ファイル保持・archive復元は未検証。
- [ ] 合成Tool Calling往復（2.1節）と実HTTP SSE、実bridgeの所有/interface確認、許可・隔離・通信保護の実機検証。
- [ ] Docker管理操作の権限設計、sandboxからの隔離と実機互換性確認。
- [x] 既存のlocal-fastを利用し、新規モデル・重複推論エンジンを導入せず初回推論成功。
- [ ] sandboxからGatewayへの限定経路・非管理認証・ネットワーク制御を設計する。現時点で検査対象のDB設定はない。仮想キーの利用可否や代替方式は未調査。Gatewayの設定変更・DB追加・停止が必要なら影響・バックアップ・復旧手順を提示して事前に相談する。
- [ ] エージェントの権限・隔離・ツール呼出し、既存Qwen環境のメモリ余裕と回帰検証を計画する。無制限sudo・Docker socket・認証なしvLLMへの迂回アクセスを許可しない。

### P3以降

MCP/Playwright → 高精度モデル（DeepSeek公式重みとspark-ds41f） → モデル排他管理 → 独自RAG・Deep Research。まず固定版のstdio MCPを別sandboxで非機密・読み取り専用の合成ツールに限定して試す案。現行assistantのimage/agent設定・stateを破壊しないことをplanで確認し、リソースと退避・承認を確認するまではapplyしない。[P3事前確認・stdio MCP計画](mcp.md)：2026-12-13実機PASS。7 unit active、基準3コンテナ稼働、Qwen/Open WebUI healthy、vLLM/Open WebUI/OpenClaw HTTP200・relay未認証401、MemAvailable 16 GiB、Swap 581 MiB、SSD空き3.3 TiB。sandbox exec exit 0、UID 10001、aarch64、Node.js 26.14.0、Python 3.14.10、workspace存在、mcporter未検出。候補plan実機試行：退避PASS、元YAMLの前後planともexit 0・complete=true・変更なし・deferred/unverified/warnings 0、既存runtime ID一致。追加候補のみexit 1、原因未取得。applyなし、事後3サービスHTTP200、MemAvailable 16 GiB・Swap 581 MiB、vmstatの後続4区間si/so 0。保存済みcandidate.jsonの読み取り診断で原因特定：固定版OpenClaw adapterがper-server MCP tool-filter supportを宣言しておらず、localprobe.allowed_toolsを互換性検査で拒否。修正版再plan実機PASS：filterのみ削除、mcppilotのfabric_agent/openshell_sandbox/terraform_data.agent_mcppilot create 3件のみ・complete=true・deferred/unverified/warnings 0、前後baseline変更なし・既存runtime ID一致、health 200/200/200・relay401、MemAvailable 16 GiB・Swap 581 MiB。applyなし。合成サーバー自身が単一tool/限定引数を公開・実行する場合に限る。改良stdio試作のローカル15項目・候補差分/plan制限/Argon2id照合の模擬試験PASS。実機ホストのMCP自己試験15項目・候補編集・スクリプトSHA-256照合PASS、credential registration特定で安全停止（digest照合・改良候補plan・apply未実施）。固定版のserver型付き参照を再確認し、属性直下ではなくserver.credential_envをmanaged openshell_inferenceに限定して検査する修正版を準備。ローカル合成state回帰17項目・MCP再試験15項目PASS。修正版実機PASS：SHA-256・候補編集・15項目自己試験、型付きserver参照・credential digest前後一致、設定/state退避、改良候補3 create限定、全plan complete=true・deferred/unverified/warnings 0、元YAML前後変更0・既存runtime ID一致、health 200/200/200・relay401、MemAvailable 15 GiB・Swap 581 MiB、applyなし。最新assistantデータ退避実機PASS：配布スクリプトSHA-256、保存済みplan・credential digest前後照合・services/guard・HTTP200/200/200・proxy/relay認証/local-fast・設定/state不変。archive exit 0、111 entries・5,918,720 bytes、読取・SHA-256 PASS。MemAvailable 16 GiB、Swap 581 MiB、SSD空き3.3 TiB。plan/apply・サービス変更なし。live archiveの復元・アプリケーション整合性未検証。2026-12-13、短時間mcppilot追加・実MCP試験・mcppilot限定削除の明示承認取得（dashboard安全停止・apply再planリスク了承）。追加専用一時スクリプトは構文・結果判定12件/模擬workflow8件PASS。前回backup照合・直前再退避・fresh plan 3 create・credential/guard/health/既存コンテナ維持確認、メモリ暫定閾値前12/後8 GiB。実機apply成功：直前archive 111 entries/5,918,720 bytes・3 create限定、apply exit 0/succeeded・同じ3 createのみ、既存assistant runtime/コンテナID維持、candidate-after変更0、credential/guard/health/認証/catalog PASS。MemAvailable 15.98→14.50 GiB、Swap 581 MiB、vmstat後続4区間si/so 0。初回実MCP用mcppilotを起動（後続で限定削除済み）、正本YAML・起動gate変更なし。実MCP試験：事前認証/catalog/health PASS・MemAvailable 15.07 GiB、invoke exit 0、Fabric/Agent succeeded・marker一致・MCP unavailable報告なし。native traceは前後ファイル0件で未確認。事後credential/guard/3サービスHTTP200 PASS、Proxy catalog失敗で停止。正規キーHTTPコード未表示、Relay/コンテナID/メモリ事後検査・summary未到達。keep_state未指定の一時stateと永続state限定探索の不整合、共通単一要求gateの429競合等を疑うが未確定。読み取り診断実機PASS：保存済みmarker一致、credential/guard/health 200/200/200、Proxy/Relay 401/401/200・local-fast初回確認、state/config/container ID不変、MemAvailable 14 GiB・Swap 581 MiB。前回Proxy失敗は再現せずjournal集計空のため原因不明。native traceはretained root 1、temporary/process path 0、files/prompt/paired calls 0で未確認と確定。再invoke/plan/applyなし。承認済みmcppilot限定削除の準備：追加前/現行の全managed ID比較、OpenShell管理ラベルとsandbox ID、fresh candidate変更0、最新assistant archive、元YAML fresh planのdelete 3件のみ・既存runtime維持、資格情報/guard/health、適用後に全managed IDとコンテナID、元YAML変更0再確認。一時スクリプト構文・ローカル判定25件PASS。続いて限定削除実機PASS：保存記録/managed binding/管理ラベル対・credential/guard/認証/health・candidate-before変更0、最新archive 111 entries/5,949,440 bytes読取/SHA-256 PASS、remove-plan/apply（exit 0/succeeded）同じdelete 3件のみ、既存assistant runtime/managed ID/コンテナID維持、mcppilot対のみ削除、baseline-after変更0・deferred/unverified/warnings 0、credential/guard/3サービス200/Proxy・Relay 401/401/200・local-fast PASS。MemAvailable 14.89→15.90 GiB、Swap 581 MiB・vmstat後続4区間si/so 0。元構成復帰・一時試験終了、再推論/再起動/実restoreなし。一時試験中の再起動制約は解除済み（通常の手動runtime復旧手順は維持）。Mac既存会話表示・新規応答の回帰PASS（ユーザー実機報告）。SearXNGトップページHTTP200、初回Docker socket権限不足後sudoで読取再確認PASS：running、127.0.0.1:8888のみ、image ID/RepoDigestは記録値と一致。権限変更・image更新・外部検索なし。固定版kind: apiのREST grantとMCP allowlistが別であることを確認。検索専用仲介の許可/結果整形コアを実機外の合成上流で14件PASS（完全一致の事前許可query・一回消費・4並列で1回のみ、引数/結果上限、audit本文なし）。MCP/HTTP本体・実上流・永続audit/許可・credential/実機統合未実装。2026-12-13、公開検索語 `SearXNG documentation` のJSON API実機検証・外部送信を明示許可済み。固定queryのloopback GET 1回は実機PASS：curl exit 0、HTTP200/application/json、query一致、29件、unresponsive engines 0。承認済み試験終了。MCP 2025-06-18限定のStreamable HTTP仲介候補を試作、loopback限定ASGI・独立Bearer・単一tool・SQLite承認消費とaudit・固定上流client、実機外Python3.13.5/Starlette0.50.0/httpx0.28.1でオフライン35件PASS（ASGITransport/MockTransportのみ）。候補/テストはGit管理外、実機未導入。既存Gateway venvでのオフライン実機試験PASS（両SHA-256一致、35/35、1.888秒、asyncio debug診断あり・失敗なし）。次のloopback wire試験は実機外7判定群PASS：一時Uvicorn/合成上流のみ、認証/Host/Origin/MCP lifecycle/単一tool、未承認拒否、4並列で合成GET1回、audit ID照合、listener/app再生成・DB再open、redirect拒否/再使用不可。実機wireもSHA-256一致・7/7 PASS（Starlette 1.10.0/httpx 0.29.0/Uvicorn 0.56.0/h11 0.16.0、一時listener閉鎖）、sudo/install/外部検索なし。独立service事前確認実機PASS：OS Python3.12.3、venv/ensurepip moduleあり・主要9依存Requires-Python整合、OS側主要ライブラリ未導入。systemd255、14002未listen、候補unit/user/group/path未作成、MemAvailable約15 GiB/Swap581 MiB。OS Python3.12専用venvを候補とし、通常ユーザーが了承してPyPI wheel取得・一時venvだけ導入するstage_search_mcp_deps.pyを準備（構文・合成wheel判定9件PASS）。主要9版固定・全解決版hash lock、no-index/require-hashesによる一時導入・pip check・35+7の3.12回帰、stage保存。追加推移依存は事前未固定、取得物hashは独立署名検証ではない。実機stage PASS：配布SHA-256/3コード一致、OS Python3.12.3一時venv作成、PyPI wheel 10件（9固定版＋typing-extensions4.16.0）、hash lock/offline install・pip check・10版一致、ASGI35/35（1.305秒）・wire7/7 PASS、一時listener閉鎖。2026-12-13、専用user/venv/credential/新規systemd serviceの作成とloopback限定一時起動・検証・停止の明示承認取得。既存サービス変更、firewall変更、外部検索、NemoClaw applyは範囲外。wheel manifest再照合10件OK・lock具体値採取済み。固定10 hashとbroker/launcher/unit照合、専用UIDのPrivateNetwork一時buildでoffline venv、root所有化、独立暗号化credential、実unit verify/daemon-reload、別一時unit bind/IPv6拒否試験、host-only一時起動・MCP拒否/audit・finally停止・既存環境前後照合を行う install_search_mcp_host_only.py を準備。構文・ローカル15件PASS（初回HTTP client名衝突修正）。初回実機：固定hash/既存事前health/credential/guard、MemAvailable15.90 GiB、専用UID・offline build/root所有venv・独立暗号化credential往復・unit配置/verify/daemon-reloadまでPASS。bind-check exit1でprovision終了前に停止、本体start/MCP/audit/事後snapshot未到達。専用ファイル保全、再install禁止。systemd v255公式仕様でanyは正ポート対象、旧probeのport0拒否前提は誤り（実機直接原因は保存ログ待ち）。再開スクリプト準備：元ログの一意なRuntimeError一致時のみ、immutable files/未起動状態を照合し、固定14003拒否・14002許可・IPv6拒否→承認済み一時起動/検証/finally停止。ローカル16件PASS、実機再開は旧port-zero assertion・専用immutable files/credential/inactive/empty state・既存事前health/guard・Proxy/Relay認証PASS、MemAvailable15.83 GiB。固定port bind-recheck exit1で再停止、本体未起動・MCP/audit/事後snapshot未到達、resume marker/log保全。旧assertion一致だけではBPF強制を証明しない。保存resume.log/専用journalの実機読取で固定14003 bindが成功したため拒否assertionで停止と確定（14002許可/IPv6拒否未到達）。本体loaded/inactive/static/PID0、14002非listen、cgroup2fs確認。旧port0失敗の原因を試験方法だけに帰した説明を訂正。正ポート制限がprobeで強制されていないが原因未確定。PID1 Version255.4-1ubuntu8.19、unit制限property反映・NeedDaemonReload=no、kernel BPF関連5項目y、限定journalは旧probe起動記録。Featuresは省略されBPF_FRAMEWORK未取得、直接原因未確定。BPF_FRAMEWORKの符号は切替時に取得（診断のみ、原因確定待ちで停止しない）。代替socket activation+PrivateNetwork/AF_UNIX限定を試作：厳密な単一loopback FD受領、新規INET socket拒否を起動時確認、実上流遮断維持。実機外9件PASS（実seccompでINET作成拒否し継承FD経由MCP/audit確認）、候補2unit構文verify PASS。専用unit退避/差替え・socket追加・PrivateNetwork変更・一時起動/検証/停止の明示承認取得。switch_search_mcp_socket_only.py準備、既存UID/venv/credential再利用、旧2ログ/hash照合・旧unit退避・root-only新baseline保存、実機verify、継承FD/namespace(loのみ)/Seccomp/UID/caps/起動時INET拒否/認証/audit・finally両unit停止・事後比較。ローカル切替22件＋継承FD/seccomp9件再試験PASS。実機切替PASS：-BPF_FRAMEWORK（socket bind制限のビルド時非対応確定）、配布hash/旧証跡/専用環境・旧unit退避、実機verify、loopback/専用UID/caps/NoNewPrivs/PrivateNetwork(loのみ)/Seccomp/新規INET拒否/activation FD、MCP認証・単一tool・未承認拒否、private DB approval0/denied2/request ID、journalキー/合成query非混入、両unit停止・未enable・port閉鎖、fresh baseline前後既存環境比較PASS。MemAvailable15.95→15.89 GiB。実検索/既存service変更なし。host-only完了。次はPrivateNetwork/AF_UNIX限定を維持し専用UNIX socket/別UIDの固定検索egress仲介候補（実機外9件PASS、実UNIX socket＋子seccomp・二重Store、一回限定、合成上流のみ）。実機別UID/permission、egressプロセスのOS宛先制限、実上流/恒常化未検証。新規egress専用環境/MCP限定一時差替え・模擬成功後の公開query SearXNG documentation 一回と外部送信・試験後host-only復帰を明示承認取得。test_search_mcp_egress_pilot.py準備（追加11件＋既存9件再試験PASS、両phase unit構文verify PASS）。元host-only DB/UID/venv/credential保全、root管理UDS/別UID、mockは両service PrivateNetwork/AF_UNIX、別DBの600秒一回承認、独立拒否/permission/監査と既存比較成功後のみreal-attempt marker→egress実版/固定query一回（再試行なし）。両phase停止、mode disabled、旧host-only unit復元、新egress unit退避、証跡保持。実機egress pilot PASS：配布hash/host-only proof/元audit/専用環境、mock/real両phase別UID・UDS未許可peer拒否・MCP隔離/認証・未承認拒否、両approval消費・上流各1回・MCP request ID、mock1件/real5件。元host-only service完全復元、egress units退避・全listener閉鎖・元audit/既存fresh baseline比較PASS、MemAvailable15.95→15.83 GiB。証跡/別UID/コード/DB保全、両host-only unit停止・未enable・実上流無効。今回の一回外部送信承認消費済み、再実行なし。実egress OS宛先制限・全面AF_UNIX隔離は未証明。次は既存assistant/stateを保全する別HCL workspace候補。固定NemoClaw openshell_api.mcpは認証＋exact MCP allowlist（YAML kind:apiのfull RESTでは不可）、既定OpenShell revision2025-11-25対broker2025-06-18の不整合を確認。別revision候補を一時コピー・元hash不変で検証、ローカル35+7+5=47件PASS（task禁止、合成上流のみ）。専用Python3.12.3実機でも配布/元3 hash一致・候補hash一致、Starlette1.10.0/httpx0.29.0/Uvicorn0.56.0/h110.16.0で35/35（1.218秒）+7/7+5/5（0.133秒）=47/47 PASS、元ファイル不変・一時listener/ファイル閉鎖、外部検索なし。新revisionは一時候補のみ、現用host-onlyは2025-06-18のまま。実機読取PASS：bundle0.1.0/OpenTofu1.13.10（UID0・0700）、openshell/fabric provider0.1.0/linux_arm64同梱、manifest OpenShell項目なし（以前の0.1.10基準）、bridge IPv4割当/local route、14004非listen、検索MCP両unit inactive/static、独立nft table名非競合、MemAvailable15 GiB・swap581MiB。次はcheck_search_mcp_hcl_schema.pyでunshare --net（別namespace/loのみ）・root-only一時project/clean env・既存bundle filesystem mirrorのみ・固定版でversion/init/schema/validate。dummy endpoint/image/engine socket/credential変数名のみ、MCP exact method/toolとFabric custom_headers/独立workspace refの静的検証、元bundle不変・一時project削除。構文/合成7件PASS。実機初回は配布hash/別namespace/固定bundle、実行版1.13.10、mirror-only init/lock PASS、両provider getProviderSchema応答失敗で停止、validate/事後hash比較未到達。固定版共通providerは127.0.0.1 TCP gRPC、元unshare --netでlo存在のみ確認しUP/TCP可用性を未確認だった。lo DOWNが有力候補、直接原因未確定。実機再試験PASS：lo up前TCP Errno101、後PASS、配布hash/別namespace/固定bundle/実行版1.13.10/init/lock、両schema(MCP rules、Fabric custom_headers)、独立workspace/sandbox/provider ref、validate valid=True/errors0/warnings0、元bundle hash不変/一時project削除。lo無効による内部TCP不足の説明を強く支持。既存state/credential/gateway/host network変更なし。次は固定版additional_ca_bundleがgateway全体の起動時設定で再起動/影響sandbox stop/startが必要と確認。既存gateway保全のため合成データ・使い捨て鍵のみの短時間HTTP例外pilot設計と独立live planを明示承認取得（実検索/恒常TLS要件は維持）。過去実機Supervisor host net/lo local routeに合わせ14004別guardで全拒否→lo/local sourceのみ、Supervisor単独識別不可、独立認証/厳密Host/合成上流/別DB/PrivateNetwork維持。承認済みplan_search_mcp_standalone.py準備。固定managed Docker gatewayは既定loopback/認証不要管理API、実機保存ref/runtime configと稼働container設定照合時のみ読取、異なる認証方式なら停止。既存credentialを使わず、14004合成MCP＋14005独立合成推論fixture（未実装・別承認）を設計。別owner/generation固定、5 create-only、固定image/CPU2/4Gi/GPUなし、MCP exact allowlist・modelのみenforce REST、元SDK stateは読取のみでbackendに不使用。root-only独立project/固定mirror/clean env、version/init/validate/plan/show、既存状態/元audit前後比較。ローカル構文・合成12件PASS、実機live plan未実施。host net namespace使用のためOS egress隔離なし、外部endpoint指定なし。次は配布hash照合後に実機plan、保存plan review専用・apply禁止。既存SDK state/証跡/credentialを共有しない。apply/listener/guard作成/host network変更は承認外。別guard/socket/TLS/Host/所有権・実native client未検証、資源/ネットワーク作成・追加外部検索は別承認。自動再試行・設定緩和・再install/削除なし。IP egress/port0全面制限は未証明。host-only起動候補とunit案を準備：承認空・実上流をMockTransportで強制拒否、専用UID/credential、127.0.0.1:14002、Restart=no・未enable・資源/権限制限。launcher構文・合成4判定、ExecStart置換したsystemd257 verify PASS。実機systemd255の起動/隔離は未検証。専用venv/UID/unitとsocket配置、一時起動・隔離/MCP/監査/停止は実機PASS、両unit停止・未enable。network/guard変更・追加外部検索・既存サービス変更は範囲外。管理者所有の専用venv/静的非ログインUID、独立credential・DB、host-onlyで承認なしの試験を候補。現試作loopback Host制限と固定版HCL credential付きMCP ruleの実機互換性、単発approval/audit/session上限・恒常運用は未解決。新規user/専用venvへのoffline install/新規unit一時起動は上記限定承認内、network/外部検索は別途承認、既存サービス変更なし。追加外部検索やnetwork grantは別途承認。[次工程](mcp.md#8-次工程検索専用mcp試作済み未導入)。実検索は外部送信のため限定許可が必要、新規network grant/恒常sandboxは別途承認。試験中の予期せぬ再起動はdashboard gateが安全停止し得るためリスクを明示し、3件createの直前plan、最新archiveと承認、元YAMLでmcppilotのみdeleteの切戻し確認が必要。dashboard gateと復旧スクリプトは元YAML/stateを前提とするため、試験終了後に元構成へ戻し、永続MCP追加は運用整合性を確認するまで行わない。高精度モデルのホスト要件は未検証で、現在の4 KiBカーネルを無断で変更しない。[roadmap.md](roadmap.md) を参照する。

## 5. 引き継ぎ更新ルール

新しい作業終了時に、日付、変更したサービス、実機確認の結果、未確認点、次の一手を更新する。実機情報が取れない場合は未取得のままとし、提案を適用済みと記録しない。バージョン・技術判断・時系列履歴は対応する文書に分離し、重複した記述が古くならないようにする。
