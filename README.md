# qwen4-GSQ-3080

本仓库记录单张 **RTX 3080 20 GB**（WSL2 Ubuntu-24.04）上基于 `Strata v0.2.35`（`strata 0.1.85` / `v0.2.35-18-gdd5b3455f`）+ 68-SM 专项优化部署 **`Qwen4-35B-A3B GSQ-RCO IQ3_XXS`**（原版 & **`SC117` 去审查 `IQ3_XXS-abliterated`**）的完整源码、配置、调优实测、引擎横向对比（vs `seppia v0.8.1`）与客户端接入指南（`dsh-go` / `DSH`）。在保住 **`327,680`（320K）上下文**、**`10,240 / 10,240` 全专家常驻显存（零门铃图）**、**DFlash2 投机加速**及 **CPU 视觉/4K 视频理解**的前提下，经 **`LimitMEMLOCK=infinity` 锁死 20.3 GiB PLE 表** 与 **`--draft-conf 0.42` 阈值校准** 后，`SC117 IQ3_XXS-abliterated` 思考模式 5 组中位数达到 **`chat 194.4 / code 238.6 / zh 201.7 / doc4k 204.2 / doc32k 187.5 tok/s`（`opt1` 曾达 `doc32k 206.6 tok/s`，`doc32k` Prefill `3,370.3 tok/s`）**，全面追平并多项反超此前原版峰值，同时解决历史 `ud-q4-k-m` 无法在 20 GB 显存全驻留及原版过度拒答问题。

更新日期：2026-12-20。测试机：`cole007`（Windows + WSL2 Ubuntu-24.04，双路 Intel Xeon E5-2678 v3，WSL 可见 `98 GiB` 内存，RTX 3080 `20,480 MiB`，驱动 `610.88`，CUDA `13.0`，功耗上限 `230 W`，`PCIe Gen3 x16`）。

---

## 1. 仓库目录结构

```text
qwen4-GSQ-3080/
├── README.md                                          本文档（含原版 IQ3_XXS 与 SC117 Abliterated 对比、v0.2.35/Memlock、seppia 对照及客户端接入）
├── docs/
│   ├── 2026-12-07-initial-iq3xxs.md                   初版部署记录归档（25745511 / int8 KV / BF16 PLE）
│   ├── 2026-12-20-seppia-vs-strata-3080.md            Strata 8081 vs sfumato-ai/seppia v0.8.1 同机对比实测
│   ├── 2026-12-26-strata-v0.2.44-sm86-w64-tuning.md   Strata v0.2.44 参数 A/B 调优、宽窗口源码修复与视频理解迁移完整报告
│   ├── 2026-12-26-strata-v0.2.44-sm86-w64-report.pdf  同上完整优化报告（11 页排版版 PDF，含矢量流程图）
│   └── dsh-go-strata-integration.md                   dsh-go / DSH 本地直连与多协议接入排查指南
├── src/                                               Strata v0.2.35 (engine/control 0.1.85) 完整源码快照（含 3080opt + 视觉/视频补丁，MIT）
├── configs/
│   ├── clients/
│   │   ├── dsh-go-model-channels.example.json         dsh-go 多协议通道去敏模板（openai / responses / anthropic + 本地/公网回退）
│   │   └── dsh-llm-pi-ai-strata.example.yml           DSH llm-pi-ai providers 去敏模板（strata-local + strata-wsl）
│   ├── qwen4-iq3xxs-v0.2.44-sm86-w64-320k-8081.json   最新 Strata v0.2.44 (sm_86 W=64) 线上最优配置（全量 320K 显存 KV、prefill 16384、GDN_BV8、DRAFT_COPY、W=64 宽窗口）
│   ├── gsq-iq3xxs-abl-3080opt-320k-8081.json          历史 v0.2.35 去审查配置（SC117 IQ3_XXS-abliterated, 320K, YaRN 1.25, draft-conf 0.42, vision, MCP）
│   ├── gsq-iq3xxs-3080opt-320k-8081.json              原版最优配置（IQ3_XXS, 320K, YaRN 1.25, STRATA_RTX30_Q4=1, draft-conf 0.35, vision）
│   ├── gsq-iq3s-3080opt-229k-8081.json                高精度备用配置（IQ3_S, 229K, kv-resident 163840）
│   ├── gsq-dflash2-s6-8081.json                       2026-12-07 历史配置
│   ├── gsq-dflash2-s6-8081-ctx262k.json               2026-12-07 历史配置
│   ├── gsq-nodf2-s2-8081.json                         2026-12-07 历史配置
│   └── reference-8080-qwen4-official-dflash2-s6-8080.json
├── scripts/
│   ├── systemd/
│   │   ├── strata-8081.service                        系统级 systemd 服务（control 0.1.85 + LimitMEMLOCK=infinity，锁定 20.3 GiB PLE 表）
│   │   └── active-8081.env                            当前激活的配置文件路径切换文件（iq3xxs / iq3xxs-abl）
│   ├── frp-caddy/
│   │   └── Caddyfile.example                          去敏版外网 HTTPS 反代模板（/__login Cookie 登录 + Bearer / X-Api-Key 多协议鉴权）
│   ├── web_search_mcp.py                              零依赖 stdio MCP 服务（web_search / fetch_url）
│   ├── dl-gsq-abl.sh                                  下载并校验 SC117 IQ3_XXS-abliterated 分片 1（15.54 GB）
│   ├── prep-gsq-abl.sh                                拆包并转换 SC117 IQ3_XXS-abliterated 为 Strata pack 格式
│   ├── dl-3080opt-assets.sh                           下载并校验 ngram-Q8_0 和 dflash2-q4_0-sel4.pack
│   ├── build-0230-3080opt.sh                          sm_86 + q4_lite + WINDOW_MAX_T=64 编译脚本
│   ├── start-8081-3080opt.sh                          命令行手动启停/切换（iq3xxs | iq3xxs-abl | iq3s，control 0.1.85）
│   ├── stop-8081-gsq.sh                               停止 8081
│   ├── dl-gsq.sh / prep-gsq.sh                        下载并转换原版 IQ3_XXS 主模型权重
│   └── build-gsq.sh / common-8081.sh / start-8081-gsq.sh  历史脚本
├── patches/
│   ├── strata-v0.2.44-native-mmvq-kqp-wide-tc.patch   v0.2.44 native_mmvq.cu:6234-6262 修复补丁（KQP_CUDA_FAST=1 下恢复 Q4_K/Q5_K/IQ4_XS 宽窗口 Tensor Core）
│   ├── strata-v0.2.44-video-frames.patch              v0.2.44 视频抽帧理解补丁（video_frames.py + frontend/server/app.js）
│   ├── strata-0230-3080opt.patch                      Strata-gsq-0230（884d957ed）上的 12 文件 3080 补丁
│   ├── strata-0230-vision-video.patch                 图片/视频抽帧补丁
│   ├── pr8514-merged-into-6172a47b.patch              2026-12-07 PR #8514 合并补丁
│   ├── dsh-go-bare-origin-v1.patch                    dsh_agent_host 网关/通道自动补 /v1 补丁（兼容裸本地/反代 URL）
│   └── README.md
├── power-tuning/                                      RTX 3080 功耗墙/降压锁频调优（四档实测对比表、优化思想、MSI Afterburner 恢复脚本）
└── bench/
    ├── bench_opt_think.py                             5 组速度压测脚本（chat / code / zh / doc4k / doc32k）
    ├── quality.py                                     8 题中文/代码质量抽测脚本
    ├── run-gsq-test.sh                                历史一键测试脚本
    └── results/
        ├── session-20261218-sc117-abl/                2026-12-18 v0.2.33 原版 vs SC117 Abl + Memlock + draft-conf 4 档 A/B 与 4K 多模态数据
        ├── session-20261214-3080opt/                  2026-12-14/15 五组对照原始 JSON/Log 及启动日志
        ├── session-20261207-222937/                   2026-12-07 历史数据
        └── deploy-logs/                               下载与转换日志
```

`src/` 已同步至本地实跑的 `Strata v0.2.35`（`strata 0.1.85`，对应 `v0.2.35-18-gdd5b3455f`，含 3080opt、YaRN、CPU `strata-vision` 与 `video_frames.py`，不含 `.git`、`build*`、模型权重或编译产物）。

---

## 2. 优化内容与模型对比

### 2.1 模型选型演进：原版 `gsq-iq3xxs` vs 历史 `sc117-abliterated-ud-q4-k-m` vs `SC117 GSQ-RCO IQ3_XXS-abliterated`

之前仓库提交过 **`qwen4-35b-a3b-gsq-iq3xxs`**，历史对照里也有用户常用的 **`qwen4-35b-a3b-sc117-abliterated-ud-q4-k-m`**；本次最终落地的是 **`SC117/Qwen4-35B-A3B-abliterated-GSQ-RCO-GGUF`（`IQ3_XXS-abliterated`）**，三者取舍如下：

| 对比维度 | 原版 `qwen4-35b-a3b-gsq-iq3xxs` | 历史 `sc117-abliterated-ud-q4-k-m` | **本版 `SC117 GSQ-RCO IQ3_XXS-abliterated`** |
|---|---|---|---|
| 权重格式 / 体积 | ISTA GSQ-RCO `IQ3_XXS`（`15.54 GB`） | Unsloth Dynamic `Q4_K_M`（非 GSQ，~22 GB+） | **SC117 GSQ-RCO `IQ3_XXS`（`15.54 GB`）** |
| 3080 20 GB 全专家常驻 | ✅ `10,240 / 10,240` 专家全驻 VRAM | ❌ 体积超 20 GB 无法全驻，必须频繁 CPU-GPU 换页 | ✅ **`10,240 / 10,240` 专家全驻 VRAM** |
| DFlash2 `Q4_0 sel4` 兼容 | ✅ 原生匹配 `106,299` 裁剪词表与零门铃图 | ⚠️ 需高配/外溢权衡，无法兼顾 320K 全常驻高速 | ✅ **直接兼容，53%–85% 高草稿接受率** |
| 审查 / 误拒答表现 | 较严格（安全技巧/成人言情场景容易硬拒答） | 去审查（不误拒） | ✅ **去审查（测试边界题拒答率 `2/2 → 0/2`）** |
| 基础智商与多模态 | 8/8 中文逻辑/代码准确 + 支持图文视频 | 单精度略占优但长文/并发受换页拖累 | ✅ **8/8 中文/代码同样通过 + 4K 图文视频** |

> **核心思路**：不直接拿 `ud-q4-k-m` 硬塞 20 GB 显存去忍受换页掉速，而是选用同为 SC117 去审查系列且采用 **GSQ-RCO 结构** 的 `IQ3_XXS-abliterated`，保留 **11.28 GiB 全专家零门铃图 + 320K YaRN + DFlash2 + `Q8_0` PLE** 全部架构红利。

### 2.2 全系列累计优化项

1. **基础架构优化（沿用并完善前版 `3080opt`）**：
   - `Strata` 从 `v0.2.30` 升级至 **`v0.2.35`（`strata 0.1.85` / `v0.2.35-18-gdd5b3455f`）**，启用 `STRATA_RTX30_Q4=1`、`YaRN 1.25`（`--rope-scaling yarn --rope-scale 1.25` 覆盖 `327,680` 超长上下文）；
   - `BF16` PLE（`38.1 GiB`）替换为 `Q8_0` PLE（`20.3 GiB`）；
   - DFlash2 采用 `dflash2-q4_0-sel4.pack`（`222.7 MB`）+ `draft_vocab.bin`（`106,299` 词表）；
   - `--prefill 8192` + `STRATA_LFUSE=1` + `--kv k8v4 --kv-resident 196608 --vram-reserve-mib 512` + 64-token 后缀查找图；
   - CPU `strata-vision`（24 线程、零 VRAM 增量）+ `ffmpeg` 抽帧支持。
2. **本轮新增关键优化 ①：系统级 `systemd` `LimitMEMLOCK=infinity` 真正锁死 20.3 GiB PLE 表**
   - WSL2 普通 shell / `nohup` 启动不走 PAM，即使用 `limits.d` 也会把进程 `RLIMIT_MEMLOCK` 卡死在 `64 MiB`，导致引擎提示 `the PLE table (20.3 GiB) was not locked in RAM ... measured up to 6% faster in decode (#4671)` 且在主机高负载/显存紧张时发生页面抖动；用户级 `systemd --user` 也仅能拿到约 `12.3 GiB` 上限，仍装不下 `20.3 GiB` PLE。
   - 改用系统级 `/etc/systemd/system/strata-8081.service`（设 `LimitMEMLOCK=infinity` + `User=yys` + `CPUAffinity=0-23`）后，实测 `/proc/<pid>/limits` 为 `unlimited`，热启动 **`PLE table locked in RAM in 0.5 s`**，`chat/code/zh/doc4k/doc32k` Decode 相比未锁页基线立即跳涨 **`+10.9% ~ +22.2%`**，峰值显存从 `19,998 MiB` 回落到 `19,108–19,492 MiB`。
3. **本轮新增关键优化 ②：针对 Abliterated 的 DFlash2 `--draft-conf 0.42` 四档寻优**
   - 去审查正交投影会轻度改变 `--draft-tap block-input` 层的激活分布，导致原版默认 `--draft-conf 0.35` 在代码思考段接受率略降 ~5%。
   - 实测 `--draft-conf` 四档（`0.25 / 0.35 / 0.42 / 0.48`）呈现清晰单峰曲线：`0.25` 过松反降速 `-4% ~ -14%`，`0.48` 过严开始掉速，**`0.42` 精准剪掉低置信尾草稿浪费**，将 `zh` 推到 **`201.7 tok/s`**、`doc4k` **`204.2 / 3,067.5 tok/s`**、`code` **`238.6 tok/s`**（峰值 `243.7`）。

### 2.3 全阶段实测性能对比（`bench_opt_think.py`，3 轮中位数，`srv_decode_tps / srv_prefill_tps`）

原始 JSON 全部保存在 [bench/results/session-20261218-sc117-abl/](bench/results/session-20261218-sc117-abl/) 与 [bench/results/session-20261214-3080opt/](bench/results/session-20261214-3080opt/)。

| 阶段 / 配置 | `chat` (512) | `code` (512) | `zh` (512) | `doc4k` (4K→256) | `doc32k` (37K→256) | 峰值显存 |
|---|---:|---:|---:|---:|---:|---:|
| ① 最初未调优（原 `0230`, `iq3s 229K`） | 133.0 / 332.6 | 151.9 / 264.5 | 136.6 / 257.8 | 140.6 / 2211.0 | 136.0 / 1611.1 | 19,729 MiB |
| ② 原版 1 轮优化（`0230` `3080opt` 最优） | 185.4 / 415.9 | 222.5 / **666.0** | 194.2 / 321.1 | 187.0 / 3014.9 | 193.4 / 3381.0 | 19,572 MiB |
| ③ 原版巅峰（`0233-fast-yarn`, 未锁 PLE） | 188.0 / 426.4 | **239.5** / 611.7 | 189.0 / 315.7 | 199.4 / 2955.1 | 181.2 / **3382.4** | **18,931 MiB** |
| ④ SC117 优化前基线（`opt0`, 未锁 PLE + `0.35`） | 162.4 / 343.2 | 203.6 / 571.7 | 168.6 / 293.9 | 179.4 / 2716.2 | 169.0 / 2776.9 | 19,998 MiB |
| ⑤ SC117 + Memlock（`opt1`, `0.35`） | **197.3** / **439.4** | 235.4 / **746.4** | 188.6 / **326.7** | 195.3 / 2903.7 | **206.6** / 3180.2 | 19,492 MiB |
| — SC117 + Memlock + `0.25`（`opt2`） | 180.3 / 419.1 | 218.2 / 310.3 | 190.9 / 321.4 | 187.2 / 2888.8 | 177.6 / 3288.6 | 19,155 MiB |
| **⑥ SC117 最终最优（`opt3`, Memlock + `0.42`）** | **194.4** / 426.8 | **238.6** / 639.3 | **201.7** / 319.8 | **204.2 / 3067.5** | 187.5 / **3370.3** | 19,406 MiB |
| — SC117 + Memlock + `0.48`（`opt4`） | 187.0 / 409.1 | 229.4 / 591.9 | 184.2 / 341.8 | 199.6 / 2914.4 | 179.1 / 3339.1 | 19,336 MiB |

*(注：同机 8 题 `quality.py` 完整问答对比中，`SC117` 在全 8 题上均准确作答，引擎解码达 **`174.6–307.4 tok/s`**、DFlash2 接受率 **`53.8%–84.8%`**，详见 `quality-orig-iq3xxs.json` 与 `quality-abl-iq3xxs.json`。)*

### 2.4 4K 图片与 4K 视频多模态实测（2026-12-18）

在最终版（Memlock + `--draft-conf 0.42`）上实测真 `3840×2160`（4K）素材：

| 测试项 | 规格 | 端到端耗时 | `prompt_n` | Decode | DFlash2 接受率 | 结果 |
|---|---|---:|---:|---:|---:|---|
| 4K 图片 | `3840×2160` PNG（4 象限 + 中心白块） | `11.67 s` | 1,067 | `286.4 tok/s` | `17/19` (`89.5%`) | 准确识别四角颜色与中心正方形 |
| 4K 视频（默认） | `3840×2160 @ 30fps` 6s MP4（自动 `max_frames=12, max_side=640`） | `7.45 s` | 1,453 | `167.0 tok/s` | `22/41` (`53.7%`) | 准确识别红→绿→蓝及左→中→右移动 |
| 4K 视频（高清） | 同上 4K MP4（`max_frames=6, max_side=1280`） | `29.75 s` | 5,653 | `223.5 tok/s` | `29/39` (`74.4%`) | 准确识别渐变与位移轨迹 |

> 因为 `strata-vision` 跑在 CPU 24 线程上，4K 原图会按 `max_tokens: 1024` 保留高分辨率编码（CPU 编码约占 ~10 s）；4K 视频经 `video_frames.py` + `ffmpeg` 默认按长边 `640px` 抽帧，耗时反而比单张 4K 原图更短。视频体积硬上限为 `128 MiB`（`video_frames.py`），单次最多 32 帧 / 长边 1280px。

### 2.5 同机横向对照：`Strata 8081` vs `sfumato-ai/seppia v0.8.1`（2026-12-20）

在同机同模型 / 同权重预算约束（`>= 256K` 上下文、`RTX 3080 20 GB`）下对 [`sfumato-ai/seppia`](https://github.com/sfumato-ai/seppia) `v0.8.1 (cu134)` 进行了实测对照，结论汇总如下（完整数据表见 [docs/2026-12-20-seppia-vs-strata-3080.md](docs/2026-12-20-seppia-vs-strata-3080.md)）：

- **同权重 `GSQ-RCO-IQ3_XXS` 对照**：`seppia` 缺少 `iq2_xxs/iq3_s` 原生 MMA 内核（`moe_mma=OFF`）且通用 `DFlash2` 草稿词表未针对 `IQ3_XXS` 裁剪适配，`chat_greedy`（`146.9` vs `226.1 tok/s`）与 `8K Decode`（`114.7–125.8` vs `170.8 tok/s`）均明显慢于 `Strata 8081`，且不支持视频。
- **切换 `UD-IQ4_XS`（4-bit）对照**：`seppia` 开启 `moe_mma=ON` 后 `8K Prefill` 提升至 **`~5,200 tok/s`**、代码/数学峰值可达 **`318–433 tok/s`**；但在 20 GB 显存下只能放 `228–230 / 256` 专家槽（约 `10%` 内存回退、剩余显存仅 `491–699 MiB`）、并发槽位退至 `1–2` 路、仍无视频支持，且 `chat_greedy`（`173–178 tok/s`）仍低于 `Strata 8081`（`226.1 tok/s`）。
- **结论**：日常多模态（图文 + 视频）、高稳定并发（8 路槽位 / 1.4 GiB 显存余量）与 3-bit 全常驻解码仍保留 **`Strata 8081`** 作为主力服务。

### 2.6 GPU 功耗墙与降压锁频调优（2026-12-23）

在同机 `SC117 IQ3_XXS-abliterated`（`Strata v0.2.35`）上对比了原厂 `320W`、纯锁功耗 `230W` 及两档 MSI Afterburner 平滑降压锁频（仅改 `VFCurve` 偏移、`15 MHz` bin 对齐、`≤ 725 mV` 保持原厂、右侧拉平 + 5 点风扇曲线，完整原理与一键恢复脚本见 [power-tuning/README.md](power-tuning/README.md)）：

| 测试项 | 指标 | 默认 320W（原厂） | 纯 230W（未降压） | 230W + 850mV @ 1680MHz | **250W + 900mV @ 1800MHz** | 甜点档 vs 默认 |
| --- | --- | ---: | ---: | ---: | ---: | --- |
| **`code-512`** | Decode | **222.3 tok/s** | 199.4 tok/s | 196.8 tok/s | 197.8 tok/s | `-11.0%` |
| | Prefill | 468.8 tok/s | 400.7 tok/s | 436.5 tok/s | 444.2 tok/s | `-5.2%` |
| | 功耗 Avg / Max | 230.1 / 302.7 W | 188.8 / 229.9 W | **166.7 / 202.5 W** | 181.8 / 230.4 W | **`-72.3 W` 峰值** |
| | SM 频率 Avg / Max | 1572 / 1920 MHz | Avg 1752 MHz | 1680 / 1680 MHz | **1800 / 1800 MHz** | `-120 MHz` 峰值 |
| | 温度 / 风扇 | 51°C / 0% *(停转起步)* | 49°C / 47% | **44°C / 46%** | 48°C / 50% | **`-3°C`** |
| **`zh-512`** | Decode | 187.8 tok/s | 155.7 tok/s | 151.4 tok/s | **234.6 tok/s** *(draft 74.5%)* | `+24.9%` *(含接受率波动)* |
| | Prefill | 507.0 tok/s | 454.2 tok/s | 491.7 tok/s | 483.3 tok/s | `-4.7%` |
| | 功耗 Avg / Max | 271.8 / 300.2 W | 225.1 / 229.8 W | **195.2 / 201.3 W** | 226.9 / 237.5 W | **`-62.7 W` 峰值** |
| | SM 频率 Avg / Max | 1915 / 1920 MHz | Avg 1746 MHz | 1680 / 1680 MHz | **1800 / 1800 MHz** | `-120 MHz` 峰值 |
| | 温度 / 风扇 | 52°C / 30% | 51°C / 53% | **45°C / 49%** | 50°C / 50% | **`-2°C`** |
| **冷 Prefill** (`cache_n=0`) | Prefill | **3538.7 tok/s** *(14.7K)* | 3164.4 tok/s *(17.3K)* | 3042.3 tok/s *(14.7K)* | **3396.2 tok/s** *(14.7K)* | **`-4.0%`（保留 96%）** |
| | Decode | **169.7 tok/s** | 154.6 tok/s | 141.3 tok/s | 154.6 tok/s | `-8.9%` |
| | 功耗 Avg / Max | 278.5 / 301.1 W | 219.7 / 229.8 W | **173.5 / 211.6 W** | 216.8 / 234.0 W | **`-61.7 W` 平均 / `-67.1 W` 峰值** |
| | SM 频率 Avg / Max | 1901 / 1920 MHz | Avg 1746 MHz | 1566 / 1680 MHz | **1807 / 1815 MHz** | `-105 MHz` 峰值 |
| | 温度 / 风扇 | 56°C / 48% | 55°C / 61% | **52°C / 54%** | **52°C / 50%** | **`-4°C`** |
| **能效比** | 冷 Prefill `tok/s/W` | `12.7` | `14.4` (`+13%`) | **`17.5` (`+38%`)** | **`15.7` (`+23%`)** | 明显提升 |

> **核心结论**：`250W + 900mV @ 1800MHz` 保留原厂 **`96%`** 冷 Prefill 速度的同时峰值功耗直降 **`67 W`**（`301 W → 234 W`），比纯锁 `230W` 更快更凉；追求极致静音省电可选 `230W + 850mV @ 1680MHz`（能效 **`+38%`**）。一键恢复脚本与 `.bat` 见 [`power-tuning/`](power-tuning/)。

### 2.7 Strata `v0.2.44` 升级调优、`sm_86 W=64` 宽窗口源码修复与视频理解迁移（2026-12-26）

升级至 `Strata v0.2.44`（`engine 0.1.94`，CUDA 13.0）后完成了两阶段全栈优化（完整分析、5 组 A/B 数据、矢量流程图与回滚手册见 [docs/2026-12-26-strata-v0.2.44-sm86-w64-tuning.md](docs/2026-12-26-strata-v0.2.44-sm86-w64-tuning.md) 与 [PDF 版报告](docs/2026-12-26-strata-v0.2.44-sm86-w64-report.pdf)）：

1. **第一阶段（参数调优，官方 8-row 构建）**：移除 `--kv-resident 245760` 实现 **320K `k8v4` KV + 10,240 全专家 100% 显存常驻（`kv_mode=0`）**，消除 22.5K/64K 的 `181.6 / 366.5 MiB` PCIe RAM 回读并省 `2.49 GiB` 锁页内存；叠加 `--prefill 16384`、`--prompt-cache-tail`、`STRATA_RTX30_Q4_GDN_BV8=1`、`STRATA_DRAFT_COPY=1`、`STRATA_CKPT_ASYNC=1`，并通过 5 组受控 A/B 验证保留 `--draft-conf 0.42`（优于默认 `0.35` 与 `STRATA_RTX30_Q4_SPEC_EV=1`）。
2. **第二阶段（宽窗口源码修复 + 视频补丁迁移）**：定位并修复 `native_mmvq.cu:6234-6262` 在 `STRATA_KQP_CUDA_FAST=1` 下跳过 101 个 `Q4_K/Q5_K/IQ4_XS` 稠密权重 `dense_i8_tc_mmvq` 的 `else` 回归（[patches/strata-v0.2.44-native-mmvq-kqp-wide-tc.patch](patches/strata-v0.2.44-native-mmvq-kqp-wide-tc.patch)），以 `STRATA_WINDOW_MAX_T=64` + `sm_86` 单架构编译 `strata-sm86-w64`（119.96 MB），将 `32/48/64` 窗口 `prio -2` 节点数从 `1308 / 1534 / 1760` 降至 **`959 / 965 / 971`**（64-tok `-789` 节点）；同步迁入视频抽帧理解补丁（[patches/strata-v0.2.44-video-frames.patch](patches/strata-v0.2.44-video-frames.patch)），完整脱敏配置见 [configs/qwen4-iq3xxs-v0.2.44-sm86-w64-320k-8081.json](configs/qwen4-iq3xxs-v0.2.44-sm86-w64-320k-8081.json)。

| 测试场景（250W @ 1800 MHz，贪婪 `temp=0`） | `v0.2.44` 调优前（240K 流式） | 第一阶段 `W=8 Arm E` | **第二阶段 `sm_86 W=64` 修复版** | 相对调优前变化 |
| --- | ---: | ---: | ---: | --- |
| `code-512` 预填充 / 解码 | `336.6` / `275.7 tok/s` | `404.9` / **`283.2 tok/s`** | **`497.5`** / `280.4 tok/s` | 预填充 **+47.8%** / 解码 **+1.7%** |
| `refactor-512` 预填充 / 解码 | `1027.8` / `293.2 tok/s` | **`1274.5`** / `297.0 tok/s` | `1252.9` / **`299.6 tok/s`** | 预填充 **+21.9%** / 解码 **+2.2%** |
| `json-512` 预填充 / 解码 | `712.0` / `406.2 tok/s` | **`1852.5`** / `398.8 tok/s` | `1847.1` / `393.1 tok/s` | 预填充 **+159.4%** / 解码持平 |
| **`suffix-burst`（代码复写改参）** | 仅 `<=8` 行 | 仅 `<=8` 行 | **`485.6 tok/s`** (`51w: 695/747`) | **16/32/48/64 宽窗口爆发满血恢复** |
| `cold-22k` 预填充 / 解码（kvRAM） | `3348.9` / `198.3` (`181.6 MiB`) | `3480.0` / `227.4` (`0 MiB`) | **`3488.6` / `230.7`** (`0 MiB`) | 预填充 **+4.2%** / 解码 **+16.3%** / 读 RAM 归零 |
| `cold-64k` 预填充 / 解码（kvRAM） | `3267.1` / `205.7` (`366.5 MiB`) | `3415.2` / **`245.9`** (`0 MiB`) | **`3450.7`** / `228.0` (`0 MiB`) | 预填充 **+5.6%** / 解码 **+10.8%** / 读 RAM 归零 |
| **线上 177K 大海捞针 + MP4 视频理解** | — | `3,217.6 tok/s` / 未迁视频 | **`3,251.4 tok/s`**（`63°C`）+ **MP4 1.48s 准确识别** | 精确召回 `EMERALD-COMET-412`，`/health` `videos: true` |

---

## 3. 如何部署这个项目

以下命令在 WSL2 Ubuntu-24.04 中执行。前提：单张 RTX 3080 20 GB（10 GB / 12 GB 不适用）、CUDA 13.0、GCC 13、Ninja、Python 3.12（Strata Control `0.1.85`）与至少 `75 GB` 本地 SSD（若同时保留原版与 SC117 两套 pack）。

### 3.1 同步源码与编译（`v0.2.35` / `engine 0.1.85` + CPU Vision）

```bash
git clone https://github.com/tyloryang/qwen4-GSQ-3080.git
cp -r qwen4-GSQ-3080/src /home/yys/project/bigmodelproject/Strata-gsq-0230-3080opt

# 编译主推理引擎（sm_86, q4_lite, WINDOW_MAX_T=64）
bash qwen4-GSQ-3080/scripts/build-0230-3080opt.sh

# 编译 CPU 视觉塔（图片/视频需要）
cmake -S /home/yys/project/bigmodelproject/Strata-gsq-0230-3080opt/terminal/tools/vision \
      -B /home/yys/project/bigmodelproject/Strata-gsq-0230-3080opt/build-vision \
      -G Ninja -DCMAKE_BUILD_TYPE=Release -DSTRATA_PORTABLE=OFF
cmake --build /home/yys/project/bigmodelproject/Strata-gsq-0230-3080opt/build-vision --target strata-vision -j 12
```

静态 `ffmpeg` / `ffprobe` 放入 `~/.local/bin` 即可开启视频抽帧（无需 sudo）。

### 3.2 准备配套资产与模型权重

1. 下载 `Qwen4-35B-A3B-ngram-Q8_0.gguf`（`20.3 GiB`）和 `dflash2-q4_0-sel4.pack`（`222.7 MB`）：

```bash
bash qwen4-GSQ-3080/scripts/dl-3080opt-assets.sh
```

2. 下载并打包 **SC117 去审查主模型**（`Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-abliterated-00001-of-00002.gguf`，`15,537,914,144` B，SHA-256 `8c10000e08a4c97def0fdddf0aeda3bb9c801c832eb256d56aee03c0b5e4b4f3`）：

```bash
bash qwen4-GSQ-3080/scripts/dl-gsq-abl.sh
bash qwen4-GSQ-3080/scripts/prep-gsq-abl.sh
```

如需同时保留**原版 `IQ3_XXS`**（`15,537,914,144` B，SHA-256 `187f5736fdbb6e5a9446ac3b84f3f161a5c031fb29ebd0d413d62b7ed3d5457d`），按 `scripts/dl-gsq.sh` 与 `scripts/prep-gsq.sh` 执行即可；多模态 `mmproj-Qwen4-35B-A3B-BF16.gguf` 可复用（SHA `1beaf1fe78ba5a6adfbcf3dd58e40997562f015bb1c126253d55fd11f4d186ab`）。

### 3.3 推荐：用系统级 `systemd` 启动并锁定 20.3 GiB PLE

```bash
mkdir -p /home/yys/project/bigmodelproject/Strata-data/gsq/{scripts,logs,spill}
cp qwen4-GSQ-3080/configs/gsq-iq3xxs-abl-3080opt-320k-8081.json \
   qwen4-GSQ-3080/configs/gsq-iq3xxs-3080opt-320k-8081.json \
   qwen4-GSQ-3080/scripts/start-8081-3080opt.sh \
   qwen4-GSQ-3080/scripts/web_search_mcp.py \
   qwen4-GSQ-3080/scripts/systemd/active-8081.env \
   /home/yys/project/bigmodelproject/Strata-data/gsq/scripts/

sudo cp qwen4-GSQ-3080/scripts/systemd/strata-8081.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now strata-8081.service
```

若仅临时测试且不关心 PLE 锁页，也可以直接命令行切换：

```bash
bash /home/yys/project/bigmodelproject/Strata-data/gsq/scripts/start-8081-3080opt.sh iq3xxs-abl   # 或 iq3xxs / iq3s
```

### 3.4 验收检查

确认服务就绪与锁页生效：

```bash
curl -s http://127.0.0.1:8081/health
grep "Max locked memory" /proc/$(pgrep -f 'build-sm86/strata --serve' | head -1)/limits
grep -E "PLE table locked|10240 slots|DFlash2|VRAM free" /home/yys/project/bigmodelproject/Strata-data/gsq/logs/strata-engine-gsq-iq3xxs-abl-3080opt-320k-8081.log | tail -n 10
```

期望出现 `Max locked memory unlimited`、`PLE table locked in RAM`、`pre-filled 10240 of 10240 slots` 及 `images: true, videos: true`。

### 3.5 可选：FRP + Caddy 外网 HTTPS 反代

仓库 `scripts/frp-caddy/Caddyfile.example` 提供了适配 Strata `0.1.85` 的去敏反代模板（本地 Caddy 监听 `127.0.0.1:18443` 申请 Let's Encrypt 短效 IP 证书再由 `frpc` 映射到公网端口，`{$PUBLIC_HOST}` / `{$PUBLIC_PORT}` / `{$STRATA_FRP_TOKEN}` 通过环境变量注入）：
- Web UI 路径（`/`、`/web/*`、`/health`、`/config`、`/settings`、`/status`、`/api/expert-heat`、`/tool-media/*` 等）通过 `/__login`（`127.0.0.1:18444`）或 `?key=...` 登录写入 `strata_key` Cookie，同时支持 `Authorization: Bearer` 与 `X-Api-Key`，对 `/settings` 与 `/config` 的 POST 校验同源防 CSRF；
- API 端点已放行 `/v1/models*`、`/models*`、`/v1/chat/completions`、`/v1/messages`（含 `/count_tokens`）、`/v1/responses`、`/completion`，统一校验 `Authorization: Bearer` 或 `X-Api-Key`。

### 3.6 可选：`dsh-go` / DeepSeek Harness (`DSH`) 本地直连接入

针对 Windows 端 **`dsh-go`** 与内置 **`dsh web`（`llm-pi-ai`）** 接入 WSL2 本地 `Strata 8081` 及公网映射兜底，仓库新增完整排查文档、通道模板与宿主网关补丁（[docs/dsh-go-strata-integration.md](docs/dsh-go-strata-integration.md)）：
- 网关/通道补丁：[patches/dsh-go-bare-origin-v1.patch](patches/dsh-go-bare-origin-v1.patch)（修复仅填写裸原点如 `http://127.0.0.1:8081` 时 `/models` 返回 `200` 但聊天返回 `404` 的问题，自动为 OpenAI/Responses 补齐 `/v1` 并在 `404` 时单次回退无 `/v1` 路径）；
- 客户端模板：[configs/clients/dsh-go-model-channels.example.json](configs/clients/dsh-go-model-channels.example.json)（优先直连 `http://127.0.0.1:8081` 并挂载 `openai` / `responses` / `anthropic` 三协议端点，公网 `strata` 作为 fallback）与 [configs/clients/dsh-llm-pi-ai-strata.example.yml](configs/clients/dsh-llm-pi-ai-strata.example.yml)（修复 `llm-pi-ai` 校验规则，接入 `strata-local` 与 `strata-wsl`）。

---

## 4. 核心参数详解

配置全文见 [configs/gsq-iq3xxs-abl-3080opt-320k-8081.json](configs/gsq-iq3xxs-abl-3080opt-320k-8081.json)（原版见 [configs/gsq-iq3xxs-3080opt-320k-8081.json](configs/gsq-iq3xxs-3080opt-320k-8081.json)）。

| 参数 / 变量 | 值 | 说明 |
|---|---|---|
| `--max-context` / `--rope-scaling yarn --rope-scale 1.25` | `327680` / `1.25` | 将原生 `262,144` 上下文平稳扩展至 `320K`（带 YaRN 幅度补偿） |
| `--kv` / `--kv-resident` | `k8v4` / `196608` | K 用 INT8、V 用旋转 Q4_0（`816 B/cell`）；`192K` 常驻显存，完整 KV 另置 `2.49 GiB` 锁页 RAM |
| `--expert-cache auto` / `--vram-reserve-mib 512` | `10240` 槽 / `512` | 装满全部 `10,240` 个路由专家（`11.28 GiB`），实现 `100% VRAM resident: zero-doorbell graph` |
| `--prefill` | `8192` | Prefill 批大小，长文读取比 `4096` 更快 |
| `--draft dflash2 --draft-fallback none` | `dflash2-q4_0-sel4.pack` | 关闭 MTP 层省出 ~`0.9 GiB` 显存，挂载 `106,299` 裁剪词表（`draft head 170.3 MiB + drafter 401 MiB`） |
| `--draft-conf` | **`0.42`**（SC117）/ `0.35`（原版） | selector 累积概率截断阈值；`SC117` 下由 `0.35` 上调到 `0.42` 以适配去审查分布 |
| `--spec` / `--draft-cap` / `--lookup-max-t` | `8` / `64` / `64` | 配合 `--lookup-sizes 16,32,48,64` 支持最长 64 token 后缀查找 |
| `LimitMEMLOCK`（systemd） | `infinity` | 解除 WSL `64 MiB` 默认限制，将 `20.3 GiB` PLE 表真正锁定物理内存 |
| `STRATA_RTX30_Q4` / `STRATA_LFUSE` / `STRATA_3080_*` | 均设为 `1` | 启用 `0.2.35` Ampere 30 系专属融合、Q6_K 输出头预取与分段 Top-K 图 |
| `--vision` / `STRATA_VIDEO_*` | CPU `24` 线程 / 默认 `12` 帧 `640px` | 零显存开销图片与抽帧视频；支持在请求体覆盖 `max_frames`（1–32）和 `max_side`（128–1280） |

> 注：若本地或经外网反代需要启用接口鉴权，可在实机部署副本 `gsq-iq3xxs-abl-3080opt-320k-8081.json` 中自行补充 `"api_key": "<your-secret>"`（仓库示例文件已省略该字段）。

### 4.1 实机最优完整启动参数（当前 `8081` 生效命令行与环境变量）

`systemd` 托管入口（[scripts/systemd/strata-8081.service](scripts/systemd/strata-8081.service)，核心：`CPUAffinity=0-23`、`LimitMEMLOCK=infinity`）：

```bash
# systemd ExecStart
/home/yys/.local/share/strata/components/control/0.1.85/python/bin/python3.12 \
  /home/yys/project/bigmodelproject/Strata-gsq-0230-3080opt/terminal/serve/server.py \
  --engine strata \
  --config /home/yys/project/bigmodelproject/Strata-data/gsq/scripts/gsq-iq3xxs-abl-3080opt-320k-8081.json \
  --port 8081 --host 0.0.0.0 --shutdown-timeout 30
```

实际拉起的引擎完整命令行与环境变量（来自在线进程实采）：

```bash
STRATA_3080_DF2=1 \
STRATA_3080_HEAD_IL=1 \
STRATA_LFUSE=1 \
STRATA_NO_ARENA_THP=1 \
STRATA_RTX30_Q4=1 \
STRATA_SELECT_TWO_PASS=1 \
STRATA_TOPK_SPLIT_AT=65536 \
/home/yys/project/bigmodelproject/Strata-gsq-0230-3080opt/build-sm86/strata \
  --serve --draft dflash2 \
  --pack /home/yys/project/bigmodelproject/Strata-data/qwen4-35b-a3b-gsq-rco-iq3xxs-abliterated/pack-GSQ-RCO-IQ3_XXS-abliterated \
  --native /home/yys/project/bigmodelproject/Strata-data/qwen4-35b-a3b-gsq-rco-iq3xxs-abliterated/trunk40-GSQ-RCO-IQ3_XXS-abliterated.gguf \
  --native-dense-gguf /home/yys/project/bigmodelproject/Strata-data/qwen4-35b-a3b-gsq-rco-iq3xxs-abliterated/trunk40-GSQ-RCO-IQ3_XXS-abliterated.gguf \
  --ple-gguf /home/yys/project/bigmodelproject/strata-3080-author/downloads/Qwen4-35B-A3B-ngram-Q8_0.gguf \
  --expert-profile /home/yys/project/bigmodelproject/strata-3080-author/models/expert-profile.bin \
  --expert-cache auto --prefill 8192 --max-context 327680 \
  --rope-scaling yarn --rope-scale 1.25 \
  --kv k8v4 --kv-resident 196608 --vram-reserve-mib 512 \
  --spec 8 --prompt-cache 12 --prompt-cache-spread \
  --conversation-cache-mib 24576 --conversation-cache-slots 8 \
  --conversation-cache-min-tokens 8192 \
  --conversation-spill-dir /home/yys/project/bigmodelproject/Strata-data/gsq/spill \
  --conversation-cache-park-gain 4096 --conversation-cache-rewind-keep 4096 \
  --draft-fallback none \
  --draft-model /home/yys/project/bigmodelproject/strata-3080-author/downloads/dflash2-q4_0-sel4.pack \
  --draft-tap block-input --draft-conf 0.42 \
  --mtp-draft-vocab /home/yys/project/bigmodelproject/strata-3080-author/src/terminal/data/draft_vocab.bin \
  --draft-cap 64 --lookup-max-t 64 --lookup-sizes 16,32,48,64 --vision
```

> 采样默认值：`temperature=0.3`、`top_p=0.98`、`top_k=20`、`effort=high`、`thinking=on`。

---

## 5. 常见故障与处理

### `the PLE table (20.3 GiB) was not locked in RAM ... RLIMIT_MEMLOCK`
- **原因**：在 WSL2 shell 直接 `nohup` 启动不会加载 `/etc/security/limits.d/*.conf`，进程锁定上限停在 `64 MiB`；即使 `systemd-run --user` 也只有约 `12.3 GiB` 上限。
- **处理**：使用 [scripts/systemd/strata-8081.service](scripts/systemd/strata-8081.service)（system 级服务设 `LimitMEMLOCK=infinity`），重启服务即可锁定全部 `20.3 GiB` PLE 表。

### `below 512 MiB` 或显存接近 `20,000 MiB` 时突发掉速/抖动
- **原因**：Windows WDDM 桌面浏览器 / Electron 客户端叠加 WSL 占用后，若整卡剩余显存跌破 `512 MiB`，`doc4k/doc32k` Prefill 会抖动甚至暴跌（`kv-resident=0` 时可跌到 `660 tok/s`）。
- **处理**：保持 `--kv-resident 196608`，关闭非必要的桌面 GPU 硬件加速进程保留 `1 GiB+` 显存余量；若桌面常驻极重负载，可把 `--kv-resident` 下调到 `163840` 或 `131072`。

### `video exceeds 128 MiB limit` 或 4K 图片处理较慢
- **原因**：CPU `strata-vision` 编码单张 `3840×2160` 4K 原图约需 `10 s`；`video_frames.py` 对单个视频限制 `128 MiB` 上限。
- **处理**：本地大视频优先传文件路径（避免 base64 再膨胀 ~33%），超 `128 MiB` 的高码率 4K 视频先用 `ffmpeg` 裁剪或转码再传。

### 外网反代访问 `/v1/messages`、`/v1/responses` 或 `#settings` 返回 `404`
- **原因**：早期 `Caddyfile` 白名单仅放行 `/`、`/v1/models` 和 `/v1/chat/completions`。
- **处理**：参照 [scripts/frp-caddy/Caddyfile.example](scripts/frp-caddy/Caddyfile.example) 更新路由白名单与 Cookie / Bearer / X-Api-Key 鉴权并重载 `caddy`。

### `dsh-go` / `DSH` 拉取模型正常但聊天返回 `404`，或列表不显示 `strata-local`
- **原因**：一方面 `dsh-go` 原版仅对 `anthropic` / `gemini` 补路径，填写裸地址（不带 `/v1`）访问 OpenAI/Responses 端点会触发 `/models` `200` 而推理 `404`；另一方面 `llm-pi-ai` 配置中出现非标准 `input`（如 `pdf`）或未加引号的 `off: null`（YAML 1.1 解析成 `false`）会导致整份 provider 配置被 schema 拒绝。
- **处理**：按 [docs/dsh-go-strata-integration.md](docs/dsh-go-strata-integration.md) 应用 [patches/dsh-go-bare-origin-v1.patch](patches/dsh-go-bare-origin-v1.patch)（注意备份文件不要留在 `packages/dsh_agent_host/lib` 目录内）并参考 [configs/clients/](configs/clients/dsh-go-model-channels.example.json) 配置模板热重启宿主与 `dsh web`。

### 原版与 SC117 快速互切
- 改 `/home/yys/project/bigmodelproject/Strata-data/gsq/scripts/active-8081.env` 中的 `CFG=` 指向 `gsq-iq3xxs-3080opt-320k-8081.json` 或 `gsq-iq3xxs-abl-3080opt-320k-8081.json`，然后执行 `sudo systemctl restart strata-8081.service`。
