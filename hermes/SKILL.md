---
name: hermes
description: 当用户明确点名用本机 Claude Code 处理某段提示词时使用（别名：信使）。触发词如："用 Claude 做 X"、"让 Claude 回答"、"问问 Claude"、"交给 Claude"、"调用本地 Claude"、"claude 帮我写/改/分析"。它通过本机 CLI 驱动 Claude 并原样带回结果，用户无需打开终端。仅在用户点名 Claude 时触发，普通任务不要使用此 skill。
agent_created: true
---

# Hermes · 信使

把用户在对话框里给出的提示词，捎给本机 Claude Code，再把回答原样带回来。用户不需要打开终端。

## 触发与边界

- **触发**：用户明确点名 Claude——"用 Claude / 让 Claude / 问问 Claude / 交给 Claude / 调用本地 Claude / claude 帮我..."处理某段内容。
- **不触发**：用户没提 Claude 时，正常工作，不要转发，不要用 Claude 代替自己完成普通任务。

## 调用方式

辅助脚本路径（本机已装好，Git Bash 下 `$HOME` 即用户目录）：

```
$HOME/.workbuddy/skills/hermes/scripts/hermes.sh
```

### 单轮（最常用）

```bash
printf '%s' '用户提示词原文' | bash "$HOME/.workbuddy/skills/hermes/scripts/hermes.sh"
```

提示词含单引号、反引号或较长时，写临时文件更稳妥：

```bash
cat > /tmp/hermes_prompt.txt <<'EOF'
用户提示词原文
EOF
bash "$HOME/.workbuddy/skills/hermes/scripts/hermes.sh" --prompt-file /tmp/hermes_prompt.txt
```

### 多轮

仅当用户表示"继续 / 接着问 / 再让 Claude 补充"时用 `--continue`：

```bash
printf '%s' '追问内容' | bash "$HOME/.workbuddy/skills/hermes/scripts/hermes.sh" --continue
```

### 其它参数

- `--output-format json`：需要机器解析的结构化结果（含 usage，可核对请求数与花费）。
- `--cwd DIR`：先切到该目录再调用，影响 Claude 读取的项目上下文。
- `--add-dir DIR`：追加 Claude 可读目录（可重复，或逗号/分号分隔）；目录对 Claude 是**可读写**的，只给必要的。等价环境变量 `FORGE_ADD_DIRS`，命令行优先。
- `--max-retries N` / `--no-retry`：退避重试次数（默认 4，覆盖 1/2/4/8 秒）。
- `--max-concurrency N`：同时运行的 claude 数（默认 1，串行）。
- `--min-interval S`：两次请求启动的最小间隔（默认 3s）。
- `--queue-timeout S` / `--attempt-timeout S`：排队上限（默认 900s）/ 单次调用超时（默认不限）。
- `--fallback-model M` / `--max-budget-usd X`：过载兜底模型 / 单次花费上限，透传给 CLI。
- `--retry-partial`：已有部分输出时也重试（默认不开，避免重复执行改动）。
- `--dry-run`：只打印将要执行的命令与旋钮，不消耗额度。
- `--verbose`：打印每次排队、退避与冷却。
- `CLAUDE_CODE_BIN`：覆盖调用入口（默认同目录 `claude-dirs.sh`；设 `claude` 可绕过包装）。
- `--state-dir DIR`：并发槽位与冷却状态目录（默认 `$TMPDIR/forge-hermes`）。

## 限流与并发

429 的成因是**请求量**，不是网络。脚本内置四层防线，默认值可用，别急着调参：

| 层 | 行为 | 旋钮 | 默认 |
|---|---|---|---|
| 退避重试 | 429 / 529 / 5xx 按 1s→2s→4s→8s 递增，叠加抖动；上游给 `Retry-After` 就按它等 | `--max-retries` | 4 |
| 并发闸门 | 槽位文件原子抢占，同时最多 N 个 claude；僵死槽位按「pid + 启动令牌」双条件回收 | `--max-concurrency` | 1 |
| 频率闸门 | 两次请求启动的最小间隔 | `--min-interval` | 3s |
| 全局冷却 | 任一进程吃到 429 就把冷却写入共享文件，同批任务一起退避 | `$STATE_DIR/cooldown` | 自动 |

派发纪律：

1. **不要并行发**。多任务用 `;` 依次跑，或交给闸门排队；`&` 并行是最快的撞墙方式。
2. **不要裸重试**。退出码 `4` 是限流耗尽，再发还是撞；`6` 是认证/额度/请求体问题，重发无用；只有 `5`（排队超时）值得稍后再来。
3. **失败但已有输出就别整段重发**。退出码 `7` 说明已改了部分文件，用 `--continue` 续接，别让 Claude 把改动再做一遍。

### 卡住不动先分诊

排队、槽位回收、回收失败、排队超时四类事件**无条件**打到 stderr（不依赖 `--verbose`）。看到它们就是卡在闸门；一条都没有才是请求层的问题。退出码 `5` 会自动打印每个槽位的持有者是否仍存活。槽位内容形如 `pid:启动令牌:创建时间(ms)`，需要手查时看 `$TMPDIR/forge-hermes/slot.1`。

## 处理原则

- **提示词忠实转发**：不改写、不压缩、不翻译，除非用户明确要求。
- **结果原样带回**：不混入自己的点评，不声称是自己生成。需要时用一句话开场说明"这是 Claude 的回答"。
- **单轮 vs 多轮**：只在用户表达续接意图时加 `--continue`，否则单轮，避免把无关上下文串进新会话。
- **失败如实告知**：脚本会透传真实错误和非零退出码，不编造 Claude 的回答。
- 证书警告已被脚本过滤，无需向用户解释。
- 每次调用消耗用户自有 Claude 额度，正常转发即可，不必反复确认。

## 环境事实（已验证）

- `claude` 在 PATH（2.1.337），OAuth 已登录，无需再次认证；支持 `--add-dir <directories...>`，注入的目录纳入 working directories（可读写），其 `CLAUDE.md` 也会被加载。
- `claude -p -` 从 stdin 读提示词，输出文本后退出；`--continue` 续接当前目录最近会话。
- Windows 上不要用 Python `subprocess` 拉起 `claude.CMD`（会 FileNotFoundError），统一走 Bash 工具。
- 脚本校验输入非空、`claude` 存在；退出码 `0` 成功 / `2` 用法错误 / `3` 找不到 CLI / `4` 限流重试耗尽 / `5` 排队超时 / `6` 上游非重试类错误 / `7` 有部分输出且失败 / `8` 单次调用超时 / `130`·`143` 被 Ctrl-C·SIGTERM 中断（已回收槽位与临时文件）。
- 并发槽位与冷却状态落在 `$TMPDIR/forge-hermes`；槽位内容为 `pid:启动令牌:创建时间`，崩溃残留会自愈，PID 被复用也能识别。

## 辅助资源

- `scripts/hermes.sh`：调用封装，处理 stdin 传参、`--continue`、输出格式、目录切换、证书噪音过滤、429 退避重试、并发闸门、频率闸门与全局冷却。
- `scripts/claude-dirs.sh`：轻量包装，把 `FORGE_ADD_DIRS` 转成 `--add-dir` 参数后调用真正的 `claude`；无目录时原样透传。默认由 `hermes.sh` 经 `CLAUDE_CODE_BIN` 调用。
- 本技能的两个脚本与 `forge/scripts/` **内容同源**：缺陷修复会同步两边，不要只改一侧。
