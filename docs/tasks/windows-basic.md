# 任务档案：Glint Windows 基础版

> 状态：进行中（阶段 1～6 代码完成：`68e08fd`、`5aaf42c`、`d2c65ca`，待 Windows 实测；下一个是阶段 7）｜分支：`main`（`windows/` 子目录）｜创建：2026-12-07｜更新：2026-12-09

## 0. 新会话启动指令（AI 必读）
1. 读 `@AGENTS.md` 开发协议
2. 读本档案全文
3. 核对当前阶段、上次停点和下一步，按 `protocol-dev` 续接。

## 1. 目标与验收标准
- 目标：给老板用的 Windows 版 Glint 基础版，重点是多终端 + 截图粘贴 + 中文（含语音）输入不出问题。第一版对标 Mac 后 Windows 端独立维护，开放哪些功能由它自己定。
- 验收：Windows 上装好安装包，能多工作区多终端用 Claude Code / Codex，截图能粘进去，中文语音输入能输进去，侧边栏能看到运行中 / 等你回答 / 已完成，右侧待办和文件夹能用，能换配色，能自动更新。

## 2. 分阶段计划
- [ ] 阶段1 多终端：侧边栏多工作区、每个工作区多个终端标签；截图 / 文件粘贴；中文输入法和语音输入；兜底输入条；重启恢复；CI 打出安装包 — 代码完成、Mac 上冒烟通过，待 Windows 实测
  - 验收方式：装上安装包 → 开 3 个以上工作区、每个开几个标签来回切不卡；微信截图 / Win+Shift+S 后在 Claude Code 和 Codex 里 Ctrl+V 能贴成图片；搜狗 / 微信 / 讯飞 / 微软拼音 / Win+H 语音输入能把字输进终端；Ctrl+Shift+I 呼出输入条能发送；关掉重开工作区和标签都在
- [ ] 阶段2 Agent 状态：hook 自动安装，侧边栏和标签显示运行中 / 等你回答 / 已完成，设置里看到 hook 安装状态 — 代码完成、Mac 上模拟 hook 通过，待 Windows 实测
  - 验收方式：在 Glint 终端里跑 Claude Code / Codex 问一句 → 卡片变「运行中」，结束后切走的工作区显示「已完成」，切过去后消失；设置里两个 hook 显示「已安装」
- [ ] 阶段3 右侧面板：待办（分组、新建、开工、完成、右键改状态）+ 文件夹（常用 / 最近，跳到或新开工作区） — 代码完成，待 Windows 实测
  - 验收方式：新建一个待办 → 出现在 `%USERPROFILE%\.glint\backlog\`；点开工 → 在项目目录开出新工作区并复制提示词；文件夹页能加常用、点「新开」开出工作区
- [ ] 阶段4 设置与更新：配色切换（502 套主题）、字号；应用内自动更新 — 代码完成；更新需先配 secret `TAURI_SIGNING_PRIVATE_KEY` 并发两个版本才能验
  - 验收方式：设置里换主题终端和界面跟着变；CI 发新版后，旧版启动提示更新，点了能装上并重启
- [ ] 阶段5 终端补齐：分屏（左右 / 上下、拖动分隔线、Alt+方向键切焦点）；新标签和分屏沿用当前目录；重启后自动恢复 Claude Code / Codex 会话（带原来的权限参数，设置里可选「恢复时总是跳过权限确认」） — 代码完成（commit `5aaf42c`），Mac 上冒烟通过，待 Windows 实测
  - 验收方式：Ctrl+Shift+D / Ctrl+Shift+E 分屏，拖分隔线能调大小；在 PowerShell 里 cd 到别处后新开标签就在那个目录；用 `claude --dangerously-skip-permissions` 开一个会话、说一句，关掉 Glint 再开，这个分屏自动 `claude --dangerously-skip-permissions --resume <id>` 回到原会话；`/exit` 退出 Agent 后再重启，不会再恢复
- [ ] 阶段6 Git：侧边栏 / 标签栏显示分支和改动数，diff 审阅（语法高亮） — 代码完成，Mac 上冒烟通过，待 Windows 实测
  - 验收方式：在 Git 仓库里的工作区，侧边栏卡片和标签栏右侧显示 `⎇ 分支 ±改动数`（领先 / 落后上游时标签栏多显示 ↑↓），非仓库目录不显示；cd 到别的仓库后跟着变；让 Agent 改个文件，几秒内数字更新；Ctrl+Shift+G 或点标签栏的分支打开审阅，左侧文件列表、右侧带行号和语法高亮的 diff，↑↓ 换文件、N / P 跳改动、F 切全文、Esc 关闭；中文文件名和中文内容正常；全程不闪黑色控制台窗口
- [ ] 阶段7 外部控制与秘书：`glint` 命令行（`panes list` / `workspace new` 等，命令和返回字段跟 Mac 一致，命名管道）+ 内置秘书工作区 — 待做
- [ ] 阶段8 其余对标项：空闲 Agent 自动休眠、用量显示、快捷键自定义、新建工作区面板（git worktree）、设置崩溃回滚、新版本说明 — 待做

## 3. 架构与上下文
- 关键目录：`windows/` — Tauri 2 工程（`src/` 界面：React + TypeScript + xterm.js；`src-tauri/` Rust 后端）
- 技术决策：
  - 终端：ConPTY（portable-pty）+ xterm.js（WebGL 只给看得见的终端开，切走就卸，浏览器内核同时最多约 16 个 WebGL 上下文）；Rust 端把输出攒约 8ms 再成批二进制推给界面
  - 输入：自己接管 xterm 的输入框事件，只发定稿文字（组字结束 / 非组字输入停 30ms 后整体发送），中间结果不发；Ctrl+V 同步读剪贴板；Ctrl+Shift+I 兜底输入条
  - 粘贴：Rust 读剪贴板 → 文件列表粘路径；图片存 `%LOCALAPPDATA%\Glint\paste\*.png` 后粘路径（默认），可在设置里改成转发 CLI 自己的图片键（Claude Code Alt+V，Codex Ctrl+Alt+V）
  - hook：主程序 `Glint.exe --glint-hook <事件> <claude|codex>` 兼做上报程序，经命名管道 `\\.\pipe\glint-agent-<用户>` 发给 Glint；`GLINT_PANE_ID` 由终端环境变量传入
  - Agent 原生跑在 Windows（不走 WSL）
  - 数据格式与 Mac 一致：待办 `~/.glint/backlog/*.md`、`limits.json`；文件夹 `~/.glint/folders.json`
  - 发版：`.github/workflows/build-windows.yml`，只发到一个固定的 Release `windows-latest`（覆盖），避免挤掉 Mac 更新器只看的最近 15 个 Release
- 参考：Mac 实现 `Glint/Workspace/Backlog.swift`、`Glint/Workspace/FolderShelf.swift`、`Glint/Agent/AgentHookInstaller.swift`（reporter 脚本的事件改判规则）、`Glint/Workspace/WorkspaceStore.swift:2900`（hook → 状态机）、`Glint/Pane/GhosttySurfaceView.swift:1970`（⌘V 图片分支）

## 4. 进度台账（每次会话末追加，倒序）
### 2026-12-09（会话3）
- 先修 CI：`CI` 工作流在 `18df0e6`、`10332e3` 上失败（`scripts/test-persistence-recovery.mjs` 缺 `BotRegistry` / `AssistantWorkspace` 占位），修复提交 `1dfed14` 本地早已存在但没推，本地跑通后推送
- commit：`d2c65ca` feat(windows): ✨ Windows 版显示 Git 分支和改动数，新增 diff 审阅（语法高亮）
- 阶段 6 做了：
  - `windows/src-tauri/src/git.rs`：`git_status`（`status --porcelain=v2 --branch`，仓库根目录按 cwd 缓存）、`git_changes`（对 HEAD 的 name-status + numstat + 未跟踪文件数行数；还没有提交的仓库对空树比较）、`git_file_diff`（`-U1000000` 拿全文，未跟踪文件在 Rust 里拼成全新增；超 4MB / 二进制不返回内容；路径禁止 `..` 和绝对路径）。Windows 上 `CREATE_NO_WINDOW` 防闪控制台，`GIT_OPTIONAL_LOCKS=0` 不抢 index.lock，超时杀进程
  - `windows/src/gitWatch.ts`：按每个工作区焦点分屏的 `panes[id].cwd` 取状态；选中的 3 秒、其他 15 秒、窗口在后台 60 秒；cd / 新工作区立即取；hook 事件 800ms 防抖后刷新该分屏目录
  - `windows/src/lib/diff.ts`（按 hunk 行数解析、折叠未改动行、改动块起点）、`lib/highlight.ts`（highlight.js 只注册 28 种语言；整份文件高亮后按行切开并补全跨行 span，块注释 / 多行字符串颜色正确）、`lib/gitInfo.ts`
  - `components/Review.tsx`：全窗口覆盖层，文件列表 + diff，每 4 秒（窗口在前台时）刷新列表，选中文件的增删数变了才重读 diff；右键打开 / 在资源管理器显示 / 复制路径；配色取终端主题的 ANSI 色
  - 侧边栏卡片、标签栏右侧分支胶囊；快捷键 Ctrl+Shift+G
- 验证：Rust 23 个（含真实临时仓库的状态 / 改动 / diff 测试）、前端 58 个测试通过；`pnpm build`、`cargo check --target x86_64-pc-windows-gnu` 通过；Mac 冒烟：侧边栏和标签栏显示 `main ±3`、非仓库不显示、审阅里新文件 / 删除 / 修改三种、折叠行、TS 高亮、中文内容都正常
- 下一步：
  1. Windows 上按阶段 1～6 验收方式实测，阶段 6 重点：Git for Windows 不在 PATH 时（只装了 GitHub Desktop）是否完全不显示、GBK 编码文件的 diff 会乱码（目前按 UTF-8 宽松解码）、大仓库（几万文件）的 `git status` 耗时
  2. 阶段 7 外部控制与秘书（新会话）
- 遗留/坑：
  - Mac 冒烟时用户正在用的正式版 Glint 会抢走焦点，osascript 模拟按键可能打进正式版里；冒烟要按键时先确认最前面的进程是 `glint`（小写，dev 版）
  - 临时 HOME 跑 `pnpm tauri dev` 要同时带 `RUSTUP_HOME=$HOME/.rustup CARGO_HOME=$HOME/.cargo`，否则 rustup 找不到工具链
  - 审阅是窗口内覆盖层，不是 Mac 那样的独立窗口；没做分栏（左右对比）视图和按分支比较
### 2026-12-07（会话2）
- commit：`5aaf42c` feat(windows): ✨ Windows 版支持分屏、新标签沿用当前目录、重启后自动恢复 Claude Code / Codex 会话；CI「Build Windows」通过，安装包 `Glint_0.1.2_x64-setup.exe` 在 Release `windows-latest`
- 做了：
  - `windows/src/lib/paneTree.ts`：分屏树（拆分、关闭、拖动比例、按几何位置找相邻分屏）
  - `windows/src/lib/shellCwd.ts`：解析 OSC 9;9 / OSC 7（Git Bash 的 `/c/...` 转 `C:\...`）
  - `windows/src/store.ts`：Tab 改成 `root` 分屏树 + `activePaneId`，新增 `panes`（cwd / title / resume），存档 v2，v1 标签迁移成单分屏（叶子 id 沿用 tab.id）；启动时按 resume 生成恢复命令
  - `windows/src/agentWatch.ts`：每 15 秒 `agent_scan`，刚启动 30 秒内不清 resume；关窗（`onCloseRequested`，capabilities 加 `core:window:allow-destroy`）和安装更新前先扫描再存盘
  - `agent_scan` 改为返回 `{ panes, agents }`：没被扫描到的分屏（shell 还没启动）不会被误清
  - `Main.tsx` 递归渲染分屏，分隔线用 pointer 事件拖；快捷键 Ctrl+Shift+D / E / W、Alt+方向键（只有一个分屏时不拦截）；设置里的恢复选项
- 验证：Rust 16 个、前端 48 个测试通过；`cargo check --target x86_64-pc-windows-gnu` 通过；Mac 冒烟通过（分屏、拖动、Alt 切换、目录继承、重启后带参数恢复、退出 Agent 后不再恢复）
- 下一步：
  1. Windows 上按阶段 1～5 验收方式实测，重点：三种 shell 是否上报目录、Toolhelp32 读命令行、npm 装的 `claude.cmd` 能否识别
  2. 阶段 6 Git（新会话，见待办 091）
- 遗留/坑：
  - 本仓库 `gh` 默认指向上游，查 CI 要加 `-R dev-longshun/glint`
  - Mac 冒烟时系统中文输入法会吞掉 osascript 模拟输入，命令走剪贴板粘贴；Cmd+Shift+Tab 被系统应用切换器截走，切标签用 Ctrl+Tab
  - 测恢复只用临时 HOME 里自己编译的假 `claude`（`/usr/bin/clang`，本机 `cc` 不认 `-o`），运行前用 `which` 确认指向假程序，避免拉起真的 Claude Code
### 2026-12-07（会话1，交接）
- commit：`68e08fd` feat(windows): ✨ 新增 Windows 版基础版…（阶段 1～4）；CI「Build Windows」通过，安装包在 Release `windows-latest`；secret `TAURI_SIGNING_PRIVATE_KEY` 已配
- 阶段 5 做到一半，**未提交、未编译验证**：
  - `windows/src/lib/launchFlags.ts` + 测试：Mac `permissionFlags` / `restoreCommand` / `restoreLaunchFlags` 的移植，`pnpm test` 36 个通过
  - `windows/src-tauri/src/procs.rs`：按终端的 shell 进程往下找 Claude Code / Codex 进程和参数（Windows 用 Toolhelp32 + NtQueryInformationProcess 读命令行；Mac 开发时用 `ps`），带单元测试
  - `windows/src-tauri/src/pty.rs`：Session 记 shell pid、`shell_pids()`；shell 集成（PowerShell 用 `-EncodedCommand` 包一层 prompt 上报 OSC 9;9，cmd 用 `PROMPT`，Git Bash 用 `PROMPT_COMMAND` 上报 OSC 7）；`base64` / `encode_ps` + 测试
  - `windows/src-tauri/src/lib.rs`：`agent_scan` 命令；`Cargo.toml` 加 `Win32_System_Diagnostics_ToolHelp`、`Wdk_System_Threading`
- 下一步（新会话从这里开始）：
  1. `cd windows/src-tauri && cargo test && cargo check --target x86_64-pc-windows-gnu`，先把上面的半成品编过
  2. 前端：`store.ts` 的 Tab 改成分屏树（`root: {type:'leaf',id} | {type:'split',dir,ratio,a,b}` + `activePaneId`；旧存档里没有 `root` 的 Tab 迁移成单叶子，叶子 id 沿用 tab.id），新增 `panes: Record<paneId, {cwd?, resume?: {kind, session?, flags}}>` 并持久化
  3. `terminal/session.ts` 用 `term.parser.registerOscHandler` 收 OSC 9;9 和 OSC 7（Git Bash 的 `/c/Users/...` 转 `C:\Users\...`）更新 pane cwd；新标签 / 分屏用活动分屏的 cwd
  4. hook 带来的 `session` 写进 `panes[id].resume`；每 15 秒和关窗前调 `agent_scan` 刷新参数，找不到 Agent 进程的分屏清掉 resume；关窗用 `getCurrentWindow().onCloseRequested` 先存盘再 `destroy()`（capabilities 加 `core:window:allow-destroy`）
  5. 启动恢复：有 resume 的分屏 startup = `restoreCommand(kind, session, restoreFlags(...))`；设置加「重启后恢复 Agent 会话」和 Claude / Codex 各自的「恢复时总是跳过权限确认」
  6. 分屏组件：`Main.tsx` 的 TerminalSlot 改成递归渲染分屏树，分隔线用 pointer 事件拖（Tauri 开了 dragDropEnabled，HTML5 拖放不能用）；快捷键 Ctrl+Shift+D 左右、Ctrl+Shift+E 上下、Ctrl+Shift+W 关当前分屏（只剩一个时关标签）、Alt+方向键切焦点；标签状态点取各分屏里最急的
  7. Mac 上 `pnpm tauri dev`（临时 HOME，见第 5 节）冒烟，提交推送，看 CI
### 2026-12-07（会话1，续）
- 做了：四个阶段的代码全部写完（未提交）
  - Rust：`windows/src-tauri/src/` — `pty.rs`（ConPTY + 8ms 批量推送 + 退出等待线程）、`clipboard.rs`（文件 > 文字 > 图片）、`hook_report.rs`（`--glint-hook` 上报，移植 Mac reporter 的改判）、`agent.rs`（命名管道服务）、`hooks_install.rs`（合并 / 卸载 / 状态）、`fsx.rs`（只允许 `~/.glint` 内读写）、`paths.rs`
  - 前端：`windows/src/` — `terminal/inputMirror.ts` + `terminal/input.ts`（输入法 / 语音接管层）、`terminal/session.ts`（xterm 会话、WebGL 只给可见终端、懒启动 PTY）、`store.ts`、`lib/backlog.ts` / `lib/folderStore.ts`（Mac 格式移植）、组件
  - CI：`.github/workflows/build-windows.yml`；`build-dmg.yml` / `ci.yml` 加 `paths-ignore: windows/**`
  - 更新签名密钥：`~/.glint-signing/glint-windows-updater.key`（无密码，公钥已写进 `tauri.conf.json`）
- 验证：Rust 13 个测试、前端 30 个测试通过；`cargo check --target x86_64-pc-windows-gnu` 通过；Mac 上 `pnpm tauri dev`（临时 HOME）实跑：终端、中文输入法上屏、Cmd+V 粘贴文字和图片、OSC 标题、hook 上报 →「等你回答」/ 后台标签「已完成」、hook 自动安装（保留原有 hook）、待办面板、设置页、重启恢复都正常
- 下一步：用户配 secret 并提交推送 → CI 出安装包 → Windows 上按阶段 1～4 的验收方式实测，把问题反馈回来修
- 遗留/坑：见第 5 节

### 2026-12-07（会话1）
- 做了：定方案、建档，开始阶段 1
- 下一步：搭 `windows/` 骨架

## 5. 决策与坑记录
- 不做：Telegram、合盖不睡、WebRemote、机器人、秘书、Git 审阅、用量、空闲休眠（基础版范围外）
- Tauri 开 `dragDropEnabled` 后网页内 HTML5 拖放失效，所以待办改状态用右键菜单，工作区排序这一版不做拖动
- 本机 Rust 1.93：`tauri-plugin-dialog` 锁在 2.8.0（2.9 要 1.94）；npm 端 `@tauri-apps/api` ~2.12.5、`plugin-dialog` ~2.8.4 跟 Cargo.lock 对齐，否则 tauri CLI 报版本不一致
- ConPTY 子进程退出后输出管道不会自己 EOF，要关掉伪终端（`pty.rs` 的等待线程负责）
- xterm 6 的 `attachCustomKeyEventHandler` 在它的输入法处理之前执行；keyCode 229 必须返回 false，否则 xterm 自己的 `_handleAnyTextareaChanges` 会把文字再发一遍
- 截图在 Mac 上测试时注意：先按进程号定位窗口再截，否则会截到别的应用
- 待 Windows 验证的风险点：① Claude Code / Codex 在 Windows 上用哪个 shell 跑 hook 命令（路径用正斜杠、有空格时转 8.3 短路径）；② Claude Code 能否把粘贴的 Windows 图片路径识别成附件（不行就把设置里的「粘贴截图」改成让 CLI 自己读剪贴板）；③ 各输入法语音输入；④ Codex 共享后台进程带错 `GLINT_PANE_ID` 的问题（Mac 上靠 `--no-daemon` 例外处理，这里还没做）
- 这一版没做：工作区拖动排序
