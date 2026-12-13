# NemoClaw（P2）導入準備

2026-12-13（JST）。**導入前確認済み、CLI・エージェントは未導入。** ユーザーの実機出力と、NemoClaw v0.1.0の固定版公式文書に基づく。MacでのOpenCodeは当面保留し、Spark側の汎用エージェントを優先する。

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

## 2. 固定版CLIのインストール案（未実行）

[NemoClaw v0.1.0](https://github.com/NVIDIA/NemoClaw/releases/tag/v0.1.0)（2026-12-04 UTC公開、2026-12-13確認）。Agent ConfigsのYAMLとplan/apply方式を使う。旧v0の一括インストーラーは使わない。Linux ARM64 bundleにはOpenShell 0.1.10とOpenTofu等が同梱される。bundle全体を保全する。

公式 [install.md](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/get-started/install.md) に従い、管理者が信頼できるSparkの通常ユーザーシェルでGitHub CLIの認証を行う。Git認証設定の変更は不要。認証コード・トークンを共有しない。エージェントにはghの認証情報を渡さない。

~~~bash
gh auth login --hostname github.com --web
gh auth status --hostname github.com
~~~

次は新規専用ディレクトリに取得・展開する。チェックサム、公式releaseの固定値、GitHub attestationのいずれかが不一致・失敗の場合は停止し、未検証のまま実行しない。sudoやシェルの永続PATH変更は不要。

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

## 3. 後続作業（未実施）

- 管理者が標準Dockerのsocketに限定した操作経路を検討する。dockerグループへの加入はroot相当の権限付与であり、無断で実施しない。socketのchmod 666、エージェントへのsocket mount、無制限sudoは禁止。OpenShellの信頼された管理コンポーネントとエージェント自身を区別する。
- 既存LiteLLM local-fastを外部管理のOpenAI Chat Completions endpointとして再利用する案を優先する。新規のmanaged vLLM/Ollama等は作らない。
- LiteLLMは127.0.0.1:4000限定。OpenShell proxyからの到達性、非管理の推論専用認証、必要な接続先だけを許可する構成を先に検証する。マスターキーをエージェントへ配布しない。検査対象のDB設定なし。必要なら専用認証プロキシとLiteLLM仮想キー等を比較し、既存Gateway変更・DB追加・再起動は事前に相談する。
- releaseと同じdigestのARM64対応OpenClaw imageを用いる。isolated network policy、最小権限、単一sandbox、CPU・メモリ上限、固有deployment UID・state directoryを検討する。OpenShellの管理コンポーネントの権限・既存Dockerとの互換性、実機のメモリ余裕を確認した後にplanをレビューし、applyを判断する。CLI導入だけではこれらは検証済みにならない。
- 日本語、Tool Calling、拒否テスト、既存サービスのhealth・free/vmstatを再確認する。MCP、Web、ブラウザ等の権限は機能ごとに追加する。

参照：[公式CLIインストール](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/get-started/install.md)、[前提条件](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/get-started/prerequisites.md)、[推論接続](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/agents-inference/inference.md)、[制約](https://github.com/NVIDIA/NemoClaw/blob/v0.1.0/docs/resources/limits.md)、[既存環境のセキュリティ](security.md)。
