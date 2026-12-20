# `sfumato-ai/seppia v0.8.1` vs `Strata 8081` 同机实测对比（2026-12-20）

在同台主机 **`RTX 3080 20 GB` (`sm_86`) + Dual Xeon E5-2678 v3 + `98 GiB RAM` + WSL2 Ubuntu-24.04** 上，实际安装 `seppia v0.8.1 (cu134)` 并配合 `RadixArk/Qwen4-35B-A3B-Dflash2`（`754 MB`）在 `>= 256K` 上下文下与现有优化版 `Strata 8081`（`SC117 GSQ-RCO IQ3_XXS-abliterated`）进行了同 Prompt 对比测试。

---

## 实测对比汇总

| 对比维度 | `Strata 8081`（当前保留方案） | `seppia` 同模型对照 | `seppia` + 4-bit（320K） | `seppia` + 4-bit（262K） |
|---|---|---|---|---|
| **模型精度** | `GSQ-RCO-IQ3_XXS` (~3-bit) | `GSQ-RCO-IQ3_XXS` (~3-bit) | `UD-IQ4_XS` (~4.2-bit) | `UD-IQ4_XS` (~4.2-bit) |
| **上下文 / KV** | `320K` / `k8v4` | `320K` / `seal4` | `320K` / `seal2`（2-bit KV） | `256K` / `int8` |
| **MoE 内核 / 驻留** | `10,240/10,240` 全驻 VRAM | `moe_mma=OFF(bf16 dequant MMA)` | `moe_mma=ON`（`228–230/256` 槽进 VRAM，约 10% 内存回退） | `moe_mma=ON`（`230/256` 槽进 VRAM） |
| **显存占用 / 剩余** | **18,801 MiB / 1,453 MiB** | `19.28–19.40 GiB` | `19,639–19,763 MiB / 491–615 MiB` | `19,555 MiB / 699 MiB` |
| **并发槽位 (`slots`)** | **8 路会话槽位** | `32` 路（但无 `moe_mma`） | `2` 路（开 `--vision dynamic` 降为 `1` 路） | `1` 路 |
| **`chat_greedy` (`temp=0.0`)** | **226.1 tok/s** (`136.3ms`) | `146.9 tok/s` (`73.7ms`) | `177.2–178.2 tok/s` (`97ms`) | `173.0–175.9 tok/s` (`97.4ms`) |
| **`chat_t0.3` (`temp=0.3`)** | `167.2 tok/s` (`49.9ms`) | `137.7 tok/s` (`kv=int8`) | **174.1–175.0 tok/s** (`68.8ms`) | **175.0–176.1 tok/s** (`65.1ms`) |
| **`code_greedy` (Python LRU)** | **305.4 tok/s** (`118.6ms`) | `259.8–267.0 tok/s` (`81–83ms`) | `304.8–304.9 tok/s` (`90.6ms`) | **317.8–318.7 tok/s** (`90.4ms`) |
| **`math_think` (`effort=high`)** | `392.5 tok/s` (`118.7ms`) | — | **417.9–419.1 tok/s** (`85.9ms`) | **430.4–433.5 tok/s** (`83.4ms`) |
| **`8K Prompt Prefill` (8440 tok)** | `2,939.2 ms` (`~2,871 tok/s`) | `1,804–1,811 ms` (`~4,678 tok/s`) | `1,631–1,637 ms` (**`~5,175 tok/s`**) | `1,618 ms` (**`~5,216 tok/s`**) |
| **`8K Decode`** | **170.8 tok/s** | `114.7–125.8 tok/s` | `162.5–162.6 tok/s` | `156.6–157.8 tok/s` |
| **8K 大海捞针召回** | 正确 (`749-OMEGA-318`) | — | 正确 (`749-OMEGA-318`) | — |
| **图像 / 视频支持** | **图像 + 视频均支持** | 仅图像（`383.7ms` TTFT） | 仅图像（`188.1ms` TTFT） | 仅图像（显存更紧） |
| **授权协议** | 开源生态 | `BUSL-1.1`（年营收 < `$1M` 免费） | `BUSL-1.1` | `BUSL-1.1` |

---

## 结论

1. 若继续跑 **`GSQ-RCO-IQ3_XXS`**：`seppia` 缺乏 `iq2_xxs/iq3_s` 原生 MMA 内核（`moe_mma=OFF`）且通用 `DFlash2` 草稿词表未针对 `IQ3_XXS` 适配，常规对话与 8K Decode 明显慢于针对 RTX 3080 优化的 `Strata 8081`，同时丧失视频能力。
2. 若切换为 **`UD-IQ4_XS`（4-bit）**：`seppia` 确实凭借 `moe_mma=ON` 获得更高的 8K Prefill（**~5,200 tok/s**，约 1.8×）及代码/数学峰值（**318–433 tok/s**），但在 `RTX 3080 20 GB` 上需牺牲：**无法支持视频**、**专家 10% 内存回退且剩余显存仅 `491–699 MiB`**、**并发降至 `1–2` 路**、**日常 greedy 对话 Decode 反降约 22%**。
3. 因此日常主力服务仍保持运行 **`Strata 8081`**。
