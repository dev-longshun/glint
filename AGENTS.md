# Glint — Agent 协作协议

> Claude / Codex / Grok 共用本文件（`CLAUDE.md` 是它的软链）。skill 真源在 `.claude/skills/`，`.codex/skills`、`.grok/skills` 软链到同一处。改协议只改本文件，改 skill 只改 `.claude/skills/`。

## 项目定位

> **本仓库是官方 Glint 的二开 fork，不是上游原版。**  
> - 我们的仓：`dev-longshun/glint`（`origin`）  
> - 上游官方：`chenbstack/glint`（`upstream`）  
> 日常开发、发版、DMG 下载都以本 fork 为准。上游有更新时可以同步，但**绝不能整仓照搬上游**把我们已改的点冲掉。规则见下文「二开与上游同步」。

Glint 是**为 AI 代理打造的 macOS 终端**，底层基于 [Ghostty](https://ghostty.org)（经 `GhosttyKit.xcframework`），界面用 SwiftUI + AppKit。核心能力：多工作区 / 多分屏终端、Agent 生命周期钩子与状态展示（Claude / Codex / Devin / OpenCode / Omp / **Grok** 等）、Git 状态与 diff 审阅、**应用内 GitHub Release 一键更新**（下载 DMG → 去隔离 → 覆盖安装 → 重启；本 fork 不用 Sparkle）。

技术架构：

- **App 层（SwiftUI + AppKit）**：窗口壳、侧边栏、设置、命令面板、主题、审阅窗
- **终端层（GhosttyKit C API + AppKit 嵌入）**：`GhosttyManager` 管理 ghostty app/config/surface；`Pane` 系负责分屏树与 surface 承载
- **Agent 层**：hook 安装、状态桥接、用量与 Codex home、外部控制 socket
- **Git 层**：仓库监视、状态刷新、diff 解析
- **依赖**：`Vendor/GhosttyKit.xcframework` 不入库。`scripts/setup-ghosttykit.sh` 按子模块 SHA 查 `scripts/ghosttykit-checksums.txt`，从对应仓库的 GitHub Releases 下载并校验。新包发到 `dev-longshun/glint`，未标仓库的包从 `chenbstack/glint` 下载。本 fork 更新走 GitHub Releases API + 本地安装脚本，无 Sparkle / 无 Apple Developer 签名要求

改层边界：

- 改 UI / 交互 / 主题 / 设置 → `Glint/Chrome/`、`Glint/App/`
- 改分屏 / surface 嵌入 → `Glint/Pane/`、`Glint/Ghostty/`
- 改 Agent 状态 / hook / 控制协议 → `Glint/Agent/`
- 改 Git 状态 / diff / 审阅 → `Glint/Git/`、`Glint/Review/`
- 改工作区持久化 → `Glint/Workspace/`
- 改 Ghostty 引擎本身 → `ghostty/` submodule（`dev-longshun/ghostty` 的 `glint-dev` 分支），再经 `scripts/publish-ghosttykit.sh` 发预构建包到 `dev-longshun/glint`

## 项目基础信息

- **最低支持版本**：macOS 14.0（`project.yml` / `Glint.xcodeproj` 的 `MACOSX_DEPLOYMENT_TARGET`）
- **工程文件**：`Glint.xcodeproj`（主工程，已入库）；`project.yml`（XcodeGen 描述，改 target/源路径后需 `xcodegen generate` 再核 diff）
- **语言 / 技术栈**：Swift 5.10 · SwiftUI · AppKit · 少量 ObjC（`AEBridge.m` + bridging header）· GhosttyKit
- **Bundle ID**：正式 `app.glint.Glint`；Debug 为 `app.glint.Glint.dev`（独立 UserDefaults / 持久化目录，避免污染生产偏好）
- **其他关键配置**：`ghostty` git submodule；`Vendor/GhosttyKit.xcframework` 需 `bash scripts/setup-ghosttykit.sh`；正式发版可走 tag `v*` + 上游式 `release.yml`；**本 fork 日常 DMG 走 push `main` 触发的 `build-dmg.yml`**（ad-hoc 签名，产物在本仓 Releases）
- **Git 远程**：`origin` = 本 fork；`upstream` = 官方。禁止把 `origin` 指回官方后直接 push（无写权限，且会绕开二开发版流）

## 二开与上游同步（强制）

本 fork **有意偏离**上游。同步 `upstream/main` 时，agent / 人 **禁止**「全盘接受上游 / 用上游文件覆盖我们的改动」；必须逐处判断：**保留我们的、吸收上游新增的、两边都改时融合**。

### 已确认的二开改动（同步时优先保留）

全文在 `.claude/skills/protocol-dev/references/fork-changes.md`（为了少占每次对话的上下文，这里只留索引）。**同步 `upstream` 前读全文；平时要改的文件或功能出现在下面某一条里时，先读那一条**，里面写了上游改到这里时要保留什么、踩过的坑。清单会随后续提交增长；同步前用 `git log upstream/main..HEAD --oneline` 与 `git diff upstream/main...HEAD --stat` 复核。

1. Grok Agent 接入：`Glint/Agent/*`、`SettingsView`、`SidebarView`、`ContentView`、`WorkspaceStore`、`Assets.xcassets/Grok*`、`GlintTests/*Grok*`
2. Typeless / 无障碍粘贴：`Glint/Pane/GhosttySurfaceAccessibility.swift`、`GhosttySurfaceView.swift`（插入后发 `AXValueChanged`）
3. 终端默认观感（JetBrains Mono、竖线光标、padding 16、霞鹜文楷）：`GhosttyManager.applyGlintTheme`、`WorkspaceStore` 默认值、`FontCatalog`
4. 本 fork 的 CI / 发版 / 签名：`.github/workflows/build-dmg.yml`、`UpdaterController.swift`（只在 `codesign --verify` 失败时才 ad-hoc 重签）
5. 应用图标：`AppIcon.icon` 必须是单个 `wrapper.icon`，`xcodegen generate` 后跑 `scripts/fix-appicon-pbxproj.py`
6. 协作协议：`AGENTS.md`、`.claude/skills/`、`fork-changes.md`，上游没有对应内容，整段保留
7. Agent 恢复时保留启动参数（含 Codex `--no-daemon`、`codexHookTarget` 例外）：`PaneAgentState.swift`、`WorkspaceStore`（`launchFlags`、`restoreLaunchFlags`）、`GhosttySurfaceView.foregroundProcessArguments`
8. hook 上报脚本的 plutil 写法 `|| X=""`：`AgentHookInstaller.swift`
9. 应用内更新、退出流程、更新红点、上游提醒：`AppDelegate`、`UpdaterController`、`UpstreamTracker`、`SidebarUpdateBadges`
10. ⌘R 重命名工作区：`ShortcutStore`、`GlintApp`、`CommandPalette`、`WorkspaceStore`、`SidebarView`
11. Claude 用量读钥匙串走 `/usr/bin/security`：`UsageStore.swift`
12. 空闲 Agent 自动休眠：`WorkspaceStore`（`AgentHibernationPolicy`）、`GhosttySurfaceView`（`hibernateAgent`、`releaseSurface`）
13. Telegram 远程确认：`TelegramBridge`、`ConfirmationRelay`、`TelegramConfirmSettings`、`AgentHookInstaller`、`WorkspaceStore.handleAgentEvent`
14. 合盖继续运行：`LidAwakeController`、`LidAwakeSettings`、`AgentHookInstaller`、`GhosttySurfaceView`、`AppDelegate`
15. 机器人分组与分屏启动命令：`WorkspaceStore`（`isBot`、`startupCommand`、`initialCommand`）、`GhosttySurfaceView.startupInput`、`SidebarView.botsSection`、`AgentHookInstaller`（`GLINT_PANE_FILE`）
16. 机器人 API 配置：`BotAPIConfig`、`BotAPIConfigDialog`
17. 秘书工作区与控制命令：`AssistantWorkspace`、`AssistantSettings`、`WorkspaceStore`（`controlListPanes`、`controlCreateWorkspace`、`ensureAssistantWorkspace`、`numberedWorkspaces`）、`ControlBridge`、`CLI/main.swift`
18. 右侧待办面板：`Backlog.swift`、`BacklogPanel`、`BacklogReviewView`、`BacklogMatrix`、`ContentView`
19. 右侧面板「文件夹」页：`FolderShelf`、`FoldersPanel`、`WorkspaceStore`（`noteShelfUse` 等）
20. Windows 版：`windows/`、`build-windows.yml`、`build-dmg.yml` / `ci.yml` 的 `paths-ignore: windows/**`
21. 项目地图与双终端开工：`ProjectMap`、`MapControl`、`MapLayout`、`MapCanvasView`、`MapWindow`、`PairStart`、`Backlog.swift`、`ControlBridge`、`CLI/main.swift`、`WorkspaceStore`（`watchStartPrompt`、`controlCreatePairWorkspace`）
22. Ghostty 引擎 fork 与 GhosttyKit 发包：`.gitmodules`、`ghostty/src/config/string.zig`、`scripts/*-ghosttykit.sh`、`GhosttyResources/.ghostty-sha`
23. 按任务绑定 CC Switch 中转站：`Shared/CCSwitchProviders`、`Shared/TaskProvider`、`CLI/ProviderCommand`、`Backlog` / `PairStart` / `WorkspaceStore` / `PaneAgentState`、开工菜单（默认不变、凭据仅进程内）
24. 开机自启时 Agent 状态通道建不出来：`GitRepositoryWatcher`（不用 WatchRoot）、`WorkspaceStore.init`（先起 `AgentBridge`）、`AgentBridge`（绑定失败重试）
25. 顶栏一键提交 / 提交并推送：`QuickCommitButton`、`QuickCommitController`、`QuickCommitSettings`、`Shared/QuickCommit`、`CLI/CommitCommand`、`GitStatusPopover`、`TaskProviderLaunch.claudeConfiguration`

上游给 `ShortcutID` 加默认键时不得与 ⌘R、⌘⇧O、⌘⇧M 冲突；给 `PaneAgentKind` / `PaneAgentStatus` 加 case 时补 `launchFlagSpecs`、`skipPermissionFlags`、`LidAwakePolicy.classify` 的 switch 分支。

### 同步操作红线

- **禁止**：`git reset --hard upstream/main`、`git checkout upstream/main -- .`、无审查的 `theirs` 全收、把冲突一律选成上游。  
- **禁止**：合并完成后不跑构建就宣称「已同步」。  
- **必须**：`git fetch upstream` 后 `git merge upstream/main --no-commit --no-ff`（与 `merge-guide.md` 一致）；有冲突 **先分析 → 方案 → 等用户授权 → 再解**。  
- **冲突取舍原则**（看清楚再动）：  
  - **我们独有的功能 / 默认 / 工作流** → **保留 ours**（或在保留行为的前提下手工融合）  
  - **上游新文件、我们没改过的路径** → 可 **接受上游**  
  - **同一处双方都改** → **禁止二选一糊弄**；读上下文，合并语义（例如上游修了 bug、我们加了 AX：两边逻辑都要在）  
  - 拿不准 → **停下来问用户**，不要猜  
- **合并后自检**（最低）：  
  - `git diff --cached --stat` 确认没有误删 `build-dmg.yml` / Grok 资源 / AX 相关改动  
  - Debug 或 CI 能编过；抽查 Grok 入口、终端默认、粘贴/AX 相关路径仍在  

### 推荐同步命令（仅作备忘；真正执行仍先方案后授权）

```bash
git fetch upstream
git merge upstream/main --no-commit --no-ff
# 有冲突 → 按上表 + merge-guide 处理，禁止直接 commit
# 无冲突 → 仍用 git diff --cached 扫一遍二改路径，再按 commit-guide 生成 merge 信息
```

## 项目结构

- `Glint/App/` — 入口（`GlintApp`）、`AppDelegate`、GitHub DMG 更新（`UpdaterController`）、`ReleaseNotes`、`SettingsSafety` 崩溃回滚
- `Glint/Chrome/` — 主壳 UI：侧边栏、设置、命令面板、主题、新建工作区等
- `Glint/Pane/` — 分屏树、Ghostty surface 嵌入、`PaneView`
- `Glint/Ghostty/` — `GhosttyManager`（ghostty 生命周期与配置）
- `Glint/Agent/` — Agent 状态桥、hook 安装、控制 socket、用量
- `Glint/Git/` — Git 服务、监视、刷新协调
- `Glint/Review/` — Diff 审阅窗与语法高亮
- `Glint/Workspace/` — `WorkspaceStore`（大状态机）、`Persistence`
- `Glint/Resources/` — Info.plist、entitlements、`Localizable.xcstrings`、主题、资源
- `GlintTests/` — 单元测试
- `scripts/` — GhosttyKit 下载/发布、签名公证、appcast、资源生成
- `ghostty/` — Ghostty 子模块（默认空，需 `git submodule update --init`）
- `docs/` — 站点截图等（注意：`docs/*.md` 被 gitignore，本地草稿不入仓）
- `project.yml` — XcodeGen 工程描述
- `windows/` — Windows 版（见下节）

## Windows 版（`windows/`）

- 技术栈：Tauri 2 + React + TypeScript + xterm.js，终端走 ConPTY（portable-pty），Rust 后端在 `windows/src-tauri/`。Agent 原生跑在 Windows，不走 WSL
- 和 Mac 代码不共用，只共用约定：`~/.glint` 的数据格式（待办 `backlog/*.md`、`limits.json`、`folders.json`）和 hook 事件名。第一版对标 Mac 后独立维护，开放哪些功能由它自己定，Mac 加功能时不要求同步
- 硬要求：截图粘贴（Ctrl+V 存 PNG 再粘路径）和中文输入法 / 语音输入（`windows/src/terminal/input.ts` 接管输入框，只发定稿文字）不能退化
- 开发：`cd windows && pnpm install && pnpm tauri dev`（Mac 上也能跑，用来调界面；建议临时改 `HOME` 免得碰真实的 `~/.glint` / `~/.claude`）；测试 `pnpm test`、`cd src-tauri && cargo test`；Rust 改动在 Mac 上可用 `cargo check --target x86_64-pc-windows-gnu` 检查 Windows 分支
- Tauri 的 Rust crate 和 npm 包版本要对齐（主次版本一致），否则 tauri CLI 报错
- 发版：push `main` 且改了 `windows/**` → `build-windows.yml` → 固定 Release `windows-latest`（prerelease，覆盖旧文件，附 `latest.json` 供应用内更新）。不要改成每次新开 Release：Mac 更新器只看最近 15 个 Release 找 DMG
- 更新签名：secret `TAURI_SIGNING_PRIVATE_KEY`（minisign，和 Windows 代码签名无关），私钥备份在本机 `~/.glint-signing/glint-windows-updater.key`，公钥在 `windows/src-tauri/tauri.conf.json`。换密钥会让已安装的版本收不到更新
- 进度档案：`docs/tasks/windows-basic.md`

## 开发协议

开始任务前，先读与任务匹配的 skill 正文。本文件只是索引，读过本文件不等于读过 skill。

`.claude/skills/` 下的通用件由模板仓库统一同步，不在本项目改；本项目专属的规则写在本文件和 `.claude/skills/protocol-dev/references/project-guide.md`。

- `protocol-dev` — 主工作流：代码 / 文档修改、bug 调试、commit、分支合并、版本发布
- `task-dossier` — 大任务分阶段开发、跨会话续接
- `model-handoff` — 把机械、高 token 的子任务外包给另一个模型（默认 Grok），回收后验收
- `bug-patrol` — 系统化排查 bug 并追踪进度
- `sync-skills` — 把本项目协议适配同步到本机其他仓库

- 生成 commit / merge 信息前，必须读 `.claude/skills/protocol-dev/references/commit-guide.md`；合并分支前必须读 `merge-guide.md`，合并一律 `--no-commit --no-ff`。**同步 `upstream` 时额外遵守「二开与上游同步」**。
- 普通开发先读 `protocol-dev`，专项任务再读对应 skill。
- 未经用户要求，不创建设计文档。
- 本仓合并按 `protocol-dev`；同步 `upstream` 仍按「二开与上游同步」执行。
- 合入 `main` 只完成本地合并。推送会触发发版，先说明影响并取得明确授权；获准推送后检查 GitHub Actions 和发布产物。macOS 日常版由 `build-dmg.yml` 生成版本和 DMG，不另打 `v*` tag。
- 不同会话的改动分开提交；同一文件按差异块隔离。
- 发版前检查 `git status --short --branch`、暂存区、未暂存差异和未跟踪文件，并核对待发布的提交。确认所有应随版本发布的改动都已分别提交，工作区只剩明确无需发布的本地改动。有无法归类或可能漏发的改动，先向用户确认，再推送或打 tag。
- 同一规则多处出现时，以更具体、离当前任务更近的文件为准。需要背景时看名字含「协议 / protocol / 规范」的文档、`README.md`、`project.yml`；涉及可见文案 / 发版时看 `protocol-dev/references/localization-guide.md`、`release-guide.md`（含 `ReleaseNotes.swift` 规则）。

## 红线

- **删除只用 `trash`**：禁止 `rm` / `rm -rf` / `git clean -f`。
- **危险 git 前先备份**：`git reset --hard` / `git checkout -- .` / `git restore` / `git filter-branch` 等可能丢文件的命令，先备份受影响文件。
- **macOS 14.0 底线**：所有 API 必须兼容 macOS 14.0；用更高版本 API 必须 `@available` / `if #available` 并给降级方案。详见 `protocol-dev/references/project-guide.md`。
- **可见文案必须本地化**：面向用户的 UI 文案至少 `en` + `zh-Hans`，同步改 `Glint/Resources/Localizable.xcstrings`。禁止硬编码仅英文可见文本；helper 形参用 `LocalizedStringKey` 而非 `String`。详见 `localization-guide.md`。
- **ReleaseNotes 只在打 tag 那次写**：推版本时才改 `Glint/App/ReleaseNotes.swift` 的 `all`，禁止预先占位。详见 `release-guide.md`。
- **worktree**：新建 worktree 建在项目**同级目录**，命名 `glint--{分支名}`（分支名中的 `/` 换成 `-`），如 `../glint--feat-agent-status/`。禁止用默认 `.git/worktrees` 或项目内部路径。
- **密钥与产物**：禁止提交 `sparkle_priv.key`、`.sparkle/`、`Vendor/GhosttyKit.xcframework`、`dist/`、签名用证书材料。
- **二开保护（同步上游时）**：禁止用上游整仓覆盖本 fork；禁止冲突时无脑选 `theirs` / 上游侧。Grok、Typeless AX、Kaku 默认观感、`build-dmg.yml`、本协议中的二开说明等**必须保留**。详见上文「二开与上游同步」和 `fork-changes.md`。
