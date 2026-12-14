# バージョン・モデルrevision・イメージ管理

最終記録：ローカルLLM・エージェント 2026-12-13、リモートアクセス 2026-12-14（JST）。構築時の実機出力から確認できた値を記載し、未取得の値は明記する。イメージタグ、OCI digest、ローカルイメージID、モデル重みのrevisionは別の識別子である。

## 1. ホスト

| 項目 | 確認値 |
|---|---|
| ハードウェア | NVIDIA DGX Spark、GB10、ARM64、128 GB / 4 TB |
| OS | Ubuntu 24.04.5 LTS |
| DGX release package | 7.6.0 |
| dgx-spark-ota-update-meta | 26.09.3 |
| Kernel / page size | 7.0.0-1027-nvidia / 4096 bytes |
| NVIDIA driver / driver API | 580.196.07 / CUDA 13.0（nvidia-smi） |
| GPU compute capability | 12.1 |
| Docker Engine / CLI | 29.6.2 |
| Docker Compose / Buildx | 5.2.0 / 0.35.0 |
| containerd.io | 2.2.5 |
| NVIDIA Container Toolkit | 1.20.2 |
| Host Python（シェルのpython3） | 3.15.3（2026-12-13採取。OS標準Python・Gateway venvの版とは区別） |
| OS Python / systemd | /usr/bin/python3 3.12.3、venv/ensurepip moduleあり（同日一時venv作成・試験PASS）、systemd 255 (255.4-1ubuntu8.19)（2026-12-13実機preflight）。-BPF_FRAMEWORKを確認、専用venv導入・socket activation試験成功 |

## 2. 推論モデル・コンテナ

| 項目 | 確認値 |
|---|---|
| Qwen HF repo ID | nvidia/Qwen3.8-Flash-Next-FP4-Local |
| Qwen HF revision | キャッシュ上の唯一のsnapshotとrefs/mainが `b9ce18a6887e18c089fdea8509a33e63429a3300` で一致。稼働中のrevisionとの照合・固定は未実施 |
| Qwen weight / KV | QAD NVFP4、MXFP8等の混合精度 / FP8 KV |
| Qwen API設定 | Context 65536、2 sequences、MTP 4 |
| Qwen image tag（取得時） | eugr/spark-vllm-b12x:nightly-20261015 |
| Qwen image digest（Compose固定） | sha256:03a956544e9f9b4b7ba91690469fbe7848bdbef29a7d2e0f5788368467bb3595 |
| Qwen稼働イメージID・RepoDigest | 2026-12-13採取：image ID `sha256:03a956544e9f9b4b7ba91690469fbe7848bdbef29a7d2e0f5788368467bb3595`、RepoDigest `eugr/spark-vllm-b12x@sha256:03a956544e9f9b4b7ba91690469fbe7848bdbef29a7d2e0f5788368467bb3595`（固定値と一致） |
| vLLM version | 0.1.dev21830+g8244d1c44.d20261015 |
| API fingerprint | vllm-0.1.dev21830+g8244d1c44.d20261015-87bc3a94 |
| コンテナ内Python / PyTorch | 3.12.3 / 2.13.0+cu130 |
| B12Xの独立バージョン・commit | 未採取 |
| CUDA検証イメージ | nvcr.io/nvidia/cuda:13.0.1-devel-ubuntu24.04 |
| CUDA検証イメージdigest | sha256:7d2f6a8c2071d911524f95061a0db363e24d27aa51ec831fcccf9e76eb72bc92 |

HF revisionはモデル取得時に明示固定していないため、今後の再ダウンロードで重みが変わる可能性がある。実際に利用されたsnapshotを確認してから推論設定へrevision固定を検討する。

## 3. アプリケーション

| 項目 | 確認値・状態 |
|---|---|
| LiteLLM | 1.113.4（Gateway venvのpip show、2026-12-13）。requirements.lock.txtの内容は未採取。Gateway venv Python 3.15.3（2026-12-13実機version出力） |
| 検索MCP仲介試験の既存Gateway venv依存 | Starlette 1.10.0、httpx 0.29.0、Uvicorn 0.56.0、h11 0.16.0（2026-12-13実機wire試験時の出力）。同日preflightでanyio 4.16.0、httpcore 1.0.9、certifi 2026.11.20、idna 3.22、click 8.5.1採取。主要9依存のRequires-Pythonは3.12と整合、後続専用3.12 venvで全10依存wheel解決・試験成功（次行）。既存Gateway venvは変更なし |
| 検索MCP専用venv | OS Python 3.12.3、上記9版＋typing-extensions 4.16.0（全10件py3-none-any wheel）。2026-12-13のstagingでhash lock/offline install、pip check、35+7回帰PASS。固定hashで独立venv導入・root所有化、socket activationと一回実検索/host-only復元PASS。専用service/socket停止・未enable |
| LiteLLM API | local-fast、Chat Completionsで動作確認 |
| Open WebUI | ghcr.io/open-webui/open-webui:mainから取得、動作済みローカルタグlocal/open-webui:spark-verified |
| Open WebUI version / digest / image ID | 0.14.0（/api/version）、image ID `sha256:e395a16445712837b23b3ac3a23b9c02040a06b0db9fb6a5b95e68893ee5ee6c`、上流RepoDigest `ghcr.io/open-webui/open-webui@sha256:e395a16445712837b23b3ac3a23b9c02040a06b0db9fb6a5b95e68893ee5ee6c`（2026-12-13）。ローカルタグはグローバルに解決できない |
| SearXNG version | 2026.12.12-24d2ed53d（起動ログ） |
| SearXNG image | docker.io/searxng/searxng:latest |
| SearXNG digest / image ID | image ID `sha256:2c7656ab9a5f6d50783c9345174d126c070de859ac784045b603b90db7effcd0`、RepoDigest `searxng/searxng@sha256:2c7656ab9a5f6d50783c9345174d126c070de859ac784045b603b90db7effcd0`（2026-12-13採取、同日sudo読取再確認で一致）。Composeへのdigest固定は未実施 |
| OpenCode | 未導入・当面保留。候補MacはDarwin arm64、PATH上で未検出。再開時に版を再確認 |
| NemoClaw / OpenShell | v0.1.0 / 0.1.10（2026-12-13実機version出力）。専用ディレクトリにbundle展開済み。公式checksum・両attestation検証成功。gateway・sandbox稼働、再起動後の承認付きruntime復旧確認済み。[詳細](nemoclaw.md) |
| 同梱OpenTofu / provider | bundle manifest Version 0.1.0、OpenTofu 1.13.10、libexec/tofu root所有0700、openshell/fabric provider各0.1.0/linux_arm64のmirror存在（2026-12-13実機読取）。manifestにOpenShell項目なし。OpenTofu実行版1.13.10・mirror-only init成功を追加確認。初回schema応答失敗後、別namespace内lo up/TCP確認で再試験成功、両provider schema・dummy HCL validate valid=True/errors0/warnings0・元bundle hash不変・一時project削除を実機確認。live plan/apply未実施 |
| 検索MCP protocol | 配置済みhost-only/egress pilotは2025-06-18限定。固定OpenShell既定2025-11-25に合わせた別revision一時候補でローカル・専用Python3.12.3実機47/47 PASS（2026-12-13、既存固定依存、候補hash一致）。元ファイル不変、新revision未配置、実OpenShell/native client未検証 |
| OpenClaw | イメージ取得・sandbox起動・UI/日本語推論確認済み。v0.1.0リリース指定イメージ ghcr.io/nvidia/nemoclaw/v1/openclaw@sha256:7f075e75b59e49120cc3fbb4cefbb8c6b4d70bf2d71f8693bbce4006119b4b6a（2026-12-13取得済み、OS=linux、Arch=arm64、Size=700445724 bytes。内部OpenClaw版は未取得） |
| 現行OpenClaw sandbox内ランタイム | Node.js v26.14.0（`/usr/local/bin/node`）、Python 3.14.10（`/opt/fabric/bin/python3`）、OpenClaw/npm実行ファイルあり、mcporterはPATH上で未検出（2026-12-13実機確認）。MCP SDK・npm/OpenClaw版は未取得 |
| Hermes / DeepSeek | 未導入。実際の導入時に版を記録 |
| GitHub CLI | 2.106.1（ZeroBrew、2026-12-13）。確認時未認証 |

OpenCode v2.5.1は2026-12-13に公式リリースを確認した当時の導入候補であり、実機インストール済みではない。同日のユーザー判断でMac向け導入は保留。再開時は候補版を再評価する。配布ファイルとSHA-256は [opencode.md](opencode.md) を参照。

検討時のspark-ds41f-1209等は [model-research.md](model-research.md) の調査記録であり、この環境のインストール済みバージョンではない。

## リモートアクセス（2026-12-14）

| 項目 | 確認値 |
|---|---|
| ホストNode.js | ZeroBrew 26.15.0（起動ログ内の実行パスと `node --version` で一致。sandbox Node.jsとは別） |
| ホストnpm | 11.21.3（`npm --version`） |
| Node.js / npxのシェルパス | `~/.local/share/zerobrew/prefix/bin/node` / `~/.local/share/zerobrew/prefix/bin/npx` |
| Desktop Commander Remoteの表示Version | 0.3.6 |
| npmパッケージの指定 | `@wonderwhy-er/desktop-commander@latest` |
| npmパッケージの実行版 | 0.3.6（起動ログに対応するキャッシュ内package.jsonで確認。integrityと配布最新版は未採取） |
| OS CA | `/etc/ssl/certs/ca-certificates.crt`、Node.jsの2変数をsystemd drop-inに指定して接続成功 |

固定版・ローカル配置は今後の検討。今回はRemote表示版とnpmパッケージ版の一致を確認したが、`@latest` による起動は固定版ではない。[詳細](remote-access/desktop-commander.md)。

## 4. 実機からの安全な採取手順

以下は読み取り中心のコマンド。起動中のモデルを停止・再作成する必要はない。出力は公開前に確認し、秘密やホスト固有の識別情報を除く。環境変数の全表示、フルdocker inspect、展開済みcompose configはAPIキー等を含み得るため共有しない。

### ホストとLiteLLM

```bash
uname -r
getconf PAGESIZE
grep '^PRETTY_NAME=' /etc/os-release
nvidia-smi --query-gpu=name,driver_version --format=csv,noheader
/usr/bin/docker --version
/usr/bin/docker compose version
nvidia-ctk --version
dpkg-query -W dgx-release dgx-spark-ota-update-meta containerd.io
python3 --version
~/local-ai/gateway/.venv/bin/python -m pip show litellm | grep -E '^(Name|Version):'
```

既存のrequirements.lock.txtは依存関係の記録。共有する場合はプライベートURLやトークンを含まないか確認する。新規のpip freezeを行った場合も自動で上書き・公開しない。

### 実際に稼働中のコンテナのdigest

```bash
for name in qwen38 open-webui searxng; do
  printf '\n=== %s ===\n' "$name"
  sudo /usr/bin/docker inspect "$name" --format 'configured={{.Config.Image}} imageID={{.Image}}'
  image_id=$(sudo /usr/bin/docker inspect "$name" --format '{{.Image}}') || continue
  sudo /usr/bin/docker image inspect "$image_id" --format 'repoDigests={{json .RepoDigests}} architecture={{.Architecture}}'
done

sudo /usr/bin/docker exec qwen38 vllm --version
sudo /usr/bin/docker exec qwen38 python3 -c 'import torch; print(torch.__version__); print(torch.version.cuda)'
sudo /usr/bin/docker logs searxng 2>&1 | grep -m1 'SearXNG '
# Open WebUIがこの版で公開している場合
curl -fsS --max-time 10 http://127.0.0.1:8080/api/version
```

タグが後から別イメージを指していても、実際に動いているコンテナの.Imageで採取する。RepoDigestsが空の場合はimage IDを記録し、必要なら上流との対応を調べる。ローカルタグの作成だけでは別ホストに同じイメージは配布されない。

### モデルrevision候補の確認

```bash
MODEL_CACHE="$HOME/.cache/huggingface/hub/models--nvidia--Qwen3.8-Flash-Next-FP4-Local"
ls -d "$MODEL_CACHE"/snapshots/* 2>/dev/null
if [ -f "$MODEL_CACHE/refs/main" ]; then
  /usr/bin/cat "$MODEL_CACHE/refs/main"
fi
# 稼働中のログにrevisionやsnapshotが記録されているか確認（公開前に内容を確認）
sudo /usr/bin/docker logs qwen38 2>&1 \
  | grep -Ei 'revision|snapshots/|loading weights|model loading' | tail -30
```

refs/mainは最後に解決した参照であり、複数snapshotがある場合は稼働中のモデルのrevisionを保証しない。実際に選択されたsnapshotを起動時設定・ログなどと照合できた場合にのみ確定値とする。キャッシュパスが異なる場合は実機のマウント先に合わせる。

### 運用時の測定とUI設定（バージョン以外の残項目）

```bash
free -h
vmstat 1 10
df -h /
sudo /usr/bin/docker logs qwen38 2>&1 \
  | grep -Ei 'KV cache (size|memory)|available KV cache|maximum concurrency|GPU KV cache|model loading.*memory' | tail -30
```

- SearXNG追加後のメモリ・Swap活動・SSD容量は [validation.md](validation.md) に追記済み。KV cacheの使用率は採取済みだが確保容量は未取得。容量・最大concurrencyの初期化ログを追加確認する。
- Open WebUI管理画面で検索結果数、取得文字数、ローダーtimeout・並列数、Function Calling、組み込みツール、システムプロンプト、Cookie転送の最終保存値を確認し [web-search.md](web-search.md) と [gateway-webui.md](gateway-webui.md) に反映する。キーの画面や設定DBの生データは公開しない。
- OS再起動後の起動確認と復元試験はメンテナンス時に別途実施し、結果を [handoff.md](handoff.md) に反映する。

## 5. 更新ルール

更新前の値、更新後の値、日付、理由、確認方法、ロールバック方法を履歴に残す。モデルrevision・digestの変更をバージョンアップの暗黙の結果にしない。イメージの変更後はhealth、チャット、Tool Calling、Web検索の回帰確認を行う。最新であることを理由に自動的に更新しない。
