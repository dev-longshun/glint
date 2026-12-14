# 任务档案：Telegram 远程确认

> 状态：已完成｜分支：`feat/telegram-confirm`（阶段 1 开工时从 main 切出）｜创建：2026-10-20｜更新：2026-10-20

## 0. 新会话启动指令（AI 必读）
1. 读 `@AGENTS.md` 开发协议
2. 读本档案全文
3. 阶段 1 已完成；阶段 2、3 已取消（用户只要人工判断）。有新需求另行给方案、等授权

## 1. 目标与验收标准
- 目标：Claude 在 Glint 分屏里停下等确认时，把它最后那段话推到用户的 Telegram 机器人；用户在手机上点「✅ 执行（按推荐）」就替他打「执行」，回复消息就把文字原样发到那个分屏
- 验收（阶段 1）：用 Debug 版实测两轮——① Claude 停下 → 手机收到 → 点执行 → Claude 继续；② 回复一段补充 → 原样打进分屏并回车。再加一轮：电脑上先回了，手机上再点按钮应显示「已过期」且不打字

## 2. 分阶段计划
- [x] 阶段1 TG 推送 + 两个按钮 + 回复转发：只做 Claude — 完成（commit `1ca7ce3`）
- [ ] ~~阶段2 TG 消息里附 Haiku 建议（如「Haiku：可以直接执行（82 分）」「建议看一眼：方案里有它自己假设的前提」）：判官脚本与规则在私有项目 `00_use/auto-approve`，Glint 只调用设置里配置的命令~~ — 已取消（2026-10-20，用户只要人工判断）
- [ ] ~~阶段3（可选）把握最大的约 8% 直接自动执行，TG 发通知并带「停下」按钮（等于在该分屏按 Esc）~~ — 已取消（同上）

## 3. 架构与上下文

### 用户看到的行为（阶段 1）
- TG 消息：开头「项目名 · 分屏名」，下面是 Claude 最后那段话，太长就截掉开头、保留结尾，必须在 Telegram 4096 字符上限以内；两个按钮：左「✏️ 补充信息」，右「✅ 执行（按推荐）」
- 点「执行」：在该分屏打 `执行` 并回车；TG 消息保留原文，只在末尾加一行「✅ 已执行 · HH:mm」，按钮去掉
- 补充：点「补充信息」，或直接回复那条 TG 消息，用户写的文字原样打进该分屏并回车
- 默认只在用户没看着该分屏时推（Glint 不在前台，或分屏不在屏幕上；和提示音同一套判断 `isPaneVisible` + `NSApp.isActive`），设置里可改成每次都推
- 过期保护：该分屏在推送之后又有新一轮（UserPromptSubmit / PreToolUse 等让状态变忙的事件），或者用户已在电脑上回复，TG 按钮作废，显示「已过期」，不打字；分屏正忙时也不打

### 关键文件
- `Glint/Agent/AgentHookInstaller.swift:365` `scriptBody` — Claude 钩子上报脚本。现在只转发 session / cwd，Codex 的 PermissionRequest 额外转发 transcript（`:464-473` 的 `APPROVAL_META` 写法可照搬）。要给 Claude 的 `Stop` 加转发 `last_assistant_message`（base64，限长，比如 16KB）。Claude Stop 钩子 stdin 里本来就有这个字段，实测过
- `Glint/Agent/AgentBridge.swift:172` / `:185` `decodeHookLine` — 解码 `*_b64` 字段，照 `transcript_b64` 的写法加一个
- `Glint/Workspace/WorkspaceStore.swift:2517` `handleAgentEvent` — 收到 Stop（约 `:2602`）时交给 ConfirmationRelay
- `Glint/Workspace/WorkspaceStore.swift:3255` `controlSendText(pane:text:enter:)` — 往分屏打字，直接复用，不用打开外部控制 socket
- `Glint/Workspace/WorkspaceStore.swift:2846` `isPaneVisible` — 判断用户是否正看着
- `Glint/Workspace/WorkspaceStore.swift:1424` 附近 — 现有设置项写法（`@Published` + UserDefaults）
- `Glint/Chrome/SettingsView.swift:241` `SettingsCard` — 设置卡片写法
- `Glint/Agent/ControlBridge.swift` — 外部控制 socket，供参考；本功能不依赖它

### 计划新增 / 修改（阶段 1）
新增：
- `Glint/Agent/TelegramBridge.swift`：长轮询 `getUpdates`、`sendMessage` 带 inline keyboard、`editMessageText`、`answerCallbackQuery`；只认绑定的 chat id
  - 构建登记：在 `Glint/` 目录树内由 `project.yml` 收录；改完执行 `xcodegen generate`，`postGenCommand` 会跑 `fix-appicon-pbxproj.py`，再核 `Glint.xcodeproj` 的 diff
- `Glint/Agent/ConfirmationRelay.swift`：决定哪次停下要推；维护「TG 消息 id → 分屏 key + 轮次」；判断过期；发送前打码、截断
  - 构建登记：同上
- `GlintTests/ConfirmationRelayTests.swift`：过期判断、打码、截断、回复路由
  - 构建登记：加入 GlintTests target

修改：
- `Glint/Agent/AgentHookInstaller.swift`、`Glint/Agent/AgentBridge.swift`：同上
- `Glint/Workspace/WorkspaceStore.swift`：接 ConfirmationRelay；新增设置项（总开关、仅离开时推送）
- `Glint/Chrome/SettingsView.swift`：「Telegram 远程确认」卡片，放 Bot Token、绑定状态、开关、「发一条测试消息」
- `Glint/Resources/Localizable.xcstrings`：所有新文案补 en + zh-Hans
- `AGENTS.md`：「已确认的二开改动」清单加一项，写清文件和要保留的行为
- `GlintTests/AgentHookRoutingTests.swift` 或对应安装器测试：覆盖 Stop 新字段

### 技术决策
- 用**新建的专用机器人**，不和 ttsCopy 共用：ttsCopy 正在本机用 getUpdates 长轮询，两边会互相顶掉（409 Conflict），用户回给 Claude 的话还会被 ttsCopy 复制进剪贴板
- Bot Token 存系统钥匙串，不进 UserDefaults；由用户在设置里自己填，不经过 AI
- 绑定：用户给机器人发 `/start`，Glint 记下这个 chat id，之后只认它，其他人发来的一律忽略
- callback_data 有 64 字节上限，只放短 id，映射关系存在内存里；Glint 重启后旧按钮一律按过期处理
- 发出前打码：移植 `00_use/auto-approve/scripts/common.py` 的规则（密钥前缀、`账号----密码` 整行、Bearer、`password=`、邮箱、IP、高熵长串），只移植通用正则，私有规则不进本仓库
- 网络：本机 Telegram 走系统代理即可，ttsCopy 已经在这台机器上跑通；URLSession 默认跟随系统代理
- 先只做 Claude；Codex / Grok 以后再接（它们的停下事件有，但「最后一段话」的取法不同）
- 本仓库是公开仓库：只放通用功能，不放用户会话内容、规则和样本

### 参考
- 私有判官项目：`/Users/longshun/Desktop/Program/00_use/auto-approve`（回测结论见它的 `docs/task-dossier.md`、`reports/backtest-summary.md`）（已删除，2026-10-20）
- 回测要点：用户原样同意只占 36%，同意但改了东西占 29%。Haiku 当判官，安全放行线约在全部确认的 8%（检验集前 40 条），再放宽就会放过真正的「理解错了」
- Claude Stop 钩子实测：stdin 字段有 `last_assistant_message`、`transcript_path`、`stop_hook_active`、`session_id`、`cwd` 等

### 协议提醒
- macOS 14.0 底线；新 API 要 `#available` 并给降级
- 可见文案全部本地化（en + zh-Hans），helper 形参用 `LocalizedStringKey`
- 删除用 `trash`
- 构建验证用 Debug（bundle id `app.glint.Glint.dev`，设置和数据目录独立，不影响用户正在用的正式版）
- 生成 commit 信息前先读 `.claude/skills/protocol-dev/references/commit-guide.md`；commit 信息先给用户审，不加 Co-Authored-By；只 commit 不 push，push main 会触发打包发版
- 工作区原有未提交改动（`.claude/skills/protocol-dev/SKILL.md`、`SETUP.md`、`docs/tasks/`）不动，也不带进提交

## 4. 进度台账（每次会话末追加，倒序）
### 2026-10-20（会话2，在 00_use 层开的会话）
- 做了：阶段 1 全部实现；Debug 真机三轮验收通过（点执行 / 回复补充 / 先在电脑上回再点按钮显示已过期）；按用户要求把「执行」换到右边；按用户要求删除 auto-approve
- commit：`1ca7ce3` feat(agent): ✨ 新增 Telegram 远程确认，Claude 停下时可在手机上执行或补充信息（在 `feat/telegram-confirm`，未合并 main、未 push）
- 与计划的出入：设置项放在 `TelegramBridge`，设置卡片单独成 `Glint/Chrome/TelegramConfirmSettings.swift`，`SettingsView` 只挂一行，减少和上游的冲突；多一个设置「✅ 按钮打的字」（默认「执行」）；有待回复推送的分屏不休眠，12 小时后作废
- 下一步：无。要上线时由用户决定把分支合进 main 再 push（push main 会触发打包发版）
- 遗留/坑：按钮换位后还没在手机上复看；`~/.glint/hooks/glint-report.sh` 两个版本共用，旧正式版启动会写回旧脚本，发版后自然消失；`WebRemoteProtocolTests.testWebRemoteWakeSnapshotsPendingHistoryAtBrowserSize` 在 main 上本来就失败，和本任务无关
- 上线：用户授权后把 `feat/telegram-confirm` 快进合入 main 并 push，发布 `0.1.27-dev.23`；随后合并上游 4 个提交（同步到 v0.1.28-beta.8，无冲突，commit `1e20730`），push 发布 `0.1.27-dev.24`。测试版的 TG 开关已关，免得和正式版抢同一个机器人；正式版要用户自己填 Token 并重新发 `/start`。上面那个 WebRemote 测试在 GitHub CI 上能过，只在本机失败

### 2026-10-20（会话1，在 00_use 层开的会话）
- 做了：在 `00_use/auto-approve` 做完历史回测，确定改走「TG 远程确认 + Haiku 辅助」路线；方案已经用户确认（「执行」），换新会话开工
- commit：无（Glint 未改代码）
- 下一步：切 `feat/telegram-confirm` 分支 → 读 workflow-guide、platform-compat-guide、localization-guide → 从 `AgentHookInstaller.swift:365` 给 Claude Stop 加 `last_assistant_message` 转发开始
- 遗留/坑：需要用户在 BotFather 新建机器人并在 Debug 版设置里填 Token，联调时再要，不用提前等

## 5. 决策与坑记录
- 2026-10-20：放弃「判官全自动」作为主路线，原因是判官安全放行最多约 8%；改成手机一键确认，判官退为辅助
- 2026-10-20：不往终端里替用户打字的顾虑（用户正在打字时会混进去）在这个场景不成立：只在用户没看着分屏时推送，并且分屏忙或已过期就不打
- 2026-10-20：取消阶段 2、3，只保留人工确认。回测里原样同意不到四成、近三成同意时附带修改，让模型代批不划算；私有判官项目 auto-approve 随之删除
- 2026-10-20：按钮左「补充信息」右「执行」，执行放右边，拇指好按
