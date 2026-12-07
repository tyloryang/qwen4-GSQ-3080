# qwen4-GSQ-3080

GSQ-RCO IQ3_XXS（ISTA-DASLab）在 cole007 的 RTX 3080 20GB（sm_86）上用 Strata 部署、压测，并切换为默认服务的完整记录。仓库包含部署文档、启动参数、启动和转换脚本、压测原始数据，以及合并后的 Strata-gsq 完整源码快照。

日期：2026-12-07（PST）。机器：cole007，Windows + WSL Ubuntu-24.04，用户 yys，RTX 3080 20GB（sm_86），128GB 内存，CUDA 13.0（nvcc V13.0.88），驱动 610.88。

## 目录

```
qwen4-GSQ-3080/
├── README.md                      本文档
├── scripts/                       下载、编译、转换、启动、停止脚本（cole007 上实际用的版本）
│   ├── dl-gsq.sh                  下载 GSQ-RCO IQ3_XXS 分片 1 和 BF16 n-gram 表（固定 revision，校验 sha256）
│   ├── build-gsq.sh               sm_86 编译命令
│   ├── prep-gsq.sh                手动转换：qwen4_split_gguf 拆 trunk，iq_pack 打 pack
│   ├── common-8081.sh             启动和停止脚本共用的函数
│   ├── start-8081-gsq.sh          启动 8081（dflash2 | nodf2 | ctx262k）
│   └── stop-8081-gsq.sh           停止 8081
├── configs/                       三份 8081 启动配置（JSON），另附一份 8080 配置作对照
│   ├── gsq-dflash2-s6-8081.json
│   ├── gsq-dflash2-s6-8081-ctx262k.json
│   ├── gsq-nodf2-s2-8081.json
│   └── reference-8080-qwen4-official-dflash2-s6-8080.json
├── bench/                         压测和质检脚本，以及压测会话的原始结果
│   ├── run-gsq-test.sh
│   ├── bench_opt_think.py
│   ├── quality.py
│   └── results/
│       ├── session-20261207-222937/
│       └── deploy-logs/           下载和转换日志
├── patches/                       PR #8514 合入 6172a47b 后的 diff，以及冲突处理说明
│   ├── pr8514-merged-into-6172a47b.patch
│   └── README.md
└── src/                           Strata-gsq 25745511 的完整源码快照（git archive，不含 build 目录）
```

## 1. 结论

- 开 DFlash2 时，GSQ-RCO IQ3_XXS 的解码速度比原来的 8080（Unsloth UD-IQ4_XS）快约 15% 到 23%，显存少用约 2.3GB，10240 个专家全部放进显存。
- 代价是读长提示词（prefill）约 1300 tok/s，大约是 8080 的四成；短提示的首字时间（TTFT）约 1 秒，8080 约 0.3 秒。
- 质量抽测 8 道题，GSQ 只在一道 Python 可变默认参数题的示例上出了错，其余和 8080 一致。样本太小，只能说整体没有明显变差。
- 2026-12-07 14:49 PST 起，GSQ（8081）成为默认服务，8080 停用。

## 2. 版本与文件

| 项目 | 内容 |
|---|---|
| 源码 | `src/`，对应 Strata-gsq 分支 `gsq-local`，提交 `25745511` |
| 基线 | Strata-dflash2 `6172a47b`（Niko1221/Strata main `209be8e6` + PR #7927 + PR #7929） |
| 合入的 PR | #8514（head `4d9ab481`），GSQ-RCO 支持，详见 [patches/README.md](patches/README.md) |
| 引擎二进制 | cole007 上的 `/home/yys/project/bigmodelproject/Strata-gsq/build-sm86/strata` |
| 原始模型 | `ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF`，revision `e16ce2d2a5dd6d30fbb0b65b53b98043a484ffce` |
| 模型文件 | `Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf`（15,537,914,144 字节）和 `ngram/Qwen4-35B-A3B-ngram-BF16.gguf`（40,960,917,696 字节），合计约 53GB。放在 `/home/yys/models/Qwen4-35B-A3B-GSQ-RCO-GGUF/` |
| 转换产物 | `/home/yys/project/bigmodelproject/Strata-data/qwen4-35b-a3b-gsq-rco-iq3xxs/`：`trunk40-GSQ-RCO-IQ3_XXS.gguf`（15,051,128,128 字节）+ `pack-GSQ-RCO-IQ3_XXS/` + `expert-profile-40x256.bin` |
| Drafter | RadixArk/Qwen4-35B-A3B-Dflash2，用 `terminal/tools/dflash2_pack.py` 转成 Q8_0 pack：`/home/yys/project/bigmodelproject/Strata-data/dflash2/drafter/qwen4-dflash2.q8_0.pack`（和 8080 共用） |
| 模型 id | `qwen4-35b-a3b-gsq`；别名 `qwen4-35b-a3b-gsq-rco-iq3xxs`、`qwen4-35b-a3b`（后者是切换为默认服务时加的） |
| 端口 | `0.0.0.0:8081` |

模型文件、gguf 和编译产物都不在本仓库里。

## 3. 从零复现

以下命令都在 cole007 的 WSL Ubuntu-24.04 里执行，路径按 cole007 的实际布局写。换机器时把 `/home/yys/project/bigmodelproject` 换成自己的目录，并同步修改 JSON 配置里的路径。

### 3.1 准备源码

方式一，直接用本仓库的源码快照：

```bash
git clone https://github.com/tyloryang/qwen4-GSQ-3080.git
cp -r qwen4-GSQ-3080/src /home/yys/project/bigmodelproject/Strata-gsq
```

方式二，自己从上游重建合并（需要 `6172a47b` 和 `4d9ab481` 两个提交，见 [patches/README.md](patches/README.md)）。

### 3.2 编译（sm_86）

实际用过的命令在 `scripts/build-gsq.sh`：

```bash
S=/home/yys/project/bigmodelproject/Strata-gsq
export PATH=/home/yys/.local/bin:/usr/local/cuda-13.0/bin:$PATH
cmake -S $S/engine -B $S/build-sm86 -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_CUDA_ARCHITECTURES=86 \
  -DCMAKE_CUDA_COMPILER=/usr/local/cuda-13.0/bin/nvcc \
  -DSTRATA_ENABLE_CUDA=ON -DSTRATA_GEOMETRY=q4_lite -DSTRATA_BUILD_TESTS=OFF
nice -n 10 cmake --build $S/build-sm86 -j 16 --target strata
```

编译器是 GCC 13.3.0 和 CUDA 13.0。`CMakeCache.txt` 里确认过 `CMAKE_CUDA_ARCHITECTURES=86`、`STRATA_GEOMETRY=q4_lite`。

### 3.3 下载模型

`scripts/dl-gsq.sh` 从 Hugging Face 下载两个文件，固定 revision，支持断点续传，下载完校验大小和 sha256：

```bash
export HTTPS_PROXY=http://192.168.9.111:7890 HTTP_PROXY=http://192.168.9.111:7890   # 按自己的网络情况决定是否需要
bash scripts/dl-gsq.sh
```

| 远端文件 | 本地文件 | 字节数 | sha256 |
|---|---|---|---|
| `Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf` | 同名 | 15537914144 | `187f5736fdbb6e5a9446ac3b84f3f161a5c031fb29ebd0d413d62b7ed3d5457d` |
| `ngram/Qwen4-35B-A3B-ngram-BF16.gguf` | `Qwen4-35B-A3B-ngram-BF16.gguf` | 40960917696 | `7acac59cc1bc60d702b85cb99bee81f9912a011b91e6051f836af5d45f70ad49` |

下载日志：`bench/results/deploy-logs/dl.log`，两个文件都是 `SHA_OK`。

### 3.4 手动转换

PR #8514 在启动器和 setup 层的改动因为冲突没有进来，它的一键安装菜单不能用来选 GSQ-RCO，所以手动跑两个工具。实际执行的命令在 `scripts/prep-gsq.sh`：

```bash
T=/home/yys/project/bigmodelproject/Strata-gsq/terminal
P=/home/yys/project/bigmodelproject/Strata-official-v0.2.27/terminal/.venv/bin/python
M=/home/yys/models/Qwen4-35B-A3B-GSQ-RCO-GGUF
D=/home/yys/project/bigmodelproject/Strata-data/qwen4-35b-a3b-gsq-rco-iq3xxs
mkdir -p $D
cd $T

# 1. 拆出 trunk（去掉文件里的 MTP 块和 n-gram 表，拆开合并的张量）
nice -n 15 $P tools/qwen4_split_gguf.py \
  --gguf $M/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf \
  --out $D/trunk40-GSQ-RCO-IQ3_XXS.gguf

# 2. 打包专家和 dense 权重，导出 tokenizer
nice -n 15 $P tools/iq_pack.py \
  --gguf $D/trunk40-GSQ-RCO-IQ3_XXS.gguf \
  --out $D/pack-GSQ-RCO-IQ3_XXS --compat-bf16

# 3. 专家热度排序表，直接复用 8080 的那份
cp /home/yys/project/bigmodelproject/Strata-data/qwen4-35b-a3b-iq4xs-official/expert-profile-40x256.bin $D/
```

转换日志 `bench/results/deploy-logs/prep.log` 里的关键输出：

```
wrote .../trunk40-GSQ-RCO-IQ3_XXS.gguf: 1021 tensors, trunk 40 (+1 MTP left out), 320 splits
tokenizer/: vocab 248320, merges 247587, pre qwen4
index.txt: 901 tensors, 231 served natively, 0 in extra.bin, arena 1.74 GiB
conversions.json: 321 tensors converted to the engine's form (80 exact, 241 rounded; max |err| 0.0156)
compat-bf16: 241 tensors, 0.63 GiB; expert and PLE table bytes unchanged
```

n-gram/PLE 表不参与转换，启动时用 `--ple-gguf` 直接指向下载的 BF16 表。

### 3.5 准备 Drafter

DFlash2 drafter 和 8080 共用：从 `RadixArk/Qwen4-35B-A3B-Dflash2` 下载 `model.safetensors`，然后

```bash
cd /home/yys/project/bigmodelproject/Strata-gsq/terminal
python tools/dflash2_pack.py <drafter目录>/model.safetensors <drafter目录>/config.json \
  /home/yys/project/bigmodelproject/Strata-data/dflash2/drafter/qwen4-dflash2.q8_0.pack
```

### 3.6 启动

把 `configs/` 里的三份 JSON 放到 cole007 上启动脚本读取的位置 `/home/yys/project/bigmodelproject/Strata-data/gsq/scripts/`（启动脚本里写死了这个路径），然后：

```bash
bash scripts/start-8081-gsq.sh dflash2 --stop-8080     # 默认配置：DFlash2 spec 6，ctx 229376
bash scripts/start-8081-gsq.sh nodf2   --stop-8080     # 不开 DFlash2，spec 2
bash scripts/start-8081-gsq.sh ctx262k --stop-8080     # DFlash2 spec 6，ctx 262144
```

3080 显存只够放一个 Qwen4，所以 8080 在跑时必须加 `--stop-8080`。如果 8081 启动失败，脚本会自动把 8080 拉起来（加 `--no-restore` 可以不拉）。启动后脚本会循环请求一次对话，看到 `"choices"` 才算就绪；首次启动要几分钟，主要花在加载专家和预热 GEMM 库上。

停止：

```bash
bash scripts/stop-8081-gsq.sh
```

### 3.7 压测

`bench/run-gsq-test.sh` 是当时的一键测试会话：等编译、转换、下载完成，停 8080，依次测 GSQ 的 dflash2、nodf2、ctx262k 三种配置，然后恢复 8080 并重新测 8080。它通过 trap 保证退出时恢复 8080。

单独跑速度测试（开思考，用服务端默认采样，每组 3 次取中位数）：

```bash
PY=/home/yys/.local/share/strata/components/control/0.1.75.2/python/bin/python3.12
BENCH_THINK=1 BENCH_SERVER_SAMPLING=1 $PY bench/bench_opt_think.py \
  --port 8081 --model qwen4-35b-a3b-gsq --label gsq-df2 --runs 3 \
  --groups chat,code,zh,doc4k,doc32k --out bench-gsq-df2.json
```

单独跑质量抽测：

```bash
$PY bench/quality.py --port 8081 --model qwen4-35b-a3b-gsq --out quality-gsq-df2.json
```

`bench_opt_think.py` 的 doc4k / doc32k 提示词取自 `/home/yys/project/bigmodelproject/Strata-official-v0.2.27/docs/*.md` 拼成的文本，换机器时要改这个路径。

## 4. 启动参数

### 4.1 实际运行的进程（ps 实测）

2026-12-07 PST 在 cole007 上用 `ps` 看到的进程，GSQ 当时是默认服务：

服务层（Python）：

```
/home/yys/.local/share/strata/components/control/0.1.75.2/python/bin/python3.12 \
  /home/yys/project/bigmodelproject/Strata-gsq/terminal/serve/server.py \
  --engine strata --config /home/yys/project/bigmodelproject/Strata-data/gsq/scripts/gsq-dflash2-s6-8081.json \
  --port 8081 --host 0.0.0.0 --shutdown-timeout 30
```

引擎层（由服务层按 JSON 配置拉起）：

```
/home/yys/project/bigmodelproject/Strata-gsq/build-sm86/strata --serve --draft dflash2 \
  --pack /home/yys/project/bigmodelproject/Strata-data/qwen4-35b-a3b-gsq-rco-iq3xxs/pack-GSQ-RCO-IQ3_XXS \
  --native /home/yys/project/bigmodelproject/Strata-data/qwen4-35b-a3b-gsq-rco-iq3xxs/trunk40-GSQ-RCO-IQ3_XXS.gguf \
  --native-dense-gguf /home/yys/project/bigmodelproject/Strata-data/qwen4-35b-a3b-gsq-rco-iq3xxs/trunk40-GSQ-RCO-IQ3_XXS.gguf \
  --ple-gguf /home/yys/models/Qwen4-35B-A3B-GSQ-RCO-GGUF/Qwen4-35B-A3B-ngram-BF16.gguf \
  --expert-profile /home/yys/project/bigmodelproject/Strata-data/qwen4-35b-a3b-gsq-rco-iq3xxs/expert-profile-40x256.bin \
  --expert-cache auto --prefill 4096 --vram-reserve-mib 512 \
  --kv int8 --max-context 229376 --kv-resident 32768 --conversation-cache-mib 25088 \
  --draft-model /home/yys/project/bigmodelproject/Strata-data/dflash2/drafter/qwen4-dflash2.q8_0.pack \
  --draft-fallback none --spec 6 --draft-conf 0.35 --draft-tap block-input \
  --conversation-cache-min-tokens 1024
```

引擎日志里的 `engine started:` 行和 ps 看到的一致。最后的 `--conversation-cache-min-tokens 1024` 不在 JSON 里，是服务层自己补上的。

环境变量（从 `/proc/<pid>/environ` 读到）：

| 变量 | 值 | 说明 |
|---|---|---|
| `STRATA_DF2_HEAD` | `native` | 启动脚本用 `env -i` 显式设置，JSON 的 `env` 里也写了 |
| `LD_LIBRARY_PATH` | `/usr/local/cuda-13.0/lib64` | 启动脚本设置 |
| `STRATA_ROUTE_TAIL_SKIP` | `0` | 只在引擎进程里出现，启动脚本没有设置，是服务层写进去的；0 表示关闭 |

启动脚本实际执行的是（见 `scripts/start-8081-gsq.sh`）：

```bash
nohup setsid env -i HOME=/home/yys USER=yys LOGNAME=yys LANG=C.UTF-8 SHELL=/bin/bash \
  PATH=/home/yys/.local/bin:/usr/local/cuda-13.0/bin:/usr/lib/wsl/lib:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
  LD_LIBRARY_PATH=/usr/local/cuda-13.0/lib64 STRATA_DF2_HEAD=native \
  HTTPS_PROXY=http://192.168.9.111:7890 HTTP_PROXY=http://192.168.9.111:7890 \
  $PY $T/serve/server.py --engine strata --config $CFG --port 8081 --host 0.0.0.0 --shutdown-timeout 30
```

另外两个配置的引擎命令行只差这几处（取引擎日志）：

- ctx262k：`--max-context 262144`
- nodf2：没有 `--draft dflash2`、`--draft-model`、`--draft-fallback`、`--draft-conf`、`--draft-tap`，`--spec 2`

### 4.2 三份 JSON 配置全文

`configs/` 里是当前（切换为默认服务之后）的版本，三份都带别名 `qwen4-35b-a3b`。压测当天用的版本在 `bench/results/session-20261207-222937/`，区别只有少了这个别名，引擎参数完全一样。

### A. `configs/gsq-dflash2-s6-8081.json`（默认，DFlash2 spec 6，ctx 229376）

```json
{
 "exe": "/home/yys/project/bigmodelproject/Strata-gsq/build-sm86/strata",
 "args": [
  "--pack",
  "/home/yys/project/bigmodelproject/Strata-data/qwen4-35b-a3b-gsq-rco-iq3xxs/pack-GSQ-RCO-IQ3_XXS",
  "--native",
  "/home/yys/project/bigmodelproject/Strata-data/qwen4-35b-a3b-gsq-rco-iq3xxs/trunk40-GSQ-RCO-IQ3_XXS.gguf",
  "--native-dense-gguf",
  "/home/yys/project/bigmodelproject/Strata-data/qwen4-35b-a3b-gsq-rco-iq3xxs/trunk40-GSQ-RCO-IQ3_XXS.gguf",
  "--ple-gguf",
  "/home/yys/models/Qwen4-35B-A3B-GSQ-RCO-GGUF/Qwen4-35B-A3B-ngram-BF16.gguf",
  "--expert-profile",
  "/home/yys/project/bigmodelproject/Strata-data/qwen4-35b-a3b-gsq-rco-iq3xxs/expert-profile-40x256.bin",
  "--expert-cache",
  "auto",
  "--prefill",
  "4096",
  "--vram-reserve-mib",
  "512",
  "--kv",
  "int8",
  "--max-context",
  "229376",
  "--kv-resident",
  "32768",
  "--conversation-cache-mib",
  "25088",
  "--draft",
  "dflash2",
  "--draft-model",
  "/home/yys/project/bigmodelproject/Strata-data/dflash2/drafter/qwen4-dflash2.q8_0.pack",
  "--draft-fallback",
  "none",
  "--spec",
  "6",
  "--draft-conf",
  "0.35",
  "--draft-tap",
  "block-input"
 ],
 "cwd": "/home/yys/project/bigmodelproject/Strata-gsq/terminal",
 "tokenizer": "/home/yys/project/bigmodelproject/Strata-data/qwen4-35b-a3b-gsq-rco-iq3xxs/pack-GSQ-RCO-IQ3_XXS/tokenizer",
 "model_name": "qwen4-35b-a3b-gsq",
 "arch": "qwen4exp_q4_lite",
 "log": "/home/yys/project/bigmodelproject/Strata-data/gsq/logs/strata-engine-gsq-dflash2-s6-8081.log",
 "lib_dirs": [],
 "host": "0.0.0.0",
 "port": 8081,
 "effort": "high",
 "thinking": "on",
 "aliases": [
  "qwen4-35b-a3b-gsq-rco-iq3xxs",
  "qwen4-35b-a3b"
 ],
 "sampling": {
  "temperature": 0.3,
  "top_p": 0.98,
  "top_k": 20
 },
 "drafting": "dflash2",
 "env": {
  "STRATA_DF2_HEAD": "native"
 },
 "dflash2": {
  "tap": "block-input"
 }
}
```

### B. `configs/gsq-dflash2-s6-8081-ctx262k.json`（DFlash2 spec 6，ctx 262144）

```json
{
 "exe": "/home/yys/project/bigmodelproject/Strata-gsq/build-sm86/strata",
 "args": [
  "--pack",
  "/home/yys/project/bigmodelproject/Strata-data/qwen4-35b-a3b-gsq-rco-iq3xxs/pack-GSQ-RCO-IQ3_XXS",
  "--native",
  "/home/yys/project/bigmodelproject/Strata-data/qwen4-35b-a3b-gsq-rco-iq3xxs/trunk40-GSQ-RCO-IQ3_XXS.gguf",
  "--native-dense-gguf",
  "/home/yys/project/bigmodelproject/Strata-data/qwen4-35b-a3b-gsq-rco-iq3xxs/trunk40-GSQ-RCO-IQ3_XXS.gguf",
  "--ple-gguf",
  "/home/yys/models/Qwen4-35B-A3B-GSQ-RCO-GGUF/Qwen4-35B-A3B-ngram-BF16.gguf",
  "--expert-profile",
  "/home/yys/project/bigmodelproject/Strata-data/qwen4-35b-a3b-gsq-rco-iq3xxs/expert-profile-40x256.bin",
  "--expert-cache",
  "auto",
  "--prefill",
  "4096",
  "--vram-reserve-mib",
  "512",
  "--kv",
  "int8",
  "--max-context",
  "262144",
  "--kv-resident",
  "32768",
  "--conversation-cache-mib",
  "25088",
  "--draft",
  "dflash2",
  "--draft-model",
  "/home/yys/project/bigmodelproject/Strata-data/dflash2/drafter/qwen4-dflash2.q8_0.pack",
  "--draft-fallback",
  "none",
  "--spec",
  "6",
  "--draft-conf",
  "0.35",
  "--draft-tap",
  "block-input"
 ],
 "cwd": "/home/yys/project/bigmodelproject/Strata-gsq/terminal",
 "tokenizer": "/home/yys/project/bigmodelproject/Strata-data/qwen4-35b-a3b-gsq-rco-iq3xxs/pack-GSQ-RCO-IQ3_XXS/tokenizer",
 "model_name": "qwen4-35b-a3b-gsq",
 "arch": "qwen4exp_q4_lite",
 "log": "/home/yys/project/bigmodelproject/Strata-data/gsq/logs/strata-engine-gsq-dflash2-s6-8081-ctx262k.log",
 "lib_dirs": [],
 "host": "0.0.0.0",
 "port": 8081,
 "effort": "high",
 "thinking": "on",
 "aliases": [
  "qwen4-35b-a3b-gsq-rco-iq3xxs",
  "qwen4-35b-a3b"
 ],
 "sampling": {
  "temperature": 0.3,
  "top_p": 0.98,
  "top_k": 20
 },
 "drafting": "dflash2",
 "env": {
  "STRATA_DF2_HEAD": "native"
 },
 "dflash2": {
  "tap": "block-input"
 }
}
```

### C. `configs/gsq-nodf2-s2-8081.json`（不开 DFlash2，`--spec 2`）

```json
{
 "exe": "/home/yys/project/bigmodelproject/Strata-gsq/build-sm86/strata",
 "args": [
  "--pack",
  "/home/yys/project/bigmodelproject/Strata-data/qwen4-35b-a3b-gsq-rco-iq3xxs/pack-GSQ-RCO-IQ3_XXS",
  "--native",
  "/home/yys/project/bigmodelproject/Strata-data/qwen4-35b-a3b-gsq-rco-iq3xxs/trunk40-GSQ-RCO-IQ3_XXS.gguf",
  "--native-dense-gguf",
  "/home/yys/project/bigmodelproject/Strata-data/qwen4-35b-a3b-gsq-rco-iq3xxs/trunk40-GSQ-RCO-IQ3_XXS.gguf",
  "--ple-gguf",
  "/home/yys/models/Qwen4-35B-A3B-GSQ-RCO-GGUF/Qwen4-35B-A3B-ngram-BF16.gguf",
  "--expert-profile",
  "/home/yys/project/bigmodelproject/Strata-data/qwen4-35b-a3b-gsq-rco-iq3xxs/expert-profile-40x256.bin",
  "--expert-cache",
  "auto",
  "--prefill",
  "4096",
  "--vram-reserve-mib",
  "512",
  "--kv",
  "int8",
  "--max-context",
  "229376",
  "--kv-resident",
  "32768",
  "--conversation-cache-mib",
  "25088",
  "--spec",
  "2"
 ],
 "cwd": "/home/yys/project/bigmodelproject/Strata-gsq/terminal",
 "tokenizer": "/home/yys/project/bigmodelproject/Strata-data/qwen4-35b-a3b-gsq-rco-iq3xxs/pack-GSQ-RCO-IQ3_XXS/tokenizer",
 "model_name": "qwen4-35b-a3b-gsq",
 "arch": "qwen4exp_q4_lite",
 "log": "/home/yys/project/bigmodelproject/Strata-data/gsq/logs/strata-engine-gsq-nodf2-s2-8081.log",
 "lib_dirs": [],
 "host": "0.0.0.0",
 "port": 8081,
 "effort": "high",
 "thinking": "on",
 "aliases": [
  "qwen4-35b-a3b-gsq-rco-iq3xxs",
  "qwen4-35b-a3b"
 ],
 "sampling": {
  "temperature": 0.3,
  "top_p": 0.98,
  "top_k": 20
 },
 "drafting": "off"
}
```

### 4.3 参数说明

| 参数 | 值 | 说明 |
|---|---|---|
| `--kv` | `int8` | KV cache 用 int8 |
| `--max-context` | `229376`（ctx262k 配置为 `262144`） | 最大上下文 |
| `--kv-resident` | `32768` | 每个 QSA 层常驻显存的 KV 单元数，其余放在锁页内存 |
| `--conversation-cache-mib` | `25088` | 会话缓存大小 |
| `--prefill` | `4096` | prefill 批大小 |
| `--vram-reserve-mib` | `512` | 给显存留的余量 |
| `--expert-cache` | `auto` | 自动决定专家缓存大小，实测 10240 个专家全部进显存 |
| `--draft dflash2` 等 | `--spec 6 --draft-conf 0.35 --draft-tap block-input --draft-fallback none` | DFlash2 投机解码，和 8080 相同 |
| `thinking` / `effort` | `on` / `high` | 默认开思考 |
| `sampling` | temperature 0.3，top_p 0.98，top_k 20 | 服务端默认采样 |

## 5. 压测结果

按对比规则，两边分别列出版本、参数、结果。数据来自 `bench/results/session-20261207-222937/`，取服务端统计的中位数（`srv_decode_tps`、`srv_prefill_tps`）。

### 5.1 GSQ-RCO（8081）

- 版本：Strata-gsq `25745511`，模型 ISTA-DASLab GSQ-RCO IQ3_XXS
- 参数：int8 KV，ctx 229376，开思考（high），采样 0.3/0.98/20；DFlash2 配置为 `--draft dflash2 --spec 6 --draft-conf 0.35 --draft-tap block-input`，`STRATA_DF2_HEAD=native`

| 场景 | DFlash2 spec 6 解码（tok/s） | spec 2 解码（tok/s） | DFlash2 spec 6 TTFT（秒） | DFlash2 spec 6 prefill（tok/s） |
|---|---|---|---|---|
| chat | 187.8 | 144.6 | 1.02 | 88.7 |
| code | 211.8 | 143.3 | 0.19 | 382.9 |
| zh | 171.7 | 139.0 | 0.93 | 77.3 |
| doc4k（约 3.9k tokens） | 170.0 | 151.6 | 3.05 | 1298.5 |
| doc32k（约 37k tokens） | 164.3 | 127.7 | 27.52 | 1327.4 |

- ctx 262144 配置能正常启动，doc32k 单次探测：解码 152.2 tok/s，prefill 1291.4 tok/s。
- 显存：DFlash2 空闲 17087 MiB，压测后 17142 MiB；spec 2 空闲 16437 MiB。10240 个专家全部在显存。
- spec 不能关，最低只能设到 2。短提示的 prefill tok/s 受固定开销影响，偏低，看长文档那两行更有意义。

### 5.2 8080 Strata（原默认）

- 版本：Strata-dflash2 `6172a47b`，模型 Unsloth Qwen4-35B-A3B UD-IQ4_XS
- 参数：同 5.1 的 DFlash2 配置，int8 KV，ctx 229376，kv-resident 32768，conversation-cache 25088，开思考

| 场景 | 当日预热后实测解码（tok/s） | 当日预热后 TTFT（秒） | 当日预热后 prefill（tok/s） | 历史基线解码（tok/s） |
|---|---|---|---|---|
| chat | 156.8 | 0.28 | 341.6 | 170.2 |
| code | 172.5 | 0.27 | 260.9 | 190.2 |
| zh | 141.3 | 0.29 | 244.0 | 155.2 |
| doc4k | 148.1 | 1.37 | 2912.7 | 158.1 |
| doc32k | 133.7 | 8.77 | 3342.2 | 无 |

- 显存：空闲 19420 MiB，压测后 19483 MiB。只能放 8412 个专家进显存。
- 会话里第一次恢复 8080 后马上测的那组（`bench-official8080.json`）没有预热，chat 只有 103.7 tok/s，不作对比。

### 5.3 对比（DFlash2，同日实测）

| 场景 | GSQ | 8080 | GSQ 相对 8080 |
|---|---|---|---|
| chat | 187.8 | 156.8 | +19.8% |
| code | 211.8 | 172.5 | +22.8% |
| zh | 171.7 | 141.3 | +21.5% |
| doc4k | 170.0 | 148.1 | +14.8% |
| doc32k | 164.3 | 133.7 | +22.9% |
| 长文档 prefill | 约 1300 | 2900 到 3300 | 约 0.4 倍 |
| 显存 | 约 17.1GB | 约 19.5GB | 少约 2.3GB |

压测期间 8080 停了大约 18 分钟（07:24 到 07:42 PST），测完恢复并验证正常。

## 6. 质量抽测

- 8 道题：5 道中文（鸡兔同笼、成语、常识、翻译、逻辑），3 道代码（括号匹配、Python 可变默认参数、SQL 分组最大值），题目在 `bench/quality.py`。
- 中文题和逻辑题两边答案基本一致。
- 代码题里 GSQ 答错一道：Python 可变默认参数题中，它举例说把一个新建的空列表 `new_list` 显式传进去，结果会是 `['a', 'b', 'c', 'x']`，这不对，新建的列表不会带上之前默认列表里的内容。它对问题本身的解释和 `None` 哨兵改法是对的。8080 这道没有这个错误。
- 原始回答：`bench/results/session-20261207-222937/quality-gsq-df2.json`、`quality-8080.json`。

## 7. 切换为默认服务（2026-12-07 14:49 PST）

| 改动 | 文件 |
|---|---|
| GSQ 三个配置加别名 `qwen4-35b-a3b` | `Strata-data/gsq/scripts/*.json` |
| LiteLLM 原 8080 条目改到 8081；新增备用 `qwen4-35b-a3b-iq4` 指向 8080 | `/home/yys/litellm-langfuse-monitoring/litellm/config.local.yaml` |
| Windows Magpie 两个直连条目改到 8081 | `C:\Users\可乐\.config\magpie\providers.json` |
| FRP 入口上游改到 8081 | `/home/yys/.config/strata-frp/Caddyfile` |

所有备份都在原文件同目录，后缀 `.bak-before-gsq-default-20261208-064932`。这些网关配置本身不在本仓库里。

回滚到 8080：

```bash
bash /home/yys/project/bigmodelproject/Strata-data/gsq/scripts/stop-8081-gsq.sh
bash /home/yys/project/bigmodelproject/Strata-data/dflash2/scripts/start-8080-official.sh
cd /home/yys/litellm-langfuse-monitoring/litellm && cp -p config.local.yaml.bak-before-gsq-default-20261208-064932 config.local.yaml && systemctl --user restart litellm-gateway
cp -p "/mnt/c/Users/可乐/.config/magpie/providers.json.bak-before-gsq-default-20261208-064932" "/mnt/c/Users/可乐/.config/magpie/providers.json"
cp -p /home/yys/.config/strata-frp/Caddyfile.bak-before-gsq-default-20261208-064932 /home/yys/.config/strata-frp/Caddyfile && systemctl --user restart strata-frp-ingress
```

## 8. 源码

`src/` 是 `git archive 25745511` 导出的完整源码快照，8866 个文件，解开约 171MB，最大的单个文件约 9.6MB，没有超过 GitHub 100MB 单文件限制，所以直接作为普通目录放进仓库，没有用 submodule。快照不含 `.git` 和 `build-sm86`。Strata 使用 MIT 许可证，见 `src/LICENSE`。

PR #8514 的合并结果和冲突处理见 [patches/README.md](patches/README.md)。

## 9. 风险与待办

- 磁盘用到 94%，剩约 65GB，其中 BF16 n-gram 表占 41GB。可以试试 21.8GB 的 Q8_0 版本（还没测）。
- 8081 没设 API key，又监听 0.0.0.0，局域网里谁都能访问。
- 长上下文、大段提示词的场景 prefill 偏慢，必要时可以临时切回 8080。
- Windows 端 Magpie 需要重启才会用上新地址；麒麟 VM 上的 Magpie 还没核实；CPA 里 `strata-local` 和 `speedy` 两个条目还直连 8080。
