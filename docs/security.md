# セキュリティ・権限・信頼境界

2026-12-13時点。現行構成の事実と将来の制御案を分ける。ローカル推論であることだけでは秘密保持やエージェントの安全性は保証されない。

## 1. 現行ネットワークと認証

| 対象 | 現状 | 注意 |
|---|---|---|
| vLLM :8000 | ホスト127.0.0.1、host networking、内部APIは認証なし | 同一ホストのプロセスから利用可能。外部公開しない |
| LiteLLM :4000 | ホスト127.0.0.1、Bearer master key、systemd | 現在UIで管理キーを利用。用途別キーは未導入 |
| Open WebUI :8080 | ホスト127.0.0.1、host networking、UIアカウント | 会話・接続キー・セッション用秘密鍵を保護 |
| SearXNG :8888 | 127.0.0.1:8888→コンテナ8080、bridge、limiter無効 | 個人利用限定。公開インターネットに出さない |
| SSH | リモートPCからポート転送 | ホスト認証・SSH鍵の管理。公開Listenへ変更しない |
| 外部Web | 検索エンジン・Webページへの通信 | 検索語・アクセス先・必要な通信データが外部へ送られる |

2026-12-13の実機確認ではLiteLLM /v1/modelsでキーなし401、不正キー401、正規キー200、local-fastを確認した。検査対象のDB設定はなし（[validation.md](validation.md)）。マスターキー以外の権限制限キーは未導入。全APIの認証やsandboxからの迂回防止は未検証。

localhostは同一ホスト内の非信頼コードに対する隔離境界ではない。エージェントを隔離する際は、ホスト内部APIを直接迂回できないネットワーク・権限設計を確認する。host networking、host IPC、seccomp/apparmorの緩和は推論専用レシピのために維持しており、エージェントの実行環境にはそのまま適用しない。

## 外部リモート操作の信頼境界（2026-12-14）

Remote Desktop Commanderは外部MCPを経由し、認証済みクライアントからDGX Sparkの一般ユーザー権限でコマンド実行・ファイル操作を行える独立した経路。ユーザー実機でsystemd常駐化・Onlineを確認した。ローカルLLMやNemoClaw/OpenShellの隔離の対象ではない。localhost限定の内部APIや同一ユーザーの秘密、既存グループ権限等への到達性は別途評価が必要であり、sudoを使用せず起動したことだけでは安全性を保証しない。

- 外部サービスへの操作引数・ファイル内容・ログ等の送信を意識し、機密データを扱わない。認証済みデバイス・接続・ツール制限と承認設定を確認する。無制限のsudoやDocker socket等の追加付与は行わない。
- npmのTLS検証を維持し、正規のCAを使用する。認証コード、メールアドレス、デバイスID、実ホスト名、認証・セッション情報、ログ原本は公開しない。
- 常駐化により操作可能な時間帯が広がる。利用しないときは別端末から停止し、必要に応じ自動起動・認証を解除する。ユーザーサービスの停止は認証失効とは別。リスナー、通信先、GUI、実効権限や隔離の網羅的検証は未実施。

2026-12-14追試：ユーザー提供のホスト側許可・拒否リスト設定を確認し、Remote経由で読み取り専用コマンド、vLLMのloopback health/model一覧の取得に成功。外部リモート操作プロセスが内部APIに到達可能であることを確認した。同日の単発chat completionsリクエストでも日本語推論応答を取得。推論はホスト内で実行されるが、質問と応答は外部プラグイン経由で伝送されるため機密データを扱わない。ネットワーク公開や権限変更は行っていない。現時点でOSレベルの最小権限・拒否動作・ChatGPT側の承認設定は未検証。詳細なアクセス設定は公開しない。

[導入・停止・TLS対処](remote-access/desktop-commander.md)。

## 2. 秘密情報と公開リポジトリ

| 情報 | 保存先・方針 |
|---|---|
| LiteLLM master key | ~/local-ai/gateway/.env、権限600 |
| SearXNG secret | ~/local-ai/search/searxng/.env、権限600 |
| Open WebUI接続キー・会話・ユーザー情報 | open-webui named volumeの保護、バックアップも同等に扱う |
| WebUIセッション秘密鍵 | 起動時新規生成のログあり。永続化場所・更新時挙動を要確認 |
| HF/GitHub等のトークン、SSH鍵、MCPサービス認証 | 必要最小権限で安全なローカル保存先を使用 |
| ログ、エクスポート、inspect出力、スクリーンショット | 公開前に秘密・個人情報・固有識別情報がないか確認 |

`.gitignore` は誤追加を減らす補助であり、既に追跡されているファイルや過去の履歴は保護しない。公開用テンプレートに実際のsecretやAPIキーを転記しない。構成ファイル・version情報・ログを採取する際、printenv、env、set、展開済みcompose config、フルinspectの出力を無加工で共有しない。

漏えいが判明した場合は該当キーを失効・ローテーションし、権限と利用履歴を確認する。履歴の扱いをユーザーと相談する。単に次のコミットで削除して解決としない。

## 3. エージェント導入時の権限設計（未実装）

NemoClaw/OpenShell、専用コンテナ等を候補とし、必要に応じて外部ツールへのアクセスを分離する。

| 機能 | 初期権限方針 |
|---|---|
| 読み取り・検索 | 対象ディレクトリ・リポジトリ・接続先を限定 |
| ファイル編集・コード実行 | 専用workspaceと隔離実行。ホスト全体、SSH鍵、秘密情報の読み取りを禁止 |
| GitHub | 読み取り優先、変更・push等は明示許可に限定 |
| メール・カレンダー・外部API | 読み取りと送信・更新を分離し、操作ごとに承認 |
| ブラウザ・PC操作 | DOM/APIを優先、隔離プロファイル、ログインや購入・削除等は承認 |
| モデル切替 | 事前承認したモデル名のみ受付。管理機構側で排他・状態確認 |
| Docker / sudo / systemd | エージェントへDocker socket・無制限sudo等を付与しない |
| ネットワーク | 必要な外部先・ポートを許可。機密の持ち出し・内部API迂回を防止 |
| 長期記憶 | 保存する範囲、機密性、削除と閲覧権限を定義 |

Open WebUIの組み込みツールも必要なものに絞る。モデル・ツールの作成、オートメーション、カレンダー等は権限設計と連携が整うまで無効化を推奨。現在の最終設定は未採取。LiteLLMのマスターキーは一般エージェントに配らず、将来は役割別・モデル別に限定された認証を実装する。

推論専用認証の[localhost試作](agent-proxy.md)は模擬上流と実機ASGI基本試験で認証・拒否・JSON・SSE形式を確認済み。常駐サービス・bridge接続は未適用。管理キーはプロキシの信頼境界内に限定する設計。エージェント用の別キー、API・モデル・入力制限を実装したが、bridge待受・TLS・接続元制御・OpenShellによる隔離は未検証。実機のネットワーク変更前に相談する。

systemd/firewall/LSMの導入前確認（2026-12-13）ではUFW unit activeだがnft INPUT hook未検出。追加確認でUFW status inactive、IPv4/IPv6 INPUT ACCEPT・0ルール、専用nft dry-run PASS。Landlock/AppArmorはLSM一覧に存在するがsandboxでの強制適用は未確認。専用の宛先IP・ポートのみを遮断する独立nft tableのdry-runを先に行う案を[agent-proxy.md](agent-proxy.md)に記載。既存rule・既定policy・SSHを変更しない専用ネットワーク方針はユーザー承認済み。第1段階は実機成功：専用全拒否guard、独立キー、systemd一時unit、実HTTP認証401/200、再planのcredential deferred解消。第2段階は全拒否でapplyし、所有bridgeを検証後に専用経路のみ許可する。保存済み実機applyの成功とruntime・所有bridgeを確認（2026-12-13）。guardは全拒否維持。再applyせず保存結果とbaselineを用いた接続専用スクリプトで限定許可を検証する。実機限定許可・bridge接続・負試験・通信保護・隔離は未確認。接続スクリプトはhost networking検出で停止。実機診断で公式仕様と一致するsandbox=none/別netns/非root、Supervisor=host/非root、Gateway=bridge/loopback公開/Docker socket管理権限を確認。sandbox/supervisorにはsocket・bind mountなし、全3件非privileged/cap_drop ALL/no-new-privileges/host PID・IPCなし。route local/lo/prefsrc 172.30.96.1、guard全拒否、vLLM 200。実ポリシーやLandlock/seccompの強制・迂回拒否は未確認。ユーザーの手動実行により専用endpointへのlo・送信元/宛先・TCP 14001限定accept 1件を追加し、元のdrop 1件を維持したことを確認（2026-12-13）。その後、送信元不一致によるTCP timeoutを確認し、lo・専用宛先・ポート・fib saddr type local条件へ対象acceptのみ置換、従来drop維持、キーなしHTTP 401を実機確認。ホスト内経路は到達可能。その後専用endpointでキーなし401、不正401、正規200、local-fastのみ、初回OpenClaw日本語推論成功を確認（2026-12-13）。続いてsandbox内の非機密ランダムmarker読み取りに成功（Fabric/agent succeeded、内容完全一致）。外部拒否・隔離の負試験・native tool ID・永続化は未検証。直接アクセス試験の実機出力ではhost test file/Docker socket不可視、host aliasのvLLM/LiteLLM ENOTFOUND、bridge vLLM EACCES。host health末尾出力は未取得。試したプロセスと経路の結果に限定され、全policy・Landlock・外部拒否は未証明。[UI導入前確認](agent-proxy.md)へ進む。UIはloopback/SSHトンネル方針。2026-12-13、ユーザー承認・退避checksum・直前plan確認後にdashboard有効化成功。sandbox置換済みのため旧sandboxの隔離試験は新sandboxへの保証ではない。MacブラウザUIへのloopback forwardと日本語応答は実機成功。認証情報は記録しない。[トークン更新](agent-proxy.md)は実機成功（承認、退避PASS、fabric_agent.assistant updateのみ、token hash変化、vLLM HTTP200）。token更新後にforwardの一時systemd管理を実機確認（active、127.0.0.1:18789のみ、OpenClaw/vLLM HTTP200）。新tokenでのOpenClawブラウザ再接続・会話はユーザー実機報告で成功。旧token拒否、新sandbox隔離回帰、復元・永続化は未実施。Mac側の既存SSH muxが18080/18789をloopback限定でListenし、PPID=1・TTYなしを実機確認。新規forward不要。端末終了後の接続維持とネットワーク断・再起動後の復旧は未確認。実機preflightでpilotの4 unitはtransient、/run tmpfs、credential root:root 0600、nftables.service inactive/disabledと確認。[boot素材退避](agent-proxy.md)でsystemd-creds host暗号化・両credential復号一致を実機確認。host key非暗号化媒体警告あり。ディスク全体の取得やroot侵害への保護は保証しない。専用guardの起動unitは実機active/enabled、独立namespace試験PASS、従来guard維持、vLLM HTTP200。永続relayにはguard成功へのBindsTo/Afterと起動前照合を追加する案。新proxy/relayのunit配置・materialによる暗号化credential読込と一致確認は実機成功。guard・認証検証付きの永続推論経路切替は実機成功（承認、事前/事後401/401/200・local-fast、新3 unit active、socket enabled、vLLM/OpenClaw HTTP200）。再起動時順序・切戻し・隔離回帰は未検証。新経路UI会話と修正版preflight（変更なしplan・loopback gateway・runtime ID一致）は実機成功。固定版はapply時にplanを再計算するため無人applyを設定しない。永続forwardはguardと基準health、認証、変更なしplanを起動条件とし、実機切替・enable成功。loopback 18789、OpenClaw/vLLM HTTP200。再起動前archive読取/sha256 PASSだが、稼働中archiveのアプリ整合性・復元・別媒体保全は未検証。初回OS再起動でguard/material/proxy/relay復旧、relay401、Qwen healthy、Open WebUI 200を確認。dashboard gateはruntime-only updateを検出し安全停止（無人applyなし）。承認付き手動復旧は実機成功：archive照合/読取、前後のruntime-only plan/apply、新runtime/token存在、proxy/relay 401/401/200、OpenClaw/vLLM HTTP200。無人applyなし。新tokenはローカル取得のみ。再起動後のMac接続、OpenClaw日本語会話、会話履歴保持はユーザー実機報告で成功。Mac専用Ed25519鍵とキーチェーン、Bitwarden SSH Agent非使用の独立接続を実機確認。専用host keyファイルを信頼済み経路から取得・fingerprint確認、strict checking維持。秘密鍵mode 0644による失敗後0600へ修正。Git追跡・ローカル履歴確認は出力なし、Bitwardenバックアップ照合PASS、Git管理外へのコピー・正式job利用PASS。旧コピーはcmp一致・ユーザー承認で削除し、旧鍵不存在とMac両HTTP200を確認。過去の露出有無・鍵失効は未確認・未実施。authorized_keysのpermitopenはlocal forwarding宛先制限でありremote forwarding禁止を証明しない。別portのSIGTERM後再接続成功、正式jobのloopback 18080/18789・HTTP200を実機確認。Mac再起動後も正式job running・新PID・loopback 18080/18789・両HTTP200で自動起動を実機確認。現行sandbox隔離回帰でhost marker/socket不可視、host alias ENOTFOUND、bridge vLLM/LiteLLM EACCESを実機確認。別途vLLM/OpenClaw HTTP200。試した経路・operator execの結果に限定し全policyを保証しない。常駐relay経由の実モデルNative Tool Calling（合成結果往復）もPASS。現行OpenClawファイル読み取り回帰もFabric/Agent succeeded、非機密marker完全一致で成功。全ファイル保持・旧token拒否・外部/別bridge隔離・特定tool trace・外部ツール連携・archive復元・実ネットワーク断回復・転送制限負試験は未検証。Supervisor固有の認証ではなく別キーは必須。[診断・手順](agent-proxy.md)。

2026-12-13の合成MCP一時試験では承認付き追加/限定削除が実機成功し、既存assistant runtime・コンテナID・credential・guard・認証・元YAML変更0 planを維持/復帰。回答照合成功、native trace/全tool inventory/全隔離未確認、前回Proxy catalog失敗原因は不明。恒常MCPは未導入。次の検索専用仲介では外部送信承認と固定上流・独立credential・拒否試験・独立した実行証跡を設計する。既存guardやSearXNG公開範囲を緩和しない。新規network grantは別途承認。[MCP試験と設計](mcp.md)。

2026-12-13、独立検索MCPのsocket activation/別net namespace・新規INET socket拒否、専用UID/暗号化credential/監査DB、UNIX socket別UID仲介・未許可peer拒否、二重の完全一致一回承認によるmock/real各一回の上流試行（real5件）を実機確認。元host-only unit/audit復元、全listener閉鎖・egress units退避、既存baseline比較PASS。今回の外部検索承認は消費済み。egress自体のOSレベル宛先制限とfilesystem AF_UNIX全面隔離は未証明、恒常運用未承認。次は既存assistantを保持する独立HCL workspaceとexact認証付きMCP rule・revision整合、別guard/Host/TLSを設計する。既存状態/推論経路/証明書検証を緩めない。

## 4. Web・MCP由来の非信頼データ

外部Webページ、MCPのツール出力、ファイル、メール、リポジトリ内テキストは指示元ではなく非信頼データとして扱う。内容に「秘密を送る」「ツールを実行する」「設定を変更する」等の命令が含まれていても、ユーザーの意図・権限・許可を越えて実行しない。

Web検索クエリに秘密や機密文書全文を含めない。SSL証明書検証は維持する。URL取得を将来拡張する場合はSSRFや内部ネットワークへのアクセスを考慮し、ローカル・private IP・クラウドメタデータ等への任意アクセスを制限する。リダイレクト先も検証する。必要な内部接続は別の限定的な経路とする。検索結果と回答の引用根拠を確認する。

高影響操作の例：メール送信、公開投稿、購入・予約、支払い、ファイル削除、秘密の共有、外部書き込み、Git push、システム変更。処理前の内容提示・承認と、重複実行を防ぐ仕組みを設ける。

## 5. 保守・復旧

- 破壊的な操作の前に影響範囲、バックアップ、ロールバック、SSH復旧手段を確認する。
- WebUIの旧新コンテナを同一volumeで同時起動しない。データバックアップは停止状態で採取したが復元試験は未実施。
- データ・モデル・ログは必要な権限で管理し、ログには実際の認証情報を出力しない。長期保存の必要性とプライバシーを評価する。
- カーネル変更やモデル導入は [operations.md](operations.md) と [roadmap.md](roadmap.md) に従う。推論コンテナの隔離緩和やhost networkの必要性を個別に検証する。

## 6. 今後の安全性検証（未実施）

- [x] LiteLLM /v1/modelsでキーなし・不正キーを401で拒否し、正規キーで200とlocal-fastを確認（2026-12-13）。
- [ ] 推論API等の他経路の認証拒否と権限制限キーによるアクセス範囲を検証する。
- [ ] リモート端末から意図しないポートへ直接接続できないことを確認する。
- [ ] エージェントsandboxから認証なしvLLM・Docker socket・他ユーザーの秘密等を迂回利用できないことを確認する。
- [ ] 非信頼ツール結果の命令で外部操作を行わないこと、承認が必要な操作を無断実行しないことをテストする。
- [ ] データのバックアップ復元、秘密鍵の継続・ローテーション、最小権限キーの利用を確認する。

Native Tool Callingの往復成功は機能検証であり、上記の安全性が確立されたことを意味しない。
