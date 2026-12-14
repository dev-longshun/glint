# 用本模板起一个新项目

这是一套 **Claude / Codex 通用**的 agent 协作开发协议骨架。核心理念：

- **单一真源**：`AGENTS.md` 是唯一协议真源，`CLAUDE.md` 是它的软链，Claude 和 Codex 读到同一份。
- **skill 化 + 渐进披露**：每个 skill 的 `SKILL.md` 精简常驻，细节拆进 `references/` 按需加载。
- **红线 + 索引，不是操作手册**：`AGENTS.md` 只列红线和"该读哪个 skill"，具体规范都在 skill 里——防止 agent 凭概述跳过 skill。

按下面五步把模板落到你的新项目。

---

## 步骤 1：把模板内容放进你的项目

将本模板的 `AGENTS.md` `SETUP.md` `.gitignore` `.claude/` `.codex/` `docs/` 复制到你的项目根目录（或直接以本模板为起点 `git clone` / GitHub "Use this template"）。

> ⚠️ 软链（`CLAUDE.md`、`.codex/skills`）用 `cp -R` 或 git 会保留；若手动复制丢了软链，见步骤 4 重建。

## 步骤 2：填 `AGENTS.md` 的 `{{占位符}}`

打开 `AGENTS.md`，把所有 `{{...}}` 换成你项目的真实信息：

- `{{项目名}}` — 标题和红线里都有
- **项目定位** — 一句话说清产品 + 各层职责（改 X 去哪层）
- **项目基础信息** — 最低支持版本 / 运行环境、工程文件、语言技术栈
- **项目结构** — 关键目录和文件
- `{{平台版本}}底线` 与 **worktree 约定**（红线段，二选一）
- 顶部那行 "🧭 新项目起步" 提示删掉
- 用不到的 `<!-- 可选 -->` 段（关联项目表、逆向工程）整段删掉

## 步骤 3：删掉用不到的可选 skill

`.claude/skills/_optional/` 里是**领域专属**的示例 skill（取自一个 iOS 项目的真实 skill）：

- `benchmark-dev/` — 对标成熟竞品驱动开发
- `reverse-engineering/` — 逆向分析第三方 App
- `cloudkit-schema-guide.md` — CloudKit schema 同步检查

处理方式：

- **用得到**：把对应目录从 `_optional/` 移到 `.claude/skills/` 下，按你项目改写（别照抄 iOS 细节），并在 `AGENTS.md`「开发协议」登记该 skill。
- **用不到**：直接 `trash .claude/skills/_optional`（整个删）。

## 步骤 4：适配 protocol-dev 的 references

`.claude/skills/protocol-dev/references/` 里多数是通用件，少数需按栈填：

- **`platform-compat-guide.md`** — 把最低版本、常见"高版本 API → 降级写法"换成你的栈（文件末尾有 iOS / macOS 示例可删）
- **`format-guide.md`** — 把"新增文件如何登记到构建系统"换成你的（Xcode target / SwiftPM sources / package.json / 无需登记）
- **`debug-guide.md`** — 把日志示例换成你的语言；多进程 / 前后端项目注意日志通道隔离
- **`release-guide.md`** — 按你的发布渠道（App Store / DMG / npm / Docker / 无）改写，或删掉并去 `AGENTS.md` 去掉对应索引
- **`bug-patrol/references/area-map.md`** — 换成你项目的功能区划分
- `commit-guide.md` / `merge-guide.md` / `workflow-guide.md` — 通用，一般无需改

## 步骤 5：建两条软链并验证

若软链丢失或从零搭：

```bash
cd 你的项目根目录
# CLAUDE.md → AGENTS.md
[ -L CLAUDE.md ] || { [ -e CLAUDE.md ] && trash CLAUDE.md; ln -s AGENTS.md CLAUDE.md; }
# Codex 读同一份 skill
[ -L .codex/skills ] || { mkdir -p .codex; ln -s ../.claude/skills .codex/skills; }

# 验证
ls -l CLAUDE.md .codex/skills          # 都应显示 -> 指向
head -1 CLAUDE.md                       # 应等于 AGENTS.md 首行
diff <(ls .claude/skills) <(ls .codex/skills)   # 无差异 = 软链通
```

> **Codex 侧务必实测**一次：确认其 skill loader 能通过软链 `.codex/skills` 扫到全部 skill。若扫不到，退化为"每个 skill 单独软链"。

---

## 完成后长这样

```
你的项目/
├── AGENTS.md                 ← 唯一协议真源（已填 {{占位符}}）
├── CLAUDE.md → AGENTS.md      ← 软链
├── .claude/skills/
│   ├── protocol-dev/         ← 主工作流 + references
│   ├── task-dossier/         ← 跨会话续接
│   ├── bug-patrol/           ← bug 排查追踪
│   └── sync-skills/          ← 协议跨仓库同步
├── .codex/skills → ../.claude/skills
└── docs/tasks/               ← 大任务活档案
```

## 四个 core skill 是什么

- **protocol-dev**（主工作流）：强制"先谋后动"——任何代码/文档变更先给方案、等授权（"执行"/"改吧"）再动手。commit、merge、调试、发布都有对应 reference。
- **task-dossier**：大任务一个会话做不完、跨会话丢进度的解药。开工自动评估是否分阶段、建活档案；开新会话自动总结进度 + 产出续接启动词。
- **bug-patrol**：元级 bug 排查追踪，记录"查过哪、发现什么"，跨会话保持排查连续性。
- **sync-skills**：以本项目协议为源，智能适配同步到本机其他仓库（不是无脑复制）。

## 维护铁律

- 改协议**只改 `AGENTS.md`**（`CLAUDE.md` 是软链，别单独编辑）。
- 改 skill **只改 `.claude/skills/`**（`.codex/skills` 是软链，别在 `.codex` 改、别把它变回普通目录）。
- `AGENTS.md` 永远只放**红线 + skill 索引**，绝不放"能照着做的规范摘要"——否则 agent 会凭摘要跳过 skill。
