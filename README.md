# Agent Skills · 面向 AI Agent 的技能集

> 一组自用并开源的 AI Agent 技能，面向 WorkBuddy / Claude Code 生态。
> 把一句模糊的愿望，锻成一份能直接派工的施工委托；需要时，亲手送达执行者手中，再把结果原样带回来。

本仓库包含三个技能：**forge** 是 **briefwright**（写简报）与 **hermes**（派发给 Claude Code）合并后的继任者；后两者作为历史组件保留，仍可独立使用。`hermes/scripts/` 与 `forge/scripts/` 内容同源，同一处修复会同步到两边。

## 📌 目录

- [🎯 技能一览](#-技能一览)
- [🧩 forge 的工作流](#-forge-的工作流)
- [⚡ 触发方式](#-触发方式)
- [📂 项目目录结构](#-项目目录结构)
- [🚀 安装与使用](#-安装与使用)
- [🧠 设计取舍](#-设计取舍)
- [❓ 常见问题](#-常见问题)
- [📄 许可与致谢](#-许可与致谢)

## 🎯 技能一览

| 技能 | 状态 | 作用 | 典型触发语 |
|---|---|---|---|
| [**forge**](./forge) | 当前主用 | 三段流水线：轮次盘问澄清缺口 → 锻任务简报 → 派发给本机 Claude Code 执行并原样带回 | 「用 Claude 做 X」「帮我写个提示词」「盘问我」 |
| [**briefwright**](./briefwright) | 历史组件 | 只负责把模糊需求锻成任务简报，不含派发能力 | 「帮我写个提示词」「优化这段提示词」 |
| [**hermes**](./hermes) | 历史组件 | 把提示词原样转发给本机 Claude Code CLI 并带回结果，含 `scripts/hermes.sh` 调用封装（429 退避、并发闸门、僵死槽位回收） | 「让 Claude 回答」「问问 Claude」 |

三者关系：`briefwright` 产出简报，`hermes` 负责送达，`forge` 把两段并成一条闭环。

## 🧩 forge 的工作流

```
用户需求
   │
   ▼
┌──────────────────────┐
│ ① 盘问段              │  五维体检：目标 / 定位 / 验收 / 边界 / 规模
│ 缺口 ≥3 时轮次盘问     │  每轮 ≤3 题、附推荐答案，信息齐备即收敛
└──────────────────────┘
   │ 缺口 ≤2 时自行假设并标注，跳过此段
   ▼
┌──────────────────────┐
│ ② 锻简报段            │  六段骨架 + 8 条硬规则 + 交付前三项自检清单
│ 目标 → 定位 → 验收     │  限制搜索范围、写死停止条件、砍掉复述与总结
│ → 边界 → 流程 → 输出   │
└──────────────────────┘
   │
   ▼  写稿路径到此为止
┌──────────────────────┐
│ ③ 派发段              │  展示简报并同步调用 hermes.sh
│ hermes.sh → Claude    │  结果原样带回，不混入自己的点评
└──────────────────────┘
   │
   ▼
Claude 的回答
```

**盘问协议**采用决策树方法：只问当前边界上的问题，整轮发问、每题附推荐答案，答完再展开下一轮；收敛标准是简报所需信息齐备，不做无限追问。用户说「你看着办 / 先给一版」时，全部按假设撰写并标注，直接出稿。

**简报的默认优化场景**是 Claude Code 作为执行外壳 + 弱规划模型（如 DeepSeek Flash）作为驱动模型。针对这类组合的三种典型浪费——全仓探索烧 token、中途丢失约束、复述与总结重复输出——简报用「限定搜索位置 + 命令级验收 + 写死停止条件 + 禁止复述」把边界钉死。

## ⚡ 触发方式

forge 有三条触发路径和一个明确的禁区：

| 路径 | 用户意图 | 行为 |
|---|---|---|
| 写稿 | 要提示词或任务简报本身 | 盘问 + 锻简报，**不派发** |
| 派工 | 点名让 Claude 做事 | 三段全走，派发执行 |
| 纯盘问 | 「盘问我 / grill 一下这个方案」 | 只问不派，收敛标准由用户定 |
| 禁区 | 普通任务，既没要提示词也没提 Claude | skill 不触发，正常自己干活 |

续接追问（「继续 / 让 Claude 补充」）使用 `hermes.sh --continue`，追问内容只锻「目标一句话 + 关键约束」，不套完整简报。

## 📂 项目目录结构

```
agent-skills/
├── README.md                         # 本文件：安装、用法与说明
├── LICENSE                           # MIT 许可证
├── forge/                            # 当前主用：合并后的三段流水线
│   ├── SKILL.md                      # 触发边界、流水线、简报骨架与自检清单
│   ├── scripts/
│   │   ├── hermes.sh                 # 派发封装：stdin 传参、续接、429 退避重试、并发与频率闸门、全局冷却
│   │   └── claude-dirs.sh            # 轻量包装：把 FORGE_ADD_DIRS 注入 --add-dir 后调用真正的 claude
│   ├── references/
│   │   ├── grilling-protocol.md      # 轮次盘问协议（改写版，含署名说明）
│   │   ├── rate-limits.md            # 429 实战：退避公式、并发/频率闸门、幂等判断、排障
│   │   ├── token-economy.md          # token 花在哪、怎么砍；会话与输出预算
│   │   ├── model-targets.md          # 强弱模型能力对照、失败模式与修法
│   │   ├── patterns.md               # 7 类业务场景的必填字段
│   │   └── examples.md               # 提示词改写前后对照
│   └── assets/
│       ├── task-brief-template.md    # 空白任务简报模板
│       ├── CLAUDE.md.snippet.md      # 可粘进项目 CLAUDE.md 的纪律段落
│       └── command-template.md       # 斜杠命令模板（重复任务固化）
├── briefwright/                      # 历史组件：只写简报
│   ├── SKILL.md
│   ├── references/                   # 与 forge 同源的四份参考文档
│   └── assets/                       # 与 forge 同源的三份模板
└── hermes/                           # 历史组件：只做派发，脚本与 forge 同源
    ├── SKILL.md
    └── scripts/
        ├── hermes.sh                 # 与 forge/scripts/hermes.sh 逐字节一致
        └── claude-dirs.sh            # --add-dir 注入包装
```

## 🚀 安装与使用

把整个技能目录复制到你的 skills 目录之一：

```bash
# WorkBuddy
cp -r forge ~/.workbuddy/skills/

# Claude Code
cp -r forge ~/.claude/skills/
```

也可以只安装 `briefwright`（写稿）或 `hermes`（派发）的独立版本。

### 依赖

- 使用 **forge / hermes 的派发功能**：需要本机安装 Claude Code CLI，`claude` 在 PATH 中且已登录。脚本通过 stdin 传参，避开引号与特殊字符转义问题。
- 仅使用 **briefwright 的写稿功能**或 **forge 的盘问 / 写稿路径**：无外部依赖。

### 派发原理

```bash
# 单轮：简报全文经 stdin 传入
printf '%s' '任务简报全文' | bash "$HOME/.workbuddy/skills/forge/scripts/hermes.sh"

# 长文本或含特殊字符时走文件
bash "$HOME/.workbuddy/skills/forge/scripts/hermes.sh" --prompt-file /tmp/prompt.txt

# 续接上一轮会话
printf '%s' '追问内容' | bash "$HOME/.workbuddy/skills/forge/scripts/hermes.sh" --continue

# 追加可读目录（注入 CLI 的 --add-dir，无需复制文件）
printf '%s' '任务简报全文' | bash "$HOME/.workbuddy/skills/forge/scripts/hermes.sh" \
  --add-dir "D:/work/project;D:/work/reference"
```

脚本会校验输入非空、CLI 存在，并过滤证书告警噪音；真实错误与非零退出码原样透传。

`--add-dir` 经轻量脚本 `claude-dirs.sh` 注入（也可设 `FORGE_ADD_DIRS` 环境变量，命令行优先）。注入的目录对 Claude 是**可读写**的——CLI 把它们纳入 working directories，其 `CLAUDE.md` 也会被加载；不传时原样透传，行为不变。目录不存在会跳过并告警。该参数与限流无关，减少请求次数才是降 429 的根因。

## 🧠 设计取舍

1. **缺口驱动，而非恒问**：信息足够时不打断用户；只有五维体检发现 ≥3 项缺口才启动盘问。
2. **给搜索边界，不给搜索方法**：「只看这 3 个位置」比「请仔细分析代码结构」省一半探索 token。
3. **验收必须可判定**：写命令与输出，不写「确保功能正常」。
4. **稳定规矩写进 CLAUDE.md**：简报只保留本次特有内容，控制在 400～700 字。
5. **一次一个可验证目标**：多任务容易只做前一两件，剩下的靠「我完成了」糊过去。

## ❓ 常见问题

**q：为什么 forge 不原样转发用户提示词？**
a：原样转发是 hermes 的职责。forge 的定位是先把模糊需求锻成简报——用户随口说的话往往缺定位、验收与边界，直接转发会让执行者靠猜。若需要原样转发，请使用 `hermes/`，或在 forge 中明确说明。

**q：派发前会不会让我确认简报？**
a：盘问段已保证信息齐备，因此简报展示与派发同步进行，不多一次往返；若你随后指出简报问题，可随时打断。信息不足时则先提问、出稿、暂停，等你点头再派。

**q：这三个技能可以同时安装吗？**
a：可以，但触发词存在重叠。建议只装 forge；历史组件用于研究、二次开发或只需要单一功能的场景。

## 📄 许可与致谢

- 本仓库整体以 [MIT License](./LICENSE) 发布。
- `forge/references/grilling-protocol.md` 的方法论（决策树、frontier、整轮发问、推荐答案）灵感来自开源 skill **grilling**（原作未附署名与许可文本），已按派工场景做实质性改写（中文重写、收敛标准写死、新增护栏与纯盘问模式），并非原作的复制。
