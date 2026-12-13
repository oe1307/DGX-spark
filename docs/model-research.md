# モデル・推論エンジンの比較調査記録

2026-12-13までの設計検討の要約。現用Qwen以外はこのDGX Sparkで未検証。数値は当時の公開資料・開発者測定の調査記録であり、作成時に再調査した統一ベンチマークではない。リンク、モデル名、対応環境、バージョン、ライセンスは導入前に再確認する。

## 1. 選定の考え方

128 GBの統合メモリと比較的限られた帯域では、大規模DenseよりMoEが有利な場合がある。MoEは全expertを毎トークン使わないため、expert単位のSSDオフロードやホットexpertのキャッシュでRAMを超えるモデルを動かせる可能性。ただしSSD I/O・ランダムアクセス・熱・キャッシュ命中率に依存し、OSのswapとは異なる。

エンジンだけで知能が上がるわけではない。元モデルの能力、量子化による劣化、expert省略、KV/activation精度、正しく検証する投機的デコード、ツールパーサ、長文安定性を評価。精度優先では意図的expert skipを避ける。極端な低bitの大モデルが高bitの小モデルより優れるとは限らない。

## 2. 比較候補

| モデル | エンジン・精度 | 当時の評価・状況 |
|---|---|---|
| Qwen3.8-Flash-Next | vLLM + B12X、QAD NVFP4/MXFP8 | 通常モデル採用・実機確認済み |
| Qwen3.8-Flash-Next | TensorFold、Strata NVFP4/IQ3_S、Hibana Exact | 比較・高速化 |
| DeepSeek-V4.1-Flash-1017 | spark-ds41f、公式MXFP4/FP8/BF16 | 高精度第一候補、未導入 |
| DeepSeek-V4.1-Flash-1017 | Strata-DS、EXL3 2.9bpwまたは公式MXFP4 | 高速化・精度比較 |
| DeepSeek-V4.1-Flash-1017 | Project Maya Maya-S、ds4 (DwarfStar) | 互換性要検証 |
| GLM-5.3-Flash | TensorFold EXL3 2.5bpw + DFlash2/MTP | メモリ常駐、高速候補 |
| GLM-5.3-Flash | Project Maya Maya-S/M/L | 高bit・SSDオフロード検証 |
| GLM-5.3 744B | Project Maya Maya-XS/IQ2_M | 大規模、実験的 |
| Hy4-Flash | Project Maya Maya-L | 高bit候補、ARM64未確認 |
| MiniMax-M3.1-Flash | Project Maya Maya-S | 未確認 |
| Ling-3.2-Flash | SGLang等、SSDオフロード対応待ち | 大規模エージェント候補 |
| Ling-3.2-air | Project Maya Maya-L | 未確認 |
| Qwen4-35B-A3B | vLLM/llama.cpp BF16/Q8 | 小規模・高精度重み・画像の比較基準 |
| Inkling 2 Small 594B | Project Maya IQ2_XXS | メモリ制約あり |
| Nemotron 3.5 Super VL | vLLM NVFP4 | 比較候補 |
| gpt-oss-120b | vLLM MXFP4 | 比較基準 |

vLLM、SGLang、llama.cpp、TensorRT-LLMは汎用・対応モデルの検証に利用。Strata、Strata-DS、TensorFold、Project Maya、ds4、Hibana、Legion等は専用カーネル、メモリ階層、投機的デコード等に特色があり、モデル・環境依存の対応確認が必要。

## 3. Qwen3.8-Flash-Next

調査時仕様：N-gram Embedding込み176B、active 6B、約96 GiBのQAD重み、画像対応候補。NVIDIAの量子化対応distillationはPTQだけでなく低精度でも教師に近づける学習を行う。前回参照モデルカードの報告値：

| 評価 | BF16 | QAD NVFP4 |
|---|---:|---:|
| GPQA Diamond | 92.2% | 91.5% |
| ToolEvalBench | 89.4% | 88.7% |

Hibana Fastは近似を伴い、当時の開発者報告のExact系比較値はGPQA 84.8%→81.8%、AgentDojo 85.5%→77.5%。実装が異なる場合があり純粋な設定差だけではない。精度優先ならExactを検討。Strata IQ3_S 46.5 t/s、NVFP4 40.5 t/sの報告もあった。

現用はNVIDIAのSparkレシピに基づくvLLM B12X、約39 t/sの実測・Tool Calling成功を確認。[モデルカード](https://huggingface.co/nvidia/Qwen3.8-Flash-Next-FP4-Local)・[Strata](https://github.com/Niko1221/Strata)・[TensorFoldレシピ](https://github.com/MiaAI-Lab/Qwen3.8-Flash-Next-Single-DGX-Spark-TensorFold)・[Hibana](https://github.com/prestonlogan/Qwen3.8-Flash-Next-Single-DGX-Spark-Ultrafast)

## 4. DeepSeek-V4.1-Flash-1017

当時の調査値：Engram込み763B、除く552B、active16B、256K。Artificial Analysis Intelligence Index v5.0.2 Max 32と報告。

### spark-ds41f（高精度第一候補）

- リリース spark-ds41f-1209（2026-12-09）、vLLMベース、Spark単体tp1。
- 公式MXFP4/FP8/BF16混合精度を再量子化せず使う構成。意図的expert省略なしを選ぶ。io_uringでSSD expertキャッシュ管理、DSpark等の投機的デコード。
- 公開報告：単体13.48 t/s、4セッション合計50.39 t/s、prefill 2740 t/s（131K入力）、最大262144コンテキスト、最小MemAvailable 4.01 GiB。常駐サービス込みの保証ではない。
- 公式checkpoint約476 GiB（当時の調査値）、Dockerメモリ上限118 GiB、DGX OS 26.09.2以降、64KiBページ、専用Memory Saver DKMS UVM、headless運用が検討された。
- OpenAI互換API、Tool Calling、Reasoning Effort、画像等は資料上の候補。実機検証が必要。
- 現用4KiBカーネル7.0.0-1027-nvidia/driver 580.196.07に対し、当時の検証例7.0.0-1019-nvidia-64k/580.178.04。互換性未確認。変更前に復旧手段を確保。

[リポジトリ](https://github.com/christopherowen/spark-ds41f)・[1209 release](https://github.com/christopherowen/spark-ds41f/releases/tag/spark-ds41f-1209)・[setup](https://github.com/christopherowen/spark-ds41f/blob/spark-ds41f-1209/docs/setup.md)・[公式モデル](https://huggingface.co/deepseek-ai/DeepSeek-V4.1-Flash-1017)

### Strata-DS

EXL3 2.9bpw Sparkレシピ、約625 GBストレージ、公開測定30.8 t/s（SSD上expertの一部省略あり）。公式MXFP4で省略なし9.6 t/sの開発者報告も調査時に確認。精度比較候補。

| 設定 | KL divergence（小さいほど近い） | 次トークン一致率 |
|---|---:|---:|
| 公式重み基準 | 0 | 100% |
| MXFP4・一部expert省略 | 0.0371 | 91.5% |
| EXL3 2.9bpw・tail skip無効 | 0.0532 | 90.2% |
| EXL3・一部expert省略 | 0.0622 | 89.4% |
| EXL3・標準設定 | 0.0740 | 88.6% |

当時の開発者によるコード・英語・中国語12,750トークン位置の報告。次トークン一致率はタスク正答率ではない。`DS41_SSD_TAIL_SKIP`（例：strata-deepseek-1017-exl3-2.9bpw.json）の無効化方法は現版で確認。ARM向けEXL3 CPUカーネル制約によるexpert省略の報告もあり、完全な近似排除は未確認。画像・長文速度も実装依存。

[Strata-DS](https://github.com/Jackwwg83/Strata-DS)・[DGX Spark guide](https://github.com/Jackwwg83/Strata-DS/blob/main/docs/DEEPSEEK_SPARK.md)

## 5. GLM-5.3-Flash / TensorFold

321B active18B、EXL3 2.5bpw、約100.3 GiB、43.7～44.7 t/s、32K prefill 1865 t/s、設定可能context 768Kという12月10日レシピの公開報告。Attention等は混合bit。DFlash2/MTPによる投機的デコード。DFlash2の一部重みは非商用ライセンスとの報告があり用途に応じMTP比較。

精度優先の設定案（未検証）：QUANT=2.5bpw、THINKING=1、REASONING_EFFORT=xhigh、CONTEXT=131072、PARALLEL=1、W8A8=0（prefill activation量子化回避候補）、DRAFTER=mtp、MEMORY_RESERVE_GIB=8。現版start.shの変数を確認。

[TensorFoldレシピ](https://github.com/MiaAI-Lab/GLM-5.3-Flash-1210-DGX-Spark)・[公開測定](https://mia-ai.net/models/GLM-5.3-Flash-Single-DGX-Spark)

## 6. Project Maya

x86（AVX2/AVX-512）向け実装をARM64/NEONへそのまま移行できない。一部EXL3形式はARM未対応との報告。SSD offloadと高bit重みの実機適合を確認。

| モデル・形式 | 公開重みサイズの調査値 |
|---|---:|
| GLM-5.3-Flash Maya-S（公開速度21.1 t/s） | 96.5 GB |
| GLM-5.3-Flash Maya-M | 116 GB |
| GLM-5.3-Flash Maya-L | 156.3 GB |
| GLM-5.3 Maya-XS / IQ2_M | 170 / 238.6 GB |
| DeepSeek-V4.1-Flash Maya-S | 340 GB |
| MiniMax-M3.1-Flash Maya-S | 122 GB |
| Hy4-Flash Maya-XS/S/M/L | 44.8 / 53 / 68.4 / 89.5 GB |
| Ling-3.2-air Maya-L | 59.2 GB |

Hy4-Flashは別途約63.4 GBのN-gram tableがSSDに必要とされた。Maya-L報告値は次トークン一致率96.6%、KL 0.012。Spark ARM64のMaya-L実測は調査時点で十分に確認できていない。

[Project Maya](https://github.com/mw00/project-maya)

## 7. その他

Ling-3.2-Flash：560B active25B、DeepSWE 72.1%、AA index 33という当時の報告。Spark単体未確認。[公式モデル](https://huggingface.co/inclusionAI/Ling-3.2-flash)

Qwen4-35B-A3BはBF16/Q8比較・画像候補。公開速度64.4 t/sの量子化版報告は実機未確認。大規模モデルと同条件で品質比較。

公開速度はモデル・量子化・prompt長・デコード・測定条件が異なるので厳密な順位付けに使用しない。[評価計画](validation.md)に基づく実タスク成功率を優先する。
