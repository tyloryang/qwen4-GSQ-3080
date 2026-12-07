# patches/：PR #8514 合入 Strata-dflash2 `6172a47b` 的结果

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
