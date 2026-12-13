# NemoClaw（P2）導入準備

2026-12-13（JST）。**NemoClaw/OpenShell CLI導入・配布元検証、OpenClaw ARM64イメージ取得済み。OpenShell gateway・OpenClaw sandboxは未構築。** ユーザーの実機出力と、NemoClaw v0.1.0の固定版公式文書に基づく。MacでのOpenCodeは当面保留し、Spark側の汎用エージェントを優先する。

## 1. 導入前確認

| 項目 | 実機結果・判断 |
|---|---|
| Linux architecture / glibc | aarch64 / 2.39。Linux ARM64 CLIの配布あり、glibc 2.35以上の要件を満たす |
| Page size | 4096 bytes。変更しない |
| Docker | 29.6.2、ZeroBrewのdocker（Podman）がPATHで先行。標準 /usr/bin/docker を指定 |
| 標準Docker socket | 一般ユーザーから unix:///var/run/docker.sock への接続はpermission denied。既存のsudoによる操作実績あり。権限・daemon設定は変更しない |
| gh | 2.106.1（ZeroBrew経由）、未認証 |
| node / npm | PATH上にあり（バージョン未確認）。固定CLI bundleのため追加・更新しない |
| nemoclaw / openshell / openclaw | PATH上で未検出 |
| メモリ / Swap | MemAvailable 14 GiB、Swap使用5.0 GiB。新規エージェントのピーク使用量は未確認 |
| ディスク | ルートFS空き3.3 TiB、使用率6% |

CLIの配布要件を満たすことと、OpenShell sandbox・現用Qwenとの組合せが実機で正常に動作することは別。稼働済みの推論、Gateway、UI、検索、カーネル、Docker、Swapを維持する。既存サービス停止、別モデル取得・起動、Docker権限の変更は行わない。

## 2. 固定版CLIのインストール（実行済み）

[NemoClaw v0.1.0](https://github.com/NVIDIA/NemoClaw/releases/tag/v0.1.0)（2026-12-04 UTC公開、2026-12-13確認）。Agent ConfigsのYAMLとplan/apply方式を使う。旧v0の一括インストーラーは使わない。Linux ARM64 bundleにはOpenShell 0.1.10とOpenTofu等が同梱される。bundle全体を保全する。

公式 [install.md](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/get-started/install.md) に従い、管理者が信頼できるSparkの通常ユーザーシェルでGitHub CLIの認証を行う。Git認証設定の変更は不要。認証コード・トークンを共有しない。エージェントにはghの認証情報を渡さない。

~~~bash
gh auth login --hostname github.com --web
gh auth status --hostname github.com
~~~

以下は実行済みの新規専用ディレクトリへの取得・展開手順。再実行は不要。チェックサム、公式releaseの固定値、GitHub attestationのいずれかが不一致・失敗の場合は停止し、未検証のまま実行しない。sudoやシェルの永続PATH変更は不要。

~~~bash
/bin/bash <<'BASH'
set -eu
umask 077
test "$(uname -m)" = aarch64

TAG=v0.1.0
PLATFORM=linux_arm64
ARCHIVE="nemoclaw-$TAG-$PLATFORM.tar.gz"
RELEASE="https://github.com/NVIDIA/NemoClaw/releases/download/$TAG"
BASE="$HOME/.local/opt/nemoclaw"
INSTALL="$BASE/$TAG"
mkdir -p "$BASE"
if [ -e "$INSTALL" ] || [ -L "$INSTALL" ]; then
  echo "Installation directory already exists; stop."
  exit 1
fi
DOWNLOAD=$(mktemp -d "$BASE/download-$TAG-XXXXXX")
cd "$DOWNLOAD"

/usr/bin/curl -fLO "$RELEASE/$ARCHIVE"
/usr/bin/curl -fLO "$RELEASE/SHA256SUMS"
CHECKSUM=$(awk -v asset="$ARCHIVE" \
  '$2 == asset { print; count++ } END { if (count != 1) exit 1 }' SHA256SUMS)
printf '%s\n' "$CHECKSUM" | sha256sum -c -
printf '%s  %s\n' \
  e402418bd8e477bbba66480dc35fd8d55d4427aae2bded62667172101c270bf0 \
  "$ARCHIVE" | sha256sum -c -
gh attestation verify SHA256SUMS --repo NVIDIA/NemoClaw
gh attestation verify "$ARCHIVE" --repo NVIDIA/NemoClaw

mkdir "$INSTALL"
tar -xzf "$ARCHIVE" -C "$INSTALL"
export NEMOCLAW_DISABLE_TELEMETRY=1
"$INSTALL/dist/$PLATFORM/bin/nemoclaw" --version
"$INSTALL/dist/$PLATFORM/libexec/openshell" --version
BASH
~~~

期待：nemoclaw 0.1.0、openshell 0.1.10。バージョン表示と検証結果を記録する。ファイル展開のみでGateway・sandbox・モデルを作らない。認証が検証目的のみで不要になった場合は、管理者がGitHub CLIからログアウトしてよい。

実機結果（2026-12-13、ユーザー提供）：150 MiBのLinux ARM64アーカイブ取得、SHA256SUMS照合・固定SHA-256照合ともOK。SHA256SUMSとアーカイブ双方についてGitHub attestation検証成功（SLSA provenance v1、source NVIDIA/NemoClaw、build workflow release.yml@refs/tags/v0.1.0、signer workflow release-attest.yml@refs/tags/v0.1.0）。SHA256SUMSのSHA-256は cd6280f26f36eaf699b8ab05ed6497f347059eec16dde1f94aeabd6e5d086d0e。バージョン出力は nemoclaw 0.1.0 / openshell 0.1.10。配置先は上記の専用ディレクトリ。Docker権限や既存サービス設定は変更していない。CLIにPATHが通ったことやテレメトリ設定の永続化は意味しない。

## 3. OpenClawイメージ取得とネットワーク確認（実施済み）

[同じv0.1.0リリース](https://github.com/NVIDIA/NemoClaw/releases/tag/v0.1.0)が指定するOpenClawイメージをdigestで取得する。通常ユーザーが標準Docker socketにアクセスできないため、人がsudoを用いて取得・確認する。Dockerグループへの加入やsocket権限変更は行わない。イメージ取得はコンテナ起動ではない。既存コンテナの停止・再作成・削除、モデルのダウンロードは不要。

~~~bash
/bin/bash <<'BASH'
set -eu
IMAGE='ghcr.io/nvidia/nemoclaw/v1/openclaw@sha256:7f075e75b59e49120cc3fbb4cefbb8c6b4d70bf2d71f8693bbce4006119b4b6a'
SOCKET='unix:///var/run/docker.sock'
d() { sudo /usr/bin/docker --host "$SOCKET" "$@"; }

d pull --platform linux/arm64 "$IMAGE"
d image inspect "$IMAGE" \
  --format 'OS={{.Os}} Arch={{.Architecture}} Size={{.Size}} Digests={{json .RepoDigests}}'

echo '=== Docker networks ==='
for net in $(d network ls -q); do
  d network inspect "$net" \
    --format '{{.Name}} {{range .IPAM.Config}}{{.Subnet}} gateway={{.Gateway}} {{end}}'
done
echo '=== IPv4 routes (review before sharing) ==='
/usr/sbin/ip -4 route show table main
echo '=== Listening ports ==='
ss -lnt
echo '=== Resources ==='
free -h
df -h /
echo '=== Existing inference ==='
/usr/bin/curl -fsS --max-time 10 -o /dev/null \
  -w 'vLLM HTTP %{http_code}\n' http://127.0.0.1:8000/health
BASH
~~~

イメージのOS/Archがlinux/arm64であり、既存vLLMがHTTP 200であることを確認する。ネットワーク・Listen情報には実機固有アドレスが含まれ得るため、必要なサブネット・ポートだけを共有し公開リポジトリへ生の出力を記録しない。

実機結果（2026-12-13）：指定digestの取得成功、OS=linux、Arch=arm64、Size=700445724 bytes。既存Docker bridgeは172.17.0.0/16、SearXNG bridgeは172.18.0.0/16。提示されたmain routing table・Listenの範囲で後述の候補CIDR/ポートと競合なし。MemAvailable 14 GiB、Swap 5.0 GiB、SSD空き3.3 TiB（使用201 GiB）、既存vLLM /health HTTP 200。実機固有のLANアドレスや全Listen出力は記録しない。OpenClawのコンテナは未起動。

## 4. 接続・権限設計（候補・未実施）

NemoClawの管理CLIにはDocker管理アクセスが必要。人の明示的な管理操作に限定する案を優先し、ユーザー書き込み可能なbundleをそのままroot権限で実行せず、管理者所有の検証済みbundle・専用stateなど実行環境を設計する。常時Docker権限を付与しない。OpenShell gatewayの管理コンポーネントとsandbox内のエージェント権限は区別する。

外部管理のLiteLLMはlocalhostに固定されている。v0.1.0のDocker targetはengine・networkCIDR（private /24）・port（loopback）を宣言できる。ネットワーク確認後、既存経路と重複しない専用CIDRを選ぶ。LiteLLMをLANや0.0.0.0に公開しない。第一候補は専用bridge側の限定された認証付きリバースプロキシで、管理者キーは信頼されたプロキシにのみ保持し、エージェントには独立した推論専用キーを使う。必要なAPI（GET /v1/models、POST /v1/chat/completions）、local-fast限定、streaming、入力サイズ・並列数・タイムアウト、非許可経路の拒否、接続元制限を検証する。プロキシ実装とTLS・firewall・認証方式は未確定。既存LiteLLMへのDB追加・設定変更・再起動は現時点では行わない。

managed gateway＋外部管理の推論provider（openai / openai-completions、credential.env、model=local-fast）＋単一OpenClaw sandboxを候補とする。新しいmanaged model serviceは宣言しない。隔離設定と利用可能メモリを確認し、planを先にレビューする。公式手順ではplanは推論・イメージ取得・ランタイムリソース変更を行わないが、ローカルstateを使う。applyは別工程とする。

参照：[初回デプロイ](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/get-started/first-deployment.md)、[構成スキーマ](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/schemas/nemoclaw-v1alpha1.schema.json)、[sandbox network](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/security/sandbox-network.md)。

## 5. 初回planのみ実行（実施済み）

| 項目 | 初回候補 |
|---|---|
| Managed Docker networkCIDR | 172.30.96.0/24（提示されたmain route・Dockerネットワークと競合なし。planで再確認） |
| Managed gateway port | 17681、loopback |
| 外部推論 endpoint | http://172.30.96.1:14001/v1（将来の認証付きプロキシの候補、未稼働） |
| Model | local-fast、openai-completions |
| Sandbox | OpenClaw 1個、cpu "2"、memory "4Gi"、GPUなし |
| Network | isolated、追加grant・MCP・service exposureなし |
| Agent output | maxTokens 4096（初回の暫定値、adapterの対応はplanで確認） |

bridge IPは候補であり作成前には存在しない。isolatedの標準はLandlock best_effortのため、実際の隔離を確認するまで機密・外部連携・実タスクを扱わない。HTTPはplanのみの仮設定で、実キーを渡さない。本運用のプロキシ接続・認証・通信保護は未設計。4 GiBはsandboxのみの上限であり、gateway等の消費は別。既存4サービスを維持する。

管理者による一回のplanのため、先に検証した公式アーカイブをroot専用の新規領域にコピーし、固定digestを再照合した後に展開する。通常ユーザー所有の実行ファイル・設定をrootで直接実行しない。dockerグループの加入・socket chmod・sudoers変更はしない。環境変数の引継ぎを避け、管理用のstateとbundleを同一の専用領域に保管する。ネットワーク作成・コンテナ起動・applyは行わない。planはローカルstateを作り得る。

~~~bash
/bin/bash <<'BASH'
set -eu
ARCHIVE=$(find "$HOME/.local/opt/nemoclaw" -maxdepth 2 -type f \
  -name 'nemoclaw-v0.1.0-linux_arm64.tar.gz' -print -quit)
test -n "$ARCHIVE"

sudo /usr/bin/env -i HOME=/root PATH=/usr/sbin:/usr/bin:/sbin:/bin \
  NEMOCLAW_DISABLE_TELEMETRY=1 /bin/bash -s -- "$ARCHIVE" <<'ROOT'
set -eu
umask 077

WORK=$(mktemp -d /var/lib/local-ai-nemoclaw-pilot.XXXXXXXX)
printf 'Pilot directory: %s\n' "$WORK"
cd "$WORK"
install -m 0600 -- "$1" bundle.tar.gz
printf '%s  %s\n' \
  e402418bd8e477bbba66480dc35fd8d55d4427aae2bded62667172101c270bf0 \
  bundle.tar.gz | sha256sum -c -
tar --no-same-owner --no-same-permissions -xzf bundle.tar.gz
NC="$WORK/dist/linux_arm64/bin/nemoclaw"
"$NC" --version

DEPLOY_UID=$(cat /proc/sys/kernel/random/uuid)

cat > deployment.yaml <<YAML
apiVersion: nemoclaw.nvidia.com/v1alpha1
kind: NemoClawConfig
metadata:
  name: local-ai-pilot
  uid: $DEPLOY_UID
spec:
  gateway:
    management: managed
    target:
      docker:
        engine: unix:///var/run/docker.sock
        networkCIDR: 172.30.96.0/24
        port: 17681
  inferenceProviders:
    local:
      provider: openai
      api: openai-completions
      endpoint: http://172.30.96.1:14001/v1
      credential:
        env: LOCAL_AI_AGENT_KEY
  sandboxes:
    assistant:
      image:
        ref: ghcr.io/nvidia/nemoclaw/v1/openclaw@sha256:7f075e75b59e49120cc3fbb4cefbb8c6b4d70bf2d71f8693bbce4006119b4b6a
      cpu: "2"
      memory: "4Gi"
      network:
        tier: isolated
      harness:
        kind: nvidia.fabric.openclaw
      agent:
        name: primary
        inference:
          routes:
            - name: primary
              providerRef: local
              overrides:
                model: local-fast
                maxTokens: 4096
YAML

"$NC" plan --non-interactive -o json --progress off \
  --state-dir "$WORK/state" "$WORK/deployment.yaml" > plan.json

/usr/bin/python3 - <<'PY'
import json
with open("plan.json") as f:
    p = json.load(f)
keys = ("outcome", "complete", "changes", "deferred", "unverified", "warnings")
print(json.dumps({k: p[k] for k in keys if k in p}, ensure_ascii=False, indent=2))
PY
ROOT
BASH
~~~

planはgateway未作成・推論キー未設定などでcomplete:falseやdeferredとなり得る。endpointはまだ存在しないためカタログ取得も未確認。成功終了でも推論や隔離の動作確認を意味しない。エラー時は修正前に出力を確認し、専用ディレクトリとstateを保持する。plan結果に既存サービスの変更・削除がないことを確認する。未解決のdeferredやadvisoryを検討し、プロキシ設計、接続保護、rollback、ユーザーの確認が揃うまでapplyしない。planの全ログは秘密・実機情報の有無を確認してから共有する。

初回plan実機結果（2026-12-13）：公式bundle再照合OK、NemoClaw 0.1.0、outcome=planned、complete=false、create 9件（managed gateway runtime、docker image 2件、fabric agent、gateway storage、inference provider、sandbox、workspace、terraform_data）、update/delete 0件。deferred 3件：LOCAL_AI_AGENT_KEY未設定、gateway version/compute driverのprovider observation未完了、Fabric adapter capability未検証。既存サービス変更は計画されていないが、apply時の実機互換性を保証しない。管理者専用の既存WORK・deployment.yaml・stateを保持する。実機固有パスやUIDは記録しない。

## 6. 推論専用プロキシの実機基本試験（PASS）

[agent-proxy.md](agent-proxy.md) と [試作コード](configs/agent_proxy.py) を追加。模擬上流34件PASSに続き、2026-12-13のユーザー実機ログでSHA-256、ASGI経由の認証、拒否、local-fast、日本語JSON、SSE形式、vLLM health 200を確認。MemAvailable 14 GiB、Swap 5.0 GiB。実行した短縮版はTool Calling往復を含まない。同文書の3.2節のsystemd/firewall/ポート/LSM確認は実施済み。systemd 255・socket-proxydあり、候補ポート空き、Landlock/AppArmorのLSM一覧存在を確認。UFWの実効状態はinactive、IPv4/IPv6 INPUTはACCEPT・0ルール、専用遮断dry-run PASS。ユーザーが専用ネットワーク変更方針を承認済み。第1段階（同文書3.5節）は実機成功：全拒否guard、非rootプロキシとFreeBind relay active、実HTTP認証401/200、再planはcreate 9件のみ、credential deferred解消、gateway/Fabric互換性の2件のみ残る。vLLM health 200、MemAvailable 14 GiB、Swap 5.0 GiB。公式仕様上applyは推論リクエストを送らない。次は[第2段階スクリプト](configs/agent-pilot-apply.sh)（agent-proxy.md 3.7節）：遮断維持のままapplyし、成功・所有bridge等の確認後に限定許可。Bash/Python構文・合成9ケースPASS、実機未実施。2.1節の合成ツール往復は結果未共有。実OpenClaw応答・通信負試験・隔離は未検証。

2026-12-13の第2段階実機呼出し：固定スクリプトSHA-256 OK、既存initial-apply.jsonが存在するため重複apply防止で停止。今回の呼出しでapply・通信許可は実施していない。その後の読み取り診断で先行apply成功（9件、assistant runtime記録、errorなし）、所有bridge、guard全拒否、vLLM health 200、MemAvailable 13 GiB、Swap 5.0 GiBを確認。再apply不要。許可追加が未完了となった理由は未確定。次は[接続専用スクリプト](configs/agent-pilot-connect.sh)と[初回invoke](agent-proxy.md)（3.9–3.10節）。構文・合成9ケースPASS、実機限定許可・推論は未検証。元のYAML/state/結果は保持する。

2026-12-13、接続専用スクリプトはSHA-256 OK・vLLM 200の後、host networking検査で停止。固定版OpenShellのDocker driverはSupervisor既定host・workload noneであるため、全新規コンテナへのhost禁止条件は役割分離を考慮していなかった。実機のrole/namespace/権限・local routeを[agent-proxy.md 3.11節](agent-proxy.md)で診断する。初期guardの許可追加前に停止、再apply・invokeなし。実機診断でsandbox=none、Supervisor=host、Gateway=bridge、役割別権限、既存コンテナ維持、local route lo/prefsrc 172.30.96.1、全拒否guard、vLLM 200を確認。ユーザーの手動設定によりlo限定accept 1件追加・従来drop維持を確認（双方counter 0、2026-12-13）。その後のTCP timeoutは実パケットの送信元不一致に起因。3.16節の実機修正でlo・専用宛先・TCPポート・fib saddr type localのaccept、従来drop維持、キーなしHTTP 401を確認。次は[3.13節](agent-proxy.md)の認証試験と成功後の初回invoke（3.10節）。再applyなし。実際のエージェント通信と隔離の負試験は未検証。

2026-12-13：専用endpoint認証401/401/200、local-fastのみ、初回invoke exit 0、Fabric/agent succeeded、日本語応答を実機確認。MemAvailable 12 GiB、Swap 5.0 GiB。基本推論成功。続くファイル読み取り試験（3.18節）もFabric/agent succeeded、内容完全一致で実機成功。続く直接アクセス試験（3.19節）ではhost一時ファイル/Docker socket不可視、host aliasのvLLM/LiteLLMはENOTFOUND、bridge vLLMはEACCES。後続の実機確認でhost vLLM HTTP 200、保存済みinterfaceなし。dashboard変更plan（3.21節）はcomplete=true、agent/sandbox delete-create、管理情報updateの3件のみ、deferred/unverified 0。元YAML/state退避済み、applyなし。sandboxデータ退避（3.22節）成功：96 entries、4,587,520 bytes、archive validation PASS。稼働中tarの整合性・履歴復元は未保証。dashboard apply（3.23節）はchecksum・直前plan確認、RECREATE-PILOT承認後に実機成功。dashboard 18789、vLLM HTTP200、MemAvailable 12 GiB、Swap 5.0 GiB。現在の設定deployment-dashboard.yaml、runtime/interfaceはboot-assets/runtime-recovery-*/recovery-apply.jsonの今回成功した結果（旧設定・rotation-apply.json・旧apply結果は履歴）。dashboard接続（3.24節）はOpenShell loopback forwardおよびMacブラウザから日本語応答に成功。18789 forward停止後、token更新（3.26節）は実機成功。退避PASS、承認、runtime-only update、token変更、vLLM HTTP200。forwardの一時systemd管理（3.27節）実機成功：active、127.0.0.1:18789のみ、OpenClaw/vLLM HTTP200。新規Mac SSH背景起動はポート競合で未成立だが既存経路で両UIの画面表示、新tokenでのOpenClaw会話成功を確認。既存SSH待受確認（3.29節）で同一mux、PPID=1、TTYなし、両ポートloopback限定を実機確認。Mac SSH設定auto/1800/15/6、両UI HTTP200を確認。DGX現状確認（3.31節）で基準サービス起動設定済み、pilot unit transient、/run tmpfs、専用guard確認。boot素材退避（3.32節）はproxy/guard/両credential暗号化往復PASS、vLLM HTTP200。host key非暗号化媒体警告あり。専用guard起動unit（3.33節）は独立namespace試験PASS、active/enabled、guard維持、vLLM HTTP200。永続proxy/relay unit準備（3.34節）はmaterial active、OpenClaw/vLLM HTTP200、staged PASS。新unit未起動・未enable。永続推論経路への切替（3.35節）は事前/事後proxy/relay 401/401/200・local-fast、新3 unit active、socket enabled、vLLM/OpenClaw HTTP200、実機PASS。新経路のMac OpenClaw日本語会話は実機成功、外部通信拒否報告あり。初回preflightは正常終了済みinitializeを含む2件を数えて停止。修正版runtime復旧preflight（3.36節）はgateway 1・loopback 17681・unless-stopped、4 unit active、plan変更なし・deferred/unverified 0・runtime ID一致で実機PASS。永続dashboard forward（3.37節）はplan変更0、承認、archive読取/sha256 PASS、active/enabled、loopback 18789、OpenClaw/vLLM HTTP200、実機PASS。applyなし。初回OS再起動（3.38節）で基準/guard/material/proxy/relay/gateway/sandbox復旧、Qwen healthy、Open WebUI 200、relay401。dashboardは変更1件（fabric_agent.assistant update）で安全停止。runtime手動復旧（3.39節）はarchive照合/読取・承認・runtime-only plan/apply、新runtime/token存在、proxy/relay認証PASS、OpenClaw/vLLM HTTP200、実機成功。再起動後Mac接続・実推論（3.40節）はOpen WebUI画面、OpenClaw日本語会話、以前の会話履歴保持を実機報告で確認。Mac SSH自動再接続（3.41–3.42節）は専用鍵、別port試験でSIGTERM後再接続、正式LaunchAgentのloopback 18080/18789・両HTTP200を実機確認。Mac再起動後（3.43節）も正式job running・新PID・loopback 18080/18789・両HTTP200を実機確認。旧秘密鍵整理（3.44節）は削除と不存在、Mac両HTTP200を確認。現行sandbox隔離/Native Tool Calling回帰（3.45節）はhost marker/socket不可視、host alias ENOTFOUND、bridge両API EACCES、vLLM/OpenClaw HTTP200、稼働relay経由の実モデルfunction選択・合成結果利用PASS。現行OpenClawファイル読み取り回帰（3.46節）は最新runtimeでFabric/Agent succeeded・marker完全一致、実機PASS。次は[P3 MCP接続の準備](roadmap.md)。全ファイル保持、旧token拒否、実ネットワーク断の回復、特定tool trace・全隔離・外部ツール・長時間負荷は未検証。

## 7. 後続作業（未実施）

- 管理者が標準Dockerのsocketに限定した操作経路を検討する。dockerグループへの加入はroot相当の権限付与であり、無断で実施しない。socketのchmod 666、エージェントへのsocket mount、無制限sudoは禁止。OpenShellの信頼された管理コンポーネントとエージェント自身を区別する。
- 既存LiteLLM local-fastを外部管理のOpenAI Chat Completions endpointとして再利用する案を優先する。新規のmanaged vLLM/Ollama等は作らない。
- LiteLLMは127.0.0.1:4000限定。OpenShell proxyからの到達性、非管理の推論専用認証、必要な接続先だけを許可する構成を先に検証する。マスターキーをエージェントへ配布しない。検査対象のDB設定なし。必要なら専用認証プロキシとLiteLLM仮想キー等を比較し、既存Gateway変更・DB追加・再起動は事前に相談する。
- releaseと同じdigestのARM64対応OpenClaw imageを用いる。isolated network policy、最小権限、単一sandbox、CPU・メモリ上限、固有deployment UID・state directoryを検討する。OpenShellの管理コンポーネントの権限・既存Dockerとの互換性、実機のメモリ余裕を確認した後にplanをレビューし、applyを判断する。CLI導入だけではこれらは検証済みにならない。
- 日本語、Tool Calling、拒否テスト、既存サービスのhealth・free/vmstatを再確認する。MCP、Web、ブラウザ等の権限は機能ごとに追加する。

参照：[公式CLIインストール](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/get-started/install.md)、[前提条件](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/get-started/prerequisites.md)、[推論接続](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/agents-inference/inference.md)、[制約](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/resources/limits.md)、[既存環境のセキュリティ](security.md)。
