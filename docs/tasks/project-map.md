# 任务档案：项目地图（archify）

> 状态：进行中（阶段 2～4、6、7 代码完成、测试通过；阶段 7 双终端开工 12-14 重做成全自动，未提交，待用户验收）｜分支：`main`｜创建：2026-12-12｜更新：2026-12-14

## 0. 新会话启动指令（AI 必读）
1. 读 `@AGENTS.md` 开发协议（二开清单第 21 条是本功能）
2. 读本档案全文
3. 核对当前阶段、上次停点和下一步，按 `protocol-dev` 续接。

## 1. 目标与验收标准
- 目标：地图是规划用的，不是历史账本。用户有新想法时，AI 看得到项目已经做了什么，告诉他该插在哪、能复用什么、分几个阶段；地图默认只显示还没做的；开发过程中各阶段的状态和交接提示词由干活的 Agent 实时更新。来源是待办 #162。
- 验收：
  1. 对秘书说一个我爱德语的新想法 → 它不读代码，只看地图，就给出「放在哪 / 用到已有的 / 分几步」，并记成挂在地图上的待审核待办
  2. 打开地图，默认只看到待开发的功能和各阶段，一眼看出哪条可开工、哪条在等前一步
  3. 一个阶段做完，干活的 Agent 写小结、更新下一阶段的提示词，地图马上显示「待验收」；用户点完成后下一阶段变成「可开工」

## 2. 分阶段计划
- [x] 阶段1 地图能打开看（历史账本版）— 用户验收时否掉：满屏做完的方块，没有规划价值。画布、数据读取留用
- [ ] 阶段2 档案加厚 + 秘书会定位置和拆阶段 — 代码完成，待验收
  - 验收方式：正式版更新后，对秘书说一个我爱德语的想法，看回复和记下的待办
- [ ] 阶段3 干活的 Agent 能更新地图（`glint map` / `glint todo`）— 代码完成，待验收
  - 验收方式：开工 #165，看它交接时有没有写小结、更新 #166 的提示词
- [ ] 阶段4 地图显示改成待开发优先 — 代码完成，待验收
  - 验收方式：Debug 版 ⌘⇧M，默认「待开发」；点「已有 N 项 ▸」展开；点待办卡片上的通过 / 开工 / 完成；点功能卡片看现状并「+ 加一个阶段」
- [ ] 阶段5 给别的项目开地图：新建项目、让 Agent 扫代码起草档案 — 试用后再定做不做
- [ ] 阶段6 地图和主窗口联动 — 代码完成，待验收
  - 挂地图的阶段默认不进待办面板，「加入收件箱」后才进；卡片按钮少用的靠左、常用的靠右；开工直接带提示词启动 Agent 并切到主窗口终端；进行中可「跳到工作区」；提示词在卡片里直接改
  - 验收方式：Debug 版 ⌘⇧M 点 #165 走一遍；面板收件箱标题旁「地图里 N 条」；设置 → 秘书「开工时运行的命令」改成 cc 后开工一条看终端
- [ ] 阶段7 确定性任务的双终端开工（Codex 执行 + Claude 验收）— 代码完成，待验收（待办 #168）
  - 验收方式：正式版更新后，在地图上给一条确定性的阶段勾上「确定性任务」，点「双终端开工」：左边 Codex、右边 Claude；Claude 写验收标准、派活；Codex 停下后右边出现「【执行者停下了】」；验收通过后 Claude 标完成，回顾页显示「Claude 验收」，下一阶段变成可开工

## 3. 架构与上下文
- 关键文件：
  - `Glint/Workspace/ProjectMap.swift` — 项目文件解析、待办挂载、`MapPhase`、`ProjectMapStore`
  - `Glint/Workspace/MapControl.swift` — `glint map` / `glint todo` 的全部逻辑（纯文件操作）
  - `Glint/Workspace/MapLayout.swift` — 自动排版（字符格单位，纯逻辑），`MapViewMode`
  - `Glint/Chrome/MapCanvasView.swift` — 绘制、平移缩放、点击命中
  - `Glint/Chrome/MapWindow.swift` — 窗口、顶栏、图例、卡片和卡片上的动作
  - `CLI/main.swift` — `map` / `todo` 子命令，`todoGuide`（`glint todo help`）
  - `Glint/Agent/AssistantWorkspace.swift` — 秘书规则模板的「项目地图」一节和权限
  - `GlintTests/ProjectMapTests.swift`、`MapControlTests.swift` — 前者含两个默认跳过的渲染自测
  - `~/.glint/projects/woaideyu.md` — 我爱德语档案（8 板块 70 功能，每个功能有现状 / 代码 / 依赖）
  - `~/.glint/assistant/AGENTS.md` — 秘书实际在用的规则（模板不会覆盖它，两边要手工同步）
- 技术决策：
  - 一个阶段就是一条待办，阶段之间用 `after` 连。不另造「阶段」概念：待办本来就有状态、提示词、开工按钮
  - 地图是待办文件的另一种看法：只在待办文件加 `node` / `after` / `reported` 几行和「## 阶段小结」一节，不另存待办、不存坐标
  - Glint 不带 AI。定位置、拆阶段由秘书做（规则），保持地图准确由干活的 Agent 做（`glint todo help` 里的规矩 + 提示词末尾的「【地图】」脚注）
  - Agent 不直接改文件头，走 `glint todo`：命令校验板块和功能，写错就拒绝并列出现有的
  - 只有用户能标完成。Agent 的 `report` 只写小结和 `reported`，地图显示「待验收」
  - 新想法直接记成「待审核」，不先在对话里问一轮：审核这一步本来就是拍板
  - 默认视图只排有未完成待办的功能；一条链只要有一段没做完就整条保留（做完的阶段说明做到哪了）
  - 层级固定：项目 → 板块 → 功能 → 待办。板块横排、板块内竖排
  - 独立窗口照审阅窗的做法；和待办面板并存
- 参考：`Glint/Review/ReviewWindow.swift:1543`（自管窗口）、`Glint/Chrome/BacklogPanel.swift:468`（TUI 字体和配色）、`Glint/Chrome/BacklogPanel.swift:690`（`BacklogActions`）

## 4. 进度台账（每次会话末追加，倒序）
### 2026-12-14（会话2 续，三个开工按钮 + 双终端开工重做）
- 起因：用户实际点了双终端开工（#169）：左边 Codex 启动先自我更新然后退出，右边 Claude 输入框是空的，什么都没跑起来，全要人手动。用户要的是「不用我盯：Claude 定任务、指挥 Codex 做、验收、没问题就提交」。同时普通开工也出现过 Agent 起来没收到提示词
- 做了：
  - 三个开工按钮：`[CX 开工] [CC 开工] [双终端开工]`（`StartKind`；pair 的主按钮是双终端，其余 CC）。设置 → 秘书两条命令：CC（`glint.backlog.startCommand`）、CX（`glint.backlog.codexStartCommand`，自动补 `--no-daemon`）；用户本机设成 `cc` / `cx`（正式版和 Debug 都设了），代码默认值仍是 `claude` / `codex`
  - 开工时提示词总是同时复制到剪贴板；`WorkspaceStore.watchStartPrompt` 在 20～120 秒内发现 Agent 停在空闲没收到提示词就补贴一次
  - 双终端开工改成全自动：右边 Claude 用 `glint pair run N`（新 CLI 命令，后台跑 `codex exec` 跳过批准，第二轮起 `resume` 同一会话）派活，自己验收，合格就提交（不推送）+ report + todo done；左边只 `tail -F` 显示 Codex 的输出。删掉了往窗格打「【执行者停下了】」的通知和「双终端开工的执行者」设置
  - 秘书规则模板和 `~/.glint/assistant/AGENTS.md` 里 `--pair` 的说明同步改了
- 验证：全量 649 个测试通过（2 个照常跳过）；`glint pair run` 用真实 Codex 跑过两轮（第二轮记得第一轮的内容）、并发拒绝、参数错误都手跑过
- 没查清：12-14 那两次 Claude 没收到提示词的原因。命令确实进了 shell，同样的命令 08:49 又好了，模拟终端里复现不了；推测是启动提示屏吞掉了第一条消息，所以做了补发兜底
- 遗留：没在真实窗口里点过三个按钮和新的双终端开工；Glint 退出时正在跑的 Codex 会跟着结束
- commit：未提交

### 2026-12-13（会话2，待办 #168）
- 做了：阶段7 双终端开工
  - 数据：待办头 `mode: pair` / `closed_by`、「## 验收标准」一节；`glint todo add --pair`、`glint todo criteria`、`glint todo done`（只对 pair + 进行中 + 已 report 的有效）
  - 开工：`BacklogStore.startPair` + `WorkspaceStore.controlCreatePairWorkspace`，左 Codex（补 `--no-daemon`）右 Claude（`--disallowedTools Edit Write NotebookEdit`，提示词由 `PairStart.reviewerPrompt` 生成）
  - 通知：`paneAgentState` setter → `pairStatusesChanged`，执行者停下就给验收者排一行，验收者空下来再打；双终端的工作区不休眠
  - 界面：地图卡片「确定性任务」开关、底栏 `[加入收件箱] [开工] [双终端开工]`（pair 时双终端是主按钮）、验收标准一节；待办面板卡片和右键菜单；设置 → 秘书「双终端开工的执行者」；回顾页「Claude 验收」
  - 秘书规则：模板和 `~/.glint/assistant/AGENTS.md` 的「项目地图」一节加了 `--pair` 和 pair 的验收说明（备份 `~/.glint/backups/assistant-AGENTS-2026-12-13-before-pair.md`）
- 验证：全量 648 个测试通过（2 个渲染自测照常跳过）；CLI 参数解析手跑过
- 没做 / 遗留：
  - 没有在真实窗口里点过「双终端开工」（会建真实工作区、改真实待办），通知链路只有单元测试覆盖判断逻辑
  - 重启恢复时验收者的 Claude 不带 `--disallowedTools`；挪动或关掉窗格后左右对应关系失效
  - `todo done` 分不出调用者，只靠规矩限制给验收者用
  - 待办面板的审核卡片「通过并开工」仍是普通开工
- commit：`610b29b`（已推送，0.1.27-dev.49）
### 2026-12-13（会话1 末尾）
- 做了：阶段6。用户定了：挂地图的阶段默认不进面板；双终端时 Claude 验收通过可直接标完成；开工命令默认 claude / codex，用户自己改成 cc / cx；底栏「开工」在「双终端开工」左边（双终端用得更多，做完阶段7 后它是最右边的主按钮）
- 迁移：#041、#147 补了 `inbox:`（原本就在面板里），#165～#167 只在地图上
- commit：未提交
### 2026-12-12（会话1 后半）
- 做了：
  - 用户看了阶段 1 说没用，重新定方向（见第 1 节），按新方向做完三步
  - 四个只读 Agent 按板块扫我爱德语两个仓库，给 63 个功能补了现状 / 代码 / 依赖，另加 6 个清单里漏掉的已有功能，改了 10 处与代码不符的说明
  - `glint map` / `glint todo show|add|prompt|report|help`，接进控制通道
  - 秘书规则加「项目地图」一节（模板和实际在用的都改了），权限加三条
  - 找一个全新的 Agent 只按秘书规则处理「背单词拼写模式」：它定位到「词汇与词典 → 拼写背词（新功能）」，记了 #165～#167 三个阶段（都是待审核）。按它指出的 12 处问题补了规则，命令加了 `--name` / `--needs`
  - 地图显示：待开发 / 全部切换、折叠行、阶段号、上边框写下一步状态、卡片上通过 / 开工 / 完成、功能卡片显示档案和「+ 加一个阶段」
- commit：未提交
- 验证：全量 634 个测试通过（2 个渲染自测默认跳过）；带 `TEST_RUNNER_GLINT_MAP_SNAPSHOT` 跑时，真实窗口里点待办、点功能、点折叠行展开再收起、滚动、缩放都通过，截图看过；Debug 版里 `glint --debug map` 能打印真实地图
- 备份：`~/.glint/backups/woaideyu-2026-12-12-before-details.md`、`~/.glint/backups/assistant-2026-12-12-before-map/`
- 下一步：用户验收；提交并发版后，正式版的秘书才用得上新命令（之前会走规则里的退路：照老办法记，不挂地图）
- 遗留/坑：
  - 卡片上的通过 / 开工 / 完成、「+ 加一个阶段」只编译和看过界面，没有在真实窗口里点过（会改真实待办）
  - 干活的 Agent 交接这一环还没有真实跑过：要等 #165 开工才知道 `glint todo help` 写得够不够
  - 秘书实际在用的规则比代码里的模板旧（缺四象限、`closed` 时间那几段），这次只同步了「项目地图」一节
  - 跑测试会把 Debug 版的「外部控制」关掉（测试宿主和 Debug 版共用偏好），要用 `defaults write app.glint.Glint.dev glint.externalControlEnabled -bool true` 再重启才能用 `glint --debug`
  - 在仓库目录下跑 Debug 版的 `glint` 会留下一个 `default.profraw`，记得删
  - 档案的现状靠 Agent 的小结累积，功能下面的 `现状：` 行不会自动更新；攒多了要再扫一遍
  - 「一期一个方块」（宣传片 8 期、Lari 45 期）还是只写在功能说明里
  - 一条待办只能挂一个功能

### 2026-12-12（会话1 前半）
- 做了：讨论定稿（三版线框图 → 无限画布 → 自动排版 → 先试我爱德语）；数据层、排版、画布、窗口、四个入口、中英文案；我爱德语骨架，43 条待办各加一行 `node:`
- 备份：`~/.glint/backups/backlog-2026-12-12-before-map/`

## 5. 决策与坑记录
- xcstrings 的键不是按字母排的，新增的键追加在文件末尾，Xcode 下次编辑时会重排
- 画布里的文案用 `String(localized:)`，跟随启动时的语言，不跟设置里的即时切换
- `~/.glint/projects/*.md` 正文里除板块和功能外不能有 `- ` 开头的行，会被当成板块
- `glint todo` 的文本参数只从 `--file` 读（`-` 是标准输入）：不默认读标准输入，Agent 的 shell 里标准输入可能是个不关闭的管道，会卡死
- `ProjectMapTests` 的窗口自测会在 Debug 版的偏好里留下窗口位置和视口
