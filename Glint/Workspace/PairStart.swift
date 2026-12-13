import Foundation

/// Fork: 双终端开工 — starting a to-do on two terminals. For a to-do with a
/// clear finish line (`mode: pair`) the user doesn't need to watch: the
/// executor (Codex by default) does the work in the left pane, the reviewer
/// (Claude Code by default, with Edit / Write turned off) in the right pane
/// sets the acceptance criteria, hands the task over with `glint pane send`,
/// checks the result itself and closes the to-do with `glint todo done`.
/// Glint's part: lay out the workspace, write the reviewer's first prompt,
/// and tell the reviewer when the executor stops (see
/// `WorkspaceStore.pairStatusesChanged`).
enum PairStart {
    /// Settings → Assistant. The reviewer uses the ordinary start command
    /// (`BacklogStart.commandKey`); this is the one for the left pane.
    static let executorCommandKey = "glint.backlog.executorCommand"
    static let defaultExecutorCommand = "codex"
    static let defaultReviewerCommand = "claude"

    /// The workspace a pair start creates has exactly these two panes.
    static let executorPane = PaneID(value: 0)
    static let reviewerPane = PaneID(value: 1)

    /// The reviewer only reads, runs and reports. It can still write files
    /// through the shell; this keeps it from editing code by reflex.
    static let disallowedTools = ["Edit", "Write", "NotebookEdit"]

    /// Codex 0.157+ runs the TUI against a shared daemon whose hooks carry
    /// the env of whichever pane started it, so Glint would never hear this
    /// pane stop (AGENTS.md item 7). Other agents don't take the flag.
    static let noDaemonFlag = "--no-daemon"
    private static let otherAgents: Set<String> = ["claude", "grok", "opencode", "devin", "omp", "pi", "agy", "gemini"]

    static func savedExecutorCommand(_ defaults: UserDefaults = .standard) -> String {
        defaults.string(forKey: executorCommandKey) ?? defaultExecutorCommand
    }

    /// What the left pane types: the configured command with `--no-daemon`
    /// added unless it's already there or the command is another agent.
    static func executorCommand(_ raw: String) -> String {
        let command = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = command.isEmpty ? defaultExecutorCommand : command
        let tokens = base.split(whereSeparator: \.isWhitespace).map(String.init)
        if tokens.contains(noDaemonFlag) { return base }
        if let first = tokens.first, otherAgents.contains((first as NSString).lastPathComponent) { return base }
        return base + " " + noDaemonFlag
    }

    /// The start command, or `claude` when it's empty (empty means "copy
    /// the prompt" for a plain start, which a pair start can't do).
    static func reviewerCommand(_ raw: String) -> String {
        let command = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return command.isEmpty ? defaultReviewerCommand : command
    }

    /// `claude "$(cat …)" --disallowedTools Edit Write NotebookEdit`. The
    /// prompt goes before the flag: `--disallowedTools` takes any number of
    /// values and would swallow a prompt written after it.
    static func reviewerCommandLine(_ command: String, promptFile: URL) -> String {
        BacklogStart.commandLine(command, promptFile: promptFile)
            + " --disallowedTools " + disallowedTools.joined(separator: " ")
    }

    /// Next to the plain start's prompt file, so both live in prompts/.
    static func reviewerPromptFile(for item: BacklogItem, in backlogDirectory: URL) -> URL {
        let stem = item.url.deletingPathExtension().lastPathComponent
        return backlogDirectory.appendingPathComponent("prompts", isDirectory: true)
            .appendingPathComponent("\(stem)-reviewer.md")
    }

    /// Typed into the reviewer's pane when the executor stops.
    static func stoppedNotice(executorPane: String) -> String {
        "【执行者停下了】用 glint pane read \(executorPane) --scrollback --max-lines 300 查看"
    }

    // MARK: Telling the reviewer

    static func isBusy(_ status: PaneAgentStatus) -> Bool {
        switch status {
        case .thinking, .tool, .compacting: return true
        case .idle, .needsPermission, .justCompleted, .failed, .needsReply: return false
        }
    }

    /// The executor went from working to stopped: finished its turn, hit an
    /// error, or is waiting on an answer or an approval.
    static func executorStopped(from old: PaneAgentStatus?, to new: PaneAgentStatus) -> Bool {
        guard let old, isBusy(old) else { return false }
        return !isBusy(new)
    }

    /// A line can go into the reviewer's prompt: its turn is over and it
    /// isn't sitting on a question or an approval of its own.
    static func reviewerCanTakeNotice(_ status: PaneAgentStatus?) -> Bool {
        guard let status else { return true }
        return status == .idle || status == .justCompleted
    }

    // MARK: The reviewer's prompt

    static func reviewerPrompt(item: BacklogItem, executorPane: String, reviewerPane: String) -> String {
        let number = item.number.map(String.init) ?? "?"
        let feature = item.node.map { MapDocument.nodePath($0).feature }
        var head = [
            "你是待办 #\(number)「\(item.title)」的验收者。这是双终端开工：左边窗格是执行者（Codex），地址 \(executorPane)；你在右边（\(reviewerPane)）。",
            "这条是确定性任务，用户不在旁边盯，由你代替用户验收。你不写代码、不改项目文件（Edit / Write 已禁用），只做三件事：定标准、派活、验收。",
            "",
        ]
        if let project = item.project { head.append("项目目录：\(project)") }
        if let node = item.node { head.append("挂在项目地图：\(node)") }
        let mapLine = feature.map { "；glint map --feature \"\($0)\" 看这个功能的现状和前面各阶段的小结" } ?? ""
        let nextStage = feature.map { "glint map --feature \"\($0)\" 找到下一阶段的编号，" } ?? "有下一阶段的话，"
        let body = """
        按顺序做：
        1. 看清任务：glint todo show \(number)\(mapLine)。
        2. 定「怎么算做完」：要跑的编译命令、要跑哪些测试、哪些行为要对，写成能逐条核对的清单，写进待办的「验收标准」一节：
             glint todo criteria \(number) --file - <<'EOF'
             ……
             EOF
        3. 派活：先 glint pane read \(executorPane) 确认 Codex 已经启动（不是还停在 shell 提示符），再把任务和验收标准发过去，写成一行：
             glint pane send \(executorPane) --text "执行待办 #\(number)：先运行 glint todo show \(number) 看交接提示词和「验收标准」……" --enter
           告诉它：只做这一条，做完停下等验收；不提交 git，不改待办文件。
        4. 等：执行者停下时，Glint 会在你这里打一行「【执行者停下了】」。不要轮询，等这行出现再继续。
        5. 验收：glint pane read \(executorPane) --scrollback --max-lines 300 看它做了什么；自己跑 git diff、编译、测试，逐条核对验收标准。它说做完了不算数，以你跑出来的结果为准。
        6. 不合格：把具体问题（哪条没过、报错原文、该看哪个文件）用 glint pane send 发回去，回到第 4 步。
        7. 合格：
           a. glint todo report \(number) --file - 写阶段小结：做成了什么、代码在哪、没做完或有意留到后面的、怎么验证的，十行以内，写事实。
           b. \(nextStage)用 glint todo prompt 编号 --file - 按实际情况重写它的交接提示词（真实的代码结构、踩过的坑、做成了什么）。
           c. glint todo done \(number) 标完成。下一阶段只会变成「可开工」，不要替用户开工。
           d. 在这里用两三句话说做成了什么，然后停下。
        8. 交给用户：来回三轮还不合格，或者碰到要用户拿主意的事（方案取舍、范围变化、删数据、花钱），不要标完成：用 glint todo report \(number) 写清做到哪、卡在哪、要用户定什么（待办会显示「待验收」），在这里说明后停下。

        规矩：
        - 不提交 git、不推送，提交由用户验收后决定。
        - glint todo done 只给双终端的验收者用，只能关这一条。
        - 命令报外部控制（External control）没开时，告诉用户去 Glint 设置 → 终端 → 外部控制里打开，不要绕过去直接改文件。
        - 更多规矩：glint todo help。
        """
        return (head + [""] + [body]).joined(separator: "\n")
    }
}

/// Which workspaces are running a pair start right now, read from the
/// backlog: a `mode: pair` to-do that is 进行中 and names the workspace.
/// Nothing is stored; a to-do closed or sent back ends the pair. Cached
/// for a few seconds because status changes and the hibernation patrol
/// both ask.
@MainActor
final class PairRegistry {
    static let shared = PairRegistry()

    let directory: URL
    private var cache: (at: Date, workspaces: Set<UUID>)?
    private let maxAge: TimeInterval = 5

    init(directory: URL = BacklogStore.defaultDirectory) {
        self.directory = directory
    }

    func invalidate() { cache = nil }

    func activeWorkspaces(now: Date = Date()) -> Set<UUID> {
        if let cache, now.timeIntervalSince(cache.at) < maxAge { return cache.workspaces }
        let found = Self.scan(directory)
        cache = (now, found)
        return found
    }

    func isActive(_ workspace: UUID) -> Bool { activeWorkspaces().contains(workspace) }

    nonisolated static func scan(_ directory: URL) -> Set<UUID> {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        var out: Set<UUID> = []
        for url in urls where url.pathExtension.lowercased() == "md" {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let item = BacklogDocument.item(url: url, text: text)
            if item.problem == nil, item.isPair, item.status == .doing, let ws = item.workspace {
                out.insert(ws)
            }
        }
        return out
    }
}
