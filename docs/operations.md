# 運用・障害対応・バックアップ

[構成](architecture.md) | [推論](inference.md) | [検証](validation.md)

## 再起動後の一括診断（読み取り専用）

2026-12-14の運用・検証記録に合わせた [診断スクリプト](../scripts/post_reboot_check.py) を追加。DGX Spark上のDesktop Commanderを登録した通常ユーザーで実行する（スクリプト全体をsudoしない）。Python 3.12の標準ライブラリのみ。追加インストール不要。

```bash
python3 scripts/post_reboot_check.py
# 通常ユーザーにDocker socketの読み取り権限がない場合のみ。
# 既存のsudo認証・権限を利用し、対話入力や権限変更は行わない。
python3 scripts/post_reboot_check.py --sudo-docker
# NemoClaw pilotの永続unitとOpenClaw dashboardも含める場合。
python3 scripts/post_reboot_check.py --sudo-docker --pilot
```

| 判定 | 意味 |
|---|---|
| PASS | 検査した範囲の期待状態 |
| WAIT | 起動中またはHTTP応答待ち（猶予内）。時間をおいて手動で再実行 |
| FAIL | 明示的な停止・異常・設定不一致・猶予超過等 |
| UNKNOWN | 権限不足・情報不足等で判定不能 |
| REVIEW | dashboard gateの安全停止の可能性。承認付き手動復旧手順を確認 |

終了コード：0=PASS、1=FAIL、2=WAIT、3=UNKNOWN/REVIEW（優先順位はFAIL > UNKNOWN/REVIEW > WAIT > PASS）。一回のsnapshotであり、待機ループや自動復旧は行わない。

- Desktop Commander：user unitのactive/enabled、linger、現bootかつ現プロセス起動以降のjournalのOnline/readyマーカーを確認。TLSエラー、Offline、再起動ループ、古いログを区別する。ログは最大300件をメモリ内で判定し、原文は出さない。Onlineはローカルログ上の証拠であり外部クライアントとの現在の往復疎通を保証しない。
- Docker/LiteLLM：system unitのactive/enabledを確認。LiteLLMの未認証GET /v1/modelsは401を期待（200は異常）。キーは読み取らず、正規キー・local-fast登録・Gateway経由の実推論は別途確認する。
- vLLM：qwen38の状態・health・restart policy、/health、/v1/modelsの基準モデルIDと65536上限を照合。Open WebUIとSearXNGは対応コンテナの状態・restart policy・トップページHTTP200を確認。SearXNGの実検索や認証付きUI、推論生成は実施しない。
- 起動猶予はvLLM 45分（Composeの40分start_periodと実測649.37秒を考慮）、Desktop Commander/LiteLLM/SearXNG/pilot 3分、Docker 2分、Open WebUI 5分。45分は診断上の上限であり、実機の保証値ではない。停止、unhealthy、restart policyの逸脱等は猶予内でもFAIL。
- 基準4ポートの非loopback listenをssで検査（pilot指定時は18789も）。Docker NATやfirewall、全通信経路・隔離を証明する検査ではない。
- pilotは明示オプション。guard/material/proxy/relay.socket/dashboard unitの状態、必要なenable、dashboardがactiveの場合のOpenClaw HTTPを確認する。dashboardのFAILはREVIEWとして扱い、[手動復旧](agent-proxy.md)を確認する。guardの実ルール、relay認証、runtime/state、Mac側のトンネルは検査範囲外。plan/applyは行わない。
- 標準Dockerの絶対パスとローカルUnix socketのみ使用。sudoオプションもinspectのみに限定し、認証できない場合はUNKNOWN。固定loopbackへのGETのみ、proxy/redirectを使わない。環境変数・.env・秘密鍵・Bearer・認証URL・識別子・HTTP本文・journal/inspectの生出力を表示しない。出力は定型文に限定。実行による通常のアクセスログ等はサービス側で発生し得るが、設定やデータの更新は行わない。

実機外で構文確認・模擬単体テスト10件PASS。今後の回帰検証には以下を利用する（ホストのサービスやネットワークを操作しない）。

```bash
python3 -B -m unittest discover -s tests -v
```

実機への配置・実行、OS再起動後の診断結果は未確認。実際の状態は次の通常メンテナンス時に照合する。

## 1. 状態確認

DGX Sparkのホスト側で実行。ZeroBrewのPodmanを避けるためDockerは絶対パス。

```bash
systemctl is-active litellm
systemctl is-enabled litellm
sudo /usr/bin/docker ps
ss -lntp | grep -E ':(4000|8000|8080|8888)\b'
free -h
vmstat 1 5
df -h /
curl -sS -o /dev/null -w 'vLLM HTTP %{http_code}\n' http://127.0.0.1:8000/health
```

期待するlistenアドレスはlocalhost（SearXNGはDockerの127.0.0.1:8888公開）。WebUI/Qwenはhealth statusも確認。GPU統合メモリ全体の判断にはDocker statsだけでなくfree -hを併用。

## リモートアクセス（Remote Desktop Commander、2026-12-14）

```bash
systemctl --user is-active desktop-commander.service
systemctl --user is-enabled desktop-commander.service
loginctl show-user "$USER" -p Linger
journalctl --user -u desktop-commander.service -b -n 50 --no-pager
```

一般ユーザーのsystemdサービスであり、LiteLLM等のsystem serviceとは区別する。`active` に加え最新ログで `Device ready` / `Status: Online` を確認。ログ監視（`journalctl -f`）のCtrl+Cはサービス停止ではない。停止・再起動は別のSSH/ローカル端末から `systemctl --user stop` / `restart desktop-commander.service` で行う。npmのCAエラー、初回認証、linger、再現手順は [Remote Desktop Commander](remote-access/desktop-commander.md)。常駐化後の読み取り専用ツール実行・vLLM health/model一覧・単発の日本語推論応答取得は2026-12-14に確認済み（推論は出力上限到達）。端末切断、ログアウト、OS再起動後のOnlineは未検証。

## 2. 起動・停止・ログ

| 対象 | 管理コマンド |
|---|---|
| LiteLLM | sudo systemctl start/stop/restart litellm |
| LiteLLM状態/ログ | systemctl status litellm / sudo journalctl -u litellm -f |
| Qwen | cd ~/local-ai/inference/qwen; sudo /usr/bin/docker compose up -d --pull never |
| Open WebUI | cd ~/local-ai/webui; sudo /usr/bin/docker compose up -d --pull never |
| SearXNG | cd ~/local-ai/search/searxng; sudo /usr/bin/docker compose up -d |
| Compose状態/停止 | 各ディレクトリで sudo /usr/bin/docker compose ps / stop |
| Composeログ | sudo /usr/bin/docker compose logs -f（Qwenはサービス名qwen） |

処理中リクエストを終了してから停止・再起動。初期化に時間を要する。健康確認はモデルAPIへの実リクエストも行う。restart: unless-stoppedは明示停止したコンテナを勝手に起動しない設定だが、再作成や起動コマンドで起動できるため高精度モデルの排他制御は別途必要。

OS起動時のDocker/LiteLLM、Compose restart policyは設定済み。NemoClaw pilotは専用guard、material、proxy、relay.socket、dashboard forwardを永続化し、現bootでの切替成功。guard/relay.socket/dashboardのenableを確認済み。dashboardは変更なしplanを起動条件とし、runtime復旧のための無人applyは行わない。初回OS再起動で基準サービスとguard/material/proxy/relayの自動復旧、dashboardの安全停止を実機確認。承認付きruntime-only applyと永続dashboard再起動も成功。再起動後のMac接続（Open WebUI画面）、OpenClaw日本語会話と会話履歴保持をユーザー実機報告で確認。Mac専用LaunchAgentは別port試験でSIGTERM後再接続成功、正式版running・loopback 18080/18789・HTTP200。Mac再起動後も正式job running・新PID・loopback 18080/18789・HTTP200を実機確認しログイン時自動起動は合格。旧秘密鍵の削除と不存在確認・Mac両HTTP200は成功。トンネル専用鍵では通常shellを開かない。必要時は信頼済み専用known_hostsと公開鍵認証無効の管理用パスワードSSHを使用（実機成功、専用鍵制限は維持）。現行sandbox隔離回帰・常駐経路Native Tool Calling往復は3.45節で成功。全ファイル保持、archive復元、正式版強制終了・実ネットワーク断回復は未検証。[再起動検証・復旧（3.38–3.46節）](agent-proxy.md)を参照し、無人applyや不要な再実行を避ける。

## 3. よくあるエラー

| 症状 | 原因・対処 |
|---|---|
| zshでループ後curl等がcommand not found | pathはPATH連動の特殊変数。ループ変数にendpoint等を使う。誤って上書きした場合は新規SSHセッションを開く。 |
| docker infoでnewuidmapがない | ZeroBrewのPodmanがPATHで優先。type -a docker、/usr/bin/dockerを利用。 |
| daemon.jsonがない | 実機では正常。Docker/CDIのGPU確認が成功するなら作成不要。 |
| groups: cannot find name for group ID | コンテナ内group名欠落。実機では支障なし。 |
| python: command not found | コンテナではpython3。torchを再インストールしない。 |
| curl port 8000 connection refused | ロード・初期化中、または停止。docker ps/top/logsを確認。 |
| /healthの本文が空 | HTTP 200なら正常。curl -wでstatus確認。 |
| FP8 KV cache accuracy drop警告 | 精度低下の可能性。現用設定は維持し後日評価。 |
| Unrecognized rope_parameters | transformers警告。実機で後続推論成功。画像/長文は未検証。 |
| Unauthenticated requests to HF Hub | 取得継続可能ならそのまま。必要ならread-onlyトークンを安全に設定。 |
| Default sampling parameters overridden | generation_config由来。比較実験で条件固定。 |
| Docker statsのメモリが極端に小さい | GPU統合メモリが完全には反映されない可能性。free -h、vmstat。 |
| Swap使用量約5 GiB | 過去のスワップが残る可能性。vmstat si/soの継続的活動を確認。安易にswapoffしない。 |
| UIにモデルが表示されない | Gateway /v1/models、Bearer、UI接続、host networking。 |
| APIの401/403 | キーを表示せず.envをsourceしてAPI確認。UIのBearer設定。 |
| 検索ツールがない | 管理者・モデル・チャット・ユーザー権限、Native設定。 |
| 検索0件 | クエリ変更、SearXNGエンジン状態、ネットワーク。 |
| ContextWindowExceededError | 検索結果・ページ長・履歴を制限。新規チャット。 |

## 4. バックアップと再現性

保存対象（ホストの安全な場所、公開Gitに置かない）：

- Compose YAML、LiteLLM config.yaml、systemd unit、SearXNG settings.yml、バージョン・digest・モデルrevision。
- .env等の秘密情報は別の保護された場所。Open WebUIのAPIキー、秘密鍵、ログイン、チャットも保護。
- Open WebUIのnamed volume open-webui（/app/backend/data）、アプリのセッション秘密鍵も確認。
- モデル・コンパイルキャッシュは大容量。リビジョンを記録しバックアップ容量との兼ね合いで保存方式を決める。
- 将来のエージェントのタスク状態・DB・ツール権限。

UI移行時のバックアップは1.12 GB、停止状態でコピー。以下は同様の例（利用中は実行しない）。

```bash
mkdir -p ~/local-ai/backups
BACKUP_DIR=$(mktemp -d "$HOME/local-ai/backups/open-webui-XXXXXX")
sudo /usr/bin/docker stop open-webui
sudo /usr/bin/docker cp open-webui:/app/backend/data/. "$BACKUP_DIR/"
# コピー成功・内容確認後に再起動
sudo /usr/bin/docker start open-webui
```

復元可能性の検証は別途実施。`docker compose down -v` や無条件の`docker system prune --volumes`を避ける。

実機情報の追加採取（秘密を含み得るフルinspect・compose configは公開しない）：

```bash
~/local-ai/gateway/.venv/bin/python -m pip show litellm
sudo /usr/bin/docker inspect open-webui --format '{{.Image}}'
sudo /usr/bin/docker inspect searxng --format '{{.Image}}'
sudo /usr/bin/docker image inspect local/open-webui:spark-verified --format '{{json .RepoDigests}}'
sudo /usr/bin/docker image inspect docker.io/searxng/searxng:latest --format '{{json .RepoDigests}}'
ls ~/.cache/huggingface/hub/models--nvidia--Qwen3.8-Flash-Next-FP4-Local/snapshots
```

Open WebUI/SearXNGの稼働RepoDigest・image ID、LiteLLM版は [versions.md](versions.md) に採取済み。モデルrevisionはキャッシュ候補のみ取得、稼働revisionの確定・固定は未実施。更新前にバックアップ、回帰テスト。稼働中にむやみにlatestへ更新しない。

## 5. セキュリティ

- localhost限定、外部PCはSSHトンネル（または制限されたVPN）。直接公開しない。
- マスターキーとSearXNG secretは秘密管理・chmod 600。会話履歴、トークン、ログ原本、個人環境の識別情報等は公開しない。
- vLLM内部APIは認証なし。localhostにアクセスできるエージェントや同一ホストのプロセスも信頼境界に含める。
- 推論コンテナはseccomp/apparmor緩和あり。任意コード実行をさせず、エージェントは専用サンドボックスで最小権限、Docker socketやsudo/systemd制御を渡さない。
- SearXNG外部エンジンへ検索語が送信される。機密情報を検索に含めない。取得ページは未信頼データとして間接prompt injectionを想定。
- メール送信、予約、削除、外部書き込み、Git push等は承認制。Tool Calling成功は安全性の証明ではない。
