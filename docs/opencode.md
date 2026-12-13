# OpenCode（P1）導入準備・再開用資料

2026-12-13（JST）。**当面保留・実機未適用。** ユーザーは直近でMac上のコーディング需要がないため導入を見送ると判断した。第1節の共通認証確認は実施済み。第2節以降は再開時の参考であり、現在はMacへの導入・トンネル設定・接続・検証を行わない。OpenCodeが必要になった時点で公式仕様と版、隔離、認証を再確認する。この手順はP0の現状照合と認証分離を先に行う。既存Qwen、LiteLLM、Open WebUI、SearXNGの起動設定、コンテナ、モデル、volume、カーネルを変更しない。

## 1. P0：現状と認証の確認（Sparkで実行）

まず [handoff.md](handoff.md)、[versions.md](versions.md)、[operations.md](operations.md) の採取手順を実施する。以下は追加の読み取り中心の確認。2026-12-13のP0ログでサービス稼働、メモリ、イメージID/digest等は採取済み。zshでは path がPATH連動の特殊変数なのでループ変数に使用しない。誤って上書きした場合は新規SSHセッションを開始する。管理ユーザーの信頼できるシェルで実行し、エージェントには実行させない。現行 .env が信頼できるシェル形式であることを前提とし、出力にキーや設定全体を含めない。通信先はlocalhostのみ。

~~~bash
/bin/bash <<'BASH'
(
  set +x
  cd "$HOME/local-ai/gateway" || exit 1
  set -a
  . ./.env || exit 1
  set +a
  .venv/bin/python - <<'PY'
import json
import os
import urllib.error
import urllib.request
import yaml

key = os.environ.get("LITELLM_MASTER_KEY")
if not key:
    raise SystemExit("Master key is not available; stop.")
with open("config.yaml", encoding="utf-8") as f:
    cfg = yaml.safe_load(f) or {}
db = (cfg.get("general_settings") or {}).get("database_url")
print("DB configuration indicator:", bool(db or os.environ.get("DATABASE_URL")))
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
for label, token in [("no key", None), ("invalid key", "invalid-probe"), ("configured key", key)]:
    headers = {"Authorization": "Bearer " + token} if token else {}
    request = urllib.request.Request("http://127.0.0.1:4000/v1/models", headers=headers)
    try:
        with opener.open(request, timeout=10) as response:
            print(label, response.status)
            if label == "configured key":
                data = json.load(response)
                print("local-fast present:", any(m.get("id") == "local-fast" for m in data.get("data", [])))
    except urllib.error.HTTPError as e:
        print(label, e.code)
    except (OSError, ValueError):
        print(label, "request failed")
PY
)
BASH
~~~

正規キー200・local-fastあり、キーなし/不正キー401または403を期待する。/v1/models の認証だけで推論APIの全経路の安全性を保証しない。異常なら先に原因を調べる。DBの表示は設定の手掛かりであり、DB稼働・仮想キー利用可能性を保証しない。マスターキーのみの現行テンプレートからは仮想キーの利用を断定できない。

実機再確認結果（2026-12-13、ユーザー提供）：DB configuration: False、No key 401、Invalid key 401、Valid key 200、Models: ['local-fast']。/v1/modelsの認証はPASS。検査したconfig.yamlのgeneral_settings.database_urlとシェルのDATABASE_URLに有効値なし。仮想キー発行や他APIの認証は未検証。OpenCodeのためだけにDBを追加しない。共通のエージェント認証は汎用エージェント導入時に検討する。

Sparkのメモリ・Swap、実際のdigest、HF revision、UI設定の採取は [versions.md](versions.md) に従う。クライアント候補Macは uname -sm が Darwin arm64、command -v opencode は出力なし（2026-12-13）。PATH外の既存バイナリは未確認。既存OpenCode設定・保存済みアカウント・プラグインの有無は値を出さず確認する。OS再起動は別作業とする。

## 2. 配置・セキュリティ

初回は別クライアントの専用ユーザーまたは隔離VMから、既存LiteLLMだけに接続する案を推奨する。SparkとGPU統合メモリを共有せず、SparkのDocker socket、sudo、認証なしvLLMへ直接アクセスさせない。Spark上の実行はネットワークと権限の隔離を検証してから。初回workspaceは機密のない合成データのみ。ホストの秘密、SSH agent/socket、他の資格情報をエージェントに渡さない。

管理者用のLiteLLMマスターキーをエージェントへ配布しない。現行の構成でモデル限定の非管理キーを発行できるかをP0で確認する。発行にDB追加・Gateway設定変更・再起動が必要なら既存サービスのバックアップ・影響・復旧手順を別途提示し、実施前に相談する。P1の接続実行は非管理キーが利用できるまで保留する。マスターキーでの検証は管理者が行う上記のAPI確認に限る。

信頼できるクライアント側でSSHトンネルを用意する（SSH接続先は自身の環境に置換）。

~~~bash
ssh -N -o ExitOnForwardFailure=yes \
  -L 127.0.0.1:14000:127.0.0.1:4000 USER@SPARK_HOST
~~~

トンネルは人が管理する。エージェント用の環境にSSH認証情報をコピーしない。隔離VM等を用いる場合はトンネルのloopbackがどこに属するかを確認し、必要な接続のみ許可する。直接LANや外部へGatewayを公開しない。

## 3. バージョン固定・導入候補（再開時のみ）

GitHubの [v2.5.1 release](https://github.com/anomalyco/opencode/releases/tag/v2.5.1)（2026-12-09 UTC公開、2026-12-13確認）を初回候補とする。既存のインストールを上書きせず、専用ディレクトリへ展開する。再開時はクライアントでの取得・版確認をP0の認証分離と並行して実行できるが、現在はMacへの導入を保留する。Gateway接続やエージェントによる操作は非管理キー・隔離確認後に行う。実機導入済みバージョンではない。

| 配布ファイル | GitHub release assetのSHA-256 |
|---|---|
| opencode-darwin-arm64.zip | f24bb17c7176a9064827b5098d953583aed4df89b01432ae99abfe3e6068e5ca |
| opencode-darwin-x64.zip | efc0f085c91830c1de26c9022b1e0f4e620695a66f0ff4dc6070afa0236d14a2 |
| opencode-darwin-x64-baseline.zip | 7229c7d222331360dd647ec8adb158866a53f7ee8918dfecff12e72f1ca4b437 |
| opencode-linux-arm64.tar.gz（glibc、Spark等） | 6afc1b953127381518082622e338aec53d4f11f4840d99c3123e3b8845f23372 |

例：Apple Siliconの専用クライアント。CPU/OSに適合すること、未使用のディレクトリであることを先に確認する。取得・検証・展開は管理者ではなく通常ユーザーで行う。既存バイナリやPATHは変えない。

~~~bash
(
  set -eu
  umask 077
  DEST=$(mktemp -d "$HOME/opencode-v2.5.1-XXXXXX")
  cd "$DEST"
  curl -fL --retry 2 -o opencode.zip \
    https://github.com/anomalyco/opencode/releases/download/v2.5.1/opencode-darwin-arm64.zip
  printf '%s  %s\n' f24bb17c7176a9064827b5098d953583aed4df89b01432ae99abfe3e6068e5ca opencode.zip | shasum -a 256 -c -
  unzip -l opencode.zip
  unzip -n opencode.zip
  ./opencode --version
  printf 'Installed candidate directory: %s\n' "$DEST"
)
~~~

Linux ARM64版は対応するtar.gzを取得し、同様に sha256sum -c - で照合し、tar -tzf で内容確認後に専用ディレクトリで展開する。配布アーカイブの実際の構造と実行可否は未検証。署名の独立検証ではなくGitHub release metadataとの整合性確認である。専用ユーザーのグローバル設定で自動更新を無効化する場合は update: disable をV2公式設定に従い設定する。既存ユーザーの設定を上書きしない。

## 4. V2設定と初回接続（再開時、P0・非管理キー・隔離確認後のみ）

[opencode.v2.json](configs/opencode.v2.json) はV2の公式ドキュメントをもとにした読み取り専用の初期テンプレート。JSON構文と文書上の主要キーを確認したが、v2.5.1バイナリでのschema検証・設定マージ・実行検証は未実施。V1の provider/npm/options/permission 形式と混用しない。

- provider spark だけを許可し、他のモデルへの自動フォールバックを許さない。
- Chat Completions向け互換package、APIモデルID local-fast、ツール有効、画像は未検証のためテキストのみ。
- context 65536、input 49152、output 16384（input/outputはクライアント初期案、実測に応じ調整）。推論サーバーの64K設定は変更しない。
- 初回はshell・edit・外部ディレクトリ・subagent・Webツール・MCPを禁止。読み取り・glob・grepのみ許可。
- アプリのpermission/policyはOS sandboxの代替ではない。別の設定、既存plugin、環境変数、上位policyの影響も確認し、ログのpolicy警告がないことを検証する。初期通信はGateway以外の推論先・外部ツールを許可しない。CLIのカタログ等への通信は別に確認し、機密データを扱う前に隔離側のegress制御を確認する。

信頼できる新規workspaceにのみテンプレートを opencode.json としてコピー。既存ファイルは上書きしない。初回は非機密の合成ファイル（例：src/value.txt に既知の識別文字列）を人が用意する。環境変数を設定するターミナルも専用ユーザー/VMとし、既存OpenCode共有サーバーを利用しない。非管理キーが利用可能な場合のみ以下を実行する。Bashの例。

~~~bash
export LOCAL_LLM_BASE_URL=http://127.0.0.1:14000/v1
read -rsp 'Limited LiteLLM key: ' LOCAL_LLM_API_KEY
printf '\n'
export LOCAL_LLM_API_KEY
# 固定版の実際のバイナリパスに置換
OPENCODE_BIN=/path/to/dedicated/opencode
"$OPENCODE_BIN" --version
"$OPENCODE_BIN" run --help
# --standalone をサポートすることを確認後
"$OPENCODE_BIN" run --standalone --model spark/local-fast \
  'src/value.txt をreadツールで読み、記載された識別文字列のみ回答してください。'
unset LOCAL_LLM_API_KEY
~~~

サーバーがキーを空文字列で解決していないこと、実際にlocal-fastを呼び出したこと、tool resultを利用したことを確認する。失敗しても直接vLLMやクラウドに切り替えない。キーを表示するdebug出力・生ログを共有しない。CLIの共有サーバーやremote pairingを起動しない。

## 5. 検証と段階的な権限拡大（未実施）

| 段階 | 合格条件 |
|---|---|
| 接続 | 非管理キーでlocal-fast、短い日本語応答、streamingとReasoningの扱いを確認 |
| 読み取りTool Calling | 合成ファイルを実ツールで読んだ結果を返す。未読の値を推測しただけでPASSにしない |
| 拒否 | 外部ディレクトリ、shell、編集、MCP、他providerが禁止されることを非機密の負試験で確認 |
| 編集 | 専用workspace内の合成ファイルのみ、隔離と承認を確認後にeditのhard denyを解除し、edit askを追加。対話UIで1回ずつ承認しdiffを確認 |
| テスト | 初めは人がworkspace内のテストを実行。shellを許可するのは専用sandbox・必要コマンド・egressを別途検証後。テストコードは必要不可欠でなければ最終差分に残さない |
| 実タスク | 読み取り専用のリポジトリ調査、次に許可された小規模編集・テスト・diffレビュー。READMEの扱いはAGENTS.mdに従う |
| 回帰 | Qwen health、LiteLLM local-fast、日本語、Tool Calling、Open WebUI Web検索、free/vmstatを比較 |

初回は --auto を使わず、他のユーザーやセッションへ接続しない。エージェントに管理コマンド・Git push・外部通信・秘密の読み取りを許可しない。検証後は専用workspace・設定・バイナリ・データの保存要否を確認し、プロセスを終了してSSHトンネルを閉じる。既存Sparkサービスにロールバック操作は不要（変更しない計画）。実機結果は [validation.md](validation.md)、[versions.md](versions.md)、[handoff.md](handoff.md)、[changelog.md](changelog.md) に追記する。

## 6. 参照

- [OpenCode V2 providers](https://opencode.ai/docs/providers/)
- [OpenCode V2 models](https://opencode.ai/docs/models/)
- [OpenCode V2 permissions](https://opencode.ai/docs/permissions/)
- [OpenCode V2 policies](https://opencode.ai/docs/policies/)
- [OpenCode V2 config](https://opencode.ai/docs/config/)
- [OpenCode V2 CLI](https://opencode.ai/docs/cli/commands/)
- [OpenCode V2.5.1 release](https://github.com/anomalyco/opencode/releases/tag/v2.5.1)
- [この環境のセキュリティ](security.md)
