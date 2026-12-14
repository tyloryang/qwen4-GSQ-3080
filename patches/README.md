# patches/：引擎补丁说明

本目录包含两份补丁：

1. **`strata-0230-3080opt.patch`**（当前推荐，2026-12-14）：基于 `Strata-gsq-0230`（提交 `884d957ed`，官方 `v0.2.30` 与本地 GSQ/DFlash2 合并结果），移植 RTX 3080（68 SM、sm_86）专项优化补丁，已在 `Strata-gsq-0230` 上通过 `git apply --check` 与 Release 编译验收（`strata 0.1.79`，`qsa_topk_policy_test: PASS`）。
2. **`pr8514-merged-into-6172a47b.patch`**（历史基线，2026-12-07）：PR #8514 合入 `Strata-dflash2` `6172a47b` 的改动。

---

## 1. `strata-0230-3080opt.patch`（当前最佳版本）

### 改动范围（12 个文件）

- `engine/include/strata/core/qsa_topk_policy.hpp`（新增）：`STRATA_TOPK_SPLIT_AT` 阈值解析与自适应图选择策略。
- `engine/tests/core/qsa_topk_policy_test.cpp`、`engine/tests/core/qsa_topk_graph_test.cpp`（新增）：策略单测与 CUDA 图回放测试。
- `engine/src/core/verify.cpp`、`engine/include/strata/core/verify.hpp`：按 `pos0` 动态切换普通/分段 Top-K 图，并在显存不足时仅放弃可选分段图而不驱逐已有工作图。
- `engine/src/kernels/cuda/qsa_select.cu`、`engine/include/strata/kernels/qsa_select.hpp`：导出 `qsa_try_split_topk`。
- `engine/src/kernels/cuda/dflash2.cu`：新增 `STRATA_3080_DF2=1`（针对 68 SM Ampere 上的 `Q4_0` DFlash2 投影表：`qkv`/`out`/`select` 变体 `41`/`40`/`28`）。
- `engine/src/kernels/cuda/native_mmvq.cu`：新增 `STRATA_3080_HEAD_IL=1`（针对 68 SM Ampere 上 `2048 -> 248320` 的 `Q6_K` 输出头、`ncols=5/6` 调整预取变体 `6`/`3`），补齐 `q4_opt.hpp` 和 `emulate.hpp` 头文件引用，并移除重复的 `g_tune_rows` 定义。
- `engine/src/program/generate.cpp`：`graph_fits(T, pos0)` 与 `ver.prepare(T, no_vram, err, pos0)` 透传 `pos0`。
- `engine/CMakeLists.txt`、`engine/cmake/strata_gpu_engine.cmake`：注册上述测试目标。

### 应用方式

在 `Strata-gsq-0230`（`884d957ed`）干净工作树上执行：

```bash
git checkout -b gsq-0230-3080opt 884d957ed
git apply --check /path/to/qwen4-GSQ-3080/patches/strata-0230-3080opt.patch
git apply /path/to/qwen4-GSQ-3080/patches/strata-0230-3080opt.patch
```

之后按 `scripts/build-0230-3080opt.sh` 使用 `-DSTRATA_WINDOW_MAX_T=64` 编译。

---

## 2. `pr8514-merged-into-6172a47b.patch`（2026-12-07 历史基线）

## 文件

- `pr8514-merged-into-6172a47b.patch`：`git diff 6172a47b 25745511`，也就是合并提交最终落到树上的改动（11 个文件，+162 / -22）。

## 提交关系

| 角色 | 提交 | 说明 |
|---|---|---|
| 基线 | `6172a47b` | Strata-dflash2 的 `dflash2-local` 分支：Niko1221/Strata main `209be8e6` + PR #7927 + PR #7929 |
| PR | `4d9ab481` | PR #8514 的 head（GSQ-RCO 支持，6 个提交） |
| 共同祖先 | `067c61cd` | `git merge-base 6172a47b 4d9ab481` |
| 合并结果 | `25745511` | 本地分支 `gsq-local`，两个父提交是 `6172a47b` 和 `4d9ab481` |

PR #8514 自身包含的提交：

```
0c3d4d89 gguf_reader: name type 29 IQ1_M (it showed as "?" on a GSQ-RCO layer)
f2a92129 engine: IQ1_S (19) CUDA kernel; IQ2_XXS / IQ2_XS / IQ2_S (16 / 17 / 22) join the down formats
fe22ed4c intake: a shard published under its own name (the GSQ-RCO n-gram table) is not an incomplete set
c50ab31d setup: --build compiles the q4_lite shape (the Strata engine at the Qwen4 geometry) locally
e2f24013 qwen4: ISTA-DASLab's GSQ-RCO packs are pickable builds (IQ2_S, Q2_K_XL, IQ3_XXS, IQ3_S)
4d9ab481 qwen4: IQ2_S measured on this machine; the install test covers every quant
```

## 冲突与处理

用 `git merge-tree --write-tree 6172a47b 4d9ab481` 重放这次合并，得到 10 个冲突文件，全部是启动器（launcher）、安装（setup）和应用（app）层的文件。引擎目录 `engine/` 没有冲突，自动合并。

冲突文件（10 个），合并时全部保留 `6172a47b`（DFlash2）这边的版本：

1. `app/host/server/qwen4.mjs`
2. `app/host/src/lib/qwen4.ts`
3. `app/host/tests/qwen4-family.test.mjs`
4. `terminal/setup.py`
5. `terminal/strata_cli/launch/adopt.py`
6. `terminal/strata_cli/launch/settings.py`
7. `terminal/strata_control/qwen4_family.py`
8. `terminal/strata_control/qwen4_fit.py`
9. `terminal/tests/terminal/test_qwen4_launch.py`
10. `terminal/tools/test_setup_qwen4.py`

核对方法：逐个比较 `25745511:<file>` 与 `6172a47b:<file>` 的 blob，10 个文件完全相同。

## 最终进入 `25745511` 的改动

```
 app/host/src/components/VersionPicker.tsx          |  2 +-
 engine/include/strata/artifact/gguf_reader.hpp     |  2 +
 engine/src/kernels/cuda/iq_kernels.cu              | 65 ++++++++++++++++++++--
 engine/src/kernels/native_grouped_parity.cpp       |  5 +-
 terminal/strata_cli/launch/modelstate.py           |  2 +-
 terminal/strata_control/q36_types.py               |  4 +-
 terminal/strata_control/shape_engine.py            |  3 +
 .../tests/terminal/test_unsloth_gpu_fit_0213.py    |  5 ++
 terminal/tools/qwen4_intake.py                     | 63 +++++++++++++++++----
 terminal/tools/test_qwen4_intake.py                | 25 +++++++++
 terminal/tools/test_setup_shape_build.py           |  8 +++
 11 files changed, 162 insertions(+), 22 deletions(-)
```

影响：

- 引擎层的 GSQ 支持进来了：IQ1_S / IQ1_M 类型识别，IQ2_XXS / IQ2_XS / IQ2_S 的 CUDA kernel，这些是跑 IQ3_XXS GSQ-RCO 需要的引擎能力。`terminal/tools/qwen4_intake.py` 也自动合并进来。
- 启动器、setup 和 app 层里 PR 对 GSQ-RCO 构建的菜单和选择逻辑没有进来。所以 PR 自带的一键安装菜单在这个分支上不能用来选 GSQ-RCO，部署时改成手动转换：`terminal/tools/qwen4_split_gguf.py` 加 `terminal/tools/iq_pack.py`（这两个工具在基线里已经有，PR 没有改它们）。

## 复现合并

```bash
git clone https://github.com/Niko1221/Strata.git Strata-gsq
cd Strata-gsq
# 需要先有 dflash2-local（6172a47b）和 PR #8514（4d9ab481）两个提交
git checkout -b gsq-local 6172a47b
git merge --no-ff 4d9ab481
# 冲突的 10 个文件：
git checkout --ours -- app/host/server/qwen4.mjs app/host/src/lib/qwen4.ts app/host/tests/qwen4-family.test.mjs \
  terminal/setup.py terminal/strata_cli/launch/adopt.py terminal/strata_cli/launch/settings.py \
  terminal/strata_control/qwen4_family.py terminal/strata_control/qwen4_fit.py \
  terminal/tests/terminal/test_qwen4_launch.py terminal/tools/test_setup_qwen4.py
git add -A && git commit
```

直接用本仓库 `src/` 里的快照就不需要重做合并。
