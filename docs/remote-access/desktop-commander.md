# Remote Desktop Commander：リモート操作とsystemd常駐化

最終確認：2026-12-14（JST）。DGX Spark（Ubuntu / ARM64）でユーザーが実行したログおよびChatGPTのRemote Desktop Commander経由の実機検証に基づく。以下は公開用に個人情報・ホスト固有値を一般化した再現手順であり、OS再起動後の再接続やGUI操作は未検証。

[全体構成](../architecture.md) | [日常運用](../operations.md) | [セキュリティ](../security.md) | [設定テンプレート](../configs/guide.md)

## 1. 目的と接続構成

ChatGPT等の認証済みクライアントからDGX Spark上でファイルの参照やコマンド実行を行うためのリモート接続。ローカルLLM（vLLM、LiteLLM、Open WebUI）とは独立した、外部サービスを経由する管理・操作経路である。ローカル推論のAPIを公開したり、既存のNemoClaw/OpenShell sandboxに接続したりする設定ではない。

```mermaid
flowchart LR
    Client["ChatGPT等の認証済みクライアント"] --- Relay["Desktop Commander Remote MCP / 外部サービス"]
    Relay ---|"DGX SparkからのTLS接続"| Remote["Remote Desktop Commander / systemd user service"]
    Remote --- Local["ローカルDesktop Commander MCP / OSユーザー権限"]
    Local --> Host["許可されたファイル参照・コマンド実行"]
```

当初のフォアグラウンド起動ではターミナルを維持する必要があった。systemdユーザーサービスとlingerを使用し、端末切断、ユーザーのログアウト、OS起動時の再接続に備える。利用中の処理がある場合は停止・再起動の前に確認する。

| 項目 | 2026-12-14の確認値 |
|---|---|
| ホスト | DGX Spark / Ubuntu / ARM64 |
| Node.js | ZeroBrew経由、26.15.0（起動ログと `node --version` で一致） |
| npm | 11.21.3（`npm --version`） |
| Node.js / npx | `~/.local/share/zerobrew/prefix/bin/` |
| npmパッケージ | `@wonderwhy-er/desktop-commander@latest`、実行版0.3.6（起動ログと対応するキャッシュ内package.json） |
| RemoteログのVersion | `0.3.6`（今回のnpmパッケージ版と一致） |
| リモート接続先 | `https://mcp.desktopcommander.app` |
| サービス | `desktop-commander.service`（systemd user、active / enabledを再確認） |
| Linger | `Linger=yes` |

## 2. 初回起動とデバイス認証

### ChatGPT側の接続先

今回使用したクライアントはChatGPTの [Remote Desktop Commanderプラグイン](https://chatgpt.com/plugins/plugin_asdk_app_6a057d268ebc81919918d37eec718425?category=featured)。このリンクは利用者が提示したものであり、DGX Spark側のRemote MCP接続先 `https://mcp.desktopcommander.app` やLinuxインストーラーとは区別する。ChatGPT側で当該プラグインを接続し、ホスト側のデバイス認証後に対象端末が利用可能になっていることを確認する。プラグインの接続画面や承認・権限設定の詳細は未採取。

### DGX Spark側の初回起動

既存の認証済みサービスがある場合は新規登録しない。一般ユーザーのターミナルで、Node.jsとnpxのパスを確認する。

```bash
command -v node
command -v npx
node --version
```

実機では公式Linuxインストーラー `curl -fsSL https://mcp.desktopcommander.app/install/remote-linux.sh | sh` で起動した。新規導入時には供給元とスクリプトの内容を確認してから実行することを推奨する（以下は確認しやすい分割例）。

```bash
installer=$(mktemp)
curl -fsSL https://mcp.desktopcommander.app/install/remote-linux.sh -o "$installer"
less "$installer"
```

内容を確認し、ダウンロードが正常終了した場合にのみ実行する。

```bash
sh "$installer"
```

表示されたデバイス認証URLを信頼できるブラウザで開き、本人のアカウントでコードを照合して認証する。コードは一時的な秘密として取り扱い、公開資料に転記しない。`Device ready`、`Status: Online` を確認。クライアントから読み取り専用の操作（例：許可されたディレクトリの一覧）で接続を確認する。

初回起動ではChromeのダウンロードと依存パッケージのdeprecated警告も表示された。警告は今回の起動を妨げなかったが、脆弱性の有無を確認したものではない。使用したインストーラー・依存関係の完全なバージョン固定や署名検証は未実施。

フォアグラウンドで実行したサービスは `Ctrl+C` で停止する。既にsystemdで実行中の場合は二重起動を避け、必要な場合のみ別のSSH/ローカル端末から停止する。認証済みの同一OSユーザーを使うことで、今回の移行時は保存済みセッションが復元された。

## 3. systemdユーザーサービスの登録

通常ユーザーとして作業する（`sudo systemctl` やrootでのDesktop Commander起動は行わない）。以下は実機で確認した構成の再現手順。Node.js/npxの実際のパスを取得する。既存unit/drop-inがある場合は内容を確認・バックアップし、新規作成コマンドで上書きしない。

```bash
mkdir -p ~/.config/systemd/user
```

新規unitの場合、同じシェルで以下を実行する。

```bash
cat > ~/.config/systemd/user/desktop-commander.service <<EOF
[Unit]
Description=Remote Desktop Commander

[Service]
Type=simple
WorkingDirectory=%h
Environment="HOME=%h"
Environment="PATH=$(dirname "$(command -v node)"):$(dirname "$(command -v npx)"):/usr/local/bin:/usr/bin:/bin"
ExecStart="$(command -v npx)" --yes @wonderwhy-er/desktop-commander@latest remote
Restart=always
RestartSec=15

[Install]
WantedBy=default.target
EOF
```

ZeroBrew環境向けの同等テンプレートは [desktop-commander.service](../configs/remote-access/desktop-commander.service)。`%h` を使用し、実際のホームディレクトリやユーザー名を埋め込んでいない。Node.jsの配置が異なる場合はPATHとExecStartを修正する。テンプレートの直接適用は未実施。

`Restart=always` と `RestartSec=15` は異常終了等の後に再起動する。`systemctl --user stop` による明示的な停止は自動再起動の対象外。`WantedBy=default.target` とenableでユーザーマネージャー起動時に開始する。`@latest` は実機再現の指定で、起動時にnpmレジストリへの通信や版の更新が発生し得る。

## 4. TLS証明書エラーの対処（初回から適用可能）

最初のsystemd起動では、通常のシェルで起動できていたにもかかわらずnpmのレジストリ接続に失敗し、再起動が繰り返された。

```text
npm error code UNABLE_TO_GET_ISSUER_CERT_LOCALLY
unable to get local issuer certificate
Main process exited, code=exited, status=1/FAILURE
```

systemdは対話シェルの環境変数を必ずしも引き継がない。実機ではUbuntuのCA証明書をNode.jsから利用するため、次の2変数を追加したところnpm取得とRemote MCP接続が成功した。どちらの変数が単独で必要だったか、証明書チェーン不一致の根本原因（プロキシの有無など）は未検証。

起動済みで失敗ループに入っている場合は、別端末から `systemctl --user stop desktop-commander.service` で一旦停止する。

```bash
test -r /etc/ssl/certs/ca-certificates.crt
mkdir -p ~/.config/systemd/user/desktop-commander.service.d

cat > ~/.config/systemd/user/desktop-commander.service.d/override.conf <<'EOF'
[Service]
Environment="NODE_USE_SYSTEM_CA=1"
Environment="NODE_EXTRA_CA_CERTS=/etc/ssl/certs/ca-certificates.crt"
EOF
```

既存のoverride.confがある場合は上書きせず該当変数を追記・調整する。[CA設定テンプレート](../configs/remote-access/desktop-commander.service.d/override.conf)も参照。CAファイルが存在しない場合や管理組織のCAが必要な場合は、正規の配布経路で確認する。TLS検証を無効化する `npm config set strict-ssl false` や `NODE_TLS_REJECT_UNAUTHORIZED=0` は使用しない。

## 5. Linger・自動起動・動作確認

サービスをログアウト後も維持し、OS起動時にユーザーマネージャーを起動するため、管理者権限でlingerを有効化する。これは対象OSユーザーの他のユーザーサービスにも影響する。

```bash
sudo loginctl enable-linger "$USER"
loginctl show-user "$USER" -p Linger
```

期待値：`Linger=yes`。unitを配置後に構文・パスの確認を行い、読み直して有効化する。

```bash
systemd-analyze --user verify "$HOME/.config/systemd/user/desktop-commander.service"
systemctl --user daemon-reload
systemctl --user enable --now desktop-commander.service
```

既にenable済みのunit/drop-inを変更した場合は `systemctl --user daemon-reload` の後、`systemctl --user restart desktop-commander.service` を実行する。

```bash
systemctl --user is-active desktop-commander.service
systemctl --user is-enabled desktop-commander.service
loginctl show-user "$USER" -p Linger
journalctl --user -u desktop-commander.service -b -n 50 --no-pager
```

期待値は `active`、`enabled`、`Linger=yes`。ただしactiveだけではnpxの取得中や再起動直後と区別できないため、最新起動時刻のログで実際の接続を確認する。

```text
Connected to Desktop Commander MCP
Connected to Remote MCP
Session restored
Channel subscribed
Device marked as online
Device ready
Desktop Commander Remote is connected
Status: Online
```

2026-12-14の実機出力ではこれらを確認。過去のTLSエラーがjournalに残っていても、修正後の新しい起動ログを確認する。`journalctl -f` での監視は `Ctrl+C` で終了してよく、systemdサービス自体は停止しない。Remoteが出力する「Keep this Terminal running / Press Ctrl+C to disconnect」は対話起動時の案内である。

### 常駐化後の接続再確認（2026-12-14）

ユーザーの実機出力で `active` / `enabled` / `Linger=yes`、`systemctl --user cat` で起動コマンドとCAの2変数を再確認した。ChatGPTのプラグインでデバイスOnlineを確認し、13:58:48 JSTに `hostname; uptime; uname -m` を実行、対象端末・aarch64・終了を確認した。設定変更・書き込みなし。常駐化後のリモートコマンド実行はPASSだが、端末やSSH/RDPを実際に切断した状態かは未確認。

同日、Remote Desktop Commander経由のホスト上のHTTPリクエストで `http://127.0.0.1:8000/health` がHTTP 200、`/v1/models` が `nvidia/Qwen3.8-Flash-Next-FP4-Local` / `max_model_len=65536` を返した。vLLMの内部APIへ到達可能であることを確認。追加のポート公開やサービス設定変更は行っていない。

### Remote経由のローカルLLM推論（2026-12-14）

ユーザー承認のもと、ChatGPTからRemote Desktop Commanderのコマンド実行を通じてホスト上のvLLM loopback APIに直接1回リクエストした。LiteLLM、Open WebUI、ローカルagentは経由していない。ネットワーク公開、実機設定変更、パッケージ導入、サービス再起動は実施していない。

再現用のリクエスト例（実行時は他の推論タスクに配慮し、非機密の質問に限定する）：

```bash
curl --noproxy '*' --max-time 180 -sS --fail-with-body \
  -H 'Content-Type: application/json' \
  --data-binary '{"model":"nvidia/Qwen3.8-Flash-Next-FP4-Local","messages":[{"role":"user","content":"量子コンパイラにおける最適化の主要な課題を説明してください。"}],"max_tokens":3072,"temperature":0.2,"stream":false}' \
  http://127.0.0.1:8000/v1/chat/completions
```

| 指標 | 実測 |
|---|---|
| コマンド終了コード | 0 |
| Remoteプロセス実行時間 | 78.24 s（サーバー内部の生成時間とは異なる） |
| prompt / completion / total tokens | 67 / 3072 / 3139 |
| reasoning tokens | 859（completionに含まれる） |
| finish_reason | length（設定したmax_tokensに到達） |
| 推論APIからの応答取得 | PASS |
| 回答の完結 | 未達：最後のまとめの途中で終了 |

Qwenは計算量、マッピング、誤差モデル、多目的最適化、NISQと誤り耐性、等価性、ゲート分解、規模拡大、動的較正、中間測定・古典制御、クロスレイヤー最適化を説明した。同じ質問に対するGPT-6.2の回答との定性的な比較では、Qwenは計算量・動的回路を詳述し、GPT-6.2は光量子計算・MBQC、時空間コストにも明示的に言及した。QwenのNP-hardに関する一般化等には問題定義に応じた留保が必要。単一質問・異なる生成条件であり、優劣や研究能力の総合ベンチマークではない。

ホスト上のloopback APIが外部リモート操作から利用可能であることを確認したもので、推論自体はローカルでも質問・生成結果は外部プラグイン経由で伝送される。機密データを送らないこと。APIの認証や隔離の回帰試験ではない。出力上限到達のため、再試行する場合は簡潔な回答指定またはリクエスト単位の上限見直しを検討する（今回、追加推論は行っていない）。

## 6. 日常運用

| 操作 | コマンド |
|---|---|
| 状態 | `systemctl --user status desktop-commander.service` |
| 起動 | `systemctl --user start desktop-commander.service` |
| 停止 | `systemctl --user stop desktop-commander.service` |
| 再起動 | `systemctl --user restart desktop-commander.service` |
| ログ監視 | `journalctl --user -u desktop-commander.service -f` |
| 現在のbootの直近ログ | `journalctl --user -u desktop-commander.service -b -n 50 --no-pager` |
| 常駐と自動起動を解除 | `systemctl --user disable --now desktop-commander.service` |

自身のリモート接続経由でサービスを停止すると、その接続も切れるため、停止・復旧は別のSSHセッションやローカル端末から行う。自動起動を解除しても認証情報の失効とは別である。利用終了時は公式管理画面やクライアント側でもデバイス認証・接続を取り消す。linger自体を無効化する場合は他のユーザーサービスへの影響を確認してから `sudo loginctl disable-linger "$USER"` を実行する。

| 操作 | 設定上の挙動 | 実機確認 |
|---|---|---|
| `journalctl -f` の終了 / ターミナルを閉じる | systemd管理下のプロセスは継続 | ログ表示とサービスの独立性はsystemdの設計、実際の端末切断試験は未記録 |
| SSH / RDP / VNC接続を切断する | サービスは独立して継続 | 切断後の再操作は未検証 |
| OSユーザーからログアウトする | lingerによりユーザーサービスは継続する構成 | 未検証。GUI利用はセッション状態に依存 |
| クライアントPCの電源を切る | Sparkの電源・ネットワーク・外部サービスが維持されればサービス継続 | 未検証 |
| DGX Sparkを再起動する | enable + lingerにより自動起動する構成 | 再起動後のOnline・コマンド実行は未検証 |
| 異常終了 | 15秒後に再起動（systemdの開始制限等に従う） | TLSエラー時の再起動ログを確認 |
| DGX Sparkの電源を切る | 停止 | — |

## 7. 障害対応と未検証事項

- TLSエラーが再発する場合：`systemctl --user cat desktop-commander.service` でunitとdrop-inをローカル確認し、CAファイルの可読性、`node --version`、`npm config get cafile`、`npm config get strict-ssl`、`npm ping --fetch-retries=0` などで切り分ける。対話シェルでのnpm成功はsystemd側の成功を保証しない。環境変数・ログの全量やプロキシ認証情報を公開しない。
- `@latest`、ネットワーク、npmレジストリへの依存：今回のnpm実行版は起動ログに対応するpackage.jsonから0.3.6、npm本体は11.21.3と確認。配布中の最新版・integrity・実更新の検証は未実施。将来は固定版・専用ローカル配置を検討する。
- Node.js更新：ZeroBrewの安定パスのリンク先が有効か確認する。配置変更時はunitのPATH/ExecStartを確認する。
- OS再起動、ログアウト、SSH/RDP切断後の実際の再接続、GUI操作、ネットワーク障害からの復帰、既存ローカルLLM全体の回帰は未検証。常駐化後の読み取り専用ツール実行、vLLM health/model一覧および単一の推論応答取得は確認済み（回答は出力上限到達）。OS再起動は既存推論・エージェントの復旧手順とタスクを確認し、別途承認後に実施する。

### 実行版の採取（読み取り専用）

```bash
node --version
npm --version
journalctl --user -u desktop-commander.service -b --no-pager -o cat \
  | grep 'Connecting to Local Desktop Commander MCP using:' | tail -n 1
```

最新起動ログの `.../node_modules/@wonderwhy-er/desktop-commander/dist/index.js` と同じパッケージディレクトリの `package.json` のversionを `node -p 'require(process.argv[1]).version' /path/to/package.json` で取得する。キャッシュの識別子や絶対パスは公開しない。`systemctl --user cat desktop-commander.service` でunit/drop-inを確認し、現在の起動指定と実行版を区別する。今回、npmのレジストリ照会や更新、再起動は実施していない。

## 8. セキュリティ

これは外部の認証済みクライアントからホストの一般ユーザー権限で操作できる経路であり、NemoClaw/OpenShellのsandboxによる隔離は適用されない。sudoで起動しないだけでは、ホーム内の秘密情報やユーザーがアクセス可能なDocker socket等の保護は保証できない。実効権限・ツール制限・承認設定・デバイス認証を確認し、許可した操作だけを実行する。無制限sudo・Docker socketの追加付与や保護の緩和は行わない。コマンド引数・ファイル内容・ツール結果が外部サービスへ渡り得るため、機密情報を扱わない。公開ポートを追加する必要は今回の記録ではなく、実際のlistener/通信先の網羅的な監査は未実施。

2026-12-14、ユーザー提供の設定出力でディレクトリ許可リストとコマンド拒否リストの構成を確認した。厳密な最小権限・OSレベルの隔離・拒否動作やChatGPT側の承認設定は未確認であり、安全性の証明ではない。公開資料には実効的なアクセス範囲や拒否リストの詳細を掲載しない。確認のための設定変更や拒否コマンドの実行は行っていない。

公開資料へ認証コード、デバイスID、メールアドレス、実ホスト名、セッションファイル、ログ原本を記録しない。不要時はサービス停止と認証取り消しを行う。詳細は [security.md](../security.md) を参照。

## 参考

- [Desktop Commander Remote](https://mcp.desktopcommander.app/)
- [Desktop Commander公式リポジトリ](https://github.com/wonderwhy-er/DesktopCommanderMCP)
- [Node.js CLI: environment variables](https://nodejs.org/api/cli.html#environment-variables)
- [loginctl](https://www.freedesktop.org/software/systemd/man/latest/loginctl.html)
