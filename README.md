# Skills of Luo

一组自用 AI Agent 技能（skills），面向 WorkBuddy / Claude Code 生态。本仓库包含三个技能，其中 **forge** 是 **hermes** 与 **briefwright** 的合并继任者，后两者作为历史组件保留，可独立使用。

## 技能一览

| 技能 | 目录 | 作用 |
|---|---|---|
| **forge**（锻坊） | [`forge/`](./forge) | 三段流水线：轮次盘问澄清缺口 → 锻任务简报（针对弱规划模型调优，兼顾质量、token、防跑偏）→ 派发给本机 Claude Code 执行并原样带回结果 |
| briefwright（简报匠） | [`briefwright/`](./briefwright) | forge 的前身之一：只负责把模糊需求锻成任务简报，不含派发能力 |
| hermes（信使） | [`hermes/`](./hermes) | forge 的前身之一：把提示词原样转发给本机 Claude Code CLI 并带回结果，含 `scripts/hermes.sh` 调用封装 |

三者的关系：briefwright 产出简报，hermes 负责送达，forge 把两段并为一条闭环。

## forge 的触发方式

- **写稿**：「帮我写个提示词」「优化这段提示词」→ 出简报即止，不派发
- **派工**：「用 Claude 做 X」「交给 Claude」「问问 Claude」→ 盘问 → 简报 → 直接派发执行
- **纯盘问**：「盘问我 / grill 一下这个方案」→ 只问不派

## 安装

把整个技能目录复制到你的 skills 目录之一：

- WorkBuddy：`~/.workbuddy/skills/<技能名>/`
- Claude Code：`~/.claude/skills/<技能名>/`

`forge` 与 `hermes` 依赖本机安装 Claude Code CLI（`claude` 在 PATH 且已登录）；仅使用 briefwright 的写稿功能则无需任何外部依赖。

## 许可与致谢

- 本仓库整体以 [MIT License](./LICENSE) 发布。
- `forge/references/grilling-protocol.md` 的方法论（决策树、frontier、整轮发问、推荐答案）灵感来自开源 skill **grilling**（原作未附署名与许可文本），已按派工场景做实质性改写，并非原作的复制。
