# Qwen推論環境の再現

[構成](architecture.md) | [運用](operations.md) | [検証](validation.md)

2026-12-13に実機で動作した構成の記録。稼働中の環境では再インストールや再起動は不要。新規環境では空きメモリ、ドライバ互換性、キャッシュ権限を確認する。

## 1. ホストの確認

```bash
uname -a
uname -m
getconf PAGESIZE
cat /etc/os-release
nvidia-smi
free -h
df -h
lsblk
type -a docker
/usr/bin/docker --version
systemctl is-active docker
systemctl is-enabled docker
nvidia-ctk --version
sudo /usr/bin/docker info
dpkg -l | grep -E 'docker|containerd|nvidia-container|dgx'
```

実機ではZeroBrewの `~/.local/share/zerobrew/prefix/bin/docker` がPodmanへのsymlinkで、標準Dockerを隠していた。`docker info` で `newuidmap: executable file not found` が発生。`/usr/bin/docker` は正常だったため、Podmanの削除やuidmap導入はせず、絶対パスを使用する。`/etc/docker/daemon.json` は存在しなかったがCDIでGPUを認識した。正常な場合はdaemon.json作成やnvidia-ctk runtime configureを行わない。

```bash
sudo /usr/bin/docker run --rm --gpus all \
  nvcr.io/nvidia/cuda:13.0.1-devel-ubuntu24.04 nvidia-smi
```

実機の検証は成功。CUDAイメージdigest：
`sha256:7d2f6a8c2071d911524f95061a0db363e24d27aa51ec831fcccf9e76eb72bc92`。
nvidia-smiだけでなくPyTorch演算も後述の手順で確認した。

## 2. モデル・コンテナ

| 項目 | 値 |
|---|---|
| モデル | nvidia/Qwen3.8-Flash-Next-FP4-Local |
| 重み | NVIDIA QAD NVFP4（routed experts）＋MXFP8等の混合精度 |
| 重みサイズ | 公開資料上 約96 GiB |
| 推論エンジン | vLLM B12X専用ビルド |
| イメージタグ | eugr/spark-vllm-b12x:nightly-20261015 |
| イメージdigest | sha256:03a956544e9f9b4b7ba91690469fbe7848bdbef29a7d2e0f5788368467bb3595 |
| vLLM | 0.1.dev21830+g8244d1c44.d20261015 |
| 実際のAPI fingerprint | vllm-0.1.dev21830+g8244d1c44.d20261015-87bc3a94 |
| Python | 3.12.3 |
| PyTorch | 2.13.0+cu130 |
| KV cache | FP8 |
| 計算dtype | bfloat16 |
| Context | 65536 |
| Max sequences / batched tokens | 2 / 4096 |
| GPU memory utilization | 0.8 |
| Speculative decoding | MTP、4 tokens |
| Tool / Reasoning parser | qwen3_xml / qwen3 |
| Tensor / Pipeline parallel | 1 / 1 |

Hugging Faceのキャッシュ上の唯一のsnapshotとrefs/mainが一致するrevision候補は [versions.md](versions.md) に記録済み。稼働中revisionの照合と固定は未実施。再現性を高めるには実際の読み込みrevisionを確認し、別の変更作業として固定する。digestはコンテナの固定であってモデル重みの固定ではない。

```bash
sudo /usr/bin/docker pull eugr/spark-vllm-b12x:nightly-20261015
sudo /usr/bin/docker image inspect eugr/spark-vllm-b12x:nightly-20261015 \
  --format '{{json .RepoDigests}}'
mkdir -p ~/.cache/{huggingface,vllm,flashinfer,b12x} ~/.triton
```

初回は対話型コンテナで導入した（現在はComposeへ移行済み）。

```bash
sudo /usr/bin/docker run --rm -it --name qwen38 \
  --gpus all --ipc host --network host --shm-size=16g \
  --ulimit memlock=-1 --ulimit stack=67108864 \
  --security-opt seccomp=unconfined --security-opt apparmor=unconfined \
  -v "$HOME/.cache/huggingface:/root/.cache/huggingface" \
  -v "$HOME/.cache/vllm:/root/.cache/vllm" \
  -v "$HOME/.cache/flashinfer:/root/.cache/flashinfer" \
  -v "$HOME/.triton:/root/.triton" \
  -v "$HOME/.cache/b12x:/root/.cache/b12x" \
  --entrypoint /bin/bash \
  eugr/spark-vllm-b12x:nightly-20261015
```

コンテナ内では `python` ではなく `python3` を使用する。

```bash
python3 --version
command -v vllm
vllm --version
python3 -c "import torch; print(torch.__version__, torch.version.cuda); print(torch.cuda.is_available()); print(torch.cuda.get_device_name(0)); print(torch.cuda.get_device_capability(0)); print(torch.ones(4,device='cuda'))"
```

実機でGPU演算成功。`groups: cannot find name for group ID ...` は起動時に表示されたが支障なし。専用依存関係を壊すためpipでPyTorchを入れ直さない。Compose版と対話型コンテナを同時起動しない。

## 3. Docker Compose

`~/local-ai/inference/qwen/compose.yaml`。以下は動作確認済み設定の転記（ホストホームのパスだけ一般化）。このディレクトリの.envに `HOST_HOME=/home/実際のユーザー名` を設定するか、各volumeのパスを実機に合わせ固定する。sudo環境のHOMEを誤って参照しないようにする。

```yaml
services:
  qwen:
    image: eugr/spark-vllm-b12x@sha256:03a956544e9f9b4b7ba91690469fbe7848bdbef29a7d2e0f5788368467bb3595
    container_name: qwen38
    restart: unless-stopped
    network_mode: host
    ipc: host
    gpus: all
    stop_grace_period: 60s
    ulimits:
      memlock:
        soft: -1
        hard: -1
      stack:
        soft: 67108864
        hard: 67108864
    security_opt:
      - seccomp=unconfined
      - apparmor=unconfined
    volumes:
      - "${HOST_HOME:?set HOST_HOME}/.cache/huggingface:/root/.cache/huggingface"
      - "${HOST_HOME:?set HOST_HOME}/.cache/vllm:/root/.cache/vllm"
      - "${HOST_HOME:?set HOST_HOME}/.cache/flashinfer:/root/.cache/flashinfer"
      - "${HOST_HOME:?set HOST_HOME}/.triton:/root/.triton"
      - "${HOST_HOME:?set HOST_HOME}/.cache/b12x:/root/.cache/b12x"
    environment:
      VLLM_PLE_TABLE_MEMORY: "disk"
      B12X_DISK_BACKEND: "io_uring"
      CUTE_DSL_ARCH: "sm_121a"
      SAFETENSORS_FAST_GPU: "1"
      VLLM_WORKER_MULTIPROC_METHOD: "spawn"
      VLLM_SSM_CONV_STATE_LAYOUT: "DS"
      VLLM_USE_AOT_COMPILE: "1"
      VLLM_USE_MEGA_AOT_ARTIFACT: "1"
      VLLM_USE_V2_MODEL_RUNNER: "1"
      B12X_POLICY_MODE: "auto"
      VLLM_MXFP8_LM_HEAD: "1"
      VLLM_B12X_MOE_FP4_LAYER_MAX_INPUT_SCALE: "w13"
      VLLM_B12X_MOE_FP4_FORCE_A16: "1"
      B12X_W4A16_A4_PREFILL: "1"
    entrypoint: ["/usr/local/bin/vllm", "serve"]
    command:
      - nvidia/Qwen3.8-Flash-Next-FP4-Local
      - --host
      - "127.0.0.1"
      - --port
      - "8000"
      - --tensor-parallel-size
      - "1"
      - --pipeline-parallel-size
      - "1"
      - --mamba-cache-mode
      - align
      - --enable-prefix-caching
      - --enable-chunked-prefill
      - --dtype
      - bfloat16
      - --kv-cache-dtype
      - fp8
      - --quantization
      - modelopt_mixed
      - --block-size
      - "16"
      - --load-format
      - b12x
      - --max-model-len
      - "65536"
      - --max-num-seqs
      - "2"
      - --max-num-batched-tokens
      - "4096"
      - --speculative-config
      - '{"method":"mtp","num_speculative_tokens":4}'
      - --gdn-decode-kernel
      - b12x
      - --linear-backend
      - b12x
      - --moe-backend
      - b12x
      - --no-enable-flashinfer-autotune
      - --mm-encoder-tp-mode
      - data
      - --reasoning-parser
      - qwen3
      - --tool-call-parser
      - qwen3_xml
      - --enable-auto-tool-choice
      - --compilation-config
      - '{"pass_config":{"fuse_act_quant":true}}'
      - --gpu-memory-utilization
      - "0.8"
    healthcheck:
      test:
        - CMD
        - python3
        - -c
        - "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8000/health', timeout=5)"
      interval: 30s
      timeout: 10s
      retries: 5
      start_period: 40m
    logging:
      driver: json-file
      options:
        max-size: "50m"
        max-file: "5"
```

新規作成時のみ：

```bash
mkdir -p ~/local-ai/{inference/qwen,gateway,agents,benchmarks,logs,data}
cd ~/local-ai/inference/qwen
# 既存.envがある場合は上書きせず、HOST_HOMEを確認・追記
test -e .env || printf 'HOST_HOME=%s\n' "$HOME" > .env
sudo /usr/bin/docker compose config --quiet
```

対話型コンテナから移行する場合は処理中リクエストがないことを確認し、ログ・inspectを保存して停止する。

```bash
sudo /usr/bin/docker logs qwen38 > ~/local-ai/logs/qwen38-first-startup.log 2>&1
sudo /usr/bin/docker inspect qwen38 > ~/local-ai/logs/qwen38-first-inspect.json
sudo /usr/bin/docker stop -t 60 qwen38
# --rmで起動した対話コンテナは停止後削除される。bind mountは残る
sudo /usr/bin/docker compose up -d --pull never
sudo /usr/bin/docker compose logs -f qwen
```

キャッシュは初回モデルダウンロード・コンパイルを再利用するが、再ロード・ウォームアップは発生する。Ctrl+CはComposeログ表示のみ終了。初期restart "no"からcompose.yamlと稼働コンテナをunless-stoppedへ変更済み（`docker update --restart unless-stopped qwen38`）。

seccomp、apparmorの緩和、host IPC/networkは専用レシピ再現を優先したもの。エージェントの任意コードや未信頼処理は推論コンテナで実行しない。必要性は将来個別検証する。

## 4. API確認

```bash
curl -sS -o /dev/null -w 'HTTP %{http_code}\n' http://127.0.0.1:8000/health
curl -fsS http://127.0.0.1:8000/v1/models | python3 -m json.tool
curl -fsS http://127.0.0.1:8000/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"model":"nvidia/Qwen3.8-Flash-Next-FP4-Local","messages":[{"role":"user","content":"量子コンピュータと古典コンピュータの違いを日本語で簡潔に説明してください。"}],"temperature":0.6,"max_tokens":4096}' \
  | python3 -m json.tool --no-ensure-ascii
```

期待：health HTTP 200（本文は空でも正常）、modelsに上記IDとmax_model_len=65536、chat.completionで日本語content・reasoning・finish_reason=stop。直接APIはlocalhost限定で独立した認証はない。

初回はポートが開く前にcurlするとconnection refusedになる。`docker logs --tail 80 qwen38`、`docker top qwen38`、`sudo du -sh ~/.cache/huggingface` などで進捗確認。実測Engine初期化649.37秒（モデル取得全体ではない）。完了時は `Starting vLLM server on http://127.0.0.1:8000`、`Application startup complete`。

## 5. チューニング候補（未検証）

NVIDIA公開レシピでは256K等が案内されていたが、実機は64K・2シーケンスで確認済み。KV cache容量、MemAvailable、スワップ活動を確認し、128K → 256Kを段階的に試す。変更前にcompose.yamlをバックアップし、max-model-lenの値だけ変更して再作成、失敗時に元へ戻す。[Web検索の対処](web-search.md) も参照。

FP8 KV cacheをBF16等に変更、MTP有無・draft tokens、prefill activation量子化、B12X動作モードを個別比較する。コンテキスト上限を増やしても長文の推論品質・メモリ余裕は保証されない。モデルgeneration_configが既定samplingを上書きするログ（temperature 1.0、top_k 20、top_p 0.95）があった。比較時はサンプリング明示。

PLEは環境変数でdisk指定。初期ログにEngramConfigのtable_memory='device'も見えたため、実際のoffload経路・メモリ配置は要確認。B12X NVFP4/MXFP8 GEMM、GDN prefill/decodeのカーネル選択はログで確認済み。

参考：[モデルカード・起動レシピ](https://huggingface.co/nvidia/Qwen3.8-Flash-Next-FP4-Local)、[NVIDIA DGX Spark推論レシピ](https://nvidia.github.io/local-ai-inference-recipes/hardware/dgx-spark/index.html)
