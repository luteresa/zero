---
title: Codex CLI 斜杠命令速查（v0.172.0）
tags:
  - codex
  - cheatsheet
  - ai-tool
  - vscode
created: 2026-11-25
updated: 2026-11-26
version: codex-cli 0.172.0
---

# Codex CLI 斜杠命令速查（v0.172.0）

> 命令清单取自 `codex-rs/tui/src/slash_command.rs` 的命令枚举，与本人本机 v0.172.0 实际弹出菜单一致。
> 呼出方式：输入框里打 `/` 弹出全部命令；`Tab` 补全；`?` 看快捷键。

## 最常用的 8 个

| 命令 | 作用 |
|---|---|
| `/model` | 换模型 + 推理强度 |
| `/status` | 当前会话配置与 token 消耗 |
| `/diff` | 看当前改动（含未跟踪文件） |
| `/mention` | 引用文件，等价于输入框打 `@` |
| `/compact` | 压缩上下文，防止撞上限 |
| `/permissions` | 调整它被允许做什么 |
| `/usage` | 账号额度与重置时间 |
| `/new` | 开会话（不退出程序） |

---

## 模型与额度

| 命令 | 作用 |
|---|---|
| `/model` | 选择模型和 reasoning effort（支持带参：`/model gpt-6.2-astra`） |
| `/usage` | 查看账号用量，或使用一次额度重置 |
| `/presets` | 运行或保存可复用的提示词 / 命令预设 |
| `/daybreak` | 开启或关闭 Daybreak |

> **会写盘的行为**：`/model` 不只改当前会话，还会把 `model` 与 `model_reasoning_effort` 写进 `~/.codex/config.toml`，成为下次启动的默认值。

## 会话管理

| 命令 | 作用 |
|---|---|
| `/new` | 在对话中途开一个新会话 |
| `/resume` | 恢复一个已保存的会话 |
| `/fork` | 从当前会话分叉出新分支 |
| `/rename` | 重命名当前会话 |
| `/archive` | 归档当前会话 |
| `/delete` | 永久删除当前会话 |
| `/worktree` | 在新的 git worktree 里开始 / 继续会话 |
| `/clear` | 清屏并开新会话 |
| `/quit` / `/exit` | 退出 Codex |
| `/logout` | 登出 Codex |
| `/app` | 把这个会话转到 Desktop 应用里继续（macOS / Windows） |

## 上下文与文件

| 命令 | 作用 |
|---|---|
| `/mention` | 引用文件（等价 `@`） |
| `/diff` | 查看 git diff（包含未跟踪文件） |
| `/compact` | 压缩对话历史，避免超出上下文窗口 |
| `/recap` | 立刻总结当前对话 |
| `/init` | 生成 `AGENTS.md` 项目约定文件 |
| `/ide` | 带上 IDE 的选中内容、打开的文件等上下文，用法 `/ide [on|off|status]` |
| `/copy` | 复制上一条回复（或其中一部分） |
| `/export` | 把对话导出为 markdown |
| `/raw` | 切换原始滚动模式，方便整段复制 |
| `/cd` | 切换工作目录 |
| `/pwd` | 显示当前工作目录（别名 `/cwd`） |
| `/rollout` | 打印 rollout 文件路径（调试构建可见） |

## 权限与安全

| 命令 | 作用 |
|---|---|
| `/permissions` | 选择 Codex 被允许做什么（权限配置） |
| `/approve` | 批准最近一次自动审查拒绝的单次重试 |
| `/experimental` | 开关实验性功能 |
| `/setup-default-sandbox` | 配置提权后的 agent 沙箱 |
| `/test-approval` | 发一个测试审批请求（调试构建可见） |

## 外观与终端

| 命令 | 作用 |
|---|---|
| `/theme` | 选择语法高亮主题 |
| `/statusline` | 配置状态栏显示哪些项 |
| `/title` | 配置终端标题显示哪些项 |
| `/tui` | 选择下次启动的 TUI 模式 |
| `/keymap` | 重映射 TUI 快捷键 |
| `/vim` | 开关输入框的 Vim 模式 |
| `/pets` | 选择或隐藏终端小宠物（别名 `/pet`） |
| `/warnings` | 查看保留的警告与诊断详情 |
| `/debug-config` | 查看配置分层与来源，排查配置问题 |

## 扩展能力

| 命令 | 作用 |
|---|---|
| `/skills` | 使用技能（skills） |
| `/mcp` | 列出 MCP 工具；`/mcp verbose`、`/mcp login <name>` |
| `/plugins` | 浏览插件市场 |
| `/apps` | 管理 apps |
| `/hooks` | 查看和管理生命周期钩子 |
| `/memories` | 配置记忆的使用与生成 |
| `/import` | 从 Claude Code 导入配置、项目与近期会话 |
| `/config` | 打开 Codex 偏好设置 |

## 多代理与后台

| 命令 | 作用 |
|---|---|
| `/agents` | 打开 agent 指挥中心，浏览和切换会话 |
| `/subagents` | 在当前会话的子代理之间切换 |
| `/side` / `/btw` | 开一个旁支对话（不污染主线程） |
| `/goal` | 设置或查看长任务的 goal |
| `/plan` | 切换到 Plan 模式（只出方案不动手） |
| `/review` | 审查当前改动找问题 |
| `/voice` | 开始 / 停止语音；`/voice settings` 选声音 |
| `/daemon` | 管理本地后台服务（app-server） |
| `/rc` | 管理本地后台服务的远程控制（别名 `/remote`） |
| `/ps` | 列出后台终端 |
| `/stop` | 停止所有后台终端（别名 `/clean`） |
| `/feedback` | 给维护者发日志，或保存为 ZIP |

---

## 斜杠命令之外：换 provider 只能靠启动参数

`/model` 只能在**当前 provider** 的模型目录里选，跨 provider（OpenAI ↔ 智谱 GLM）切不了。这种情况用启动参数：

```bash
codex                          # 默认 profile，即 config.toml 顶层配置
codex -p glm                   # 叠加 ~/.codex/glm.config.toml（--profile 的短写）
codex -m gpt-6.2-astra         # 临时指定模型
codex -c model_reasoning_effort=high   # 临时覆盖任意配置项
```

`-p / --profile` 的语义是「把 `$CODEX_HOME/<name>.config.toml` 叠加到基础用户配置之上」，**它不是斜杠命令**，会话中途无法切换。

常用别名（已写入 `~/.bashrc`）：

```bash
alias codex-glm='codex -p glm'
alias codex-oai='codex -p openai'
```

## 注意

- 本版本**没有** `/profile` 命令，输入会得到 `Unrecognized command '/profile'`。
- 不要在命令前加 `sudo`，否则 `HOME` 变为 `/root`，会去读 `/root/.codex` 而弹回登录页。

---

## 附：VS Code 扩展快捷键（把选中代码交给 Codex）

扩展 ID `openai.chatgpt`（本机版本 26.1120.50957）。**官方默认只绑了 `Ctrl+N` 新建对话**，其余命令都要自己绑键。网上流传的 `Alt+G`「把选中代码发给 Codex」是旧版 ChatGPT 插件的说法，这个版本里不存在，别去找。

### 命令一览

| 命令 ID | 命令面板名称 | 默认键 | 作用 |
|---|---|---|---|
| `chatgpt.addToThread` | Codex: Add to Codex Chat | — | 把**选区**作为上下文加入当前对话 |
| `chatgpt.addFileToThread` | Codex: Add File to Codex Chat | — | 把**整个文件**加入当前对话 |
| `chatgpt.openSidebar` | Codex: Open Codex Sidebar | — | 打开 Codex 侧边栏 |
| `chatgpt.newChat` | Codex: New Chat in ChatGPT Sidebar | `Ctrl+N` / `Cmd+N` | 新建对话 |
| `chatgpt.implementTodo` | Codex: Implement with Codex | — | 把选中的 `TODO:` 注释直接实现掉 |
| `chatgpt.openCommandMenu` | Codex: Open Codex Command Menu | — | 打开 Codex 命令菜单 |
| `chatgpt.newCodexPanel` | Codex: New Codex Agent | — | 新建 agent 面板 |

### 本机已绑定的键

写在 `%APPDATA%\Code\User\keybindings.json`：

| 快捷键 | 作用 | 生效条件 |
|---|---|---|
| **`Alt+K`** | 选区（无选区则当前行）→ 当前对话 | 编辑器聚焦 |
| `Ctrl+Alt+K` | 同上（备用） | 编辑器聚焦 |
| `Ctrl+K Ctrl+K` | 同上（两段式，绕开系统级抢占） | 编辑器聚焦 |
| `Ctrl+Alt+Shift+K` | 整个文件 → 当前对话 | 编辑器聚焦 |
| `Ctrl+Alt+O` | 打开 Codex 侧边栏 | 全局 |

```json
[
  { "key": "alt+k", "command": "chatgpt.addToThread", "when": "editorTextFocus" },
  { "key": "ctrl+alt+k", "command": "chatgpt.addToThread", "when": "editorTextFocus" },
  { "key": "ctrl+k ctrl+k", "command": "chatgpt.addToThread", "when": "editorTextFocus" },
  { "key": "ctrl+alt+shift+k", "command": "chatgpt.addFileToThread", "when": "editorTextFocus" },
  { "key": "ctrl+alt+o", "command": "chatgpt.openSidebar" }
]
```

> 三个键绑同一个命令是故意的：`Alt+K` / `Ctrl+Alt+K` 走组合键，`Ctrl+K Ctrl+K` 是两段式（VS Code 先吃掉 `Ctrl+K` 再去等第二个键，操作系统层截不到）。逐个试就能判断是「键没进 VS Code」还是「命令执行了但没反应」。`when` 只留 `editorTextFocus`，不要加 `resourceScheme == file`——命令内部已经校验 scheme，多一个条件只多一处失败点。

> 为什么主键改成 `Alt+K`：Windows 上 `Ctrl+Alt+字母` 会被部分输入法 / 截图翻译类软件当成 AltGr 或全局热键抢走，VS Code 根本收不到。扩展本身没有默认键（`addToThread` 的注册代码不带任何前置判断），所以「右键能点、按键没反应」十有八九是键没被 VS Code 收到，或焦点不在编辑器。

### 不改键也能用

1. 编辑器内右键 → **Cut / Copy / Paste 之后**的 `Codex: Add to Codex Chat`。菜单分组是自定义的 `codex`，按字母序排在剪贴板项下面，很容易以为没有。
2. 文件标签页右键 → `Codex: Add File to Codex Chat`。
3. 输入框打 `@` 引用已打开的文件；图片可直接粘贴（最多 4 张，单张 ≤5 MiB）。

> 右键菜单里的 `Add Selection to Chat` / `Explain` / `Fix` / `Code Review` 属于 GitHub Copilot，不是 Codex，别点错。

### 典型流程

```text
选中代码 → Ctrl+Alt+K → 光标落到 Codex 输入框 → 打任务 → 回车
```

选区自带文件路径和行号，省掉「让 Codex 满仓库搜定位」的那一段 token；需要确认调用链时它自己会读文件。

### 排查

按「最可能 → 最不可能」顺序试：

1. **焦点不在编辑器**。`when` 要求 `editorTextFocus`，光标落在 Codex 面板、终端、资源管理器里时按键会被静默忽略。点一下代码区再按。
2. **键被别的软件吃了**。`Ctrl+K Ctrl+S` 搜 `Add to Codex Chat`：右侧若显示 `Ctrl+Alt+K` 却按不动，就是被 VS Code 之外的程序（输入法、截图、翻译、显卡驱动面板）抢了，换 `Alt+K`。
3. **配置文件没被加载**。命令面板跑 `Preferences: Open Keyboard Shortcuts (JSON)`，确认打开的正是 `%APPDATA%\Code\User\keybindings.json` 且内容在；不在的话说明用的是 Insiders / 便携版 / 其他 profile，改那个文件才有效。
4. **扩展在那个窗口没激活**。先用 `Codex: Open Codex Sidebar` 打开一次侧栏并登录，再回编辑器按。
5. 以上都排除仍无反应时，`Ctrl+Shift+P` → `Developer: Toggle Keyboard Shortcuts Troubleshooting`，按键时会在输出面板打印命中的命令（或打印「unbound」），一看便知是没加载还是被抢。TUI 里的快捷键是另一套：输入框打 `?` 看当前绑定，`/keymap` 可重映射。

### 在 Remote-SSH / 容器窗口里的额外变量

用 Remote-SSH 连远端开发时，扩展实际跑在**远端** extension host 里（本机 `exthost.log` 里搜不到 `openai.chatgpt` 的激活记录，属于正常现象，别当成没装）。这时要看的日志在远端：

```bash
# 远端窗口的激活记录
grep openai.chatgpt ~/.vscode-server/data/logs/*/exthost*/remoteexthost.log | tail
# 扩展自己的输出通道
tail -50 ~/.vscode-server/data/logs/*/exthost*/openai.chatgpt/Codex.log
```

`Codex.log` 里若出现大量 `fetch failed` / `status=432`（请求 `chatgpt.com`、`ab.chatgpt.com`），说明远端机器到 OpenAI 不通，此时命令能触发但会静默失败，表现为「右键能点、快捷键毫无反应」。先在远端验证 `curl -m 8 -o /dev/null -w '%{http_code}\n' https://chatgpt.com`。

另一个容易忽略的点：`keybindings.json` 是**本地**文件，改完远端窗口不一定立刻热加载，保险起见 `Developer: Reload Window`。
