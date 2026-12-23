# RTX 3080 20GB 功耗墙与降压锁频调优（Strata Qwen4-35B-A3B）

本目录记录在 **RTX 3080 20 GB**（驱动 `610.88`，WSL2 `Ubuntu-24.04`）运行 `Strata v0.2.35`（`strata-8081.service`，`SC117 GSQ-RCO IQ3_XXS-abliterated`）时，将满载功耗从原厂 `~301 W` 压至 `201–238 W`、温度稳压 `65°C` 以下的**优化思想、四档同脚本实测对比、MSI Afterburner 乱码修复**及**重启一键恢复脚本**。

测试日期：2026-12-23。

---

## 1. 核心优化思想

1. **为什么只降功耗墙（`nvidia-smi -pl`）不够最优？**
   - 默认原厂曲线在满载时会将电压拉高到 `~1.05 V+`、频率冲到 `1920 MHz`，动态功耗按 $P \propto C \cdot V^2 \cdot f$ 平方级暴涨至 `300–303 W`。
   - **单纯卡 `230 W` 功耗墙**（未降压）：卡在高负载下不断撞墙降频（实际核心频率跌至 `~1746 MHz`），虽然省了功耗，但仍被迫在高电压低效率点抖动，`cold-prefill` 速度掉到 `3164.4 tok/s`。
2. **功耗墙 + V/F 降压锁频（Undervolt）组合策略**：
   - 将功耗墙作为**兜底安全上限**（`230 W` 或 `250 W`），真正控功耗靠压低高频段工作电压（`850 mV` 或 `900 mV`）。
   - 解析显卡真实的出厂 `VFCurve` 后，**仅修改第 3 个 float（`offset_MHz`）**，严格按 Ampere **`15 MHz` 时钟 bin 步进对齐**，且：
     - **`≤ 725 mV`（待机/低载）**：保持原厂 `0` 偏移，确保低载不黑屏、不掉驱动；
     - **`725 mV → 目标电压`**：线性平滑过渡，避免突变台阶导致过渡负载不稳定；
     - **`目标电压 → 1237.5 mV`**：全部拉平到目标频率，禁止高电压飙升。
   - **不启用 `L` 锁死最低电压**，而是拉平右侧曲线，让待机依旧能回落到 `210–240 MHz / ~20 W`。
3. **LLM 推理负载特性与温度控制**：
   - **Decode 阶段**（配合 DFlash2 投机解码）主要受显存带宽（GDDR6X `760 GB/s`）限制，对核心频率降幅相对钝感；
   - **Prefill 阶段**（大矩阵 GEMM / Tensor Core）为算力受限，是真正把整卡功耗拉满、推高温度的元凶。
   - 配合自定义 **5 点温控风扇曲线**（`40°C→45%`、`50°C→55%`、`58°C→70%`、`64°C→85%`、`70°C→100%`，采样 `2000 ms`），在 `50–54%` 安静转速下即可把连续 `14.7K` 冷 prefill 稳压在 **`52°C`**（距 `65°C` 红线余量 `13°C+`）。
4. **注意实测个体体质（不要照抄通用攻略）**：
   - 本卡实测出厂 V/F 曲线比一般公版保守：`825 mV → 1485 MHz`、`850 mV → 1545 MHz`、`875 mV → 1605 MHz`、`900 mV → 1650 MHz`、`925 mV → 1710 MHz`（峰值 `1950 MHz`）。
   - 如果直接套网上常见的 `825 mV @ 1740 MHz`，相当于 `+255 MHz` 超频，极易不稳定；本方案选择 **`+135 MHz`（`850 mV @ 1680 MHz`）** 与 **`+150 MHz`（`900 mV @ 1800 MHz`）** 两个稳健甜点档。

---

## 2. 四档实测完整对比表（RTX 3080 / `strata-8081`）

均在同一台机器、同一个 `SC117 GSQ-RCO IQ3_XXS-abliterated` 模型、`Strata v0.2.35` 上使用同一套 Python 采样脚本（每 `0.5 s` 记录 `nvidia-smi`）完成实测：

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

> **测试口径说明**：
> - `zh-512` 在 `900 mV @ 1800 MHz` 轮次 DFlash2 接受率达 `74.5%`（常规约 `65–68%`），decode 数值偏高属正常随机波动。
> - `cold-prefill` 中纯 230W 轮次为 `17.3K` prompt，其余三档均为 `14.7K` prompt（均用随机 nonce 确保 `cache_n=0`）。
> - 默认 320W 轮次起始待机温度为 `35°C`，降压档起始约 `38°C`；长时间满载下，降压档与默认档的温差会进一步拉大。

### 选型建议
- **主力全能甜点（默认推荐）**：**`250W + 900mV @ 1800MHz`** — 保留 **`96%`** 冷 Prefill 速度，峰值功耗比默认直降 **`67 W`**（`301 W → 234 W`），且比不降压的纯 230W **更快更凉**。
- **极致省电静音备选**：**`230W + 850mV @ 1680MHz`** — 峰值仅 `201–212 W`，能效高达 **`17.5 tok/s/W`（`+38%`）**，适合夜间静音或长时挂机。

---

## 3. 脚本清单与使用方法

> **适用前提**：Windows 宿主机安装 MSI Afterburner `4.6.6`（`C:\Program Files (x86)\MSI Afterburner\`）。硬件参数通过 `rtx3080-stock-profile.cfg.bak`（对应 `VEN_10DE&DEV_2206&SUBSYS_146D10DE`）读取，不同子系统型号的 3080 请替换为你自己的原始备份 `.cfg` 文件。

| 文件 | 作用 |
| --- | --- |
| `restore_gpu_250w_900mv.ps1` | 主脚本（自动请求 UAC 管理员提权，写 Afterburner 配置、生成平滑 V/F 曲线、执行 `nvidia-smi -pl` 并重开 Afterburner） |
| `restore_250W_900mV_1800MHz.bat` | 双击一键应用 **主力甜点档**（`250W / 900mV @ 1800MHz`） |
| `switch_230W_850mV_1680MHz_quiet.bat` | 双击一键切换 **省电静音档**（`230W / 850mV @ 1680MHz`） |
| `restore_320W_stock.bat` | 双击一键 **恢复原厂默认**（`320W` + 原厂 V/F 曲线 + 默认风扇） |
| `rtx3080-stock-profile.cfg.bak` | 本卡原厂 `VEN_10DE&DEV_2206...cfg` 独立备份（不含任何密钥或隐私信息） |

### 命令行用法
```powershell
# 主力甜点档
powershell -ExecutionPolicy Bypass -File ".\restore_gpu_250w_900mv.ps1" -Preset sweet

# 极致省电静音档
powershell -ExecutionPolicy Bypass -File ".\restore_gpu_250w_900mv.ps1" -Preset quiet

# 恢复默认 320W
powershell -ExecutionPolicy Bypass -File ".\restore_gpu_250w_900mv.ps1" -Preset stock
```

---

## 4. 顺带踩坑记录

1. **MSI Afterburner 中文界面乱码原因与修复**
   - 当 Windows 非 Unicode 区域设置（`Get-WinSystemLocale`）为 `en-US` 且开启 UTF-8（代码页 `65001`）时，MSI Afterburner 的 `Localization\CHN` 语言包因采用旧版 ANSI/GBK 编码必然显示乱码。
   - 在 `Profiles\MSIAfterburner.cfg` 中设置 `Language=EN` 即可彻底恢复清晰英文界面（脚本已自动处理）。
2. **`VFCurve` 二进制格式与 CRLF 细节**
   - `VFCurve`（ver `0x20000`，`127` 点，总长 `3224` 字节）前 12 字节为 header，之后每个点为 3 个 IEEE-754 little-endian `float32`：`(voltage_mV, base_clock_MHz, offset_MHz)`。
   - Afterburner 配置文件使用 `\r\n` 换行，PowerShell 多行正则需写 `(?m)^VFCurve=([0-9A-Fa-f]+)\r?$` 才能正确匹配。
3. **后台驻留提醒**
   - 软件自定义风扇曲线需要 MSI Afterburner 在后台托盘驻留（点右上角 **`-`** 最小化，不要点 `×` 关闭）；同时脚本已开启 `StartWithWindows=1` 与 `StartMinimized=1`。
   - **Strata 本身无功耗墙控制参数**，所有功耗/降压/风扇控制均在 Windows 宿主机驱动层完成，对 WSL2 内 Strata 立即全局生效，无需重启 `strata-8081.service`。
