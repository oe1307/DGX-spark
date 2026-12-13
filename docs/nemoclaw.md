# NemoClaw（P2）導入準備

2026-12-13（JST）。**NemoClaw/OpenShell CLI導入・配布元検証済み。OpenShell gateway・OpenClaw sandboxは未構築。** ユーザーの実機出力と、NemoClaw v0.1.0の固定版公式文書に基づく。MacでのOpenCodeは当面保留し、Spark側の汎用エージェントを優先する。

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

## 3. 次の作業：OpenClawイメージ取得とネットワーク確認（未実施）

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

## 4. 接続・権限設計（候補・未実施）

NemoClawの管理CLIにはDocker管理アクセスが必要。人の明示的な管理操作に限定する案を優先し、ユーザー書き込み可能なbundleをそのままroot権限で実行せず、管理者所有の検証済みbundle・専用stateなど実行環境を設計する。常時Docker権限を付与しない。OpenShell gatewayの管理コンポーネントとsandbox内のエージェント権限は区別する。

外部管理のLiteLLMはlocalhostに固定されている。v0.1.0のDocker targetはengine・networkCIDR（private /24）・port（loopback）を宣言できる。ネットワーク確認後、既存経路と重複しない専用CIDRを選ぶ。LiteLLMをLANや0.0.0.0に公開しない。第一候補は専用bridge側の限定された認証付きリバースプロキシで、管理者キーは信頼されたプロキシにのみ保持し、エージェントには独立した推論専用キーを使う。必要なAPI（GET /v1/models、POST /v1/chat/completions）、local-fast限定、streaming、入力サイズ・並列数・タイムアウト、非許可経路の拒否、接続元制限を検証する。プロキシ実装とTLS・firewall・認証方式は未確定。既存LiteLLMへのDB追加・設定変更・再起動は現時点では行わない。

managed gateway＋外部管理の推論provider（openai / openai-completions、credential.env、model=local-fast）＋単一OpenClaw sandboxを候補とする。新しいmanaged model serviceは宣言しない。隔離設定と利用可能メモリを確認し、planを先にレビューする。公式手順ではplanは推論・イメージ取得・ランタイムリソース変更を行わないが、ローカルstateを使う。applyは別工程とする。

参照：[初回デプロイ](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/get-started/first-deployment.md)、[構成スキーマ](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/schemas/nemoclaw-v1alpha1.schema.json)、[sandbox network](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/security/sandbox-network.md)。

## 5. 後続作業（未実施）

- 管理者が標準Dockerのsocketに限定した操作経路を検討する。dockerグループへの加入はroot相当の権限付与であり、無断で実施しない。socketのchmod 666、エージェントへのsocket mount、無制限sudoは禁止。OpenShellの信頼された管理コンポーネントとエージェント自身を区別する。
- 既存LiteLLM local-fastを外部管理のOpenAI Chat Completions endpointとして再利用する案を優先する。新規のmanaged vLLM/Ollama等は作らない。
- LiteLLMは127.0.0.1:4000限定。OpenShell proxyからの到達性、非管理の推論専用認証、必要な接続先だけを許可する構成を先に検証する。マスターキーをエージェントへ配布しない。検査対象のDB設定なし。必要なら専用認証プロキシとLiteLLM仮想キー等を比較し、既存Gateway変更・DB追加・再起動は事前に相談する。
- releaseと同じdigestのARM64対応OpenClaw imageを用いる。isolated network policy、最小権限、単一sandbox、CPU・メモリ上限、固有deployment UID・state directoryを検討する。OpenShellの管理コンポーネントの権限・既存Dockerとの互換性、実機のメモリ余裕を確認した後にplanをレビューし、applyを判断する。CLI導入だけではこれらは検証済みにならない。
- 日本語、Tool Calling、拒否テスト、既存サービスのhealth・free/vmstatを再確認する。MCP、Web、ブラウザ等の権限は機能ごとに追加する。

参照：[公式CLIインストール](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/get-started/install.md)、[前提条件](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/get-started/prerequisites.md)、[推論接続](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/agents-inference/inference.md)、[制約](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/resources/limits.md)、[既存環境のセキュリティ](security.md)。
