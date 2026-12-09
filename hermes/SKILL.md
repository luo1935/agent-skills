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

- `--output-format json`：需要机器解析的结构化结果。
- `--cwd DIR`：先切到该目录再调用，影响 Claude 读取的项目上下文。
- `CLAUDE_CODE_BIN`：环境变量，覆盖可执行文件路径。

## 处理原则

- **提示词忠实转发**：不改写、不压缩、不翻译，除非用户明确要求。
- **结果原样带回**：不混入自己的点评，不声称是自己生成。需要时用一句话开场说明"这是 Claude 的回答"。
- **单轮 vs 多轮**：只在用户表达续接意图时加 `--continue`，否则单轮，避免把无关上下文串进新会话。
- **失败如实告知**：脚本会透传真实错误和非零退出码，不编造 Claude 的回答。
- 证书警告已被脚本过滤，无需向用户解释。
- 每次调用消耗用户自有 Claude 额度，正常转发即可，不必反复确认。

## 环境事实（已验证）

- `claude` 在 PATH，OAuth 已登录，无需再次认证。
- `claude -p -` 从 stdin 读提示词，输出文本后退出；`--continue` 续接当前目录最近会话。
- Windows 上不要用 Python `subprocess` 拉起 `claude.CMD`（会 FileNotFoundError），统一走 Bash 工具。
- 脚本会校验输入非空、`claude` 存在，并以退出码 `2`（用法错误）/ `3`（找不到 CLI）表示异常。

## 辅助资源

- `scripts/hermes.sh`：调用封装，处理 stdin 传参、`--continue`、输出格式、目录切换与证书噪音过滤。
