# qwen4-GSQ-3080

本仓库记录在单张 **RTX 3080 20 GB（sm_86，Windows + WSL2 Ubuntu-24.04）** 上用 Strata 部署 **Qwen4-35B-A3B GSQ-RCO** 的最优配置、补丁、脚本与实测数据。通过合并 `v0.2.30`（`strata 0.1.79`）、68-SM 专项内核补丁、`Q8_0` PLE 表、`Q4_0 sel4` DFlash2 裁剪词表和 WSL2 WDDM 显存边界校准（`--kv-resident 196608`），服务同时保留 `327,680` 上下文和全部 `10,240 / 10,240` 专家常驻显存（零门铃图）。

更新日期：2026-12-14（UTC+8）。初版（2026-12-07，`Strata-gsq 25745511`、`int8 KV`、`BF16 PLE`）归档在 [docs/2026-12-07-initial-iq3xxs.md](docs/2026-12-07-initial-iq3xxs.md)。

## 1. 适用前提与硬件环境

以下参数和结果均在 `cole007` 上实测得到，换机时需核对显存可用量、内存与散热：

| 项目 | 实测值 |
|---|---|
| GPU | 单卡 NVIDIA GeForce RTX 3080 **20 GB**（20,480 MiB，sm_86，68 SM），普通 10 GB / 12 GB 版不适用 |
| 驱动 / CUDA | Driver `610.88`，CUDA `13.0`（`/usr/local/cuda-13.0`） |
| 功耗墙 / PCIe | `230 W` 上限（板卡默认 `320 W`，因满载温度达 `80–83 °C` 不建议解锁），`PCIe Gen3 x16` |
| CPU | 双路 Intel Xeon E5-2678 v3 @ 2.50GHz（2×12C/24T，共 48 逻辑线程）；启动脚本用 `taskset -c 0-23` 锁单颗 CPU |
| 系统内存 | WSL 可见 `98 GiB`（宿主机 `128 GB`），Swap `32 GiB` |
| 系统 | Windows + WSL2 Ubuntu-24.04（WDDM 模式，桌面会额外占用约 `0.7–1.0 GiB` 显存） |

## 2. 仓库目录

```text
qwen4-GSQ-3080/
├── README.md                                          本文档（2026-12-14 最优版）
├── docs/
│   └── 2026-12-07-initial-iq3xxs.md                   初版部署记录归档
├── configs/
│   ├── gsq-iq3xxs-3080opt-320k-8081.json              当前最优配置（IQ3_XXS，320K，kv-resident 196608）
│   ├── gsq-iq3s-3080opt-229k-8081.json                高精度备用配置（IQ3_S，229K，kv-resident 163840）
│   ├── gsq-dflash2-s6-8081.json                       2026-12-07 历史配置
│   ├── gsq-dflash2-s6-8081-ctx262k.json               2026-12-07 历史配置
│   ├── gsq-nodf2-s2-8081.json                         2026-12-07 历史配置
│   └── reference-8080-qwen4-official-dflash2-s6-8080.json
├── scripts/
│   ├── build-0230-3080opt.sh                          v0.2.30 + 3080 补丁编译脚本（WINDOW_MAX_T=64）
│   ├── dl-3080opt-assets.sh                           下载并校验 ngram-Q8_0 和 dflash2-q4_0-sel4.pack
│   ├── start-8081-3080opt.sh                          启动或切换 8081（iq3xxs | iq3s）
│   ├── stop-8081-gsq.sh                               停止 8081
│   ├── common-8081.sh                                 旧版共用函数
│   ├── dl-gsq.sh / prep-gsq.sh / build-gsq.sh / start-8081-gsq.sh   历史脚本
├── patches/
│   ├── strata-0230-3080opt.patch                      移植到 Strata-gsq-0230（884d957ed）的 3080 补丁
│   ├── pr8514-merged-into-6172a47b.patch              2026-12-07 PR #8514 合并补丁
│   └── README.md                                      两份补丁的说明与应用方式
├── bench/
│   ├── bench_opt_think.py                             5 组速度压测脚本（chat/code/zh/doc4k/doc32k）
│   ├── quality.py                                     8 题质量抽测脚本
│   ├── run-gsq-test.sh                                历史一键测试脚本
│   └── results/
│       ├── session-20261214-3080opt/                  2026-12-14 四组对照原始数据与启动日志
│       ├── session-20261207-222937/                   2026-12-07 历史数据
│       └── deploy-logs/
└── src/                                               Strata-gsq-0230-3080opt 完整源码快照（884d957ed + 3080 补丁）
```

> 说明：`src/` 已同步为当前最优版 `Strata-gsq-0230-3080opt` 完整源码快照（9,463 个文件，约 168.8 MiB，不含 `.git` 与 `build-sm86`，MIT 许可证见 `src/LICENSE`），可以直接拷贝编译；若从 `Strata-gsq-0230`（`884d957ed`）自行重建，则应用 [patches/strata-0230-3080opt.patch](patches/strata-0230-3080opt.patch)。

## 3. 核心优化与实测结果（2026-12-14）

### 3.1 同口径 5 组基准（开启思考，3 轮中位数，引擎日志 `srv_*_tps`）

测试脚本为 `bench/bench_opt_think.py`（`BENCH_THINK=1 BENCH_SERVER_SAMPLING=1 --runs 3 --groups chat,code,zh,doc4k,doc32k`）。原始输出位于 [bench/results/session-20261214-3080opt/](bench/results/session-20261214-3080opt/)。

| 场景 | 原 `0230` 基线<br>`IQ3_S` + `q8_0` df2 + `BF16 PLE` | `author-trial`<br>`9,314` 槽 + `reserve 1280` | `0230-3080opt` (`kv_resident=0`)<br>WDDM 余量 `<300 MiB` | **当前最优 `0230-3080opt`**<br>`kv-resident 196608` + `10,240` 零门铃 | 相对原 `0230` |
|---|---:|---:|---:|---:|---:|
| `chat` Decode (tok/s) | 139.2 | 165.2 | 142.4 | **177.4**（峰值 179.7） | **+27.4%** |
| `code` Decode (tok/s) | 176.3 | 199.7 | 201.1 | **214.7**（峰值 218.0） | **+21.8%** |
| `zh` Decode (tok/s) | 151.9 | 161.4 | 163.7 | **183.3**（峰值 184.5） | **+20.7%** |
| `doc4k` Decode / Prefill | 150.7 / 2,359.4（3.40 s） | 146.6 / 3,161.9（3.00 s） | 113.8 / 666.5（8.17 s） | **178.3 / 2,809.7（2.86 s）** | Decode **+18.3%** |
| `doc32k` Decode / Prefill | 131.4 / 1,751.7（24.11 s） | 155.7 / 2,973.8（14.17 s） | 116.6 / 660.9（58.29 s） | **167.5 / 2,898.9（14.49 s）** | Decode **+27.5%**，Prefill **+65.5%** |
| 整卡显存峰值 (MiB) | 19,523 | 19,655 | 19,959 | **19,103**（空闲 1,163） | 少 420 MiB |

### 3.2 关思考、贪心、`64`-token 后缀窗口补充实测

- 请求：40 个 Python 函数重命名（`prompt=2,318`，`completion=512`，`temperature=0`，`seed=314159`，`reasoning_effort="none"`）。
- 结果：`512 generated in 1426 ms (359.0 tok/s)`，`drafts accepted 446 of 455`，`avg T 7.89`，`7.76 tokens/window`，`KV streaming: 99.74%` 命中显存。

### 3.3 改动拆解：为什么这样配最快

1. **PLE 表从 `BF16`（`38.1 GiB`）换为 `Q8_0`（`20.3 GiB`）**：省下约 `17.8 GiB` 系统内存，热启动从 6–14 分钟降到约 **46 秒**（专家加载 `35 s`）。此前 `98 GiB` 内存里未锁定的 `38.1 GiB` BF16 表曾引发缺页抖动（2026-12-14 `20:29` 切换 `mtp1207` 时短请求掉到 `0.4–13.6 tok/s`）。
2. **DFlash2 草稿头从 `q8_0`（`515 MB` / `248,320` 词表）换为 `dflash2-q4_0-sel4.pack`（`222.7 MB` / `106,299` 词表）**：`draft head` 显存从 `397.9 MiB` 降到 `170.3 MiB`，drafter 降到 `401 MiB`，并移除启动脚本中的 `STRATA_DF2_HEAD=native`（该变量会强制忽略裁剪词表）。
3. **主模型切到 `IQ3_XXS` + STRP `expert-profile.bin`**：`10,240` 个路由专家总占 `11.28 GiB`（比 `IQ3_S` 的 `12.22 GiB` 少约 `0.94 GiB`），腾出显存给更大 KV 池和 64 窗口缓冲。
4. **移植 3080 专项补丁 + `STRATA_WINDOW_MAX_T=64`**：在 `Strata-gsq-0230`（`0.1.79`）上启用 `STRATA_3080_DF2=1`、`STRATA_3080_HEAD_IL=1`、`STRATA_TOPK_SPLIT_AT=65536` 与 `--spec 8 --draft-cap 64 --lookup-max-t 64 --lookup-sizes 16,32,48,64`。
5. **WSL2 WDDM 下校准 `--kv-resident 196608`**：全塞 `327,680`（`kv_resident=0`）时，虽然 `10,240` 专家也在显存，但整卡占用达 `19,959 / 20,480 MiB`（剩 `<300 MiB`），触发 WDDM `<512 MiB` 显存外溢导致 `doc32k` Prefill 跌到 `660.9 tok/s`。改成 `--kv-resident 196608` 后，总上下文保持 `327,680`，`192K` 以内 KV 驻留显存，整卡余出 `1,163 MiB`，Prefill 恢复到 `2,898.9 tok/s`（峰值 `3,035.9 tok/s`）。
6. **会话缓存防抖与 SSD 二级溢出（2026-12-11 验证并延续）**：启用 `--conversation-spill-dir`、`--conversation-cache-park-gain 4096`、`--conversation-cache-rewind-keep 4096`、`--prompt-cache-spread`，解决高并发下每轮 `1–8 s` 重复拷贝与 `evictions=2~9` 抖动。

*(注：`bench_opt_think.py` 日志里个别 `code` 轮次出现 `wall_s` 为负数，属压测脚本客户端计时问题；表内吞吐均取自引擎日志 `srv_decode_tps` / `srv_prefill_tps`。)*

## 4. 部署步骤

以下命令在 WSL2 Ubuntu-24.04 中执行。若安装路径不是 `/home/yys/project/bigmodelproject`，请同步替换脚本和 JSON 中的绝对路径。

### 4.1 准备依赖文件与校验值

仓库不包含权重、GGUF 或编译产物。所需五个核心运行文件：

| 文件 | 大小（字节） | SHA-256 | 来源 |
|---|---:|---|---|
| `Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf` | 15,537,914,144 | `187f5736fdbb6e5a9446ac3b84f3f161a5c031fb29ebd0d413d62b7ed3d5457d` | `ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF` (`e16ce2d2`) |
| `Qwen4-35B-A3B-ngram-Q8_0.gguf` | 21,760,487,616 | `537fac733dd303202d4d13e517fd27eb0726b4e6452a45ae6540fa5db067ba0e` | `ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF` (`5ad37d06`) |
| `dflash2-q4_0-sel4.pack` | 222,655,488 | `5998c27230a728413d0011a3f9522ea9f856b1ccd8d7f078c4a3335b62ff008b` | `alesha-pro/Qwen4-35B-A3B-GSQ-RCO-Uncensored-GGUF` (`59f77ab1`) |
| `expert-profile.bin`（40×256 STRP v1） | 81,944 | `f0eef27456a0425c73ca7716305f1cd847d43d908823df699ad0badaf4f887fa` | 按 40×256 专家排序重建 |
| `draft_vocab.bin`（106,299 词表） | 425,196 | `b1e1d3a7a9e4bf862dcd5923ce661fb59bbd07907e594df5cf86a62ac235cb91` | 随源码 `terminal/data/draft_vocab.bin` 提供 |

下载 `Q8_0` PLE 表和 `dflash2-q4_0-sel4.pack`：

```bash
export HTTPS_PROXY=http://192.168.9.111:7890 HTTP_PROXY=http://192.168.9.111:7890  # 无需代理可省略
bash scripts/dl-3080opt-assets.sh
```

`IQ3_XXS` 主模型的下载与手动拆包转换（`qwen4_split_gguf.py` + `iq_pack.py --compat-bf16`）沿用 `scripts/dl-gsq.sh` 和 `scripts/prep-gsq.sh`，详见归档文档 [docs/2026-12-07-initial-iq3xxs.md](docs/2026-12-07-initial-iq3xxs.md)。

### 4.2 应用补丁并编译引擎

在 `Strata-gsq-0230`（`884d957ed`）工作树上创建分支并打补丁（详见 [patches/README.md](patches/README.md)）：

```bash
cd /home/yys/project/bigmodelproject/Strata-gsq-0230
git worktree add -b gsq-0230-3080opt /home/yys/project/bigmodelproject/Strata-gsq-0230-3080opt 884d957ed
cd /home/yys/project/bigmodelproject/Strata-gsq-0230-3080opt
git apply /path/to/qwen4-GSQ-3080/patches/strata-0230-3080opt.patch
bash /path/to/qwen4-GSQ-3080/scripts/build-0230-3080opt.sh
```

期望输出末尾：

```text
strata 0.1.79
qsa_topk_policy_test: PASS
```

### 4.3 复制配置并启动服务

将 `configs/gsq-iq3xxs-3080opt-320k-8081.json`、`configs/gsq-iq3s-3080opt-229k-8081.json` 和 `scripts/start-8081-3080opt.sh` 放到 `/home/yys/project/bigmodelproject/Strata-data/gsq/scripts/`，然后执行：

```bash
# 启动默认最优配置：320K IQ3_XXS + kv-resident 196608
bash /home/yys/project/bigmodelproject/Strata-data/gsq/scripts/start-8081-3080opt.sh iq3xxs

# 如需更高量化精度（保留同套新引擎、Q8_0 PLE 与 Q4_0 草稿头）
bash /home/yys/project/bigmodelproject/Strata-data/gsq/scripts/start-8081-3080opt.sh iq3s
```

期望输出：

```text
8081 ready: {"id": "...", "object": "chat.completion", ..., "choices": [{"index": 0, "message": {"role": "assistant", "content": "OK."
3080opt (iq3xxs) is serving on 0.0.0.0:8081
```

启动日志（已保存于 [bench/results/session-20261214-3080opt/engine-startup-kv192k.log](bench/results/session-20261214-3080opt/engine-startup-kv192k.log)）需核对以下关键行：

```text
strata generate: KV streaming: 196608 of 327680 cells per QSA layer in VRAM, the K/V in 2.49 GiB of pinned RAM
strata generate: expert cache 10240 slots, 11.28 GiB of VRAM; policy is
strata serve: every expert is in the GPU cache (10240 of 10240): the CPU prefill share has nothing to take
strata verify: window up to 64 tokens, 304.6 MiB of device buffers (100% VRAM resident: zero-doorbell graph)
strata dflash2: 106299-token draft head (170.3 MiB), drafter 401 MiB of VRAM (Q4_0 weights)
strata serve: conversation cache: SSD tier in .../spill/..., up to 32768 MiB
strata serve: 1481 MiB of VRAM free with everything loaded
```

## 5. 核心参数与环境变量说明

对应 [configs/gsq-iq3xxs-3080opt-320k-8081.json](configs/gsq-iq3xxs-3080opt-320k-8081.json)：

| 参数 / 环境变量 | 当前值 | 作用 |
|---|---|---|
| `--max-context` | `327680` | 总上下文上限（含输入和输出） |
| `--kv` / `--kv-resident` | `k8v4` / `196608` | 混合量化 KV；`192K` 以内常驻显存，超出部分从 `2.49 GiB` 锁页内存流式读取，规避 WSL2 WDDM 显存外溢 |
| `--expert-cache` / `--vram-reserve-mib` | `auto` / `512` | 自动分配专家槽；WSL2 下实测 `512` 可保住 `10,240 / 10,240` 全驻留且留出 `>1 GiB` 整卡余量 |
| `--prefill` | `4096` | Prefill 批大小 |
| `--spec` / `--draft-cap` / `--lookup-max-t` | `8` / `64` / `64` | DFlash2 推测步数与后缀查找最大窗口 |
| `--lookup-sizes` | `16,32,48,64` | 额外预捕获的后缀查找图尺寸 |
| `--prompt-cache` / `--prompt-cache-spread` | `12` / 开启 | 从末尾回溯分散保存检查点，局部改写历史时减少重算 |
| `--conversation-cache-mib` / `--conversation-cache-slots` | `24576` / `8` | 主机内存会话缓存上限与槽位数 |
| `--conversation-cache-min-tokens` | `8192` | 短请求不占用长会话槽位 |
| `--conversation-cache-park-gain` / `--conversation-cache-rewind-keep` | `4096` / `4096` | 避免每轮新增几百 token 或剥离思考文本后重复拷贝整份快照 |
| `--conversation-spill-dir` | `.../Strata-data/gsq/spill` | 本地 SSD 二级溢出（引擎默认上限 `min(32 GiB, 剩余空间的 1/4)`） |
| `STRATA_3080_DF2` / `STRATA_3080_HEAD_IL` | `1` / `1` | 68-SM Ampere 补丁开关（`Q4_0` DFlash2 投影与 `Q6_K` 输出头预取） |
| `STRATA_TOPK_SPLIT_AT` | `65536` | 上下文过 `65,536` 后切分段 Top-K 图 |
| `STRATA_SELECT_TWO_PASS` / `STRATA_LFUSE` / `STRATA_NO_ARENA_THP` | `1` / `0` / `1` | 两阶段 QSA 评分、关闭默认 `LFUSE`、关闭 arena 透明大页 |
| `STRATA_DF2_HEAD` | **不设置** | 切勿保留 `native`，否则引擎会忽略 `draft_vocab.bin` 并回退到 `248,320` 全词表 |
| `aliases` | 包含 `qwen4-35b-a3b-gsq-iq3s`、`qwen4-35b-a3b-gsq`、`qwen4-35b-a3b` 等 | 兼容既有客户端，不用改模型名 |

注：默认未挂载改变回答分布的 `qwen4-35b-a3b-cvec-nht.gguf` 控制向量；JSON 中的 `"effort_position": "end"` 在 `server.py` 里对 Qwen4 家族会被自动忽略（Qwen4 模板把 `Reasoning effort is set to X.` 固定在首条系统消息中）。

## 6. 常见故障与处理

### `below 512 MiB ... decode can then fall to a few tokens a second`

- 原因：`--kv-resident` 设得过大（或设为 `0` 全塞 `327,680`），Windows WDDM 桌面加模型占满 `20,480 MiB`，触发显存往系统内存换出。
- 处理：使用 `--kv-resident 196608`（若仍低于 `512 MiB`，调到 `163840` 或 `131072`）。

### 启动后未打印 `106299-token draft head`

- 原因：启动环境或配置里残留了 `STRATA_DF2_HEAD=native`。
- 处理：删掉 `STRATA_DF2_HEAD=native`，并确认 `--mtp-draft-vocab` 指向 `draft_vocab.bin`。

### `expert cache` 少于 `10,240` 个槽位

- 原因：照搬原生 Linux 的 `--vram-reserve-mib 1280` 会把 WSL2 下的专家槽压到 `9,314`，失去 `100% VRAM resident: zero-doorbell graph`。
- 处理：改回 `--vram-reserve-mib 512` 并用 `--kv-resident 196608` 平衡显存。

### `nvidia-smi -pl 205` 报错 `Insufficient Permissions`

- 原因：Windows 下修改 GPU 功耗上限需要管理员权限。
- 处理：当前满载（`230 W`）峰值温度约 `78–83 °C`，如需进一步降温静音，右键以管理员身份打开 PowerShell 手动执行 `nvidia-smi -pl 205`。

### `the PLE table (20.3 GiB) was not locked in RAM ... RLIMIT_MEMLOCK`

- 原因：WSL 普通用户默认 `ulimit -Sl` / `ulimit -Hl` 均为 `65536` KiB（64 MiB）。
- 处理：不影响运行，日志提示锁定最高可提速约 6% Decode；若需启用，由 root 修改 WSL 的 `/etc/security/limits.conf` 并在启动前执行 `ulimit -l unlimited`。

## 7. 风险与注意事项

- **网络安全**：`configs/gsq-iq3xxs-3080opt-320k-8081.json` 监听 `0.0.0.0:8081` 且未设 `api_key`，同时开启了 `"api_monitor": true`（内存保留最近 100 条请求的 prompt 和回答，`/api-monitor` 对所有能访问 `8081` 的设备可读）。仅限可信内网使用；若暴露到不可信网络，应改为 `127.0.0.1`、配置 `api_key` 或关闭 `api_monitor`。
- **超长上下文外推提示**：引擎启动日志会提示 `--max-context 327680` 超过模型原生训练长度 `262,144` 且未开启 RoPE 缩放；若实际使用超过 `262K` 发现检索退化，可加上 `--rope-scaling yarn --rope-scale 1.25`。
- **多路 CPU 亲和性**：`start-8081-3080opt.sh` 保留 `taskset -c 0-23`，用于把 Strata 绑在双路 Xeon 的单颗物理 CPU 内避免跨路 QPI 延迟；单路平台可移除该前缀。
- **散热边界**：切勿照搬原生 Linux 玩家的 `320 W` 功耗墙或固定 `40%` 风扇。
- **回滚**：停止当前服务后，用原有 `Strata-gsq-0230` 目录及 `gsq-iq3s-dflash2-s6-8081-0230.json` / `gsq-iq3s-mtp1207-dflash2-s6-8081-0230.json` 重新拉起即可。
