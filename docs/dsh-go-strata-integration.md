# dsh-go / DSH 接入第三方本地 Strata 模型 API 指南

本文记录在 Windows 上将 **`dsh-go`**（`dsh_go.exe` + `dsh-go-agents` + 内置 `dsh web`）与 **DeepSeek Harness (DSH)** 接入 WSL2 本地 `Strata 8081`（及公网 FRP 映射兜底）时踩出的 3 个典型问题及完整修复方案。

---

## 1. 排查与修复的 3 个问题

### 问题 ①：`dsh-go` 内置 `dsh web` 因 `llm-pi-ai` 校验失败无法加载任何第三方模型
- **现象**：`~/.dsh-go/agents/dsh/web.log` 启动报错：
  ```text
  llm-pi-ai (@deepseek-ai/dsh-llm-pi-ai): ValidationError: invalid config:
    - $.providers.cpa.models[60].input[2] expected "text" | "image" but got "pdf"
  ```
  以及 `reasoningEfforts` 里未加引号的 `off: null` 被 YAML 1.1 解析成布尔键 `false: null`，同样触发 schema 拒绝。
- **后果**：`@deepseek-ai/dsh-llm-pi-ai` 整体未激活，不仅 `cpa`/`magpie` 丢失，新加的 `strata-wsl` / `strata-local` 在 `dsh-go` 对话页面也完全不显示。
- **修复**：
  1. 清理 `~/.dsh/profiles/web/cordis.patch.yml` 中 `cpa` 模型 `input` 列表里的非标准模态（仅保留 `text`、`image`），并将 `off: null` 改为带引号的 `"off": null`。
  2. 添加本地直连路由 `strata-local`（`http://127.0.0.1:8081/v1`）及公网兜底路由 `strata-wsl`，补全 `compat` 与 Qwen4 `reasoningEfforts`（详见 [configs/clients/dsh-llm-pi-ai-strata.example.yml](../configs/clients/dsh-llm-pi-ai-strata.example.yml)）。
  3. 同步更新 `~/.dsh/profiles/desktop/cordis.patch.yml`，并向 `http://127.0.0.1:<hostPort>/dsh-go/v1/dsh` 发送 `{"action": "restart"}` 重启 `dsh web`。

### 问题 ②：`dsh-go` 模型通道缺 `/v1`、缺多协议端点且残留错误请求头
- **现象**：`~/.dsh-go/agents/model-channels.json` 原先只配了 `openai: "https://<host>:<port>"`（无 `/v1`），并在 `headers` 中残留了旧密钥 `"key": "..."`。
- **后果**：Strata/Caddy 允许 `/models`（无需 `/v1`）返回 `200`，但实际推理端点只挂载在 `/v1/chat/completions`、`/v1/responses`、`/v1/messages`，导致界面“测速/拉取模型”看起来正常、实际发送对话直接 **`HTTP 404`**。
- **修复**：
  - 将本地直连通道 `strata-local`（`http://127.0.0.1:8081/v1`）设为首选，公网 `strata` 设为 `fallbackIds`，去掉失效 `headers.key`，鉴权统一走 `dsh-go` 凭据存储（`Authorization: Bearer` / `x-api-key`）。
  - 同时挂载 Strata 原生支持的 3 套协议端点（[configs/clients/dsh-go-model-channels.example.json](../configs/clients/dsh-go-model-channels.example.json)）：
    - `openai`: `http://127.0.0.1:8081/v1`
    - `responses`: `http://127.0.0.1:8081/v1`
    - `anthropic`: `http://127.0.0.1:8081`

### 问题 ③：`dsh-go` 网关对“只填主机端口、不填 `/v1`”的本地 OpenAI 接口未自动补 `/v1`
- **现象**：`dsh_agent_host` 的 `lib/agents/gateway.js` 仅对 `anthropic`（补 `/v1`）和 `gemini`（补 `/v1beta`）做了裸域名补全，`openai` 与 `responses` 直接拼 `/chat/completions` / `/responses`，使得填 `http://127.0.0.1:8081` 必现 `/models` 200 而对话 404。
- **修复**：见补丁 [patches/dsh-go-bare-origin-v1.patch](../patches/dsh-go-bare-origin-v1.patch)：
  - 新增 `ensureOpenAiV1Root(base)`：当 `URL.pathname` 为空或 `/` 时自动补 `/v1`，保留非根自定义子路径不变；
  - 若少数第三方服务仅在根路径暴露 `/chat/completions`，`handleInference` 遇到 404 会单次自动回退无 `/v1` 路径重试；
  - `channels.js` 的 `MODEL_LISTS` 优先探测 `/v1/models` 并按 404 回退 `/models`。

---

## 2. 应用补丁与热升级 `dsh-go` 宿主

> 说明：`dsh_go.exe` 启动时会计算安装目录 `data/flutter_assets/packages/dsh_agent_host` 的内容哈希并与 `~/.dsh-go/host/state.json` 比对；不要在 `packages/dsh_agent_host/lib` 内保留 `.bak` 文件，备份请放至目录外。

```powershell
# 1. 备份并应用 patches/dsh-go-bare-origin-v1.patch 到
#    D:\DSHGo\data\flutter_assets\packages\dsh_agent_host\

# 2. 语法检查
D:\DSHGo\data\node\node.exe --check D:\DSHGo\data\flutter_assets\packages\dsh_agent_host\lib\agents\gateway.js
D:\DSHGo\data\node\node.exe --check D:\DSHGo\data\flutter_assets\packages\dsh_agent_host\lib\agents\channels.js

# 3. 发布新哈希版本并触发空闲热重启（保持现有 version id 不触发版本降级检测）
D:\DSHGo\data\node\node.exe D:\DSHGo\data\flutter_assets\packages\dsh_agent_host\bin\dsh-go-agents.js update --id "2.1.2+12190815"
```

---

## 3. 去敏配置参考

- 模型通道模板：[configs/clients/dsh-go-model-channels.example.json](../configs/clients/dsh-go-model-channels.example.json)（建议通过 `dsh-go` 界面或 WebSocket `channel-save` 写入，使密钥受托管存入凭据库）。
- `dsh web` / `desktop` `llm-pi-ai` 模板：[configs/clients/dsh-llm-pi-ai-strata.example.yml](../configs/clients/dsh-llm-pi-ai-strata.example.yml)，配合 `~/.dsh/.credentials.yaml` 中的 `refs.STRATA_WSL_API_KEY` 使用。

---

## 4. 验收结果（2026-12-20）

- `dsh-go` 宿主：热升级到新构建哈希 `319065c170bebc34` 运行正常。
- `channel-test` 全通过（HTTP `200`）：
  - `strata-local`：`openai`（`models` + `chat`）、`responses`（`chat`）、`anthropic`（`chat`）均通过；
  - `strata`（公网映射）：`openai` 与 `anthropic`（`chat`）均通过；
  - 传入不带 `/v1` 的裸地址 `http://127.0.0.1:8081` 发起 `chat` 探测亦直接返回 `200`。
- `dsh-go` 内置 `dsh web`：重启后 `llm-pi-ai` 零报错激活，`/api/llm/listProviders` 显示 `strata-local` 与 `strata-wsl`，`/api/llm/discoverModels` 成功读取 `STRATA_WSL_API_KEY` 从 `http://127.0.0.1:8081/v1` 拉取到全部 10 个模型且上下文识别为 `327680`。
