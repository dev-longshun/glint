import Darwin
import Foundation

/// Fork: 双终端开工 — a to-do with a clear finish line (`mode: pair`) run
/// without the user watching. Claude Code in the right pane is in charge:
/// it writes the acceptance criteria, hands the work to Codex with
/// `glint pair run N` (which runs `codex exec` in the background and
/// resumes the same Codex session on later rounds), checks the result
/// itself, sends it back or commits it and closes the to-do with
/// `glint todo done`. The left pane only shows Codex's output.
/// Glint's part: lay out the workspace, write the run's files and
/// Claude's first prompt.
enum PairStart {
    static let defaultReviewerCommand = "claude"

    /// The workspace a pair start creates has exactly these two panes:
    /// Codex's log on the left, Claude on the right.
    static let logPane = PaneID(value: 0)
    static let reviewerPane = PaneID(value: 1)

    /// The reviewer only reads, runs and reports. It can still write files
    /// through the shell; this keeps it from editing code by reflex.
    /// No subagents either (`Agent`, `Task` in older Claude Code): a follow-up
    /// question would otherwise get researched on Claude's quota instead of
    /// going to Codex. No `Grep` / `Glob`: combing through code is Codex's job.
    /// `Read` stays: screenshots and the odd file the reviewer has to see.
    static let disallowedTools = ["Edit", "Write", "NotebookEdit", "Agent", "Task", "Grep", "Glob"]

    /// The CC start command, or `claude` when it's empty (empty means "copy
    /// the prompt" for a plain start, which a pair start can't do).
    static func reviewerCommand(_ raw: String) -> String {
        let command = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return command.isEmpty ? defaultReviewerCommand : command
    }

    /// `claude "$(cat …)" --disallowedTools Edit Write …`. The
    /// prompt goes before the flag: `--disallowedTools` takes any number of
    /// values and would swallow a prompt written after it.
    static func reviewerCommandLine(_ command: String, promptFile: URL) -> String {
        BacklogStart.commandLine(command, promptFile: promptFile)
            + " --disallowedTools " + disallowedTools.joined(separator: " ")
    }

    /// The left pane: Codex's output as `glint pair run` writes it.
    static func logCommandLine(_ logFile: URL) -> String {
        "clear; tail -n +1 -F \(BacklogStart.shellPath(logFile))"
    }

    /// Next to the plain start's prompt file, so both live in prompts/.
    static func reviewerPromptFile(for item: BacklogItem, in backlogDirectory: URL) -> URL {
        backlogDirectory.appendingPathComponent("prompts", isDirectory: true)
            .appendingPathComponent(BacklogStart.promptFileName(for: item.url, suffix: "-reviewer"))
    }

    // MARK: The reviewer's prompt

    static func reviewerPrompt(item: BacklogItem, logFile: URL) -> String {
        let number = item.number.map(String.init) ?? "?"
        let feature = item.node.map { MapDocument.nodePath($0).feature }
        var head = [
            "你是待办 #\(number)「\(item.title)」的负责人。这是双终端开工：用户不在旁边盯，由你指挥 Codex 把它做完、代替用户验收，合格就提交。",
            "你自己不写代码、不开子代理（Edit / Write / Agent / Grep 已禁用），只做四件事：定标准、派活给 Codex、验收、提交。",
            "",
        ]
        if let project = item.project { head.append("项目目录：\(project)") }
        if let node = item.node { head.append("挂在项目地图：\(node)") }
        head.append("Codex 的完整输出：\(logFile.path)（左边窗格实时显示的就是它）")
        let mapLine = feature.map { "；glint map --feature \"\($0)\" 看这个功能的现状和前面各阶段的小结" } ?? ""
        let nextStage = feature.map { "glint map --feature \"\($0)\" 找到下一阶段的编号，" } ?? "有下一阶段的话，"
        let body = """
        按顺序做：
        1. 看清任务：glint todo show \(number)\(mapLine)。不要自己翻代码找该改哪里：任务说明不够你定标准时，先派 Codex 只调查、不改代码（用第 3 步的命令），让它回报该改哪些文件、打算怎么改、有什么风险，看过再定标准、派正式的活。
        2. 定「怎么算做完」：要跑的编译命令、要跑哪些测试、哪些行为要对，写成能逐条核对的清单，写进待办的「验收标准」一节：
             glint todo criteria \(number) --file - <<'EOF'
             ……
             EOF
        3. 派活：用 Bash 在后台跑（run_in_background），跑完会自动通知你，不要轮询：
             glint pair run \(number) --file - <<'EOF'
             （任务说明：要做什么、为什么、验收标准、相关文件和注意事项）
             EOF
           Codex 在项目目录里直接改代码，不会停下来等批准。告诉它：只做这一条；不提交 git、不改 ~/.glint 下的待办文件；做完自己跑编译和测试，在最终答复里写清跑了哪些命令、结果、失败的报错原文。构建依赖、发包、跑很久的测试这类活也交给它。
           命令结束时会打印 Codex 的最终答复；要看过程：tail -n 50 \(logFile.path)
        4. 验收：自己跑 git status、git diff、编译、测试，逐条核对验收标准。Codex 说做完了不算数，以你跑出来的结果为准。先 git status --short && git diff --stat 看范围，只对关键文件看完整 diff；编译和测试的输出只留结尾和报错行（如 2>&1 | tail -n 30）；几项检查尽量合成一条命令。
        5. 不合格：把具体问题（哪条没过、报错原文、该看哪个文件）再用 glint pair run \(number) --file - 发回去。第二轮起会接着同一个 Codex 会话，它记得前面做过什么。回到第 4 步。
        6. 合格：
           a. 提交：先看项目的提交规范（CLAUDE.md / AGENTS.md 里提到的 commit 规范或指南），按它写提交信息。只 git add 这条任务改动的文件，git diff --cached --stat 核对后再 git commit。工作区里有分不清是不是这次改的文件时，不要提交，在小结里写明。不推送。
           b. glint todo report \(number) --file - 写阶段小结：做成了什么、代码在哪、提交的短哈希、没做完或有意留到后面的、怎么验证的，十行以内，写事实。
           c. \(nextStage)用 glint todo prompt 编号 --file - 按实际情况重写它的交接提示词（真实的代码结构、踩过的坑、做成了什么）。
           d. glint todo done \(number) 标完成。下一阶段只会变成「可开工」，不要替用户开工。
           e. 在这里用两三句话说做成了什么、提交了什么，然后停下，等用户在这里追加要求。
        7. 交给用户：来回三轮还不合格，或者碰到要用户拿主意的事（方案取舍、范围变化、删数据、花钱、要推送或部署），不要提交、不要标完成：用 glint todo report \(number) 写清做到哪、卡在哪、要用户定什么（待办会显示「Agent 说做完」），在这里说明后停下。

        用户在这里追加要求（追问、调研、改动，标完成之后也一样）：只要这个工作区还开着，任务就没结束。照上面的流程交给 Codex：glint pair run \(number) --file - 接着同一个会话，你只定标准、验收；有改动就按 6a 提交，然后 glint todo report \(number) 补一段小结（已标完成的这条也能用，会追加在原小结后面，状态不变）。不新建待办，不让用户重新开工。

        规矩：
        - 不推送、不部署、不改 git 历史（不 reset、不 rebase、不 force）。
        - glint todo done 只给双终端的负责人用，只能关这一条。
        - 命令报外部控制（External control）没开时，告诉用户去 Glint 设置 → 终端 → 外部控制里打开，不要绕过去直接改文件。
        - 省 Claude 额度：读进来的每段输出之后每一步都要重读。别把整份日志、整个文件、完整构建输出读进来，看 Codex 的过程用 tail -n 50。翻代码找东西、调研、跑几分钟以上的脚本，都写成任务交给 Codex。
        - 更多规矩：glint todo help。
        """
        return (head + [""] + [body]).joined(separator: "\n")
    }
}

/// The files of one pair start under `~/.glint/backlog/runs/`, keyed by the
/// to-do number. The app writes `N.json` (where to run) and starts the
/// log; `glint pair run` (CLI/main.swift, `PairRunCommand`) reads the same
/// names: keep the two in step.
struct PairRun {
    let number: Int
    let directory: URL

    init(number: Int, backlogDirectory: URL) {
        self.number = number
        self.directory = backlogDirectory.appendingPathComponent("runs", isDirectory: true)
    }

    var statusFile: URL { directory.appendingPathComponent("\(number).status.json") }
    var specFile: URL { directory.appendingPathComponent("\(number).json") }
    var logFile: URL { directory.appendingPathComponent("\(number).log") }
    /// Codex's session id after the first round, for `codex exec resume`.
    var sessionFile: URL { directory.appendingPathComponent("\(number).session") }
    var roundFile: URL { directory.appendingPathComponent("\(number).round") }
    var lastMessageFile: URL { directory.appendingPathComponent("\(number).last.md") }

    var lockFile: URL { directory.appendingPathComponent("\(number).lock") }

    /// `glint pair run` holds an exclusive flock throughout one round. On
    /// Darwin F_GETLK sees that lock without taking a competing lock, which
    /// would occasionally make the CLI's nonblocking start fail.
    var isRunning: Bool {
        let fd = open(lockFile.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var query = flock()
        query.l_type = Int16(F_RDLCK)
        query.l_whence = Int16(SEEK_SET)
        return fcntl(fd, F_GETLK, &query) == 0 && query.l_type == F_WRLCK
    }

    /// Reopening an existing run keeps its endpoint/model even if the start menu
    /// is back on its default selection. Invalid saved bindings must not fall back.
    func savedProvider() throws -> TaskProviderBinding? {
        guard FileManager.default.fileExists(atPath: specFile.path) else { return nil }
        guard let object = try JSONSerialization.jsonObject(with: Data(contentsOf: specFile)) as? [String: Any] else {
            throw TaskProviderError.invalidBinding
        }
        guard let value = object["provider"] else { return nil }
        guard let data = try? JSONSerialization.data(withJSONObject: value),
              let binding = try? JSONDecoder().decode(TaskProviderBinding.self, from: data),
              binding.app == .codex else { throw TaskProviderError.invalidBinding }
        return binding
    }

    /// Fresh: a new Codex session and an empty log. Otherwise (reopening a
    /// pair in progress) the session carries on and the log grows.
    /// `codexModel` goes in `N.json` as `model`; `glint pair run` passes it
    /// to `codex exec --model`. nil = Codex's own setting.
    func prepare(project: String, fresh: Bool, codexModel: String? = nil, codexProvider: TaskProviderBinding? = nil) -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let provider = fresh ? codexProvider : try savedProvider() ?? codexProvider
            let model = provider?.model ?? codexModel
            var object: [String: Any] = ["project": project]
            if let model, !model.isEmpty { object["model"] = model }
            if let provider {
                object["provider"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(provider))
            }
            let spec = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            try spec.write(to: specFile, options: .atomic)
            if fresh {
                PairRunStatus().write(to: statusFile)
                for url in [sessionFile, roundFile, lastMessageFile] where fm.fileExists(atPath: url.path) {
                    try fm.removeItem(at: url)
                }
                try Data("双终端开工 #\(number)：等 Claude 派活……\n".utf8).write(to: logFile, options: .atomic)
            } else if !fm.fileExists(atPath: logFile.path) {
                try Data("双终端开工 #\(number)：重新打开\n".utf8).write(to: logFile, options: .atomic)
            }
            return true
        } catch {
            return false
        }
    }
}

/// Which workspaces are running a pair start right now, read from the
/// backlog: a `mode: pair` to-do that is 进行中 and names the workspace, or
/// one already 完成 (done/) whose workspace is still open — the user may add
/// a request there and the reviewer must hear Codex finish it. Nothing is
/// stored; a to-do sent back or dropped, or its workspace closed, ends the
/// pair. Cached for a few seconds (done/ until its listing changes): the
/// hibernation patrol asks for every idle pane.
@MainActor
final class PairRegistry {
    static let shared = PairRegistry()

    let directory: URL
    private var cache: (at: Date, workspaces: [UUID: Int])?
    /// done/ only grows or shrinks; a closed file's `mode` / `workspace`
    /// don't change. Keyed on the folder's modification date.
    private var doneCache: (modified: Date?, workspaces: [UUID: Int])?
    private let maxAge: TimeInterval = 5

    init(directory: URL = BacklogStore.defaultDirectory) {
        self.directory = directory
    }

    func invalidate() { cache = nil; doneCache = nil }

    private func activeWorkspaces(now: Date = Date()) -> [UUID: Int] {
        if let cache, now.timeIntervalSince(cache.at) < maxAge { return cache.workspaces }
        let done = Self.doneDirectory(directory)
        let modified = (try? done.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if doneCache == nil || doneCache?.modified != modified {
            doneCache = (modified, Self.scanDone(done))
        }
        let found = Self.scanOpen(directory).merging(doneCache?.workspaces ?? [:]) { current, _ in current }
        cache = (now, found)
        return found
    }

    func isActive(_ workspace: UUID) -> Bool { activeWorkspaces()[workspace] != nil }

    func run(for workspace: UUID) -> PairRun? {
        activeWorkspaces()[workspace].map { PairRun(number: $0, backlogDirectory: directory) }
    }

    /// Every workspace a pair to-do names, open or finished. Workspaces that
    /// were since closed don't matter: nothing asks about them.
    nonisolated static func scan(_ directory: URL) -> Set<UUID> {
        Set(scanOpen(directory).keys).union(scanDone(doneDirectory(directory)).keys)
    }

    nonisolated static func doneDirectory(_ directory: URL) -> URL {
        directory.appendingPathComponent("done", isDirectory: true)
    }

    nonisolated static func scanOpen(_ directory: URL) -> [UUID: Int] {
        workspaces(in: directory, statuses: [.doing, .verifying])
    }

    nonisolated static func scanDone(_ folder: URL) -> [UUID: Int] {
        workspaces(in: folder, statuses: [.done])
    }

    private nonisolated static func workspaces(in folder: URL, statuses: Set<BacklogStatus>) -> [UUID: Int] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        var out: [UUID: Int] = [:]
        for url in urls where url.pathExtension.lowercased() == "md" {
            guard let text = try? String(contentsOf: url, encoding: .utf8),
                  text.contains("mode:") else { continue }
            let item = BacklogDocument.item(url: url, text: text)
            if item.problem == nil, item.isPair, statuses.contains(item.status), let ws = item.workspace {
                out[ws] = item.number
            }
        }
        return out
    }
}
