# 已确认的二开改动（全文）

> 项目件，模板同步不会覆盖。`AGENTS.md`「二开与上游同步」里只放索引，细节都在这里。改二开清单时只改本文件，并同步 `AGENTS.md` 的索引行。
> 什么时候读：同步 `upstream` 前读全文；平时要改的文件或功能出现在索引里时，读对应那一条。

清单会随后续提交增长；同步前用 `git log upstream/main..HEAD --oneline` 与 `git diff upstream/main...HEAD --stat` 复核。当前至少包括：

1. **Grok Agent 接入**  
   - 状态 / 选择 / hook / UI：`Glint/Agent/*`、`SettingsView`、`SidebarView`、`ContentView`、`WorkspaceStore` 相关  
   - 资源：`Glint/Resources/Assets.xcassets/Grok*`、`scripts/generate_grok_action_gifs.py`  
   - 测试：`GlintTests/*Grok*`、`AgentHookRoutingTests` 等  

2. **Typeless / 无障碍粘贴（终端 AX）**  
   - `Glint/Pane/GhosttySurfaceAccessibility.swift`：`textArea` 角色、value/selectedText 读取；`GhosttySurfaceView.swift`：插入后 `AXValueChanged`（对标 MUX0，保证「复制最后的转录」类工具可用）  
   - 上游若改 surface 嵌入，**保留我们的 AX 行为**，再合入对方无关修复  

3. **终端默认观感（对标 Kaku / MUX0）**  
   - `GhosttyManager.applyGlintTheme`：默认 `JetBrains Mono`、`cursor-style = bar`、padding `16`、`adjust-cell-height = 4`、CJK 默认 `LXGW WenKai Mono`（本机已装且用户未显式清空时）  
   - `WorkspaceStore` 同名默认；`FontCatalog` 推荐列表（JetBrains 置顶、CJK 含霞鹜文楷等宽）  
   - 上游若改默认字体/光标/padding：**不得静默退回 SF Mono / block / 旧 padding**，除非用户明确要求  

4. **本 fork 的 CI / 发版**  
   - `.github/workflows/build-dmg.yml`：push `main` → 自动打 DMG + GitHub Release  
   - 不要被上游只保留 `release.yml`（仅 `v*` tag）的结构删掉或覆盖  
   - 签名：secrets `GLINT_SIGNING_CERT_P12` / `GLINT_SIGNING_CERT_PASSWORD` 提供固定自签名证书「Glint Fork Code Signing」（证书与密码备份在本机 `~/.glint-signing/`），指定要求 = bundle id + 证书指纹，系统隐私权限跨版本保留；未配置时退回 ad-hoc 并告警  
   - `Glint/App/UpdaterController.swift`：应用内更新只在 `codesign --verify` 失败时才 ad-hoc 兜底重签。上游若改签名 / 更新流程，**不得恢复无条件 ad-hoc 重签**（否则每次更新都要重新授权系统权限）  

5. **应用图标（AppIcon.icon）**  
   - 必须是 **单个** `lastKnownFileType = wrapper.icon` 资源；禁止把 `icon.json` / `background.png` / `foreground.png` 拆成 Copy Bundle Resources  
   - `xcodegen generate` 后必须跑 `python3 scripts/fix-appicon-pbxproj.py`（`project.yml` 的 `postGenCommand` 已挂）  
   - 验证：归档产物 `Glint.app/Contents/Resources/AppIcon.icns` 存在  

6. **协作协议**  
   - 本文件 `AGENTS.md`、技能树、本「二开」章节：上游若无对应内容，**整段保留**  

7. **Agent 恢复时保留启动权限参数**  
   - `Glint/Agent/PaneAgentState.swift`：`permissionFlags(fromArguments:)` 白名单 + `restoreCommand(launchFlags:)`  
   - `Glint/Workspace/WorkspaceStore.swift`：`Pane.launchFlags` 持久化，`captureSurfaceState` 从前台进程参数记录  
   - `Glint/Pane/GhosttySurfaceView.swift`：`foregroundProcessArguments()`  
   - 作用：`cc` / `cx` / `gk` 这类带权限参数启动的 Claude / Codex / Grok，重启恢复时带上同样的参数  
   - 上游若改 `restoreCommand` 或恢复逻辑：保留 `launchFlags` 这条链路  
   - 设置 → 代理：Claude / Codex / Grok / Antigravity 的「恢复时总是跳过权限确认」（`restore*SkipPermissions` + `PaneAgentKind.skipPermissionFlags` + `WorkspaceStore.restoreLaunchFlags`），开启时用固定跳过参数替换记录值，兜住升级后没记到参数、裸命令启动等情况  
   - 上游给 `PaneAgentKind` 新增 case 时，`launchFlagSpecs` / `skipPermissionFlags` 这两个穷举 switch 要补分支，否则编译失败（同步 agy 时踩过）  
   - Codex 白名单里还有非权限参数 `--no-daemon`（`isPermission: false`）：Codex 0.157+ 默认让 TUI 连共享后台进程，hook 在后台进程里带着第一个启动它的窗格的 `GLINT_PANE_ID` / `GLINT_AGENT_SOCK` 执行，Codex 状态会全部丢失。「总是跳过权限确认」只替换权限参数，`--no-daemon` 经 `nonPermissionFlags` 保留  
   - 上游 9425719 的 `WorkspaceStore.codexHookTarget` 不信任 hook 自报的窗格地址（防共享后台进程带错环境），同目录多个 Codex 窗格时会丢掉还没登记 session 的事件。本 fork 在「已登记 session 优先」之后、「cwd 唯一命中」之前加了例外：被寻址窗格正在跑带 `--no-daemon` 的 Codex（`codexRunsInProcess`：先读实时 argv，读不到用 `Pane.launchFlags`）时直接用该地址。测试 `AgentHookRoutingTests.testNoDaemonCodexHookTrustsAddressedPaneInSharedCwd`。上游若改 `codexHookTarget`：保留这条例外  

8. **hook 上报脚本的 plutil 读取写法**  
   - `Glint/Agent/AgentHookInstaller.swift` 的 reporter 脚本：一律写成 `X=$(plutil -extract … 2>/dev/null) || X=""`，禁止上游的 `|| true` 写法  
   - 原因：macOS 15 的 plutil 提取失败时把报错写到 stdout，`|| true` 会把报错文本当成值，导致 `GROK_SESSION_ID` 等兜底逻辑失效  
   - 上游在脚本里新增 plutil 读取时（如 agy 的 `conversationId`），合并时逐行改成这种写法  

9. **应用内更新：退出流程、更新红点与上游提醒**  
   - `Glint/App/AppDelegate.swift`：`terminateAfterDismissingSheets()`，配合 `WorkspaceStore.dismissSheetsForQuit()` 在退出前关闭所有 sheet（sheet 挂着时 AppKit 会在询问 delegate 前直接拒绝 terminate）  
   - `Glint/App/UpdaterController.swift`：退出被取消时进入 `readyToInstall`（「退出并安装」）；replace.sh 不设超时、等进程退出，先复制到 `.Glint-update-staging` 再改名替换；`showsUpdateBadge`；后台检查（启动后一次、每 30 分钟、切回 Glint 且距上次检查 ≥10 分钟时补查）不清空已知结果  
   - 跨版本直接装最新：`installAndRelaunch` 在已知版本时下载前也重新查一次（查不到就装已知的），否则后台 30 分钟前查到的旧版本会被装上，得连升两次；`pickAsset` 按版本号取最大，不依赖 GitHub 返回顺序；打开侧边栏更新弹窗时 `refreshIfStale`（距上次检查 ≥1 分钟才查）；release 请求不走 URL 缓存（GitHub 给 max-age=60）。测试 `UpdaterVersionTests.testPickAssetChoosesHighestVersion`  
   - `Glint/App/UpstreamTracker.swift`：compare 接口统计上游 `chenbstack:main` 未合并提交数  
   - `Glint/Chrome/SidebarUpdateBadges.swift`：「新建工作区」右侧的更新 / 上游胶囊与弹窗；`ContentView` 齿轮红点；`SettingsView`「显示上游新提交」开关  
   - `SettingsView` 关于页「检查更新」行（`AboutUpdateRow`）：显示更新状态，按钮按阶段在「检查」「下载并安装」「退出并安装」之间切换；状态文案和可用条件是 `UpdaterController` 的扩展 `statusText` / `canStartManualCheck` / `canStartInstall`，和通用页的更新卡片共用  
   - 上游若改更新流程、`installAndRelaunch` 或侧边栏底部布局：保留以上入口与退出流程，不得退回直接 `NSApp.terminate(nil)`  

10. **⌘R 重命名工作区快捷键**  
   - `Glint/App/ShortcutStore.swift`：`ShortcutID.renameWorkspace`（workspace 组，默认 ⌘R，可在设置里改键）；`Glint/App/GlintApp.swift`：菜单「Rename Workspace」；`Glint/Chrome/CommandPalette.swift`：命令面板同名条目（快捷键显示读 `ShortcutStore`，执行推迟到面板关闭后）  
   - `Glint/Workspace/WorkspaceStore.swift`：`pendingWorkspaceRenameID` + `requestRenameSelectedWorkspace()`（弹层打开或无选中时提示音，侧栏收起时先展开）  
   - `Glint/Chrome/SidebarView.swift`：`WorkspaceCard.consumeRenameRequest()` 在 onAppear / onChange 时进入改名；`SidebarView` 外层包 `ScrollViewReader`，`revealWorkspaceForRename` 负责清空过滤搜索词并滚到卡片  
   - 上游若给 `ShortcutID` 加新快捷键：默认键不得与 ⌘R 冲突（`ShortcutStoreTests.testDefaultChordsAreUnique` 会拦）；上游若重写侧栏列表或卡片改名逻辑：保留这条外部触发改名的链路  

11. **Claude 用量读钥匙串走 /usr/bin/security**  
   - `Glint/Agent/UsageStore.swift`：`ClaudeUsageReader.readKeychainViaSecurityTool` 用 `security find-generic-password -w` 读 `Claude Code-credentials`，禁止改回进程内 `SecItemCopyMatching`  
   - 原因：本 fork 没有 Team ID，进程内读取需要钥匙串分区列表里有 Glint 的 `cdhash:`；但 Claude Code 每次换 token 重写条目时都会把分区列表重置成只剩 `apple-tool:`，再加上每次更新 cdhash 都会变，「始终允许」只能撑到下次换 token（几小时）；`security` 本来就在该条目的 ACL 和 `apple-tool:` 分区里，读取不弹窗  
   - 上游若改 Claude 用量读取：保留这条读取路径  

12. **空闲 agent 自动休眠**  
   - `Glint/Workspace/WorkspaceStore.swift`：`AgentHibernationPolicy`、`hibernateIdleAgentIfEligible`（挂在 `offlineIdleTerminals` 30 秒巡检上）、`agentResumeCommand`（与启动恢复共用）、设置 `hibernateIdleAgentsEnabled` / `idleAgentTimeoutSeconds`  
   - `Glint/Pane/GhosttySurfaceView.swift`：`hibernateAgent(resumeInput:)`、`agentProcessTreeIsDisposable()`、`releaseSurface(_:)`（shell 离线与 agent 休眠共用）  
   - `SettingsView`「空闲 Agent」卡片；`SidebarView`「已休眠」胶囊  
   - 上游若改 idle-offline / `createSurface` / 恢复命令：保留休眠分支与 `pendingInitialInput` 唤醒链路  

13. **Telegram 远程确认（目前只接 Claude）**  
   - `Glint/Agent/TelegramBridge.swift`：Bot API 长轮询、只认发过 `/start` 的那个私聊、Bot Token 存钥匙串（service = bundle id + `.telegram`，Debug 和正式版各用各的机器人，避免两边抢 `getUpdates` 报 409）  
   - `Glint/Agent/ConfirmationRelay.swift`：推送记账与过期判断（每个 hook 事件都让该分屏进入新一轮，`Notification` 除外，旧按钮随之作废）、发送前打码、超长时保留结尾；`Glint/Chrome/TelegramConfirmSettings.swift`：设置 → Agents「Telegram 远程确认」卡片，`SettingsView` 里只有一行挂载  
   - `Glint/Agent/AgentHookInstaller.swift` 的 reporter 脚本：Claude 的 `Stop` 额外转发 `last_assistant_message` 末尾 16KB（`message_b64`）；`AgentBridge.decodeHookLine` 解成 `message`，`utf8DroppingLeadingPartial` 丢掉被 `tail -c` 切断的半个字符  
   - `Glint/Workspace/WorkspaceStore.swift`：`handleAgentEvent` 末尾调 `ConfirmationRelay.shared.agentEvent`；`confirmationTitle` / `deliverConfirmation`（只往停在提示符、推送后没人打过字的分屏里打字）；`hibernateIdleAgentIfEligible` 跳过还有待回复推送的分屏  
   - 上游若改 reporter 脚本、`handleAgentEvent` 结尾或休眠条件：保留这三处挂点  

14. **合盖继续运行（Agent 在干活时 Mac 不睡）**  
   - `Glint/Agent/LidAwakeController.swift`：`LidAwakePolicy`（纯判断：在推进不限时、等你回答默认 30 分钟、无进展默认 2 小时、结束后 5 分钟）、`LidSleepEngine`（经 `sudo -n pmset -a disablesleep` 切换，只放开自己置的值）、`LidAwakeController`（5 秒巡检，同时负责把被其他程序改回的开关重新置上）；`Glint/Chrome/LidAwakeSettings.swift`：设置 → Agents 卡片，`SettingsView` 里只有一行挂载；`SidebarUpdateBadges` 的胶囊  
   - 为什么走 `pmset` + sudoers：`caffeinate` / `IOPMAssertion` 只挡闲置，挡不住合盖；本 fork 没有 Team ID，装不了特权 helper。规则文件 `/etc/sudoers.d/glint-lid` 只放行两条固定命令；机器上已有规则放行时（如 Amphetamine 的 PowerProtect）直接用，不弹密码  
   - SleepDisabled 跨重启保留，塞进包里不睡是最要防的：置 1 必须同时起看门进程，起不来就放弃；标记键 `lidAwake.ownsSleepDisabled` 故意不用 `glint.` 前缀（否则会被 seed 进 Debug，开发版启动时会清掉正式版持有的开关）  
   - 放开时盖子是合上的要主动 `pmset sleepnow`：`pmset sleep 0` 的机器不会闲置睡眠。外接显示器、近 2 分钟有输入（远程桌面）、其他程序持有开关时不睡  
   - 进展只看 hook 事件和 Agent 子进程 CPU，不看 Agent 自身 CPU 和终端输出：转圈动画在卡死时也会刷新  
   - 后台任务（Monitor、`run_in_background`）：回合结束后还活着的，是 Agent 进程树下、不在前台进程组的 shell（`GhosttySurfaceView.backgroundJobShells`）。有它时 `idle` 也算 `.working`，但只有 hook 事件和它自己的 CPU 能刷新「无进展」计时（闲置的 dev server 长得一样）；等你回答时只有它占 CPU 才延长。任务结束后再给一次 5 分钟收尾：Agent 通常随即被唤醒，这一拍放开开关可能直接睡过去。`/loop`、定时唤醒没有进程，已脱离 Agent（ppid 1）的进程也看不到  
   - `AgentHookInstaller` reporter：Claude 的 `AskUserQuestion` / `ExitPlanMode` 和 Codex 的 `request_user_input` 的 `PreToolUse` 改判 `NeedsReply`，否则等你回答会被当成在跑工具  
   - `AgentHookInstaller` reporter：丢弃 Claude 内部分支的工具事件（有 `agent_id` 无 `agent_type`；真实子 Agent 两个都有）。建议分支在 `Stop` 之后想调工具时，`PreToolUse` 发出后才被拒绝，没有后续事件，分屏会一直显示运行中，合盖时白白撑到无进展时限。上游若改 reporter：这段要放在提问工具改判 `NeedsReply` 之前  
   - `Glint/Pane/GhosttySurfaceView.swift`：`foregroundJobIsRunning`（包装脚本启动时前台是 `bash`，不能只看进程名）、`foregroundChildrenCPUNanoseconds`、`cpuNanoseconds`（Apple Silicon 上 `proc_taskinfo` 单位是 Mach tick，要换算）  
   - `AppDelegate.applicationWillTerminate` 开头的 `shutdown()`；`WorkspaceStore` 的 `lidAwakePanes`、`handleAgentEvent` 结尾的 `agentActivityChanged`  
   - 上游给 `PaneAgentStatus` 新增 case 时，`LidAwakePolicy.classify` 这个穷举 switch 要补分支；上游若改 reporter、退出流程或 `handleAgentEvent` 结尾：保留以上挂点  

15. **机器人分组与分屏启动命令**  
   - `Glint/Workspace/WorkspaceStore.swift`：`Workspace.isBot`（存盘键 `bot`，只在为真时写）、`Pane.startupCommand`（只在有值时写）；`activeWorkspaces` = `regularWorkspaces` + `botWorkspaces`（机器人排在最后，⌘1…⌘9 的编号跟侧边栏从上到下一致）；`initialCommand` 的优先级是一次性命令 → 启动命令 → Agent 恢复；`setWorkspaceIsBot` / `setStartupCommand` / `promptStartupCommand`  
   - `Glint/Pane/GhosttySurfaceView.swift`：`startupInput`，每一代 surface 在没有一次性输入时都会打一遍（空闲离线后重开也执行）  
   - `Glint/Chrome/SidebarView.swift`：`botsSection`（「机器人」分组，没有机器人时不显示，组内不参与拖动排序和「完成优先」排序）；卡片右键「移到机器人 / 移回工作区」「启动命令…」  
   - `Glint/Agent/AgentHookInstaller.swift` 的 reporter 脚本：设置了 `GLINT_PANE_FILE` 时，窗格地址只从这个文件读（两行：窗格 id、socket 路径），不用环境变量。用途：Agent 跑在 tmux 等脱离窗格的会话里，由接入会话的窗格把自己的地址写进文件。环境变量不可信的原因：tmux 服务进程会带着启动它的那个窗格的 `GLINT_PANE_ID` / `GLINT_AGENT_SOCK`，而且 socket 路径每次启动 Glint 都会变  
   - `WorkspaceStore.handleAgentEvent` 结尾：机器人工作区不走 `ConfirmationRelay`（机器人每次回复都会触发 Stop，否则会刷屏）  
   - 上游若改侧边栏列表、`initialCommand`、reporter 开头的窗格判断或 `handleAgentEvent` 结尾：保留以上挂点  

16. **机器人 API 配置（订阅 / 中转站切换）**  
   - `Glint/Agent/BotAPIConfig.swift`：`BotAPIConfig` 读写机器人状态目录里的 `api.env`，只管 `GLINT_API_MODE` / `ANTHROPIC_BASE_URL` / `ANTHROPIC_AUTH_TOKEN` 三行，其他行（如 `ANTHROPIC_MODEL`）原样保留，切回订阅时地址和密钥留在文件里；`BotRegistry` 从启动命令 `glint-attach.sh <名字>` 找到 `tgbots/bots.json` 里的机器人，`restart` 写 `restart.flag` + `restart.continue` 后结束该机器人的 Claude，启动循环带 `--continue` 重开  
   - `Glint/Chrome/BotAPIConfigDialog.swift`：配置弹窗；`SidebarView` 机器人卡片右键「API 配置…」只有一处挂载  
   - 配置放在机器人那边而不是 Glint 里：机器人跑在 tmux，开机由 `start-all.sh` 拉起，Glint 没开也要生效  
   - 仓库外约定：`~/.claude/channels/tgbots/api-env.sh` 每次起 Claude 前重读 `api.env`，解析规则要和 `BotAPIConfig(parsing:)` 一致（`BotAPIConfigTests`）；`pkill` 用 POSIX ERE，只转义 ERE 元字符（`NSRegularExpression.escapedPattern` 会转义 `/`，不能用）  
   - 上游若改侧边栏右键菜单：保留这一项  

17. **秘书工作区与它用的控制命令**  
   - `Glint/Workspace/WorkspaceStore.swift`：`controlListPanes` 额外返回 `workspace` / `workspaceName` / `bot` / `archived` / `selected` / `hibernated` / `agentKind` / `agentSince`；`controlCreateWorkspace`（总是新建，不走同目录去重）、从 `openFolderWorkspace` 拆出的 `appendFolderWorkspace`  
   - `Glint/Agent/ControlBridge.swift`：`workspace-new` 命令（需要 token）；`CLI/main.swift`：`glint workspace new --cwd DIR [--name NAME]`  
   - 用途：仓库外的秘书 Agent（`~/.glint/assistant/CLAUDE.md`，待办存 `~/.glint/backlog/`）靠 `panes list` 判断并行占用、靠 `workspace new` 给待办开工。测试 `ControlBridgeIntegrationTests.testCLICreatesNamedWorkspaceAndListsWorkspaceContext`  
   - 上游若改 `controlListPanes`、ControlBridge 命令表或 CLI 参数解析：保留这些字段和命令  
   - 内置秘书工作区：`Glint/Agent/AssistantWorkspace.swift`（`~/.glint/assistant`，`AGENTS.md` 规则模板 + `CLAUDE.md` 软链 + Claude 权限配置，只在两个规则文件都不存在时写入，绝不覆盖；另有秘书自己维护的 `memory.md`（项目根目录、叫法 → 路径、习惯，用户聊天中纠正时它当场改写；缺失时才写模板），权限只放行改这一个文件，规则文件禁止它改）；`Workspace.isAssistant`（存盘键 `assistant`，只在为真时写）；`WorkspaceStore.ensureAssistantWorkspace`（启动时补建，关掉的重建、归档的恢复，不抢当前选中）、`assistantEnabled` 开关（关闭时取消置顶，移回普通列表）、`promptExternalControlForAssistantIfNeeded`（只问一次）  
   - 位置：`AssistantPlacement`（最上面 / 工作区下面、机器人上面 / 最下面，默认第二种，存 `glint.assistantPlacement`），设置 → 秘书卡片「在侧边栏的位置」里选；`SidebarView` 按它在三处挂 `assistantSection`，`activeWorkspaces` 按同样顺序把秘书插进 `regularWorkspaces` / `botWorkspaces` 之间（⌘⇧] / ⌘⇧[ 切换顺序与侧边栏一致）  
   - 编号：⌘1…⌘9 和侧边栏数字角标用 `numberedWorkspaces`，秘书不占编号。`regularWorkspaces` / `botWorkspaces` 都排除秘书  
   - `AppDelegate.applicationDidFinishLaunching` 里调用，XCTest 下跳过（测试宿主是 Glint.app，否则会碰真实的 `~/.glint/assistant`）；`SidebarView.assistantSection` 右键隐藏「移到机器人」「归档」；`Glint/Chrome/AssistantSettings.swift` 设置卡片，`SettingsView` 里只有一行挂载；测试 `AssistantWorkspaceTests`  
   - 上游若改 `activeWorkspaces` / ⌘n 编号、侧边栏列表或启动流程：保留秘书位置设置和编号排除  

18. **右侧待办面板（秘书待办的审核与开工）**  
   - `Glint/Workspace/Backlog.swift`：`BacklogDocument`（解析 / 改写 `~/.glint/backlog/*.md`，只改 `status` / `started` / `workspace` 这几行和「## 交接提示词」一节，其他内容原样保留）、`BacklogLimits`（名额上限存在 `~/.glint/backlog/limits.json`，不放 UserDefaults：秘书 Agent 要读同一份，正式版和 Debug 版也要一致；只有一个总数 `total`，默认 2，`0` = 不限，设置 → 秘书卡片里改。待办不分轻重，搭配由用户自己定：旧文件里的 `weight` 行和 `limits.json` 里的 `heavy` / `light` 键都忽略，下次保存时去掉）、`BacklogCapacity`（占用只按「进行中」算）、`BacklogStore`（面板打开时每秒按文件名 + 修改时间 + 大小检查一次，秘书原地改文件也能刷新；开工 = `controlCreateWorkspace` + 复制提示词 + 标进行中；完成 = 移到 `done/`，不覆盖同名文件）  
   - 状态「待审核」：秘书新记的待办都是这个状态，不能开工，拖去「待办」/「进行中」会先弹审核卡片  
   - 自己加待办：面板标题栏 `[+ 新建]` → `BacklogNewView`（在 `BacklogReviewView.swift`，`BacklogReviewState.composing` 控制，`ContentView` 另挂一个 `modalOverlay`）。写的内容原样当原话和交接提示词，状态直接「待办」，备注写 `BacklogDocument.manualNote` 让秘书别改写；项目默认当前工作区的仓库目录。`BacklogStore.add` 编号取 `highestNumber()`（含 `done/`）+ 1，`.withoutOverwriting` 写入，撞号顺延  
   - `Glint/Chrome/BacklogPanel.swift`（终端 TUI 风格：用终端的字体和 ANSI 配色；面板外壳、条目、右键菜单、`BacklogActions` 超额确认；底下垫 `NoDragSurface`，否则主窗口可按背景拖动，拖条目会带着整个窗口走）、`Glint/Chrome/BacklogReviewView.swift`（审核卡片：点遮罩关闭但把没保存的修改存进 `BacklogReviewState.promptDrafts`，下次打开接着改；取消 / Esc 才丢弃；新建待办卡片同理用 `composeDraft`。光标不在编辑框时 ↩ = 通过，⌘↩ = 通过并开工；卡片里和展开的待办行都有「复制提示词」（`TUICopyButton`，按钮自己变成「✓ 已复制」，宽度不变；面板顶部提示浮在占用行上，不占位置）  
   - `ContentView`：主 HStack 末尾挂面板（宽 300，开关存 `glint.backlogPanelOpen`）、`modalOverlay` 挂审核卡片；`ToolbarHeader` 的「checklist」按钮（`ToolbarIconButton` 多了 `active` 参数）；`GlintApp`「显示」菜单「显示或隐藏待办」  
   - 秘书规则模板（`AssistantWorkspace.rulesTemplate`）同步：新待办写「待审核」，不判断轻重，占用不再根据终端动静猜。测试 `BacklogTests`
   - 四象限：状态（待审核 / 待办 / 进行中）不再分组，只体现在条目符号上；面板主体是收件箱区 + 2×2 四象限（`Glint/Chrome/BacklogMatrix.swift`：收件箱和两行象限的高度按面板高度和两个比例算（`SidePanel.boardHeights`，默认收件箱 30%、两行平分），不随条目多少变；两条横线是 `BoardSplitter`，悬停出手柄、上下拖动改比例（存 `glint.backlogInboxShare` / `glint.backlogTopRowShare`，每块至少 60pt），双击复原，`BacklogLaneView` 每格各自滚动，拖进来显示插入线）。拖动只在收件箱和象限之间挪位置，没有底部投放区（试过「搁置 / 放弃 / 完成」投放区和「最近关闭」折叠，拖动时来回切换显得闪，用户不要）；改状态全走右键：收件箱里搁置 / 取消搁置 / 放弃，象限里开工 / 放回待办 / 完成 / 移回收件箱。象限和顺序写在待办文件头部 `quadrant` / `rank`（`BacklogBoard` 纯逻辑：进行中固定排在象限最上，每次落下整格重排 10、20、30…，只重写变了的文件；搁置的拖进象限变回待办）。新状态「放弃」和完成一样移到 `done/`，面板不再列出。`BacklogStore.knownPlacement`：本次运行里文件丢了 `quadrant` 行（被整份重写）就补回一次  
   - 收件箱区分页（`BacklogInboxView`，存 `glint.backlogInboxView`）：标题行是「计划中 │ 待验收 │ 搁置」三个页签带数字，样式同顶部页签。计划中 = 原来的收件箱（没分象限的待审核 / 待办 / 进行中），搁置的不再沉在收件箱底部，单独一页；`BacklogBoard.lane(nil)` 只给计划中，另外两页走 `BacklogBoard.shelf`。只有计划中接受拖放（`LaneDropDelegate.enabled`）  
   - 状态「待验收」（`BacklogStatus.verifying`）：活在工作区里干完了，等部署 / 推送后用户验收。和搁置不同：工作区、终端、`workspace` / `started` / `quadrant` / `rank` 都保留（`holdsWorkspace`），只是离开象限、不占进行中名额，待会儿就要验收。文件头加 `verifying: 时间`，卡片显示「已等 N 小时」，超过一天变黄。进行中卡片按钮 `[跳到工作区] [待验收] [完成] [完成并关闭]`（搁置挪进右键菜单）；待验收卡片 `[有问题，退回] [跳到工作区] [完成] [完成并关闭]`，退回 = 回进行中原象限，超额先确认（`BacklogActions.requestSendBack`）。待验收卡片不能拖。双终端的待验收仍算 `PairRegistry` 活跃（不休眠），`WorkLog` 继续记时。地图上 `MapPhase.verifying` 显示「待验收」，`MapStatus` 归进行中（下一阶段仍「等 #N」）  
   - Agent `glint todo report` 留下的 `reported` 标记改叫「Agent 说做完」（`MapPhase.reported`、`glint map` 输出、report 回复、双终端负责人提示词、秘书规则），免得和「待验收」状态重名；它仍留在原来的位置，要用户马上看。点「待验收」会清掉 `reported`。测试 `BacklogTests.testInboxPages…` / `testToAccept…` / `testMapShowsToAccept…`  
   - Windows 版的 `STATUSES` 不认识「待验收」，读到会当「待办」，没跟着改  
   - 右侧面板宽度可拖（`ContentView.SidePanelResizeHandle`，存 `glint.sidePanelWidth`，默认 560、300…900，双击复原；`SidePanel.effectiveWidth` 给终端至少留 420）；不到 520 宽时四象限改成单列可折叠  
   - 上游若改 `ContentView` 主布局、工具栏右侧按钮组或「显示」菜单：保留这三处挂点  

19. **右侧面板「文件夹」页（常用 + 最近）**  
   - `Glint/Workspace/FolderShelf.swift`：`FolderShelfData`（纯逻辑：常用的添加 / 拖动排序 / 改名，最近的学习与上限，过滤家目录、`~/.glint`、临时目录）、`FolderShelf`（存 `~/.glint/folders.json`，不放 UserDefaults：正式版和 Debug 共用、秘书也能读；第一次打开面板时用现有工作区（含归档）补种「最近」；XCTest 下改用临时目录）、`SidePanel` / `SidePanelTab`（右侧面板开关仍用 `glint.backlogPanelOpen`，页签存 `glint.sidePanelTab`）  
   - `Glint/Chrome/FoldersPanel.swift`：TUI 风格列表；每行直接给 `[跳到工作区]`（侧边栏已有该目录的工作区时）和 `[+ 新开]`，不用先点开；归档的工作区不算「已打开」也不会被恢复（归档 = 那件事做完了）；筛选框 ↑↓ / ↩ 跳转或新开 / ⌘↩ 总是新开（本地 NSEvent 监听，同命令面板）；从 Finder 拖文件夹进来加入常用；`SidePanelTabs` 同时挂在待办页标题  
   - `WorkspaceStore`：`shelfFolder(of:)`、`shelfWorkspaces(at:)`、`openShelfFolderInNewWorkspace`、`openShelfFolderInNewTab`、`focusCurrentTerminal`；「最近」的学习挂在 `selectWorkspace`（切走和切到的两边都记）、`archiveWorkspace`、`deleteWorkspace` 开头的 `noteShelfUse`  
   - 入口：工具栏文件夹按钮、`ShortcutID.favoriteFolders`（默认 ⌘⇧O）、「显示」菜单「常用文件夹」、命令面板同名条目、侧边栏卡片右键「加入常用 / 移出常用」。测试 `FolderShelfTests`  
   - 上游若改 `selectWorkspace` / 归档 / 关闭工作区、`ContentView` 右侧面板或工具栏按钮组：保留以上挂点  

20. **Windows 版子目录与它的 CI**  
   - `windows/` 整个目录、`.github/workflows/build-windows.yml`：上游没有，整段保留  
   - `.github/workflows/build-dmg.yml` 和 `ci.yml` 的 `paths-ignore: windows/**`：只改 Windows 代码时不跑 Mac 构建、不发 DMG。上游若改这两个工作流的触发条件：保留这几行  

21. **项目地图（规划用的独立窗口 + 给 Agent 的地图命令）**  
   - 用途：一个项目有哪些功能、每个功能做到什么程度、还差什么；新想法由秘书看着地图定位置、拆阶段，干活的 Agent 交接时自己更新。默认只显示待开发的，做完的收成一行  
   - 数据：一个项目一份 `~/.glint/projects/<名字>.md`（头部 `name` / `dirs`，正文顶格 `- ` 是板块、缩进 `- ` 是功能，行尾 `[已有]` / `[已砍]`；功能下面缩进的 `现状：` `代码：` `依赖：` 三行是给 AI 看的档案）。待办文件头部的 `node: 板块/功能` 把它挂到功能下，`after: 编号` 表示接着哪条做（一串 `after` 就是阶段一、二、三）；`reported` + 「## 阶段小结」是干活的 Agent 报告做完（地图显示待验收，只有用户能标完成）。不放 UserDefaults：秘书要读写，正式版和 Debug 版要一致。地图不存待办本身，也不存坐标  
   - `Glint/Workspace/ProjectMap.swift`：`MapDocument`（解析）、`MapProject.owns`（一个项目可以跨多个目录，兼容 `/System/Volumes/Data` 写法）、`MapTree`（挂载；没有 `node` 或指向不存在的功能进「未归类」；`after` 成环时丢掉后一条）、`MapPhase`（可开工 / 等 #N / 待审核 / 进行中 / 待验收…）、`ProjectMapStore`（窗口打开时每 2 秒按文件签名检查，读 `backlog/` 和 `done/`）；`Glint/Workspace/Backlog.swift` 的 `BacklogItem.node` / `after` / `feedback` / `reported` / `summary`、`BacklogDocument.replaceSummary`（小结插在交接提示词前面，提示词必须是最后一节）、`setStatus` 离开进行中时清掉 `reported`  
   - `Glint/Workspace/MapControl.swift`：`glint map`（把地图打印成文字；`--area` / `--feature` 给出现状、代码、依赖和每条待办的小结）和 `glint todo show / add / prompt / report / criteria / done`。纯文件操作，在控制连接自己的线程上跑。`todo add` 固定写「待审核」、校验 `--node`（板块或功能写错就拒绝并列出现有的，不让待办掉进未归类）、`--new-feature` 连功能一起写进项目文件、`--before` 插到链中间、提示词末尾加一行「【地图】」脚注让干活的 Agent 知道去看 `glint todo help`；`report` 不改状态。`Glint/Agent/ControlBridge.swift` 的 `map-show` / `todo-*`（都要 token，`mapControl` 可注入）；`CLI/main.swift` 的 `map` / `todo` 子命令和 `todoGuide`（`glint todo help`，干活 Agent 的交接规矩，改规矩改这里）  
   - 秘书：`AssistantWorkspace.rulesTemplate` 的「项目地图」一节（新想法 → 看地图 → 定位置、找能复用的、拆阶段 → 直接记成待审核）和权限模板里的 `Bash(glint map:*)` / `Bash(glint todo:*)` / `Edit(~/.glint/projects/**)`。已有的 `~/.glint/assistant/AGENTS.md` 不会被覆盖，改模板后要手工同步  
   - 地图和待办面板的分工：挂在地图上的待办（有 `node`）默认只在地图里，待办文件头有 `inbox: 时间` 才进面板（`BacklogItem.inPanel`，`BacklogBoard.lane` 按它过滤；进行中、待验收的总在面板里）。地图卡片「加入收件箱 / 移回地图」、面板右键「移回地图」（`BacklogStore.moveToInbox` / `moveToMap`，移回会清掉象限）、`glint todo add --inbox`；从地图开工时自动补 `inbox`。收件箱标题旁「地图里 N 条」打开地图  
   - 开工直接启动 Agent，四个按钮从左到右「MN 开工」「CX 开工」「CC 开工」「双终端开工」（`StartKind`，主按钮 `StartKind.primary`：`mode: pair` 的是双终端，其余是 CC）：`BacklogStore.start(agent:)` 把提示词写到 `~/.glint/backlog/prompts/<文件名>`，新工作区第一个窗格打 `命令 "$(cat 文件)"`（`MN 开工` 走 `agy` 的 `-i "$(cat 文件)"`，`BacklogStart.commandLine`，经 `controlCreateWorkspace(initialInput:)`），同时把提示词复制到剪贴板。命令在设置 → 秘书：「CC 开工运行的命令」（`glint.backlog.startCommand`，默认 `claude`）、「CX 开工运行的命令」（`glint.backlog.codexStartCommand`，默认 `codex`，`BacklogStart.launchCommand` 总会补 `--no-daemon`）、「MN 开工运行的命令」（`glint.backlog.agyStartCommand`，默认 `agy --dangerously-skip-permissions` 即 Turbo 模式，不接 CC Switch 中转站）；留空 = 只复制提示词。默认值不用 `cc` / `cx`：别人机器上 `cc` 是 C 编译器。待办面板和地图共用这一条  
   - 开工选模型：四个开工按钮（待办卡片、审核 / 新建弹窗、地图卡片）都是 `TUIStartButton`，直接点用默认模型，鼠标停 0.3 秒弹出模型列表（`StartModelMenu`）。列表是具体型号 + 说明（`StartModelOption`，JSON 存 `glint.backlog.claudeModelList` / `codexModelList` / `agyModelList`，默认存 `claudeDefaultModel` / `codexDefaultModel` / `agyDefaultModel`，空 = 不加 `--model`），设置 → 秘书在各开工命令下面逐行编辑（`StartModelListEditor`）。`BacklogStart.withModel` 往命令后加 `--model`（Claude Code、Codex 和 `agy` 都认这个写法），替换命令里已有的 `--model` / `-m`，带 `[]` 的名字加引号。双终端开工的列表分两列：左边选负责人（Claude），点右边的 Codex 型号开工；Codex 的型号写进 `runs/N.json` 的 `model`，`glint pair run` 每一轮（含 resume）都带 `--model`。选的模型经 `StartModels` 传到 `BacklogActions.requestStart` → `start` / `startPair`。已知限制：重启恢复窗格时不带 `--model`。测试 `PairStartTests.testPickedModelGoesIntoTheCommandAndThePairRunSpec`  
   - `Glint/Workspace/MapLayout.swift`：自动排版，单位是终端字符格。板块横排，板块内功能和待办竖着缩进往下排，一条链的各阶段按先后竖着排并带阶段号。`MapViewMode.planned`（默认）只排还有待办没做完的功能，链只要有一段没完就整条保留，其余功能折成一行「已有 N 项 ▸」，点开只列名字。功能不横排：真实项目有几十个功能，横排会变成二十屏宽的长条  
   - `Glint/Chrome/MapCanvasView.swift`：`MapRenderer`（纯绘制，可离屏渲染；方块上边框写下一步状态，可开工的用链接色）、`MapCanvasNSView`（平移、缩放、点击命中；缩放低于 `farScale` 时待办画成色块、只留名字）；`Glint/Chrome/MapWindow.swift`：`MapWindowController`（自管 NSWindow，同审阅窗）、顶栏（待开发 / 全部，存 `glint.map.view`）、待办卡片（按钮少用的靠左、常用的靠右、最右是主操作：左 `[放弃] [复制提示词]`，右按状态是 `[通过] [通过并开工]` / `[加入收件箱] [CX 开工] [CC 开工] [双终端开工]` / `[完成] [跳到工作区]` / `[打回] [完成]`；「打开文件」「在 Finder 中显示」收进标题行 `[···]`；交接提示词可直接改，停手 0.8 秒自动存，「【地图】」脚注不显示、保存时补回（`MapControl.splitFooter`）；全部走 `BacklogStore` 和 `BacklogActions`，和待办面板同一套；开工后 `WorkspaceStore.revealWorkspaceInMainWindow` 切回主窗口的终端）、功能卡片（现状、代码、依赖、`[+ 加一个阶段]` 直接写成「待办」，可「加上并开工」）  
   - 提示词补发（`WorkspaceStore.watchStartPrompt`，判断在 `StartPromptCheck`）：Agent 偶尔起来后输入框是空的（启动时的提示屏会吞掉第一条消息，2026-12-14 碰到过）。开工后 20 / 40 / 70 / 120 秒各看一次：Agent 进入过非空闲状态 = 收到了；Glint 认得的 Agent 停在空闲、用户没打过字，就把提示词贴进输入框回车，只补一次；一直没看到 Agent 就提示「提示词在剪贴板里」。没有 Agent 状态时绝不往里打字（可能还是 shell，提示词会被当命令执行）。挂点：`paneAgentState` 的 setter 调 `noteStartPromptTaken`  
   - 入口：`ContentView` 工具栏地图按钮、`GlintApp`「显示」菜单「Project Map」、`CommandPalette` 同名条目、`ShortcutID.projectMap`（默认 ⌘⇧M）。测试 `ProjectMapTests`（带 `TEST_RUNNER_GLINT_MAP_SNAPSHOT=路径前缀` 跑时会把真实地图和窗口渲染成 PNG）、`MapControlTests`、`ControlBridgeIntegrationTests.testCLIReadsTheMapAndAddsAStage`  
   - 双终端开工（确定性待办，用户不盯：右边 Claude 指挥 Codex 做完、验收、提交）：待办文件头 `mode: pair`（`BacklogItem.isPair`，秘书用 `glint todo add --pair` 记，地图卡片「确定性任务」开关 = `BacklogStore.setPair`，进行中不能改）。`BacklogStore.startPair` 和开工一样建工作区、标进行中、补 `inbox`、占名额，并补写 `mode: pair`；`WorkspaceStore.controlCreatePairWorkspace` 左右分屏：左 `PairStart.logPane`（0）默认显示 Codex 工作面板，查看完整日志时跑 `tail -F`，右 `reviewerPane`（1，拿键盘）跑「CC 开工运行的命令」（留空时用 `claude`），提示词放在命令和 `--disallowedTools Edit Write NotebookEdit` 之间（这个参数吃任意多个值，放后面会把提示词吞掉）。提示词由 `PairStart.reviewerPrompt` 生成，写到 `backlog/prompts/<文件名>-reviewer.md`：看任务（不清楚先派 Codex 只调查、不改代码）→ 定验收标准 → 派活（构建、测试、发包等耗时的活交给 Codex，它在答复里报结果）→ 自己跑 diff / 构建 / 测试验收（先看 `--stat`，输出只留结尾和报错行，省 Claude 额度）→ 不合格发回返工 → 合格按项目的提交规范只提交这条任务的文件（不推送）→ report → 重写下一阶段提示词 → `todo done`；三轮不过或要用户拿主意就停在待验收
   - Codex 怎么跑：`glint pair run N --file 任务.md`（`CLI/main.swift` 的 `PairRunCommand`，不走 socket）。Claude 用 Bash 后台跑，跑完收到通知，不用 Glint 往窗格里打字。它在项目目录跑 `codex exec --dangerously-bypass-approvals-and-sandbox`（没人批准，只能跳过），任务从 stdin 给，输出追加到 `~/.glint/backlog/runs/N.log`，结束打印最终答复（`-o N.last.md`）；第一轮从 `thread.started.thread_id` 存 `N.session`，以后各轮 `codex exec resume <id>`，Codex 记得前文；`N.lock` 用 flock 防同一条并发跑；子进程去掉 `GLINT_PANE_ID` / `GLINT_AGENT_SOCK` / `GLINT_PANE_FILE`，否则 Codex 的 hook 会把状态报到 Claude 的窗格上。`N.json`（项目目录）由 App 在开工时写（`PairRun.prepare`，新开工清掉旧会话，重新打开工作区接着用），文件名两边要一致
   - 左侧 Codex 状态面板：首轮和 resume 都保留 `--json` 和 `-o`。`CLI/PairRunRecorder.swift` 并发排空 stdout、静默时约 5 秒心跳，`Shared/PairRunStream.swift` 把 JSONL 写成人能读的 `N.log`（未知行保留），`Shared/PairRunStatus.swift` 原子更新 `N.status.json`，不要把事件流混进 Claude 读的最终答复。新开工重置为等派活，重开、解除搁置和重启按 `PairRun` / `PairRegistry` 恢复左窗格绑定。`Glint/Pane/PairRunPane.swift` 复用待办 `TUIStyle`，无状态文件时退回原日志；命令耗时和无进展时间分开判，心跳过期核实 PID，单条命令失败不能判整轮失败。同步时保留两个 target 共用的解析和判定、`GlintTests/Fixtures/PairRun.jsonl` 及 `PairRunStatusTests`（`TEST_RUNNER_GLINT_PAIR_SNAPSHOT` 指定截图前缀）。
   - 之前的做法（2026-12-13，已推翻）：左右各开一个交互界面，Claude 用 `glint pane send` 往 Codex 窗格打字、Glint 在 Codex 停下时往 Claude 窗格打通知。实际跑起来 Codex 启动先自我更新退出、交互界面会停下等批准，全要人盯。不要退回这条路  
   - `hibernateIdleAgentIfEligible` 跳过双终端的工作区（`PairRegistry`：从待办目录读 `mode: pair` + 进行中 + `workspace`，缓存 5 秒，开工 / 关闭时 `invalidate`）：Claude 等 Codex 时是空闲的，被休眠就收不到后台任务的完成通知  
   - 权限：`glint todo done N`（`MapControl.closeAsReviewer`）只对 `mode: pair`、进行中、已经 `report` 过的待办有效，其余一律拒绝；标完成写 `closed_by: claude` 并移到 `done/`，回顾页显示「Claude 验收」（`RecapEntry.closedBy`）。`glint todo criteria N` 写「## 验收标准」（`BacklogDocument.replaceSection`，和阶段小结一样插在交接提示词前面），地图卡片显示这一节。用户手动标完成的规矩不变；`todo done` 只靠规矩约束只给双终端的负责人用（命令分不出是谁调的）  
   - 已知限制：重启恢复时右边的 Claude 不会带回 `--disallowedTools`（`launchFlagSpecs` 只记权限类参数）；Glint 退出或 Claude 被关掉时，正在跑的 `glint pair run` 和 Codex 跟着结束，重开后 Claude 要重新派这一轮（会话会接上）。测试 `PairStartTests`、`MapControlTests.testTodoDoneOnly…` / `testCriteriaSit…` / `testAddCanMark…`  
   - 上游若改 `BacklogDocument.item` / `setStatus`、ControlBridge 命令表、CLI 参数解析、秘书规则模板、工具栏按钮组、「显示」菜单或给 `ShortcutID` 加默认键：保留以上挂点，默认键不得与 ⌘⇧M 冲突；上游若改 `paneAgentState` 的存取或休眠条件：保留提示词补发和双终端不休眠这两处挂点  

22. **Ghostty 引擎 fork 与 GhosttyKit 发包仓库**
   - `.gitmodules`：`ghostty/` 指向 `dev-longshun/ghostty` 的 `glint-dev` 分支，从 `chenbstack/ghostty` fork。
   - `ghostty/src/config/string.zig`：`parse` 把 `\xNN` 还原为原始字节，修复 `initial_input` 中文乱码。
   - `scripts/publish-ghosttykit.sh` 默认把新包发到 `dev-longshun/glint`，仓库名写入 `scripts/ghosttykit-checksums.txt` 第 4 列。没有第 4 列时，`scripts/setup-ghosttykit.sh` 默认从 `chenbstack/glint` 下载。两个脚本都优先用 `GHOSTTYKIT_RELEASE_REPO`。
   - 上游若改 `.gitmodules`，保留我们的 URL。上游若改子模块指针，先把 `chenbstack/ghostty` 的新提交合进我们 fork 的 `glint-dev`，保留 `string.zig` 修复，再用 `scripts/build-ghosttykit.sh` 和 `scripts/publish-ghosttykit.sh` 自行构建发包。
   - 更换子模块指针时同步更新 `GhosttyResources/.ghostty-sha`，CI 的 `scripts/verify-ghostty-resources.sh` 会核对两者。子模块的 `terminfo` 或 `shell-integration` 有变化时还要重新拷贝资源；只改引擎代码时只更新标记。


23. **按任务绑定 CC Switch 中转站（#207）**
   - `AssistantSettings.StartProviderSettings` 在各自开工模型旁配置「可选中转站」和「默认中转站」；`StartProviderPreferences` 的 UserDefaults 仅存 ID/显示名称。菜单只列勾选项并预选默认，普通点击、双终端、审核与地图入口共用默认解析；显式「沿用当前配置」可覆盖设置默认。删除项保留名称并提示失效、读取失败启动报错；未安装/数据库不存在时提示并仅提供当前配置，不清除已保存偏好。默认沿用当前配置时命令/环境不变。
   - `Shared/CCSwitchProviders.swift` 只读 `~/.cc-switch/cc-switch.db`；App 菜单只读对应 app_type 的 ID/名称，CLI 解析 JSON / 内嵌 TOML（固定版本 TOMLDecoder）。禁止调用全局切换、写 CC Switch 或 Claude/Codex 全局配置。
   - `BacklogPanel.StartModelMenu` 和 `Backlog.StartModels` 透传 Claude / Codex 各自选择，审核、地图入口复用。默认「沿用当前配置」不加任何 provider 参数或环境；选中时模型优先级为显式选择 → provider 默认 → 原开工默认。
   - `Pane.taskProvider` 持久化 ID、地址、模型映射、请求头名称等非敏感快照；`agentResumeCommand` / `restoreCommand` 共用于重启和休眠唤醒。`PairRun` 的 `N.json` 保存 Codex 绑定，`CLI/main.swift` 首轮及 resume 都使用它；左窗格仍只展示输出。
   - `CLI/ProviderCommand.swift` 启动时读取凭据；Claude 使用无密钥 `--settings` 和 `glint provider key` 管道，覆盖旧认证 env；Codex 用独立 provider 名、`-c` 和 env_key / env_http_headers。key / 敏感请求头不得进入 argv、持久化、日志或临时文件；`provider dry-run` 只显示参数与打码环境。支持直接 CLI、嵌套/自引用 zsh alias、command/builtin/noglob/nocorrect 前缀及以 "$@" 转发参数的单命令函数；只解析、不 eval 或调用函数体，复杂 shell 包装拒绝执行。解析通过 posix_spawn 的独立 helper 执行 setsid 后启动 zsh，三个标准流不接 tty，10 秒超时杀进程组并回收，避免交互式 zsh 被 SIGTTIN/SIGTTOU 暂停。主启动器保持原会话/前台进程组及 tty，最终 execve 到 Agent。`scripts/test-cli.py` 使用 forkpty 覆盖别名、函数、超时清理和 Agent 的 tty 输入。
   - 保留 Codex `CODEX_HOME`、交互式 `--no-daemon`、pair 子进程清除 GLINT_PANE_ID / GLINT_AGENT_SOCK / GLINT_PANE_FILE；provider 删除、配置坏掉、端点或请求头结构变更时停止，不能回退默认站点。普通终端与秘书工作区不参与。
   - 同步上游时保留两个 target 共用的启动/解析代码、Pane 可选字段和默认分支；测试 `TaskProviderTests` 使用临时 SQLite，不读取真实中转站凭据。

24. **开机自启时 Agent 状态通道建不出来（#253）**
   - 现象：Glint 由 launchd 启动（开机自启 / Dock / Finder）时文件数软上限是 256，`ghostty_init` 之后才调高。仓库工作区一多，`WorkspaceStore.init` 先建的 Git 监视器把句柄用完，`AgentBridge` 的 socket 建不出来（EMFILE）。窗格照样拿到 `$GLINT_AGENT_SOCK`，hook 脚本见 socket 不存在就静默退出，侧栏所有工作区都没有状态。从终端启动时上限高，复现不了。
   - `Glint/Git/GitRepositoryWatcher.swift`：`streamFlags` 去掉 `kFSEventStreamCreateFlagWatchRoot`。这个选项给每个被监视路径的每一级上层目录各占一个 fd，实测每个仓库约 20 个。回调不看事件类型，去掉后只少了「仓库目录本身被移走」这一条，由定时刷新 Git 兜底。上游若改监视器，不要把 WatchRoot 加回来。
   - `WorkspaceStore.init`：`AgentBridge.shared.start()` 放在 `syncGitWatchers()` 之前。
   - `Glint/Agent/AgentBridge.swift`：`start()` 先定下路径（按 pid 区分），绑定失败每 3 秒重试同一路径，最多 20 次，已经开着的窗格会自己恢复。`init(runDirectory:retryDelay:maxRetries:makeListeningSocket:)` 和 `stop()` 是给测试用的。
   - 不在启动时自己调高 `RLIMIT_NOFILE`：Ghostty 会把调高后的值当原始值，所有终端子进程都会继承调高后的上限，改变终端里程序的运行环境。
   - 测试：`GitRepositoryWatcherTests.testWatcherDoesNotHoldAncestorDirectoryDescriptors`、`AgentHookRoutingTests.testBridgeRetriesSamePathAfterFailedBind` / `testBridgeStopsRetryingAfterLimit`。

25. **顶栏 Git 弹窗一键提交 / 提交并推送（#270、#273）**
   - 入口只保留 `GitStatusPopover` 里的「提交」「提交并推送」（无改动只有待推送时显示「推送」），运行时在弹窗内显示状态和取消按钮；移除顶栏独立提交按钮。设置在 `QuickCommitSettings.swift` 的 `QuickCommitCard`：模型默认 `haiku`，CC Switch 中转站默认 Claude 订阅，可选主备站，偏好只存 ID 和名称。
   - 执行：`Glint/Git/QuickCommitController.swift` 在后台起 `glint commit`（`CLI/CommitCommand.swift`），不往 Agent 会话输入任何东西。每次只读 `~/.claude/settings.json` 中 cc-line 写入的代理环境变量，并确认代理配置完整、本机代理端口可连接；配置无效或线路中断时停止，不直连。代理环境仅注入本次 CLI / Claude 子进程，不写任何 Claude 配置。CLI 跑 `claude -p --model <m> --effort low --setting-sources "" --settings <deny + 中转站> --strict-mcp-config --tools Bash --permission-mode bypassPermissions --no-session-persistence --output-format json`，结果取最后一个 `OK …` / `SKIP …` 行。
   - 为什么这样写（2026-12-15 用 15 个真实场景验证过，3～9 秒一次）：
     - `--setting-sources ""`：不加载用户 settings，Glint 装在 `~/.claude/settings.json` 的 hooks 不触发，侧栏不会把这个后台进程当成 Agent。不能换成 `--bare`，它不读 OAuth，用不了订阅。
     - 权限用 bypass + deny 列表（`QuickCommitSettingsJSON.deny`：reset、强推、clean、checkout、restore、rebase、stash、branch -D、amend、rm 等），不用 allowedTools 白名单：Haiku 爱写 `cd x && git … @{u}`，白名单会全拒。
     - 单工作区时提示词要求「所有改动合成一个提交，不要拆分」：允许它自己拆会把同一功能的代码和文档拆开。同一仓库被多个工作区在改时按工作区各一个提交：`QuickCommitAnalysis` 用各窗格 `sessionIds` 找 Claude / Codex 会话记录，看改动文件的相对路径出现在哪个会话里（会话里多数编辑走 Bash / exec_command，只看 Edit/Write 不够），只有别的工作区确有线索才分组，并在确认框提醒。
     - 收集 diff 不得改 index：未跟踪文件用 `git diff --no-index /dev/null <file>`，不能用 `git add -N` + `git reset`（会冲掉用户已暂存的内容）。上限 60000 字节。
     - Agent 正在工作（`WorkspaceStore.isBusyStatus`）时先弹确认。
   - 提交规范优先读被提交仓库的 `.claude/skills/protocol-dev/references/commit-guide.md`，没有就用内置副本（模板仓库原文）。
   - 中转站：`TaskProviderLaunch.claudeConfiguration` 是从 `prepare` 的 Claude 分支抽出来的，开工和一键提交共用，凭据仍只走 `glint provider key` 管道。`ProviderCommand.resolve` 改为 internal 供 `commit` 找 `claude`。单次最长 45 秒；取消或超时会结束整个子进程树，且不再自动重试，避免提交结果不明时执行第二次。
   - 测试：`QuickCommitTests`、`scripts/test-cli.py` 的 `CommitCommandTests`（假 claude 真提交、代理失效阻断、dry-run 不漏 key、首选失败换备用、取消与超时）。同步上游时只保留 Git 弹窗入口。

26. **历史任务页（右侧面板第四个页签）**
   - `Glint/Chrome/HistoryPanel.swift`：列出 `done/` 里最近 60 个「完成」的任务（`BacklogStore.recentlyDone`），点一下：工作区还开着就跳过去，否则按任务文件里存的会话在新工作区恢复（`WorkspaceStore.reopenClosedBacklog`）。`SidePanelTab.history`、`SidePanelTabs`、`ContentView` 的 switch 要保留。
   - 「完成」「完成并关闭」和双终端 `glint todo done` 都保存 `BacklogResume`（优先 Claude），Agent 先退回 shell 或工作区先删除时也留一份，重新开工清除旧记录。「完成并关闭」与搁置共用 `captureBacklogSessions`，无法确认正在运行的 Agent 会话时不销毁工作区。
   - `resume_provider` 与 `Pane.taskProvider` 共用不含凭据的快照。历史恢复复用精确会话命令，保留 `CODEX_HOME`、启动参数和中转站，不把文件里的内容当 shell 行执行。
   - `BacklogHistory` 在后台只读补查旧任务。优先用归档工作区，缺 ID 时只接受项目路径、开工时间和首条提示词唯一匹配的本机会话；旧 Codex 的 `glint_task_*` 按 CC Switch ID 生成的名称匹配，不切到默认站点。测试：`BacklogResumeTests`、`MapControlTests`。

27. **待办搁置时恢复 Agent 会话（#265）**
   - `Glint/Workspace/WorkspaceStore.swift`：启动命令未确认前，短暂的 shell 前台状态不得清除已存 Agent/session ID；搁置前检查每个存活 surface，无法精确恢复的 Agent 窗格阻止搁置并保留进程。
   - `Glint/Pane/GhosttySurfaceView.swift`：从 Codex 当前 PID 写入的 rollout 文件、Claude PID 对应 session 元数据读取确切 session ID，不用 cwd 下最近会话猜测。
   - `Glint/Agent/PaneAgentState.swift`：从当前 Codex `CODEX_HOME/shell_snapshots` 按精确 `GLINT_PANE_ID` 找回冷启动时遗失的线程 ID；多个 ID 冲突时拒绝猜测。
   - 测试：`BacklogTests`、`PaneAgentKindTests`。
