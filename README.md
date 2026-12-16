# qwen4-GSQ-3080

本版本在单张 RTX 3080 20 GB（WSL2 Ubuntu-24.04）上用 `Strata v0.2.30`（`strata 0.1.79`）加 68-SM 专项补丁运行 `Qwen4-35B-A3B GSQ-RCO IQ3_XXS`，同时保住 `327,680` 上下文和全部 `10,240 / 10,240` 专家常驻显存（零门铃图），思考模式解码中位数达到 `185.4–222.5 tok/s`（`code` 峰值 `245.4 tok/s`，`doc32k` Prefill `3,381.0 tok/s`，关思考 64 窗口代码改写单次 `345.1–359.0 tok/s`），相比原 `0230` 基线解码提升 `24.1%–47.2%`、长文 Prefill 提升 `93.0%`。已启用 CPU 版 `strata-vision` 原生图片理解（零额外显存）与 `ffmpeg` 抽帧视频支持（纯视觉、无音轨），文本解码无回退（`216.7 tok/s`）。

更新日期：2026-12-16。测试机：`cole007`（Windows + WSL2 Ubuntu-24.04，双路 Intel Xeon E5-2678 v3，WSL 可见 `98 GiB` 内存，RTX 3080 `20,480 MiB`，驱动 `610.88`，CUDA `13.0`，功耗上限 `230 W`，`PCIe Gen3 x16`）。

---

## 1. 仓库目录结构

```text
qwen4-GSQ-3080/
├── README.md                                          本文档（2026-12-16 最优版，含图片/视频）
├── docs/
│   └── 2026-12-07-initial-iq3xxs.md                   初版部署记录归档（25745511 / int8 KV / BF16 PLE）
├── src/                                               当前最优版完整源码快照（含 3080opt + 视觉/视频抽帧补丁，MIT）
├── configs/
│   ├── gsq-iq3xxs-3080opt-320k-8081.json              当前默认最优配置（IQ3_XXS，320K，kv-resident 196608，prefill 8192，LFUSE=1，CPU vision）
│   ├── gsq-iq3s-3080opt-229k-8081.json                高精度备用配置（IQ3_S，229K，kv-resident 163840）
│   ├── gsq-dflash2-s6-8081.json                       2026-12-07 历史配置
│   ├── gsq-dflash2-s6-8081-ctx262k.json               2026-12-07 历史配置
│   ├── gsq-nodf2-s2-8081.json                         2026-12-07 历史配置
│   └── reference-8080-qwen4-official-dflash2-s6-8080.json
├── scripts/
│   ├── dl-3080opt-assets.sh                           下载并校验 ngram-Q8_0 和 dflash2-q4_0-sel4.pack
│   ├── build-0230-3080opt.sh                          sm_86 + q4_lite + WINDOW_MAX_T=64 编译脚本
│   ├── start-8081-3080opt.sh                          启动或切换 8081（iq3xxs | iq3s）
│   ├── stop-8081-gsq.sh                               停止 8081
│   ├── dl-gsq.sh / prep-gsq.sh                        下载并转换 IQ3_XXS 主模型权重
│   └── build-gsq.sh / common-8081.sh / start-8081-gsq.sh  历史脚本
├── patches/
│   ├── strata-0230-3080opt.patch                      Strata-gsq-0230（884d957ed）上的 12 文件 3080 补丁
│   ├── strata-0230-vision-video.patch                 图片/视频支持补丁（frontend.py / server.py / app.js / video_frames.py）
│   ├── pr8514-merged-into-6172a47b.patch              2026-12-07 PR #8514 合并补丁
│   └── README.md                                      补丁说明与手动应用方式
└── bench/
    ├── bench_opt_think.py                             5 组速度压测脚本（chat / code / zh / doc4k / doc32k）
    ├── quality.py                                     8 题质量抽测脚本
    ├── run-gsq-test.sh                                历史一键测试脚本
    └── results/
        ├── session-20261214-3080opt/                  2026-12-14/15 五组对照原始 JSON/Log 及启动日志
        ├── session-20261207-222937/                   2026-12-07 历史数据
        └── deploy-logs/                               下载与转换日志
```

`src/` 已包含 `884d957ed`、`patches/strata-0230-3080opt.patch` 和 `patches/strata-0230-vision-video.patch` 的全部改动（不含 `.git`、`build-sm86`、`build-vision`）。仓库不存放模型权重、GGUF 或编译产物。

---

## 2. 优化了哪些内容

### 2.1 八项核心改动

1. **引擎升级并移植 68-SM RTX 3080 补丁**：以 `Strata-gsq-0230`（`884d957ed`，`strata 0.1.79`）为基线合入 12 文件补丁，开启 `STRATA_3080_DF2=1`（针对 68 SM Ampere 上 `Q4_0` DFlash2 投影表）、`STRATA_3080_HEAD_IL=1`（`Q6_K` 输出头预取）和 `STRATA_TOPK_SPLIT_AT=65536`（超 64K 切分段 Top-K 图），并用 `-DSTRATA_WINDOW_MAX_T=64` 编译。
2. **PLE 表从 `BF16`（`38.1 GiB`）改为 `Q8_0`（`20.3 GiB`）**：省下约 `17.8 GiB` 系统内存，热启动从 6–14 分钟缩短到约 `46 s`（专家加载 `35 s`），消除了 `98 GiB` 内存下未锁定大表引发的缺页卡顿（此前 `2026-12-14 20:29` 切换 `mtp1207` 时曾掉到 `0.4–13.6 tok/s`）。
3. **DFlash2 草稿头换为 `Q4_0 sel4` + 裁剪词表**：从 `qwen4-dflash2.q8_0.pack`（`515 MB`，`248,320` 词表，`397.9 MiB` draft head）切到 `dflash2-q4_0-sel4.pack`（`222.7 MB`）+ `draft_vocab.bin`（`106,299` 词表，`170.3 MiB` draft head，drafter `401 MiB`），同时移除旧脚本里的 `STRATA_DF2_HEAD=native`（该变量会绕过裁剪词表）。
4. **主模型切到 `IQ3_XXS` 并配 STRP 专家排序**：`10,240` 个路由专家占用 `11.28 GiB`（比 `IQ3_S` 的 `12.22 GiB` 少约 `0.94 GiB`），使用 `f0eef274...` 的 `40×256` 排序文件，配置里保留全部旧模型别名。
5. **按 WSL2 WDDM 显存边界校准 `--kv-resident 196608`**：全量 `327,680` 常驻显存（`kv_resident=0`）会让整卡占用升至 `19,959 / 20,480 MiB`（剩 `<300 MiB`），触发驱动显存外溢，使 `doc32k` Prefill 跌到 `660.9 tok/s`。改为 `--kv-resident 196608` 后，总上下文保持 `327,680`，`192K` 以内 KV 常驻显存，整卡压测峰值稳在 `19,103–19,572 MiB`（`>512 MiB` 安全线以上），同时保住 `10,240 / 10,240` 专家零门铃图。
6. **64 窗口后缀查找与会话缓存防抖**：启用 `--spec 8 --draft-cap 64 --lookup-max-t 64 --lookup-sizes 16,32,48,64`，并沿用 `--conversation-spill-dir`、`--conversation-cache-park-gain 4096`、`--conversation-cache-rewind-keep 4096`、`--prompt-cache-spread`，避免高并发每轮重复拷贝 `1–2 GiB` 快照（此前 `evictions=2~9`、单次停驻耗时 `5.6–8.1 s`）。
7. **2026-12-15 A/B 复调：`--prefill 8192` + `STRATA_LFUSE=1` + 去掉 `STRATA_DECODE_TIMING`**：在 `strata 0.1.79` 上打开 `STRATA_LFUSE=1` 并去掉诊断计时环境变量后，不触发 `8192` 分块的短提示（`chat`/`code`/`zh`）Decode 稳涨 `+3.6%–5.9%`；叠加 `--prefill 8192`（Prefill 阶段从 `1,930` 增至借用 `3,018` 个专家槽）后，`doc32k` Decode 再涨 `+15.5%`、Prefill 再涨 `+16.6%`。
8. **2026-12-16 启用 CPU 图片与 `ffmpeg` 抽帧视频支持**：编译 `terminal/tools/vision` 的自有视觉塔 `strata-vision`（CPU `24` 线程，常驻 `915 MB` RAM、零额外显存），加载元数据还原后的 `mmproj-Qwen4-35B-A3B-BF16.gguf`；同时新增 `terminal/serve/video_frames.py` 并修改 `frontend.py` / `server.py` / `web/app.js`，支持 OpenAI `video_url` 与网页端直接附带视频（均匀抽帧并带时间戳交给 `strata-vision`，仅画面无音轨，非原生 3D `<|video_pad|>`）。

### 2.2 同口径实测对比（2026-12-14 / 12-15）

测试命令：`BENCH_THINK=1 BENCH_SERVER_SAMPLING=1 python bench/bench_opt_think.py --runs 3 --groups chat,code,zh,doc4k,doc32k`。表内为 3 轮中位数，吞吐取引擎日志 `srv_decode_tps` / `srv_prefill_tps`，原始记录见 [bench/results/session-20261214-3080opt/](bench/results/session-20261214-3080opt/)。

| 场景 | 原 `0230` 基线<br>`IQ3_S` + `q8_0` df2 + `BF16 PLE` | `author-trial`<br>`9,314` 槽 + `reserve 1280` | `3080opt` 初调<br>`pf4096` + `LFUSE=0` + `TIMING=1` | 当前最优 `3080opt`<br>`pf8192` + `LFUSE=1` + 去 `TIMING` | 相对原 `0230` |
|---|---:|---:|---:|---:|---:|
| `chat` Decode (tok/s) | 139.2 | 165.2 | 177.4 | **185.4**（峰值 190.2） | +33.2% |
| `code` Decode (tok/s) | 176.3 | 199.7 | 214.7 | **222.5**（峰值 245.4） | +26.2% |
| `zh` Decode (tok/s) | 151.9 | 161.4 | 183.3 | **194.2**（峰值 197.7） | +27.8% |
| `doc4k` Decode / Prefill | 150.7 / 2,359.4（3.40 s） | 146.6 / 3,161.9（3.00 s） | 178.3 / 2,809.7（2.86 s） | **187.0 / 3,014.9（2.65 s）** | Decode +24.1%，Prefill +27.8% |
| `doc32k` Decode / Prefill | 131.4 / 1,751.7（24.11 s） | 155.7 / 2,973.8（14.17 s） | 167.5 / 2,898.9（14.49 s） | **193.4 / 3,381.0（12.46 s，峰值 3,466.6）** | Decode +47.2%，Prefill +93.0% |
| 整卡显存峰值 (MiB) | 19,523 | 19,655 | 19,103（空闲 1,163） | **19,572**（空闲 693，CUDA 空 1,629） | 安全 `>512 MiB` |

*(注：`kv_resident=0` 全塞 `327,680` KV 触及 WDDM 悬崖的对照数据也留在同目录 `bench-3080opt-kv0-wddm-cliff.*` 中：`doc32k` Prefill 跌至 `660.9 tok/s` / `58.29 s`。)*

另测一轮关思考、贪心、`64`-token 后缀窗口代码改写（`prompt=2,318`，`completion=512`，`temperature=0`，`seed=314159`，`reasoning_effort="none"`）：初调轮为 `359.0 tok/s`（`446/455` 接受），本次 `pf8192 + LFUSE=1` 轮为 `345.1 tok/s`（`451/684` 接受，`suffix drafts: 83/313` 属单次推测分支波动）。

`bench_opt_think.py` 日志里个别轮次的 `wall_s` 为负数（约 `-12 s`）或偏大（约 `+17.9 s`），来自 WSL2/Windows 约 15 秒的时钟跳变，不影响引擎内部单调时钟统计的 `srv_decode_tps` 和 `srv_prefill_tps`。

### 2.3 图片与视频实测（2026-12-16）

启用 CPU `strata-vision`（`915 MB` RAM，加载完成时 CUDA 空闲 `1,695 MiB`，整卡 `19,214 / 20,480 MiB`）+ `ffmpeg` 抽帧视频支持后，`/health` 返回 `"images": true, "videos": true`：

| 测试项 | 端到端耗时 | 解码速度 | 结果 |
|---|---:|---:|---|
| 四色象限 PNG（`image_url`） | `1.71 s` | `266.0 tok/s`（`36/55`） | 准确识别 Red / Green / Blue / Yellow |
| 3 秒红→绿→蓝 MP4（`video_url`） | `2.52 s` | `202.3 tok/s`（`4/7`） | 准确回答 `Red, green, blue.` |
| 纯文本回归（128 tok 思考） | — | `216.7 tok/s`（`78/118`） | 与启用前 `219.9 tok/s` 一致，无回退 |

---

## 3. 如何部署这个项目

以下命令在 WSL2 Ubuntu-24.04 中执行。前提：单张 RTX 3080 20 GB（10 GB / 12 GB 版不适用）、CUDA 13.0、GCC 13、Ninja、Python 3.12（含 Strata `server.py` 依赖）和至少 `60 GB` 可用本地 SSD 空间。换目录时同步修改脚本与 JSON 里的 `/home/yys/project/bigmodelproject`。

### 3.1 克隆仓库并拷贝源码

```bash
git clone https://github.com/tyloryang/qwen4-GSQ-3080.git
cp -r qwen4-GSQ-3080/src /home/yys/project/bigmodelproject/Strata-gsq-0230-3080opt
```

若你本地已有 `Strata-gsq-0230`（`884d957ed`）仓库，也可以只打补丁：

```bash
cd /home/yys/project/bigmodelproject/Strata-gsq-0230
git worktree add -b gsq-0230-3080opt /home/yys/project/bigmodelproject/Strata-gsq-0230-3080opt 884d957ed
cd /home/yys/project/bigmodelproject/Strata-gsq-0230-3080opt
git apply /path/to/qwen4-GSQ-3080/patches/strata-0230-3080opt.patch
```

### 3.2 编译引擎

```bash
bash qwen4-GSQ-3080/scripts/build-0230-3080opt.sh
```

期望输出末尾：

```text
strata 0.1.79
qsa_topk_policy_test: PASS
```

### 3.3 准备模型与配套文件

五个必需运行文件清单：

| 文件 | 大小（字节） | SHA-256 | 来源 |
|---|---:|---|---|
| `Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf` | 15,537,914,144 | `187f5736fdbb6e5a9446ac3b84f3f161a5c031fb29ebd0d413d62b7ed3d5457d` | `ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF` (`e16ce2d2`) |
| `Qwen4-35B-A3B-ngram-Q8_0.gguf` | 21,760,487,616 | `537fac733dd303202d4d13e517fd27eb0726b4e6452a45ae6540fa5db067ba0e` | `ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF` (`5ad37d06`) |
| `dflash2-q4_0-sel4.pack` | 222,655,488 | `5998c27230a728413d0011a3f9522ea9f856b1ccd8d7f078c4a3335b62ff008b` | `alesha-pro/Qwen4-35B-A3B-GSQ-RCO-Uncensored-GGUF` (`59f77ab1`) |
| `expert-profile.bin`（40×256 STRP v1） | 81,944 | `f0eef27456a0425c73ca7716305f1cd847d43d908823df699ad0badaf4f887fa` | 40×256 专家排序表 |
| `draft_vocab.bin`（106,299 词表） | 425,196 | `b1e1d3a7a9e4bf862dcd5923ce661fb59bbd07907e594df5cf86a62ac235cb91` | 源码 `src/terminal/data/draft_vocab.bin` |
| `mmproj-Qwen4-35B-A3B-BF16.gguf`（图片/视频可选） | 902,822,368 | `1beaf1fe78ba5a6adfbcf3dd58e40997562f015bb1c126253d55fd11f4d186ab` | `ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF`（`5ad37d06`，原 SHA `93d26db1...`）经 `restore_mmproj.py` 还原元数据 |

如需启用图片与视频：

```bash
# 1) 编译 CPU 视觉塔（无 llama.cpp 依赖）
cmake -S /home/yys/project/bigmodelproject/Strata-gsq-0230-3080opt/terminal/tools/vision \
      -B /home/yys/project/bigmodelproject/Strata-gsq-0230-3080opt/build-vision \
      -G Ninja -DCMAKE_BUILD_TYPE=Release -DSTRATA_PORTABLE=OFF
cmake --build /home/yys/project/bigmodelproject/Strata-gsq-0230-3080opt/build-vision --target strata-vision -j 12

# 2) 准备静态 ffmpeg / ffprobe（放入 ~/.local/bin，免 sudo；仅视频抽帧需要）
#    例如解压 BtbN/FFmpeg-Builds 的 ffmpeg-master-latest-linux64-gpl.tar.xz 中的 bin/ffmpeg 和 bin/ffprobe

# 3) 若使用未合入视觉/视频补丁的旧源码树，应用补丁
git apply /path/to/qwen4-GSQ-3080/patches/strata-0230-vision-video.patch
```

下载 `Q8_0` PLE 表与 `dflash2-q4_0-sel4.pack`：

```bash
export HTTPS_PROXY=http://192.168.9.111:7890 HTTP_PROXY=http://192.168.9.111:7890
bash qwen4-GSQ-3080/scripts/dl-3080opt-assets.sh
```

`IQ3_XXS` 主模型分片 1 的下载和拆包转换沿用 `scripts/dl-gsq.sh`（可跳过其中的 `BF16` n-gram 表）和 `scripts/prep-gsq.sh`（执行 `qwen4_split_gguf.py` 和 `iq_pack.py --compat-bf16`），具体命令见 [docs/2026-12-07-initial-iq3xxs.md](docs/2026-12-07-initial-iq3xxs.md)。若配置中引用 `/home/yys/project/bigmodelproject/strata-3080-author/src/terminal/data/draft_vocab.bin`，也可改为指向 `Strata-gsq-0230-3080opt/terminal/data/draft_vocab.bin`（先核对 SHA-256 为 `b1e1d3a7...`）。

### 3.4 复制配置并启动

```bash
mkdir -p /home/yys/project/bigmodelproject/Strata-data/gsq/scripts
cp qwen4-GSQ-3080/configs/gsq-iq3xxs-3080opt-320k-8081.json \
   qwen4-GSQ-3080/configs/gsq-iq3s-3080opt-229k-8081.json \
   qwen4-GSQ-3080/scripts/start-8081-3080opt.sh \
   /home/yys/project/bigmodelproject/Strata-data/gsq/scripts/
chmod +x /home/yys/project/bigmodelproject/Strata-data/gsq/scripts/start-8081-3080opt.sh

# 启动默认最优版（320K IQ3_XXS + kv-resident 196608）
bash /home/yys/project/bigmodelproject/Strata-data/gsq/scripts/start-8081-3080opt.sh iq3xxs

# 切到高精度 IQ3_S 备用版（229K + kv-resident 163840）
bash /home/yys/project/bigmodelproject/Strata-data/gsq/scripts/start-8081-3080opt.sh iq3s
```

期望输出：

```text
8081 ready: {"id": "...", "object": "chat.completion", ..., "choices": [{"index": 0, "message": {"role": "assistant", "content": "OK."
3080opt (iq3xxs) is serving on 0.0.0.0:8081
```

停止服务：

```bash
bash qwen4-GSQ-3080/scripts/stop-8081-gsq.sh
```

### 3.5 启动验收检查

打开 `bench/results/session-20261214-3080opt/engine-startup-pf8192-lfuse1.log` 对照本机引擎日志，确认出现以下 6 行：

```text
strata generate: KV streaming: 196608 of 327680 cells per QSA layer in VRAM, the K/V in 2.49 GiB of pinned RAM
strata generate: expert cache 10240 slots, 11.28 GiB of VRAM; policy is
strata serve: the prompt path borrows 3018 CUDA0 cache slots (3.33 GiB)
strata verify: window up to 64 tokens, 304.6 MiB of device buffers (100% VRAM resident: zero-doorbell graph)
strata dflash2: 106299-token draft head (170.3 MiB), drafter 401 MiB of VRAM (Q4_0 weights)
strata serve: 1629 MiB of VRAM free with everything loaded
```

---

## 4. 核心参数详解

配置全文见 [configs/gsq-iq3xxs-3080opt-320k-8081.json](configs/gsq-iq3xxs-3080opt-320k-8081.json)。

### 4.1 显存与上下文参数

| 参数 | 值 | 说明 |
|---|---|---|
| `--max-context` | `327680` | 总上下文容量（输入 + 输出）。超过模型原生训练长度 `262,144` 时引擎会提示未开 RoPE 缩放，实际跑超 `262K` 出现退化可加 `--rope-scaling yarn --rope-scale 1.25` |
| `--kv` | `k8v4` | K 用 INT8、V 用旋转 Q4_0，每单元 `816 B`（`int8` 为 `1,056 B`） |
| `--kv-resident` | `196608` | 每个 QSA 层常驻显存 `192K` 位置，完整 KV 另在 `2.49 GiB` 锁页内存中。保住 `10,240` 专家全驻留并给 WSL2 WDDM 留出约 `1.1 GiB` 余量 |
| `--expert-cache` | `auto` | 按剩余显存自动分配专家槽，本配置装满全部 `10,240` 个专家（`11.28 GiB`） |
| `--vram-reserve-mib` | `512` | 引擎分配期保留给其他程序的显存。WSL2 下不要照搬原生 Linux 的 `1280`，否则专家槽会被压到 `9,314` |
| `--prefill` | `8192` | Prefill 批大小（运行时临时借用 `3,018` 个专家槽 / `3.33 GiB`，长文 Prefill 提升显著） |

### 4.2 推测解码与后缀查找参数

| 参数 | 值 | 说明 |
|---|---|---|
| `--draft` / `--draft-fallback` | `dflash2` / `none` | 仅加载 DFlash2，不加载 MTP 层（省约 `0.9 GiB` 显存给专家缓存） |
| `--draft-model` | `dflash2-q4_0-sel4.pack` | `Q4_0 sel4` 草稿头（`222.7 MB`），配合 `STRATA_3080_DF2=1` 命中专属投影表 |
| `--draft-tap` / `--draft-conf` | `block-input` / `0.35` | 挂载层输入特征；selector 概率乘积低于 `0.35` 时截断草稿窗口 |
| `--mtp-draft-vocab` | `draft_vocab.bin` | `106,299` 裁剪词表，显存从 `397.9 MiB` 降到 `170.3 MiB` |
| `--spec` / `--draft-cap` | `8` / `64` | DFlash2 验证步数与最大窗口宽度（需 `-DSTRATA_WINDOW_MAX_T=64` 编译） |
| `--lookup-max-t` / `--lookup-sizes` | `64` / `16,32,48,64` | 重复文本/代码改写时启用最多 64 token 的后缀查找验证图 |

### 4.3 缓存、采样与环境变量

| 参数 / 变量 | 值 | 说明 |
|---|---|---|
| `--prompt-cache` / `--prompt-cache-spread` | `12` / 开启 | 从对话末尾向前回溯分散保存 12 个检查点，局部改写历史时只重算修改点之后的内容 |
| `--conversation-cache-mib` / `--conversation-cache-slots` | `24576` / `8` | 停驻会话的 RAM 预算（`24 GiB`）和最大槽位数 |
| `--conversation-cache-min-tokens` | `8192` | 短请求不挤占长会话槽位 |
| `--conversation-cache-park-gain` | `4096` | 会话推进超过 `4096` tokens 才重写快照，避免每轮多出几百 token 就做整份拷贝 |
| `--conversation-cache-rewind-keep` | `4096` | 客户端剥离上一轮思考文本回退不超过 `4096` tokens 时跳过无意义停驻 |
| `--conversation-spill-dir` | `.../Strata-data/gsq/spill` | 本地 SSD 二级溢出（引擎默认上限 `min(32 GiB, 剩余空间的 1/4)`） |
| `STRATA_3080_DF2` / `STRATA_3080_HEAD_IL` | `1` / `1` | 68-SM RTX 3080 补丁开关 |
| `STRATA_TOPK_SPLIT_AT` | `65536` | 上下文达 `65,536` 后切换分段 Top-K 图 |
| `STRATA_SELECT_TWO_PASS` / `STRATA_LFUSE` / `STRATA_NO_ARENA_THP` | `1` / `1` / `1` | 两阶段 QSA 评分、融合 shared expert gate 与 router GEMV（实测 `0.1.79` 上优于 `0`）、关闭 arena 透明大页；已移除日常不必要的 `STRATA_DECODE_TIMING` |
| `STRATA_DF2_HEAD` | **不要设置** | 若设为 `native`，引擎会忽略 `draft_vocab.bin` 并回退到 `248,320` 全词表 |
| `--vision` / `"vision"` | 开启 / CPU `24` 线程 | 使用 `build-vision/bin/strata-vision` + `mmproj-Qwen4-35B-A3B-BF16.gguf`（`gpu: false`、`max_tokens: 1024`，零额外显存、常驻约 `915 MB` RAM） |
| `STRATA_VIDEO_MAX_FRAMES` / `STRATA_VIDEO_FPS` / `STRATA_VIDEO_MAX_SIDE` | 默认 `12` / 自动 / `640` | 控制 `video_frames.py` 对 `video_url` 的均匀抽帧数量（1–32）、帧率与长边缩放（128–1280 px）；也可在单个请求块中传同名字段覆盖。仅画面无音轨 |
| `aliases` | 含 `qwen4-35b-a3b-gsq-iq3s`、`qwen4-35b-a3b-gsq`、`qwen4-35b-a3b` | 兼容现有客户端模型名 |
| `host` / `port` / `api_monitor` | `0.0.0.0` / `8081` / `true` | 当前无 `api_key`，仅限可信内网使用；`api_monitor` 会在内存保留最近 100 条请求与回答并暴露 `/api-monitor` |

注：默认未挂 `qwen4-35b-a3b-cvec-nht.gguf` 控制向量；JSON 中的 `"effort_position": "end"` 对 Qwen4 家族会被 `server.py` 忽略（Qwen4 模板把 `Reasoning effort is set to X.` 固定在首条系统消息里）。双路 Xeon 机器在 `start-8081-3080opt.sh` 里用 `taskset -c 0-23` 绑单颗 CPU，单路机器可去掉该前缀。

---

## 5. 常见故障与处理

### `below 512 MiB ... decode can then fall to a few tokens a second`

触发原因：把 `--kv-resident` 设成 `0`（全量 `327,680` 驻留）或过高，加上 Windows WDDM 桌面占用后整卡剩余 `<512 MiB`，触发显存往系统内存外溢，`doc32k` Prefill 会跌到 `660 tok/s` 左右。

处理：设为 `--kv-resident 196608`；若桌面还有其他重度显存程序，依次下调至 `163840` 或 `131072`。

### 日志未出现 `106299-token draft head`

触发原因：启动脚本或 JSON `env` 中残留了 `STRATA_DF2_HEAD=native`。

处理：删除 `STRATA_DF2_HEAD`，确认 `--mtp-draft-vocab` 指向正确的 `draft_vocab.bin` 并重启。

### `expert cache` 小于 `10,240` 个槽位

触发原因：照搬原生 Linux 配置里的 `--vram-reserve-mib 1280`，WSL2 下会被缩减到 `9,314` 槽，失去 `zero-doorbell graph`。

处理：改为 `--vram-reserve-mib 512` 并配合 `--kv-resident 196608`。

### `the PLE table (20.3 GiB) was not locked in RAM ... RLIMIT_MEMLOCK`

触发原因：WSL 普通用户默认 `ulimit -Sl` / `ulimit -Hl` 均为 `65536` KiB（64 MiB）。

处理：不影响启动与正常速度，但引擎提示锁定后 Decode 最高可再快约 6%。如需启用，以 root 调整 WSL `/etc/security/limits.conf` 并在启动前执行 `ulimit -l unlimited`。

### `nvidia-smi -pl 205` 报错 `Insufficient Permissions`

触发原因：Windows 下修改 GPU 功耗上限需要管理员权限。当前 `230 W` 上限满载温度约 `78–83 °C`，不要照搬原生 Linux 的 `320 W` 功耗墙或固定 `40%` 风扇。

处理：如需进一步降温降噪，右键以管理员身份打开 PowerShell 手动执行：

```powershell
nvidia-smi -pl 205
```

### 回滚到上一版 `0230`

停止当前 `8081` 服务后，用原有 `Strata-gsq-0230` 目录及 `gsq-iq3s-dflash2-s6-8081-0230.json`（或 `gsq-iq3s-mtp1207-dflash2-s6-8081-0230.json`）重新拉起即可。初版 `2026-12-07` 配置与回滚命令见 [docs/2026-12-07-initial-iq3xxs.md](docs/2026-12-07-initial-iq3xxs.md)。
