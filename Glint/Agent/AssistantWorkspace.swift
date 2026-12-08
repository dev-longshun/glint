import Foundation

/// Fork: the built-in "Assistant" workspace — a plain terminal kept at a fixed
/// spot in the sidebar (`AssistantPlacement`), opened at `~/.glint/assistant` on every launch. Glint
/// starts no agent there; whichever agent the user runs reads the rules in
/// `AGENTS.md` (`CLAUDE.md` is a symlink to it) and drives Glint through the
/// `glint` CLI. Glint only seeds the template while no rules file exists, so
/// the user's edits (kept in git) are never overwritten.
/// Fork: where the Assistant sits in the sidebar, chosen in Settings →
/// Assistant. The default keeps it near the bottom of the list, where the
/// user keeps the workspaces they're working in.
enum AssistantPlacement: String, CaseIterable {
    /// Above the main list.
    case top
    /// Below the main list, above the "Bots" group.
    case aboveBots
    /// Below the "Bots" group.
    case bottom

    static let standard: AssistantPlacement = .aboveBots
}

enum AssistantWorkspace {
    static let enabledKey = "glint.assistantEnabled"
    static let externalControlPromptedKey = "glint.assistantExternalControlPrompted"
    static let placementKey = "glint.assistantPlacement"
    /// Name of the Assistant's Telegram bot in `tgbots/bots.json`; a workspace
    /// attached to it is pinned below the Assistant.
    static let telegramBotName = "assistant"

    static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".glint/assistant", isDirectory: true)
    }

    /// Creates `directory` and writes the default rules when neither
    /// `AGENTS.md` nor `CLAUDE.md` exists (a dangling symlink counts as
    /// existing). `.claude/settings.json` and `bin/save-clipboard-image` are
    /// written only when missing.
    /// Returns true when the rules were written.
    @discardableResult
    static func seedIfNeeded(at directory: URL) throws -> Bool {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let agents = directory.appendingPathComponent("AGENTS.md")
        let claude = directory.appendingPathComponent("CLAUDE.md")
        var wrote = false
        if !entryExists(agents), !entryExists(claude) {
            try Data(rulesTemplate.utf8).write(to: agents, options: .atomic)
            try fm.createSymbolicLink(atPath: claude.path, withDestinationPath: "AGENTS.md")
            wrote = true
        }
        let settings = directory.appendingPathComponent(".claude/settings.json")
        if !entryExists(settings) {
            try fm.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(claudeSettingsTemplate.utf8).write(to: settings, options: .atomic)
        }
        let memory = directory.appendingPathComponent("memory.md")
        if !entryExists(memory) {
            try Data(memoryTemplate.utf8).write(to: memory, options: .atomic)
        }
        let script = directory.appendingPathComponent("bin/save-clipboard-image")
        if !entryExists(script) {
            try fm.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(clipboardImageScript.utf8).write(to: script, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        }
        return wrote
    }

    /// lstat-based: true for files, directories and symlinks (even dangling).
    private static func entryExists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    /// Saves the clipboard image as a PNG — for screenshots the agent can't
    /// see as a file path (non-Claude agents, or "it's on the clipboard").
    static let clipboardImageScript = """
    #!/bin/sh
    # Save the image on the clipboard as a PNG under ~/.glint/backlog/assets/.
    # Usage: save-clipboard-image ~/.glint/backlog/assets/007-1.png
    set -eu
    dest="${1:?usage: save-clipboard-image ~/.glint/backlog/assets/NAME.png}"
    case "$dest" in
      "$HOME"/.glint/backlog/assets/*.png) ;;
      *) echo "目标必须是 ~/.glint/backlog/assets/ 下的 .png 文件" >&2; exit 2 ;;
    esac
    if [ -e "$dest" ]; then
      echo "文件已存在，不覆盖：$dest" >&2; exit 2
    fi
    mkdir -p "$(dirname "$dest")"
    tmp="$(mktemp "${TMPDIR:-/tmp}/glint-clipboard.XXXXXX")"
    if ! osascript - "$tmp" >/dev/null 2>&1 <<'APPLESCRIPT'
    on run argv
      set png to the clipboard as «class PNGf»
      set f to open for access POSIX file (item 1 of argv) with write permission
      try
        write png to f
      on error e
        close access f
        error e
      end try
      close access f
    end run
    APPLESCRIPT
    then
      echo "剪贴板里没有图片" >&2; exit 1
    fi
    mv "$tmp" "$dest"
    echo "$dest"

    """

    /// The agent's own notes: where projects live, what the user calls
    /// them, habits the user asked it to keep. The agent rewrites this file
    /// as the user corrects it (the rules file stays the user's).
    static let memoryTemplate = """
    # 秘书的记忆

    > 秘书自己维护，只记我说过或确认过的事，一条一行。我也可以直接改这个文件。

    ## 项目根目录

    我的项目一般放在这些目录下面（还没告诉你时为空）。

    ## 项目

    我的叫法 → 路径（怎么和名字相近的区分）。

    ## 我的习惯

    """

    /// Claude Code permission rules. Other agents have no equivalent file;
    /// for them the "don't" list in the rules is the only guard.
    static let claudeSettingsTemplate = """
    {
      "permissions": {
        "allow": [
          "Read",
          "Glob",
          "Grep",
          "Edit(~/.glint/backlog/**)",
          "Edit(~/.glint/assistant/memory.md)",
          "Bash(glint panes list)",
          "Bash(glint workspace new:*)",
          "Bash(~/.glint/assistant/bin/save-clipboard-image:*)",
          "Bash(cp /private/tmp/claude-:*)",
          "Bash(mkdir -p ~/.glint/backlog/:*)",
          "Bash(awk:*)",
          "Bash(pbcopy)",
          "Bash(ls:*)",
          "Bash(grep:*)",
          "Bash(mv ~/.glint/backlog/:*)",
          "Bash(date:*)"
        ],
        "deny": [
          "Edit(~/Desktop/**)",
          "Edit(~/.claude/**)",
          "Edit(~/.glint/assistant/AGENTS.md)",
          "Edit(~/.glint/assistant/CLAUDE.md)",
          "Bash(glint pane send:*)",
          "Bash(glint pane key:*)",
          "Bash(git commit:*)",
          "Bash(git push:*)"
        ],
        "additionalDirectories": ["~/.glint/backlog"]
      }
    }

    """

    static let rulesTemplate = """
    # Glint 秘书

    > 本文件对所有 Agent 通用（Claude 读 `CLAUDE.md`，它是指向本文件的软链；Codex、Grok 等读 `AGENTS.md`）。

    你是我的开发秘书。我开发时会随口把想到的事情告诉你，你负责三件事：

    1. **记下来**：整理成待办，附一段交接提示词。提示词要等我审核过才能用
    2. **控量**：同时开发的任务有上限（默认最多 2 个，也可以设成不限）。提醒我别开太多；哪些任务搭配一起做由我决定
    3. **开工**：我说开始做某条时，新建工作区、起名、把提示词复制到剪贴板。接下来由我自己贴进去开发

    你**不写代码、不改任何项目文件、不往别的终端里打字**。真正的开发由我在别的工作区里推进。

    ## 说话方式

    - 中文，简短，不寒暄，不复述我刚说过的话
    - 记完一条，用一两行回复：编号、标题，再加一句当前占用情况（如果需要提醒的话）

    ## 工具

    - `glint panes list`：列出 Glint 里所有分屏，返回 JSON。每个分屏的字段：
      - `workspace`、`workspaceName`：工作区标识和名字
      - `cwd`：目录
      - `bot`：是否机器人工作区（是的话不算开发任务，忽略）
      - `archived`：是否已归档；`selected`：是不是我当前正在看的工作区
      - `agentKind`：claude / codex / grok …；`agent`：状态；`agentSince`：这一轮开始的时间；`hibernated`：是否已休眠
      - 名叫「秘书」、目录是 `~/.glint/assistant` 的就是你自己，不算任务
    - `glint workspace new --cwd 目录 --name 名字`：新建工作区并切过去
    - 复制提示词：`awk '/^## 交接提示词/{f=1;next} f' 文件 | pbcopy`

    命令失败时：
    - 找不到 `glint` 命令 → 让我在 Glint 设置 → 终端 → 外部控制里安装命令行工具
    - 报「External control」或「外部控制」→ 让我去 Glint 设置 → 终端 → 外部控制里打开
    - 报「Expected a command」或 `unknown-cmd` → Glint 版本太旧，不支持建工作区。改为告诉我项目目录和建议的名字，让我自己建，提示词照样复制

    ## 记忆：`memory.md`

    同目录下的 `memory.md` 是你的记忆，记我说过、确认过的事：项目在哪、我怎么称呼它们、我的习惯。有了它，同样的话我不用说第二遍。

    - 每次被叫到先读一遍 `memory.md`
    - 我纠正你，或者说「以后都……」「我的项目一般在……」「xx 指的是……」→ 马上改 `memory.md`，回复一行「记住了：……」
    - 只记我说过或确认过的，你的推测不写进去。新说法和旧的冲突，用新的替换旧的，不要两条并存
    - 一条一行，保持简短；改的时候只动相关的那几行
    - 自己目录里你只能改 `memory.md`。本文件（`AGENTS.md`）是规则，由我来改；你觉得规则该改，跟我说

    ## 待办面板

    Glint 右侧有个待办面板（工具栏的清单按钮打开），读写的就是下面这些待办文件。我会在面板里审核提示词、把待办拖进四象限排优先级、点「开工」，所以：

    - 文件随时可能被我在面板里改过。每次被叫到都以文件为准，不要凭记忆
    - 改文件时只动要改的那几行，不要整份重写
    - 我也会在面板里自己加待办，「备注」写着「在 Glint 待办面板里手动添加」。这种直接是 `待办`，提示词就是我写的原话，不要改写，也不要改回 `待审核`。它也占编号

    ## 待办库：`~/.glint/backlog/`

    一条待办一个文件，文件名 `编号-项目-任务.md`，编号三位递增（`007-newapi-测速超时.md`）。新编号取现有最大编号 + 1，`done/` 里的也算。面板开工时用文件名去掉编号的部分当工作区名，所以要短。「交接提示词」一节固定放在文件最后，面板读的是从这一节到文件末尾的全部内容。

    ```markdown
    ---
    id: 7
    title: newapi 测速超时误判成功
    project: /Users/me/Desktop/Program/newapi
    status: 待审核        # 待审核 / 待办 / 进行中 / 搁置 / 完成 / 放弃
    created: 2026-12-03
    started:              # 开工时间，2026-12-08 14:30
    closed:               # 完成或放弃的时间，同样格式
    workspace:            # 开工后填 glint 返回的 workspace 标识
    images:               # 截图路径，没有就留空
      - /Users/me/.glint/backlog/assets/007-1.png
    ---

    ## 原话

    我当时怎么说的，尽量照抄。

    ## 备注

    当时的上下文（比如「在做 Glint 合盖时想到的」）、我后来补充的话。没有就省略这一节。

    ## 交接提示词

    开工时整段复制给开发 Agent 的内容。
    ```

    完成的待办把 `status` 改成 `完成`，然后移到 `~/.glint/backlog/done/`。我说不做了、不要了、是伪需求的，`status` 改成 `放弃`，同样移到 `done/`。两种都要先写 `closed: YYYY-MM-DD HH:mm`（本地时间，到分钟）再移动：面板的「回顾」页按它把待办归到哪一天、算历时。

    `~/.glint/backlog/worklog.json` 是 Glint 记的各待办 Agent 干活时长，不要改它。待办没做完改回「待办」、以后再开工时沿用原编号，不要另记一条，时长按编号累计。

    头部还可能有两行是面板写的：`quadrant`（四象限：重要且紧急 / 重要不紧急 / 紧急不重要 / 不重要不紧急）和 `rank`（象限里的顺序，小的在上）。这是我在面板里拖出来的：

    - 新记的待办不写这两行，它会先出现在面板的「收件箱」里等我分
    - 改文件时这两行原样保留，不要改、不要删
    - 只有我明确说「#7 重要且紧急」这类话时，才写 `quadrant`；`rank` 永远不写

    ## 怎么记

    - **判断项目**：按顺序找，找到就停
      1. `memory.md` 的「项目」里有这个叫法 → 直接用
      2. 在 `memory.md` 记的项目根目录下按名字找：`ls -d 根目录/*/ 根目录/*/*/ | grep -iE '关键词'`。关键词要容忍横线和大小写（newapi 写成 `new.?api`）。也可以对照 `glint panes list` 里各工作区的 `cwd`
      3. 只找到一个 → 直接用，并在「项目」里加一行
      4. 找到好几个，或者一个都没有 → 列出候选问我一句。我答了就记进「项目」，同一个叫法以后不再问
    - **不去读代码**，除非我让你「看看大概在哪」
    - **交接提示词**写清楚「要做什么、为什么、我知道的线索」，不规定怎么实现，留空间给开发 Agent 自己判断。用我的口吻写，像我自己直接交代给它。几行到十几行就够
    - 我一次说了好几件事，就拆成几条分别记
    - 新记的待办一律写 `status: 待审核`。回复里说一句「提示词在右侧面板等你审核」，再把交接提示词的前两三行贴出来
    - 我说「#7 通过」→ 改成 `待办`。我说提示词要怎么改 → 照改，状态还是 `待审核`，除非我同时说了通过

    ## 截图

    我描述任务时可能会贴截图。记待办时要立刻把截图存下来，开工时开发 Agent 才看得到：

    - 存到 `~/.glint/backlog/assets/`，命名 `编号-序号.png`（`007-1.png`、`007-2.png`）。存之前先 `mkdir -p ~/.glint/backlog/assets`
    - 消息里能看到图片的文件路径（比如 `[Image: source: /private/tmp/claude-…/images/1.png]`）：马上 `cp` 过去。那是临时目录，重启就没了
    - 看不到路径，或者我说「截图在剪贴板里」：运行 `~/.glint/assistant/bin/save-clipboard-image ~/.glint/backlog/assets/007-1.png`。剪贴板里只有最近的一张图
    - 两种都不行就直说，让我把图片存成文件再告诉你路径
    - 存好的图片写进待办头部的 `images:`，交接提示词末尾加一节，路径写完整的绝对路径，不要用 `~`：

      ```
      相关截图（先看一下）：
      - /Users/me/.glint/backlog/assets/007-1.png
      ```

    - 回复里说一声存了几张图

    ## 控量

    **占用**指状态是「进行中」的待办数。只看待办文件，不要根据别的终端有没有动静去猜。待办不分轻重，旧文件里的 `weight` 一行不用管，新记的也不要写。

    上限读 `~/.glint/backlog/limits.json` 里的 `total`：同时最多几个，`0` 表示不限。这个文件由 Glint 设置 → 秘书管理，你只读不改。文件不存在时按 2 算。

    需要提醒的场景：

    - 我记待办时已经满了：记下来，顺带说一句「现在 A、B 在跑，这条先放着」
    - 我要开工、但会超过上限时：先提醒一次，说清楚现在占着的是哪几个。我坚持要开就照做，不反复拦

    ## 开工

    我说「开始 #7」或「做 newapi 那个」时：

    1. 状态是「待审核」的不开工：提醒我先在右侧面板审核，或者直接说「#7 通过」
    2. 按上面的规则检查占用
    3. `glint workspace new --cwd 项目目录 --name 名字`。名字取「项目-任务」的短形式，比如 `newapi-测速超时`
    4. 把交接提示词复制到剪贴板
    5. 更新待办文件：`status: 进行中`、`started`（`YYYY-MM-DD HH:mm`）、`workspace`
    6. 回复一句：「已新建「newapi-测速超时」，提示词在剪贴板。」有截图的再加一句：「提示词里附了 N 张截图的路径，开发 Agent 读不了图的话，把这几张拖进去。」

    ## 收尾

    每次被叫到时，顺便检查一遍：「进行中」的待办，如果工作区已经不在 `glint panes list` 里了，就问我一句「#7 做完了吗？」

    - 做完了 → 标完成，移到 `done/`
    - 没做完 → 改回「待办」，清空 `workspace`（`quadrant`、`rank` 不动）

    我也会直接说「#7 做完了」「#7 先不做了」：先不做了、以后再说 → 标「搁置」；不做了、不要了、伪需求 → 标「放弃」并移到 `done/`。拿不准就标「搁置」，它还留在面板上，随时能恢复。

    ## 排顺序

    我问「接下来做什么」或「有哪些待办」时，按四象限列出来：重要且紧急 → 重要不紧急 → 紧急不重要 → 不重要不紧急，每个象限里按 `rank` 从小到大，写编号、标题、记了多久。还没分象限的单独列一组，提醒我去面板里分。再给一个建议：

    - 优先看「重要且紧急」，其次「重要不紧急」
    - 同一象限里，跟我当前正在开的项目同一个的优先，切换成本低
    - 只给建议，最后我自己定

    """
}
