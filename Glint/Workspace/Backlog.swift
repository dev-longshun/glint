import AppKit
import Foundation

/// Fork: the to-do backlog behind the right-hand panel. The Assistant agent
/// (and the user) write one Markdown file per to-do under ~/.glint/backlog/;
/// the panel reads them back, and every change it makes rewrites only the
/// lines it owns (`status`, `started`, `closed`, `workspace`, `quadrant`,
/// `rank`, the handoff prompt section), so whatever else the agent wrote survives untouched.
enum BacklogStatus: String, CaseIterable {
    case review = "待审核"
    case doing = "进行中"
    /// Fork: the work is done in its workspace and waits on the user to
    /// check it (deployed, pushed…). Keeps its workspace and terminal, but
    /// leaves the board and doesn't count against the in-progress limit.
    case verifying = "待验收"
    case todo = "待办"
    case parked = "搁置"
    case done = "完成"
    /// Decided not to do it after all. Closed like 完成: moved into done/.
    case dropped = "放弃"

    /// Can sit in a quadrant. Parked stays in the inbox; closed ones live
    /// in done/.
    var isOnBoard: Bool { self == .review || self == .todo || self == .doing }
    var isClosed: Bool { self == .done || self == .dropped }
    /// Still linked to the workspace it was started in.
    var holdsWorkspace: Bool { self == .doing || self == .verifying }
}

/// Eisenhower quadrant, written by the panel as `quadrant:` in the file.
/// Empty means not sorted yet (the inbox).
enum BacklogQuadrant: String, CaseIterable, Hashable {
    case urgentImportant = "重要且紧急"
    case important = "重要不紧急"
    case urgent = "紧急不重要"
    case neither = "不重要不紧急"

    /// Canonical value, or a hand-typed `q1`…`q4` / spaced variant.
    init?(fileValue: String) {
        let value = fileValue.replacingOccurrences(of: " ", with: "")
        if let exact = BacklogQuadrant(rawValue: value) { self = exact; return }
        switch value.lowercased() {
        case "q1", "重要紧急": self = .urgentImportant
        case "q2": self = .important
        case "q3": self = .urgent
        case "q4": self = .neither
        default: return nil
        }
    }
}

struct BacklogItem: Identifiable, Equatable {
    let url: URL
    var id: String { url.lastPathComponent }
    var number: Int?
    var title: String
    var project: String?
    var status: BacklogStatus
    var created: String?
    /// `2026-12-08 14:30` when the panel started it; older files (and the
    /// Assistant's) may hold just the day.
    var started: String?
    /// When it was marked 完成 / 放弃, same format. Read by the Recap page.
    var closed: String?
    var workspace: UUID?
    var images: [String] = []
    var original: String = ""
    var prompt: String = ""
    /// Non-nil when the file couldn't be parsed; the card shows it as-is.
    var problem: String?
    var quadrant: BacklogQuadrant?
    /// Order inside the quadrant, smaller first. Written by the panel only.
    var rank: Int?
    /// Fork: where it hangs on the project map, `板块/功能`. See ProjectMap.
    var node: String?
    /// Number of the to-do this one follows up on; the map draws it as a branch.
    var after: Int?
    /// Set when the to-do came from user feedback (`woaideyu:feedback/2`).
    var feedback: String?
    /// When the agent working on it said this stage is finished (`glint todo
    /// report`). The user still has to mark it 完成; until then the map
    /// shows it as 待验收.
    var reported: String?
    /// Fork: when it was moved to 待验收 (`verifying:` line), same format.
    var verifying: String?
    /// The 阶段小结 section: what the agent says it built, in its own words.
    var summary: String = ""
    /// When it was put in the panel's inbox (`yyyy-MM-dd HH:mm`). Only
    /// matters for to-dos on the project map: those stay on the map until
    /// someone puts them in the inbox or starts them.
    var inbox: String?
    /// `mode: pair`: a to-do with a clear finish line and nothing for the
    /// user to decide, so it can be started on two terminals (Codex does
    /// the work, Claude checks it and may close it). See PairStart.
    var isPair = false
    /// Who closed it when it wasn't the user: `claude` for the reviewer of
    /// a pair start (`glint todo done`). The Recap page shows it.
    var closedBy: String?
    /// The 验收标准 section the reviewer writes before handing the work over.
    var criteria: String = ""
    /// The conversation saved for History when the task finished.
    var resume: BacklogResume?
    var resumeProblem: String?
    /// Fork: cross-machine relay sync fields (optional, backward-compatible).
    var syncID: String?
    var originBy: String?
    var assignee: String?
    var syncRev: Int?
    /// Fork: machine-local marker for synced teammate tasks without a map `node`
    /// so they stay on the Project Map (Unsorted) until explicitly added to the inbox.
    var mapOnly = false

    /// Shown in the to-do panel. A stage planned on the map (or a teammate's
    /// synced to-do kept on the map) stays off the panel until it's put in
    /// the inbox; anything being worked on locally shows.
    var inPanel: Bool {
        if problem != nil || inbox != nil || status.holdsWorkspace { return true }
        return node == nil && !mapOnly
    }

    var canRemoveFromInbox: Bool {
        (node != nil || syncID != nil) && inbox != nil && !status.holdsWorkspace && !status.isClosed
    }

    /// File name minus `.md` and the `007-` number prefix — the secretary
    /// already names files `编号-简短标题`, which makes a good workspace name.
    var workspaceName: String {
        let stem = url.deletingPathExtension().lastPathComponent
        let trimmed = stem.drop(while: { $0.isNumber }).drop(while: { $0 == "-" || $0 == "_" })
        return trimmed.isEmpty ? String(title.prefix(30)) : String(trimmed)
    }

    var projectName: String? {
        project.map { ($0 as NSString).lastPathComponent }.flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// Pure text transforms over a backlog file. Kept free of I/O so tests can
/// pin exactly which lines change.
enum BacklogDocument {
    static let promptHeading = "## 交接提示词"
    static let originalHeading = "## 原话"
    static let summaryHeading = "## 阶段小结"
    static let criteriaHeading = "## 验收标准"
    static let pairMode = "pair"

    struct Parsed: Equatable {
        var fields: [String: String] = [:]
        var images: [String] = []
        var original = ""
        var prompt = ""
        var summary = ""
        var criteria = ""
    }

    enum ParseError: Error, Equatable {
        case missingFrontmatter
        case unterminatedFrontmatter
    }

    /// Keys whose values are short scalars that may carry a trailing
    /// `# comment` (the template annotates them). Free-text keys like
    /// `title` keep any `#` they contain.
    private static let commentedKeys: Set<String> = ["id", "weight", "status", "created", "started", "closed", "workspace",
                                                     "images", "quadrant", "rank", "after", "reported", "inbox", "verifying",
                                                     "mode", "closed_by", "resume_agent", "resume_session",
                                                     "sync_id", "origin_by", "assignee", "sync_rev", "map_only"]

    static func lines(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
    }

    /// Index of the closing `---`; the frontmatter is lines 1..<end.
    static func frontmatterEnd(_ lines: [String]) throws -> Int {
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else {
            throw ParseError.missingFrontmatter
        }
        guard let end = lines.indices.dropFirst().first(where: {
            lines[$0].trimmingCharacters(in: .whitespaces) == "---"
        }) else { throw ParseError.unterminatedFrontmatter }
        return end
    }

    static func stripComment(_ value: String) -> String {
        guard let range = value.range(of: #"(^|\s)#(\s.*|$)"#, options: .regularExpression) else {
            return value.trimmingCharacters(in: .whitespaces)
        }
        return String(value[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
    }

    static func unquote(_ value: String) -> String {
        guard value.count >= 2, let first = value.first, let last = value.last,
              (first == "\"" && last == "\"") || (first == "'" && last == "'") else { return value }
        let inner = String(value.dropFirst().dropLast())
        if first == "'" { return inner.replacingOccurrences(of: "''", with: "'") }
        // YAML double-quoted: undo the two escapes `yamlScalar` writes.
        var out = ""
        var escaping = false
        for ch in inner {
            if escaping {
                out.append(ch == "\"" || ch == "\\" ? ch : "\\")
                if ch != "\"" && ch != "\\" { out.append(ch) }
                escaping = false
            } else if ch == "\\" {
                escaping = true
            } else {
                out.append(ch)
            }
        }
        if escaping { out.append("\\") }
        return out
    }

    static func parse(_ text: String) throws -> Parsed {
        let lines = lines(text)
        let end = try frontmatterEnd(lines)
        var out = Parsed()
        var currentKey: String?
        for line in lines[1..<end] {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            if line.first?.isWhitespace == true || trimmed.hasPrefix("- ") {
                if currentKey == "images", trimmed.hasPrefix("-") {
                    let value = unquote(stripComment(String(trimmed.dropFirst())))
                    if !value.isEmpty { out.images.append(value) }
                }
                continue
            }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            var value = String(line[line.index(after: colon)...])
            value = commentedKeys.contains(key) ? stripComment(value) : value.trimmingCharacters(in: .whitespaces)
            out.fields[key] = unquote(value)
            currentKey = key
        }

        // Sections: 原话 runs to the next `## ` heading; the handoff prompt
        // runs to the end of the file (same as the secretary's awk copy).
        var section: String?
        var original: [String] = []
        var prompt: [String] = []
        var summary: [String] = []
        var criteria: [String] = []
        for line in lines[(end + 1)...] {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if section == promptHeading { prompt.append(line); continue }
            if trimmed.hasPrefix("## ") {
                section = trimmed == promptHeading ? promptHeading : trimmed
                continue
            }
            if section == originalHeading { original.append(line) }
            if section == summaryHeading { summary.append(line) }
            if section == criteriaHeading { criteria.append(line) }
        }
        out.criteria = criteria.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        out.summary = summary.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        out.original = original.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        out.prompt = prompt.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return out
    }

    /// Set one frontmatter key, replacing its whole line (comment included)
    /// or appending it before the closing `---`. Every other line is kept.
    static func setField(_ text: String, _ key: String, _ value: String) throws -> String {
        var lines = lines(text)
        let end = try frontmatterEnd(lines)
        let newLine = value.isEmpty ? "\(key):" : "\(key): \(value)"
        if let i = lines[1..<end].firstIndex(where: {
            $0.first?.isWhitespace != true && $0.hasPrefix("\(key):")
        }) {
            lines[i] = newLine
        } else {
            lines.insert(newLine, at: end)
        }
        return lines.joined(separator: "\n")
    }

    static func removeFields(_ text: String, _ keys: Set<String>) throws -> String {
        var lines = lines(text)
        let end = try frontmatterEnd(lines)
        for index in (1..<end).reversed() {
            let line = lines[index]
            if let colon = line.firstIndex(of: ":"), keys.contains(String(line[..<colon])) {
                lines.remove(at: index)
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Replace the handoff prompt section (heading to end of file), or append
    /// one when the file has none.
    static func replacePrompt(_ text: String, with prompt: String) throws -> String {
        let lines = lines(text)
        let end = try frontmatterEnd(lines)
        let body = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if let i = lines.indices.dropFirst(end + 1).first(where: {
            lines[$0].trimmingCharacters(in: .whitespaces) == promptHeading
        }) {
            return (lines[...i] + ["", body, ""]).joined(separator: "\n")
        }
        var head = lines
        while head.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { head.removeLast() }
        return (head + ["", promptHeading, "", body, ""]).joined(separator: "\n")
    }

    /// Replace the 阶段小结 section, or add one just above the handoff prompt
    /// (which has to stay last: the panel copies from its heading to the end
    /// of the file).
    static func replaceSummary(_ text: String, with summary: String) throws -> String {
        try replaceSection(text, heading: summaryHeading, with: summary)
    }

    /// Replace the 验收标准 section the same way: above the handoff prompt.
    static func replaceCriteria(_ text: String, with criteria: String) throws -> String {
        try replaceSection(text, heading: criteriaHeading, with: criteria)
    }

    /// Replace the section under `heading`, or add one just above the
    /// handoff prompt (or at the end when there is none).
    static func replaceSection(_ text: String, heading summaryHeading: String, with summary: String) throws -> String {
        var lines = lines(text)
        let end = try frontmatterEnd(lines)
        let body = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        func heading(_ title: String) -> Int? {
            lines.indices.dropFirst(end + 1).first { lines[$0].trimmingCharacters(in: .whitespaces) == title }
        }
        let promptStart = heading(promptHeading)
        if let start = heading(summaryHeading), promptStart.map({ start < $0 }) ?? true {
            let stop = lines.indices.dropFirst(start + 1).first {
                lines[$0].trimmingCharacters(in: .whitespaces).hasPrefix("## ")
            } ?? lines.count
            lines.replaceSubrange((start + 1)..<stop, with: ["", body, ""])
            return lines.joined(separator: "\n")
        }
        guard let promptStart else {
            while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
            return (lines + ["", summaryHeading, "", body, ""]).joined(separator: "\n")
        }
        lines.insert(contentsOf: [summaryHeading, "", body, ""], at: promptStart)
        return lines.joined(separator: "\n")
    }

    static func item(url: URL, text: String) -> BacklogItem {
        let fileNumber = Int(url.lastPathComponent.prefix(while: { $0.isNumber }))
        let fallbackTitle = url.deletingPathExtension().lastPathComponent
        let parsed: Parsed
        do {
            parsed = try parse(text)
        } catch let error as ParseError {
            let problem = error == .missingFrontmatter
                ? String(localized: "No front matter (the --- block at the top)")
                : String(localized: "Front matter is missing its closing ---")
            return BacklogItem(url: url, number: fileNumber, title: fallbackTitle,
                               status: .todo, problem: problem)
        } catch {
            return BacklogItem(url: url, number: fileNumber, title: fallbackTitle,
                               status: .todo, problem: error.localizedDescription)
        }
        let f = parsed.fields
        func nonEmpty(_ key: String) -> String? {
            f[key].flatMap { $0.isEmpty ? nil : $0 }
        }
        let resume = BacklogResume(fields: f)
        return BacklogItem(
            url: url,
            number: nonEmpty("id").flatMap(Int.init) ?? fileNumber,
            title: nonEmpty("title") ?? fallbackTitle,
            project: nonEmpty("project").map { ($0 as NSString).expandingTildeInPath },
            status: nonEmpty("status").flatMap(BacklogStatus.init(rawValue:)) ?? .todo,
            created: nonEmpty("created"),
            started: nonEmpty("started"),
            closed: nonEmpty("closed"),
            workspace: nonEmpty("workspace").flatMap(UUID.init(uuidString:)),
            images: parsed.images.map { ($0 as NSString).expandingTildeInPath },
            original: parsed.original,
            prompt: parsed.prompt,
            quadrant: nonEmpty("quadrant").flatMap(BacklogQuadrant.init(fileValue:)),
            rank: nonEmpty("rank").flatMap { Int($0) },
            node: nonEmpty("node"),
            after: nonEmpty("after").flatMap { Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "# "))) },
            feedback: nonEmpty("feedback"),
            reported: nonEmpty("reported"),
            verifying: nonEmpty("verifying"),
            summary: parsed.summary,
            inbox: nonEmpty("inbox"),
            isPair: nonEmpty("mode")?.lowercased() == pairMode,
            closedBy: nonEmpty("closed_by"),
            criteria: parsed.criteria,
            resume: resume,
            resumeProblem: resume == nil && nonEmpty("resume_provider") != nil ? TaskProviderError.invalidBinding.localizedDescription : nil,
            syncID: nonEmpty("sync_id"),
            originBy: nonEmpty("origin_by"),
            assignee: nonEmpty("assignee"),
            syncRev: nonEmpty("sync_rev").flatMap(Int.init),
            mapOnly: nonEmpty("map_only")?.lowercased() == "true"
        )
    }
}

extension Workspace {
    var backlogResume: BacklogResume? {
        let candidates = panes.values.sorted { $0.id.value < $1.id.value }.compactMap(BacklogResume.init(pane:))
        return candidates.first { $0.agent == PaneAgentKind.claude.rawValue } ?? candidates.first
    }
}

/// Fork: what it takes to reopen a closed to-do's agent conversation. Stored
/// as `resume_*` lines in the to-do file; the command itself is rebuilt (and
/// its pieces re-validated) by `PaneAgentKind.restoreCommand` at restore time,
/// never read back from the file as a shell line.
struct BacklogResume: Codable, Equatable {
    var agent: String
    var session: String
    var cwd: String
    var flags: [String] = []
    var codexHome: String?
    var provider: TaskProviderBinding?

    init(agent: String, session: String, cwd: String, flags: [String] = [], codexHome: String? = nil,
         provider: TaskProviderBinding? = nil) {
        self.agent = agent
        self.session = session
        self.cwd = cwd
        self.flags = flags
        self.codexHome = codexHome
        self.provider = provider
    }

    init?(pane: Pane) {
        guard let token = pane.lastAgent, PaneAgentKind(rawValue: token) != nil,
              let id = pane.sessionIds[token], PaneAgentKind.isValid(sessionId: id), !id.hasPrefix("-"),
              let cwd = pane.workingDirectory, !cwd.isEmpty else { return nil }
        self.init(agent: token, session: id, cwd: cwd, flags: pane.launchFlags[token] ?? [],
                  codexHome: pane.codexHome, provider: pane.taskProvider?.app.rawValue == token ? pane.taskProvider : nil)
    }

    init?(fields f: [String: String]) {
        guard let agent = f["resume_agent"], !agent.isEmpty,
              let session = f["resume_session"], PaneAgentKind.isValid(sessionId: session), !session.hasPrefix("-"),
              let cwd = f["resume_cwd"], !cwd.isEmpty else { return nil }
        var provider: TaskProviderBinding?
        if let encoded = f["resume_provider"], !encoded.isEmpty {
            guard let binding = try? TaskProviderBinding.decode(encoded), binding.app.rawValue == agent else { return nil }
            provider = binding
        }
        self.init(agent: agent, session: session, cwd: (cwd as NSString).expandingTildeInPath,
                  flags: (f["resume_flags"] ?? "").split(separator: " ").map(String.init),
                  codexHome: f["resume_codex_home"].flatMap { $0.isEmpty ? nil : $0 }, provider: provider)
    }

    /// Lines for `BacklogDocument.setField`, single-line values only.
    var fileFields: [(String, String)] {
        [("resume_agent", agent), ("resume_session", session), ("resume_cwd", cwd),
         ("resume_flags", flags.joined(separator: " ")), ("resume_codex_home", codexHome ?? ""),
         ("resume_provider", provider?.encoded ?? "")]
    }

    static let fieldNames: Set<String> = ["resume_agent", "resume_session", "resume_cwd", "resume_flags",
                                          "resume_codex_home", "resume_provider"]

    func writing(to text: String) throws -> String {
        try fileFields.reduce(text) { try BacklogDocument.setField($0, $1.0, $1.1) }
    }
}

// MARK: - Writing a new to-do by hand

extension BacklogDocument {
    /// Goes in 备注 so the Assistant knows the prompt is the user's own
    /// words and leaves it alone.
    static let manualNote = "在 Glint 待办面板里手动添加，提示词就是我自己写的，不用改写。"

    /// `007-glint-修拖动.md`: the same `编号-项目-任务` shape the Assistant
    /// uses, so the workspace opened from it is named `glint-修拖动`.
    static func fileName(number: Int, project: String, title: String) -> String {
        let projectPart = slug((project as NSString).lastPathComponent, limit: 16)
        let titlePart = slug(title, limit: 20)
        let parts = [projectPart, titlePart.isEmpty ? "待办" : titlePart].filter { !$0.isEmpty }
        return String(format: "%03d", number) + "-" + parts.joined(separator: "-") + ".md"
    }

    /// File-name-safe, dash-separated, at most `limit` characters.
    static func slug(_ text: String, limit: Int) -> String {
        let banned = CharacterSet(charactersIn: "/\\:*?\"<>|#`'")
            .union(.controlCharacters).union(.newlines)
        var out = ""
        for scalar in text.unicodeScalars {
            if banned.contains(scalar) { continue }
            if CharacterSet.whitespaces.contains(scalar) || scalar == "_" {
                if !out.isEmpty, !out.hasSuffix("-") { out.append("-") }
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        let trimmed = String(out.trimmingCharacters(in: CharacterSet(charactersIn: "-.")).prefix(limit))
        return trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "-."))
    }

    /// Front matter plus 原话 / 备注 / 交接提示词. The text the user typed is
    /// both the original words and the prompt; an empty text uses the title.
    static func newDocument(number: Int, title: String, project: String,
                            text: String, created: String) -> String {
        let oneLineTitle = title.components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let prompt = body.isEmpty ? oneLineTitle : body
        return """
        ---
        id: \(number)
        title: \(yamlScalar(oneLineTitle))
        project: \(yamlScalar(project))
        status: \(BacklogStatus.todo.rawValue)
        created: \(created)
        started:
        closed:
        workspace:
        images:
        ---

        \(originalHeading)

        \(prompt)

        ## 备注

        \(manualNote)

        \(promptHeading)

        \(prompt)

        """
    }

    /// A to-do written through `glint todo add`: waits for review, and
    /// carries where it hangs on the project map.
    static func newMappedDocument(number: Int, title: String, project: String, created: String,
                                  node: String?, after: Int?, said: String, note: String,
                                  prompt: String, status: BacklogStatus = .review,
                                  inbox: String? = nil, pair: Bool = false) -> String {
        let oneLineTitle = title.components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        var head = [
            "---",
            "id: \(number)",
            "title: \(yamlScalar(oneLineTitle))",
            "project: \(yamlScalar(project))",
            "status: \(status.rawValue)",
            "created: \(created)",
            "started:",
            "closed:",
            "workspace:",
            "images:",
        ]
        if let node, !node.isEmpty { head.append("node: \(node)") }
        if let after { head.append("after: \(after)") }
        if let inbox { head.append("inbox: \(inbox)") }
        if pair { head.append("mode: \(pairMode)") }
        head.append("---")
        let said = said.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        var body = ["", originalHeading, "", said.isEmpty ? oneLineTitle : said, ""]
        if !note.isEmpty { body += ["## 备注", "", note, ""] }
        body += [promptHeading, "", prompt.trimmingCharacters(in: .whitespacesAndNewlines), ""]
        return (head + body).joined(separator: "\n")
    }

    /// Quote a value only when a YAML reader would misread it bare.
    static func yamlScalar(_ value: String) -> String {
        let risky = value.contains(": ") || value.contains(" #") || value.hasSuffix(":")
            || value.first.map { "\"'[]{}&*!|>%@`,#-?".contains($0) } == true
        guard risky else { return value }
        return "\"" + value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

/// Fork: the pages of the panel's inbox area (计划中 │ 待验收 │ 搁置).
enum BacklogInboxView: String, CaseIterable {
    /// The inbox proper: on the board but not in a quadrant yet.
    case planned
    case verifying
    case parked

    static let storageKey = "glint.backlogInboxView"
}

/// Where cards sit on the four-quadrant board. Pure: the panel asks it for
/// each lane's order and for the `quadrant` / `rank` writes a drop needs.
enum BacklogBoard {
    static let rankStep = 10

    struct Placement: Equatable {
        var id: String
        var quadrant: BacklogQuadrant?
        var rank: Int?
    }

    /// Cards in one lane (nil = the inbox), in display order. In a quadrant
    /// the ones in progress come first, then the rest; each part by rank.
    /// The inbox has no ranks: by number. Parked and 待验收 cards are in
    /// neither: see `shelf`.
    static func lane(_ quadrant: BacklogQuadrant?, in items: [BacklogItem]) -> [BacklogItem] {
        let readable = items.filter { $0.problem == nil && $0.inPanel }
        guard quadrant != nil else {
            return readable.filter { $0.status.isOnBoard && $0.quadrant == nil }.sorted(by: byNumber)
        }
        let cards = readable.filter { $0.status.isOnBoard && $0.quadrant == quadrant }
        return cards.sorted { a, b in
            if (a.status == .doing) != (b.status == .doing) { return a.status == .doing }
            let ra = a.rank ?? .max, rb = b.rank ?? .max
            return ra != rb ? ra < rb : byNumber(a, b)
        }
    }

    /// What one page of the inbox area lists. 待验收 and parked cards keep
    /// the quadrant their file names (they go back there when they return)
    /// but only show here. 待验收: the longest waiting first.
    static func shelf(_ view: BacklogInboxView, in items: [BacklogItem]) -> [BacklogItem] {
        let readable = items.filter { $0.problem == nil && $0.inPanel }
        switch view {
        case .planned:
            return lane(nil, in: items)
        case .verifying:
            return readable.filter { $0.status == .verifying }.sorted { a, b in
                let ta = a.verifying ?? "", tb = b.verifying ?? ""
                return ta != tb ? ta < tb : byNumber(a, b)
            }
        case .parked:
            return readable.filter { $0.status == .parked }.sorted(by: byNumber)
        }
    }

    private static func byNumber(_ a: BacklogItem, _ b: BacklogItem) -> Bool {
        (a.number ?? .max, a.id) < (b.number ?? .max, b.id)
    }

    /// Drop `id` into `quadrant` just above `beforeID` (nil = at the end).
    /// Returns only the cards whose `quadrant` / `rank` change; the lane is
    /// renumbered 10, 20, 30… so ranks never run out of room.
    static func placements(moving id: String, to quadrant: BacklogQuadrant?, before beforeID: String?,
                           in items: [BacklogItem]) -> [Placement] {
        guard let moving = items.first(where: { $0.id == id }) else { return [] }
        guard let quadrant else {
            return moving.quadrant == nil && moving.rank == nil ? [] : [Placement(id: id)]
        }
        var list = lane(quadrant, in: items).filter { $0.id != id }
        let index = beforeID.flatMap { b in list.firstIndex { $0.id == b } } ?? list.count
        list.insert(moving, at: index)
        // In-progress stays on top whatever spot it was dropped on.
        let doing = list.filter { $0.status == .doing }
        let rest = list.filter { $0.status != .doing }
        return (doing + rest).enumerated().compactMap { offset, item in
            let rank = (offset + 1) * rankStep
            guard item.quadrant != quadrant || item.rank != rank else { return nil }
            return Placement(id: item.id, quadrant: quadrant, rank: rank)
        }
    }
}

/// How many to-dos may run at once. Lives in ~/.glint/backlog/limits.json
/// rather than UserDefaults so the Assistant agent reads the same numbers
/// (and the release and Debug builds agree). Set from Settings → Assistant.
///
/// Only a total: which to-dos go together is the user's call, so there are
/// no per-kind limits. `total` 0 means no limit. Older files may still carry
/// `heavy` / `light` keys; they're ignored and dropped on the next save.
struct BacklogLimits: Codable, Equatable {
    static let fileName = "limits.json"
    static let standard = BacklogLimits(total: 2)
    static let unlimited = 0
    static let totalRange = 1...6

    var total: Int

    var isUnlimited: Bool { total == Self.unlimited }

    /// 0 (no limit) or 1…6.
    var clamped: BacklogLimits {
        total <= 0 ? BacklogLimits(total: Self.unlimited)
            : BacklogLimits(total: min(total, Self.totalRange.upperBound))
    }

    /// Missing or unreadable file, or no `total` → the default.
    static func load(from directory: URL) -> BacklogLimits {
        let url = directory.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let total = (object["total"] as? NSNumber)?.intValue else {
            return standard
        }
        return BacklogLimits(total: total).clamped
    }

    func save(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var data = try encoder.encode(clamped)
        data.append(0x0A)
        try data.write(to: directory.appendingPathComponent(Self.fileName), options: .atomic)
    }
}

/// How many to-dos are in progress, against `BacklogLimits`. Counted only
/// from what's marked 进行中 — never guessed from terminal activity.
struct BacklogCapacity: Equatable {
    var limits: BacklogLimits
    var doing = 0

    init(_ items: [BacklogItem], limits: BacklogLimits = .standard) {
        self.limits = limits
        doing = items.filter { $0.status == .doing && $0.problem == nil }.count
    }

    /// Starting one more would go past the total. Never with no limit.
    var isFull: Bool { !limits.isUnlimited && doing >= limits.total }
    /// Slots left; nil with no limit.
    var left: Int? { limits.isUnlimited ? nil : max(0, limits.total - doing) }
}

@MainActor
final class BacklogStore: ObservableObject {
    static let panelOpenKey = "glint.backlogPanelOpen"
    static let shared = BacklogStore()

    nonisolated static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".glint/backlog", isDirectory: true)
    }

    let directory: URL
    @Published private(set) var items: [BacklogItem] = []
    @Published private(set) var limits: BacklogLimits = .standard
    /// One-line confirmation shown at the top of the panel ("prompt copied").
    @Published var notice: String?

    private var signature: [String] = []
    /// Last quadrant and rank seen per file this session. Only the panel
    /// takes a card out of a quadrant, so a file that comes back without
    /// one was overwritten by something else; `load` writes it back.
    private var knownPlacement: [String: BacklogBoard.Placement] = [:]
    private var timer: Timer?
    private var watchers = 0
    private var noticeToken = 0

    init(directory: URL = BacklogStore.defaultDirectory) {
        self.directory = directory
    }

    var capacity: BacklogCapacity { BacklogCapacity(items, limits: limits) }

    @discardableResult
    func setLimits(_ new: BacklogLimits) -> Bool {
        do {
            try new.save(to: directory)
        } catch {
            return false
        }
        reload()
        return true
    }

    // MARK: Loading

    /// Polls while the panel is on screen. The agent edits files in place
    /// (no rename), which a directory vnode watch would miss, so a cheap
    /// name+mtime+size signature check once a second is the reliable route.
    func startWatching() {
        watchers += 1
        reload()
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.reloadIfChanged() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stopWatching() {
        watchers = max(0, watchers - 1)
        guard watchers == 0 else { return }
        timer?.invalidate()
        timer = nil
    }

    private func markdownFiles() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles])) ?? []
        return urls.filter { $0.pathExtension.lowercased() == "md" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func signature(of urls: [URL]) -> [String] {
        urls.map { url in
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let mtime = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
            return "\(url.lastPathComponent)|\(mtime)|\(values?.fileSize ?? -1)"
        }
    }

    private var limitsURL: URL { directory.appendingPathComponent(BacklogLimits.fileName) }
    var doneDirectory: URL { directory.appendingPathComponent("done", isDirectory: true) }

    func reloadIfChanged() {
        let urls = markdownFiles()
        if signature(of: urls + [limitsURL]) != signature { load(urls) }
    }

    func reload() { load(markdownFiles()) }

    nonisolated private static func read(_ url: URL) -> BacklogItem {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            return BacklogItem(url: url, number: nil, title: url.lastPathComponent,
                               status: .todo, problem: String(localized: "Not a UTF-8 text file"))
        }
        return BacklogDocument.item(url: url, text: text)
    }

    private func load(_ urls: [URL], restoring: Bool = true) {
        signature = signature(of: urls + [limitsURL])
        let newLimits = BacklogLimits.load(from: directory)
        if newLimits != limits { limits = newLimits }
        let loaded = urls.map(Self.read).filter { !$0.status.isClosed }
            .sorted { ($0.number ?? .max, $0.id) < ($1.number ?? .max, $1.id) }
        if restoring, restoreOverwrittenPlacements(loaded) {
            load(markdownFiles(), restoring: false)
            return
        }
        for item in loaded where item.problem == nil {
            if let quadrant = item.quadrant {
                knownPlacement[item.id] = .init(id: item.id, quadrant: quadrant, rank: item.rank)
            }
        }
        let present = Set(loaded.map(\.id))
        knownPlacement = knownPlacement.filter { present.contains($0.key) }
        if loaded != items { items = loaded }
    }

    /// Put back a quadrant the file lost since the panel last saw it. Returns
    /// true when something was written.
    private func restoreOverwrittenPlacements(_ loaded: [BacklogItem]) -> Bool {
        var restored: [Int] = []
        for item in loaded where item.problem == nil && item.quadrant == nil {
            guard let known = knownPlacement[item.id], let quadrant = known.quadrant else { continue }
            NSLog("%@", "📖 [BacklogStore.restore] 文件丢了象限，补回 id=\(item.id) status=\(item.status.rawValue) → \(quadrant.rawValue)")
            let ok = (try? writeInPlace(item.url) { text in
                let text = try BacklogDocument.setField(text, "quadrant", quadrant.rawValue)
                return try BacklogDocument.setField(text, "rank", known.rank.map(String.init) ?? "")
            }) != nil
            // Tried once: whatever happened, don't try again for this file.
            knownPlacement[item.id] = nil
            if ok, let number = item.number { restored.append(number) }
            else if ok { restored.append(0) }
        }
        guard !restored.isEmpty else { return false }
        let names = restored.filter { $0 > 0 }.map { "#\($0)" }.joined(separator: " ")
        flash(String(localized: "Put \(names) back in its quadrant (the file was overwritten)."))
        return true
    }

    private func writeInPlace(_ url: URL, _ transform: (String) throws -> String) throws {
        let text = try String(contentsOf: url, encoding: .utf8)
        let updated = try transform(text)
        if updated != text { try Data(updated.utf8).write(to: url, options: .atomic) }
    }

    func item(id: String) -> BacklogItem? { items.first { $0.id == id } }

    /// Fork: the most recently finished to-dos (完成 only), newest first,
    /// read from done/ for the History page.
    nonisolated static func recentlyDone(in directory: URL, limit: Int = 60) -> [BacklogItem] {
        let folder = directory.appendingPathComponent("done", isDirectory: true)
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        let items = urls.filter { $0.pathExtension.lowercased() == "md" }.compactMap { url -> BacklogItem? in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            let item = BacklogDocument.item(url: url, text: text)
            return item.problem == nil && item.status == .done ? item : nil
        }
        return Array(items.sorted { ($0.closed ?? "", $0.number ?? 0) > ($1.closed ?? "", $1.number ?? 0) }.prefix(limit))
    }

    func waitingFor(_ item: BacklogItem) -> Int? {
        guard item.status == .todo, item.reported == nil, let after = item.after,
              items.contains(where: { $0.number == after && $0.problem == nil }) else { return nil }
        return after
    }

    // MARK: Editing

    /// Read the file fresh (the agent may have just written it), apply the
    /// transform, write it back atomically.
    @discardableResult
    private func rewrite(_ item: BacklogItem, _ transform: (String) throws -> String) -> Bool {
        do {
            try writeInPlace(item.url, transform)
            reload()
            TeamRelayStore.shared.notifyLocalBacklogChanged()
            return true
        } catch {
            reload()
            return false
        }
    }

    /// Drop a card into a quadrant (nil = back to the inbox) above
    /// `beforeID`. A parked card must be unparked before placing it in a
    /// quadrant; a 待验收 one has to be sent back first.
    @discardableResult
    func place(_ id: String, in quadrant: BacklogQuadrant?, before beforeID: String?) -> Bool {
        guard let moving = item(id: id), moving.problem == nil, moving.status != .verifying,
              quadrant == nil || moving.status != .parked else { return false }
        let changes = BacklogBoard.placements(moving: id, to: quadrant, before: beforeID, in: items)
        NSLog("%@", "📖 [BacklogStore.place] id=\(id) status=\(moving.status.rawValue) 原象限=\(moving.quadrant?.rawValue ?? "nil") → \(quadrant?.rawValue ?? "收件箱") before=\(beforeID ?? "末尾") 写入=\(changes.map { "\($0.id):\($0.quadrant?.rawValue ?? "nil")" })")
        var ok = true
        for change in changes {
            guard let target = item(id: change.id) else { continue }
            do {
                try writeInPlace(target.url) { text in
                    let text = try BacklogDocument.setField(text, "quadrant", change.quadrant?.rawValue ?? "")
                    return try BacklogDocument.setField(text, "rank", change.rank.map(String.init) ?? "")
                }
                knownPlacement[change.id] = change.quadrant == nil ? nil : change
            } catch {
                ok = false
            }
        }
        reload()
        return ok
    }

    @discardableResult
    func setStatus(_ item: BacklogItem, _ status: BacklogStatus, now: Date = Date()) -> Bool {
        if status.isClosed { return close(item, as: status, now: now) }
        NSLog("%@", "📖 [BacklogStore.setStatus] id=\(item.id) \(item.status.rawValue) → \(status.rawValue) 文件里的象限=\(self.item(id: item.id)?.quadrant?.rawValue ?? "nil") 已知象限=\(knownPlacement[item.id]?.quadrant?.rawValue ?? "nil")")
        return rewrite(item) { text in
            var text = try BacklogDocument.setField(text, "status", status.rawValue)
            // 进行中 ⇄ 待验收 keeps the workspace; anything else lets it go.
            if !status.holdsWorkspace, item.status.holdsWorkspace {
                text = try BacklogDocument.setField(text, "started", "")
                text = try BacklogDocument.setField(text, "workspace", "")
            }
            if status == .verifying, item.status != .verifying {
                text = try BacklogDocument.setField(text, "verifying", Self.minuteString(now))
            } else if status != .verifying, item.verifying != nil {
                text = try BacklogDocument.setField(text, "verifying", "")
            }
            // Sent back to be worked on again: the agent's "finished" no longer holds.
            if item.reported != nil {
                text = try BacklogDocument.setField(text, "reported", "")
            }
            return text
        }
    }

    enum ParkResult: Equatable { case parked, missingSession, failed }

    func park(_ item: BacklogItem, in store: WorkspaceStore) -> ParkResult {
        let fresh = Self.read(item.url)
        guard fresh.problem == nil, !fresh.status.isClosed, fresh.status != .parked else { return .failed }
        if let id = fresh.workspace, fresh.status.holdsWorkspace {
            guard !store.workspaces.contains(where: { $0.id == id && $0.isPinned }) else { return .failed }
            guard store.captureBacklogSessions(id) else { return .missingSession }
        }
        // Keep the original link and start time. Closing only after the write
        // succeeds leaves the running terminal alone if the file can't be saved.
        guard rewrite(fresh, { text in
            var text = try BacklogDocument.setField(text, "status", BacklogStatus.parked.rawValue)
            if fresh.verifying != nil { text = try BacklogDocument.setField(text, "verifying", "") }
            return fresh.reported == nil ? text : try BacklogDocument.setField(text, "reported", "")
        }) else { return .failed }
        if let id = fresh.workspace, fresh.status.holdsWorkspace { store.parkBacklogWorkspace(id) }
        PairRegistry.shared.invalidate()
        return .parked
    }

    enum UnparkResult: Equatable {
        case restored(UUID, missingSession: Bool)
        case returnedToTodo(missingWorkspace: Bool)
        case atCapacity
        case failed
    }

    func unpark(_ item: BacklogItem, in store: WorkspaceStore, allowOverCapacity: Bool = false) -> UnparkResult {
        reloadIfChanged()
        let fresh = Self.read(item.url)
        guard fresh.problem == nil, fresh.status == .parked else { return .failed }
        guard let id = fresh.workspace, store.workspaces.contains(where: { $0.id == id }) else {
            guard rewrite(fresh, { text in
                var text = try BacklogDocument.setField(text, "status", BacklogStatus.todo.rawValue)
                if fresh.started != nil { text = try BacklogDocument.setField(text, "started", "") }
                if fresh.workspace != nil { text = try BacklogDocument.setField(text, "workspace", "") }
                return text
            }) else { return .failed }
            return .returnedToTodo(missingWorkspace: fresh.workspace != nil)
        }
        guard allowOverCapacity || !capacity.isFull else { return .atCapacity }
        guard rewrite(fresh, { try BacklogDocument.setField($0, "status", BacklogStatus.doing.rawValue) }) else {
            return .failed
        }
        let pairRun = fresh.number.flatMap { number -> PairRun? in
            guard fresh.isPair else { return nil }
            let run = PairRun(number: number, backlogDirectory: directory)
            return FileManager.default.fileExists(atPath: run.specFile.path) ? run : nil
        }
        let missingSession = store.restoreBacklogWorkspace(id, pairRun: pairRun)
        PairRegistry.shared.invalidate()
        return .restored(id, missingSession: missingSession)
    }

    @discardableResult
    func savePrompt(_ item: BacklogItem, _ prompt: String) -> Bool {
        rewrite(item) { try BacklogDocument.replacePrompt($0, with: prompt) }
    }

    /// Review → 待办, saving the edited prompt in the same write.
    @discardableResult
    func approve(_ item: BacklogItem, prompt: String) -> Bool {
        rewrite(item) { text in
            let text = try BacklogDocument.replacePrompt(text, with: prompt)
            return try BacklogDocument.setField(text, "status", BacklogStatus.todo.rawValue)
        }
    }

    /// An agent can exit to its shell, or its workspace can be deleted, before
    /// the user marks the task done. Keep that ID separate from shell restore.
    func saveSession(_ resume: BacklogResume, workspace: UUID) {
        reloadIfChanged()
        guard let item = items.first(where: { $0.workspace == workspace && $0.status.holdsWorkspace }),
              item.resume != resume else { return }
        rewrite(item) { text in
            let current = BacklogDocument.item(url: item.url, text: text)
            guard current.workspace == workspace, current.status.holdsWorkspace else { return text }
            return try resume.writing(to: text)
        }
    }

    /// Mark 完成 and move the file into done/ (never overwriting a file there).
    @discardableResult
    func markDone(_ item: BacklogItem) -> Bool { close(item, as: .done) }

    func markDoneAndCloseWorkspace(_ item: BacklogItem, in store: WorkspaceStore) {
        let fresh = Self.read(item.url)
        guard fresh.status.holdsWorkspace, let id = fresh.workspace, id == item.workspace,
              store.workspaces.contains(where: { $0.id == id && !$0.archived }) else { return }
        store.deleteWorkspace(id) { [self] in
            let current = Self.read(fresh.url)
            guard current.status.holdsWorkspace, current.workspace == id else { return false }
            guard store.captureBacklogSessions(id) else {
                flash(String(localized: "An Agent pane has no confirmed session ID. The workspace was left open to keep the session running."))
                return false
            }
            let resume = store.workspaces.first { $0.id == id }?.backlogResume
            return close(current, as: .done, resume: resume)
        }
    }

    func drop(_ item: BacklogItem, in store: WorkspaceStore) {
        guard close(item, as: .dropped), item.status == .parked, let id = item.workspace else { return }
        store.releaseParkedBacklogWorkspace(id)
    }

    /// 完成 or 放弃: set the status and the `closed` time, then move the
    /// file into done/.
    @discardableResult
    func close(_ item: BacklogItem, as status: BacklogStatus, now: Date = Date(),
               resume: BacklogResume? = nil) -> Bool {
        precondition(status.isClosed)
        var resume = resume
        if resume == nil, status == .done, let id = item.workspace {
            resume = WorkspaceStore.current?.backlogResume(workspace: id)
        }
        knownPlacement[item.id] = nil
        guard rewrite(item, { text in
            var text = try BacklogDocument.setField(text, "status", status.rawValue)
            text = try BacklogDocument.setField(text, "closed", Self.minuteString(now))
            return try resume?.writing(to: text) ?? text
        }) else {
            return false
        }
        let moved = (try? Self.move(item.url, into: doneDirectory, closedAt: now)) != nil
        PairRegistry.shared.invalidate()
        reload()
        TeamRelayStore.shared.notifyLocalBacklogChanged()
        return moved
    }

    /// Move into `folder` under the same name, or `name-2.md`, `-3`… when
    /// taken.
    nonisolated static func move(_ url: URL, into folder: URL, closedAt: Date) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var target = folder.appendingPathComponent(url.lastPathComponent)
        var n = 2
        while fm.fileExists(atPath: target.path) {
            let stem = url.deletingPathExtension().lastPathComponent
            target = folder.appendingPathComponent("\(stem)-\(n).md")
            n += 1
        }
        try fm.moveItem(at: url, to: target)
        let item = read(target)
        if item.status == .done {
            BacklogHistory.Entry(done: item, at: closedAt).save(in: url.deletingLastPathComponent())
        }
    }

    // MARK: Adding

    /// Largest number among the to-dos here and in done/, from the
    /// `007-` file-name prefix the Assistant and the panel both use.
    func highestNumber() -> Int { Self.highestNumber(in: directory) }

    nonisolated static func highestNumber(in directory: URL) -> Int {
        let fm = FileManager.default
        let dirs = [directory, directory.appendingPathComponent("done", isDirectory: true)]
        let names = dirs.flatMap { (try? fm.contentsOfDirectory(atPath: $0.path)) ?? [] }
        return names.compactMap { name -> Int? in
            guard name.lowercased().hasSuffix(".md") else { return nil }
            return Int(name.prefix(while: { $0.isASCII && $0.isNumber }))
        }.max() ?? 0
    }

    enum AddError: Error, Equatable {
        case emptyTitle
        case writeFailed
    }

    /// Write a to-do the user typed into the panel: straight to 待办 (their
    /// own words need no review). Never overwrites: if the Assistant took
    /// the same number a moment ago, the next one is used.
    func add(title: String, project: String, text: String,
             today: Date = Date(), firstNumber: Int? = nil) -> Result<BacklogItem, AddError> {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return .failure(.emptyTitle) }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return .failure(.writeFailed)
        }
        var number = firstNumber ?? highestNumber() + 1
        for _ in 0..<20 {
            let url = directory.appendingPathComponent(
                BacklogDocument.fileName(number: number, project: project, title: title))
            let document = BacklogDocument.newDocument(number: number, title: title, project: project,
                                                       text: text, created: Self.dayString(today))
            do {
                try Data(document.utf8).write(to: url, options: .withoutOverwriting)
            } catch CocoaError.fileWriteFileExists {
                number += 1
                continue
            } catch {
                return .failure(.writeFailed)
            }
            reload()
            guard let item = item(id: url.lastPathComponent) else { return .failure(.writeFailed) }
            return .success(item)
        }
        return .failure(.writeFailed)
    }

    // MARK: Starting

    enum StartError: Error, Equatable {
        case needsReview
        case parked
        case verifying
        case noProject
        case projectMissing(String)
        case createFailed
        case writeFailed
        case provider(String)

        var message: String {
            switch self {
            case let .provider(message): return message
            case .needsReview: return String(localized: "Review the prompt before starting this to-do.")
            case .parked: return String(localized: "Unpark this to-do before starting it.")
            case .verifying: return String(localized: "Send this to-do back to In Progress before starting it again.")
            case .noProject: return String(localized: "This to-do has no project folder.")
            case let .projectMissing(path): return String(localized: "Project folder not found: \(path)")
            case .createFailed: return String(localized: "Couldn't create the workspace.")
            case .writeFailed: return String(localized: "The workspace is open, but the to-do file couldn't be updated.")
            }
        }
    }

    static func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    nonisolated static func dayString(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    /// `2026-12-08 14:30`, local time: what `started` and `closed` hold.
    nonisolated static func minuteString(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }

    /// Reads `2026-12-08 14:30` or a bare `2026-12-08` (start of that day).
    /// `hasTime` tells the two apart: only full values give a duration.
    nonisolated static func parseStamp(_ value: String?) -> (date: Date, hasTime: Bool)? {
        guard let value = value?.trimmingCharacters(in: .whitespaces), value.count >= 10 else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd HH:mm"
        if let date = f.date(from: String(value.prefix(16))) { return (date, true) }
        f.dateFormat = "yyyy-MM-dd"
        if let date = f.date(from: String(value.prefix(10))) { return (date, false) }
        return nil
    }

    /// New workspace in the project folder, named after the to-do, file
    /// marked 进行中. The agent (CC 开工 = Claude Code, CX 开工 = Codex;
    /// commands in Settings → Assistant) is launched there with the prompt
    /// as its first message. The prompt also goes on the clipboard, and
    /// Glint types it in itself if the agent comes up without it
    /// (`WorkspaceStore.watchStartPrompt`). An empty command = the old way:
    /// clipboard only. The capacity warning is the caller's job (it's a
    /// question for the user, not a refusal).
    func start(_ item: BacklogItem, in store: WorkspaceStore, agent: StartAgent = .claude,
               models: StartModels = StartModels(),
               today: Date = Date(), launch: String? = nil,
               copy: (String) -> Void = BacklogStore.copyToPasteboard) -> Result<UUID, StartError> {
        if let problem = startProblem(item) { return .failure(problem) }
        guard let project = item.project else { return .failure(.noProject) }
        let raw = (launch ?? BacklogStart.savedCommand(agent)).trimmingCharacters(in: .whitespacesAndNewlines)
        let binding: TaskProviderBinding?
        do { binding = try models.providerBinding(agent) }
        catch { return .failure(.provider(error.localizedDescription)) }
        if binding != nil && raw.isEmpty { return .failure(.provider(TaskProviderError.command.localizedDescription)) }
        let model = binding?.model ?? models.resolved(agent)
        let original = BacklogStart.withModel(BacklogStart.launchCommand(raw, agent: agent), model)
        let command = binding.map { $0.command(original, helper: ControlCLIIntegration.executableURL.path) } ?? original
        var input: String?
        if !command.isEmpty, !item.prompt.isEmpty {
            let file = promptFile(for: item)
            if writePrompt(item.prompt, to: file) {
                input = BacklogStart.commandLine(command, promptFile: file, agent: agent)
            }
        }
        let workspaceID: UUID
        switch store.controlCreateWorkspace(cwd: project, name: item.workspaceName, initialInput: input, provider: binding) {
        case let .success(created): workspaceID = created.workspace
        case .failure: return .failure(.createFailed)
        }
        if !item.prompt.isEmpty { copy(item.prompt) }
        guard markStarted(item, workspace: workspaceID, today: today, pair: false) else {
            return .failure(.writeFailed)
        }
        if input != nil {
            store.watchStartPrompt(item.prompt, workspace: workspaceID, pane: PaneID(value: 0))
            var name = original.split(separator: " ").first.map(String.init) ?? original
            if let model { name += " (\(model))" }
            flash(String(localized: "Started \(name) with the prompt. It's on the clipboard too."))
        } else {
            flash(String(localized: "Prompt copied. Paste it into the new workspace."))
        }
        return .success(workspaceID)
    }

    /// Pair start (双终端开工): the same as `start` — workspace, 进行中,
    /// inbox, one slot — but nobody has to watch it. Claude Code (the CC
    /// start command, with Edit / Write turned off) runs in the right pane
    /// with a prompt Glint writes: set the finish line, hand the work to
    /// Codex with `glint pair run` (`codex exec` in the background), check
    /// it, send it back or commit and close it. The left pane shows Codex's
    /// output as it runs. Marks the to-do `mode: pair`, since
    /// `glint todo done` only works on those.
    func startPair(_ item: BacklogItem, in store: WorkspaceStore, models: StartModels = StartModels(),
                   today: Date = Date(),
                   reviewer: String = BacklogStart.savedCommand(.claude)) -> Result<UUID, StartError> {
        if let problem = startProblem(item) { return .failure(problem) }
        guard let project = item.project else { return .failure(.noProject) }
        guard let number = item.number else { return .failure(.writeFailed) }
        let run = PairRun(number: number, backlogDirectory: directory)
        let claudeProvider: TaskProviderBinding?, codexProvider: TaskProviderBinding?
        do {
            claudeProvider = try models.providerBinding(.claude)
            codexProvider = try (item.status == .doing ? run.savedProvider() : nil) ?? models.providerBinding(.codex)
        } catch { return .failure(.provider(error.localizedDescription)) }
        // A fresh start begins a new Codex session; reopening one in
        // progress carries on with the same one.
        // Codex's model goes in N.json for `glint pair run` to read.
        guard run.prepare(project: project, fresh: item.status != .doing,
                          codexModel: codexProvider?.model ?? models.resolved(.codex), codexProvider: codexProvider) else { return .failure(.writeFailed) }
        let file = PairStart.reviewerPromptFile(for: item, in: directory)
        let original = BacklogStart.withModel(PairStart.reviewerCommand(reviewer), claudeProvider?.model ?? models.resolved(.claude))
        let reviewerCommand = claudeProvider.map { $0.command(original, helper: ControlCLIIntegration.executableURL.path) } ?? original
        let reviewerLine = PairStart.reviewerCommandLine(reviewerCommand, promptFile: file)
        let workspaceID: UUID
        switch store.controlCreatePairWorkspace(cwd: project, name: item.workspaceName,
                                                run: run, reviewerInput: reviewerLine, reviewerProvider: claudeProvider, workerProvider: codexProvider) {
        case let .success(id): workspaceID = id
        case .failure: return .failure(.createFailed)
        }
        // Written before the run loop turns, so before the shell reads it.
        let prompt = PairStart.reviewerPrompt(item: item, logFile: run.logFile)
        guard writePrompt(prompt, to: file) else { return .failure(.writeFailed) }
        guard markStarted(item, workspace: workspaceID, today: today, pair: true) else {
            return .failure(.writeFailed)
        }
        PairRegistry.shared.invalidate()
        store.watchStartPrompt(prompt, workspace: workspaceID, pane: PairStart.reviewerPane)
        let name = original.split(separator: " ").first.map(String.init) ?? original
        flash(String(localized: "Started \(name) to run this with Codex. Codex's output is on the left."))
        return .success(workspaceID)
    }

    private func startProblem(_ item: BacklogItem) -> StartError? {
        guard item.status != .review else { return .needsReview }
        guard item.status != .parked else { return .parked }
        guard item.status != .verifying else { return .verifying }
        guard let project = item.project else { return .noProject }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: project, isDirectory: &isDir), isDir.boolValue else {
            return .projectMissing(project)
        }
        return nil
    }

    private func writePrompt(_ text: String, to file: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try Data((text + "\n").utf8).write(to: file, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    func markDesktopStarted(_ item: BacklogItem, today: Date = Date()) -> Bool {
        let fresh = Self.read(item.url)
        guard fresh.problem == nil, fresh.reported == nil, fresh.status == .todo || fresh.status == .doing,
              fresh.status == item.status, fresh.workspace == item.workspace,
              fresh.project == item.project, fresh.prompt == item.prompt else { return false }
        return markStarted(fresh, workspace: nil, today: today, pair: false)
    }

    private func markStarted(_ item: BacklogItem, workspace: UUID?, today: Date, pair: Bool) -> Bool {
        rewrite(item) { text in
            var text = try BacklogDocument.removeFields(text, BacklogResume.fieldNames)
            text = try BacklogDocument.setField(text, "status", BacklogStatus.doing.rawValue)
            text = try BacklogDocument.setField(text, "started", Self.minuteString(today))
            // Started from the map: it's on today's list from now on.
            if (item.node != nil || item.mapOnly), item.inbox == nil {
                text = try BacklogDocument.setField(text, "inbox", Self.minuteString(today))
            }
            if item.mapOnly {
                text = try BacklogDocument.removeFields(text, ["map_only"])
            }
            if pair, !item.isPair {
                text = try BacklogDocument.setField(text, "mode", BacklogDocument.pairMode)
            }
            return try BacklogDocument.setField(text, "workspace", workspace?.uuidString ?? "")
        }
    }

    /// The map card's 确定性任务 switch: `mode: pair` on or off.
    @discardableResult
    func setPair(_ item: BacklogItem, _ on: Bool) -> Bool {
        guard item.isPair != on else { return true }
        return rewrite(item) { try BacklogDocument.setField($0, "mode", on ? BacklogDocument.pairMode : "") }
    }

    /// Where the prompt goes for the start command to read: the agent gets
    /// it as its first message, and the terminal shows a short command
    /// instead of the whole prompt.
    func promptFile(for item: BacklogItem) -> URL {
        directory.appendingPathComponent("prompts", isDirectory: true)
            .appendingPathComponent(BacklogStart.promptFileName(for: item.url))
    }

    /// Map → panel: on today's list. Keeps everything else as it is.
    @discardableResult
    func moveToInbox(_ item: BacklogItem, now: Date = Date()) -> Bool {
        let fresh = Self.read(item.url)
        guard fresh.problem == nil, !fresh.status.isClosed else { return false }
        if fresh.inbox != nil && !fresh.mapOnly { return true }
        return rewrite(item) { text in
            var text = try BacklogDocument.setField(text, "inbox", Self.minuteString(now))
            if fresh.mapOnly {
                text = try BacklogDocument.removeFields(text, ["map_only"])
            }
            return text
        }
    }

    @discardableResult
    func removeFromInbox(_ item: BacklogItem) -> Bool {
        let fresh = Self.read(item.url)
        guard fresh.canRemoveFromInbox else { return false }
        knownPlacement[item.id] = nil
        return rewrite(item) { text in
            var text = try BacklogDocument.removeFields(text, ["inbox", "quadrant", "rank"])
            if fresh.node == nil && fresh.syncID != nil {
                text = try BacklogDocument.setField(text, "map_only", "true")
            }
            return text
        }
    }

    /// Planned on the map, not in the panel yet.
    var onlyOnMap: [BacklogItem] { items.filter { !$0.inPanel && !$0.status.isClosed } }

    func copyPrompt(_ item: BacklogItem) {
        Self.copyToPasteboard(item.prompt)
        flash(String(localized: "Prompt copied."))
    }

    func flash(_ message: String) {
        noticeToken += 1
        let token = noticeToken
        notice = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, self.noticeToken == token else { return }
            self.notice = nil
        }
    }

    func reveal(_ item: BacklogItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }
}

/// Fork: did the agent 开工 launched get its first prompt? Pure logic
/// for `WorkspaceStore.watchStartPrompt`.
enum StartPromptCheck {
    enum Action: Equatable { case done, wait, type, giveUp }

    /// Anything but idle means the agent has been given something to do.
    static func promptTaken(_ status: PaneAgentStatus) -> Bool {
        switch status {
        case .idle: return false
        case .thinking, .tool, .compacting, .needsPermission, .needsReply, .justCompleted, .failed: return true
        }
    }

    /// Type the prompt in only when Glint knows an agent is sitting idle
    /// in the pane: with no status it may still be a shell, and the prompt
    /// would run as commands.
    static func decide(status: PaneAgentStatus?, surfaceLive: Bool, userTyped: Bool, lastTry: Bool) -> Action {
        if userTyped { return .done }
        if let status, promptTaken(status) { return .done }
        if status == .idle, surfaceLive { return .type }
        return lastTry ? .giveUp : .wait
    }
}

/// Fork: which agent 开工 launches. MN 开工 / CX 开工 / CC 开工 on the cards.
enum StartAgent: Equatable {
    case claude, codex, agy
}

enum StartKind: String, CaseIterable {
    case desktop, agy, codex, claude, pair

    /// The main (rightmost-lit) one for a to-do: the pair start on a
    /// deterministic one, else CC 开工.
    static func primary(for item: BacklogItem) -> StartKind { item.isPair ? .pair : .claude }
}

struct StartButtonLayout: RawRepresentable, Equatable {
    static let key = "glint.backlog.startButtons"
    private(set) var order = StartKind.allCases
    var hidden: Set<StartKind> = []
    var visible: [StartKind] { order.filter { !hidden.contains($0) } }

    init() {}

    init(rawValue: String) {
        order = []
        for token in rawValue.split(separator: ",") {
            let disabled = token.hasPrefix("-")
            guard let kind = StartKind(rawValue: String(token.dropFirst(disabled ? 1 : 0))),
                  !order.contains(kind) else { continue }
            order.append(kind)
            if disabled { hidden.insert(kind) }
        }
        order += StartKind.allCases.filter { !order.contains($0) }
    }

    var rawValue: String {
        order.map { (hidden.contains($0) ? "-" : "") + $0.rawValue }.joined(separator: ",")
    }

    mutating func move(_ kind: StartKind, by offset: Int) {
        guard let index = order.firstIndex(of: kind), order.indices.contains(index + offset) else { return }
        order.swapAt(index, index + offset)
    }

    func primary(_ preferred: StartKind) -> StartKind? {
        hidden.contains(preferred) ? visible.first : preferred
    }
}

/// Fork: one model on a start button's menu: the exact ID passed to
/// `--model` and the user's note on when to use it.
struct StartModelOption: Codable, Hashable {
    var model: String
    var note: String
}

/// Fork: which model 开工 asks for. nil = the default in Settings →
/// Assistant (which may itself be "the agent's own setting": no flag).
/// The hover menus on the start buttons fill these in.
struct StartModels: Equatable {
    var desktop: String?
    var claude: String?
    var codex: String?
    var agy: String?
    var claudeProvider: StartProviderSelection
    var codexProvider: StartProviderSelection

    init(claude: String? = nil, codex: String? = nil, agy: String? = nil, desktop: String? = nil,
         claudeProvider: StartProviderSelection = .configuredDefault,
         codexProvider: StartProviderSelection = .configuredDefault) {
        self.desktop = desktop
        self.claude = claude
        self.codex = codex
        self.agy = agy
        self.claudeProvider = claudeProvider
        self.codexProvider = codexProvider
    }

    func providerBinding(_ agent: StartAgent, defaults: UserDefaults = .standard,
                         providers: CCSwitchProviders = CCSwitchProviders(),
                         lookup: (TaskProviderApp, String) throws -> TaskProviderBinding = TaskProviders.binding) throws -> TaskProviderBinding? {
        guard agent != .agy else { return nil }
        let app: TaskProviderApp = agent == .claude ? .claude : .codex
        let selection = agent == .claude ? claudeProvider : codexProvider
        let id: String
        switch selection {
        case .current: return nil
        case .provider(let selected): id = selected
        case .configuredDefault:
            guard let selected = StartProviderPreferences.load(app, defaults: defaults).defaultID else { return nil }
            let catalog = TaskProviderCatalog.load(app: app, reader: providers)
            guard catalog.availability != .notInstalled else { return nil }
            try catalog.validate(selected)
            id = selected
        }
        return try lookup(app, id)
            .selecting(model: agent == .claude ? claude : codex, fallback: BacklogStart.defaultModel(agent, defaults))
    }

    func resolved(_ agent: StartAgent, _ defaults: UserDefaults = .standard) -> String? {
        let picked: String?
        switch agent {
        case .claude: picked = claude
        case .codex: picked = codex
        case .agy: picked = agy
        }
        let model = picked?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let model, !model.isEmpty { return model }
        return BacklogStart.defaultModel(agent, defaults)
    }
}

/// Fork: what 开工 types into the new workspace. Kept in UserDefaults:
/// a per-machine preference (`cc`, `cx`, `claude`, `codex`, `agy`…), not shared data.
enum BacklogStart {
    static let commandKey = "glint.backlog.startCommand"
    static let defaultCommand = "claude"
    static let codexCommandKey = "glint.backlog.codexStartCommand"
    static let defaultCodexCommand = "codex"
    static let agyCommandKey = "glint.backlog.agyStartCommand"
    static let defaultAgyCommand = "agy --dangerously-skip-permissions"

    /// The models offered on hover, one list per agent: exact model IDs
    /// (what `--model` takes) with the user's own note ("most tasks",
    /// "hard"…). Stored as JSON. The default is what a plain click uses;
    /// empty = no `--model`, the agent's own setting.
    static let claudeModelListKey = "glint.backlog.claudeModelList"
    static let codexModelListKey = "glint.backlog.codexModelList"
    static let agyModelListKey = "glint.backlog.agyModelList"
    static let desktopModelListKey = "glint.backlog.desktopModelList"
    static let desktopDefaultModelKey = "glint.backlog.desktopDefaultModel"
    static let desktopModelList = encodeModels([
        "Gemini Neon", "Gemini Carbon", "Gemini Helium", "Gemini Hydrogen",
        "Orchestrator", "Claude Opus 5.5", "Claude Sonnet 5.5"
    ].map { StartModelOption(model: $0, note: "") })
    static let claudeDefaultModelKey = "glint.backlog.claudeDefaultModel"
    static let codexDefaultModelKey = "glint.backlog.codexDefaultModel"
    static let agyDefaultModelKey = "glint.backlog.agyDefaultModel"

    static func modelListKey(_ agent: StartAgent) -> String {
        switch agent {
        case .claude: return claudeModelListKey
        case .codex: return codexModelListKey
        case .agy: return agyModelListKey
        }
    }

    static func defaultModelKey(_ agent: StartAgent) -> String {
        switch agent {
        case .claude: return claudeDefaultModelKey
        case .codex: return codexDefaultModelKey
        case .agy: return agyDefaultModelKey
        }
    }

    /// The list until the user edits it.
    static func seedModels(_ agent: StartAgent) -> [StartModelOption] {
        switch agent {
        case .claude:
            return [StartModelOption(model: "claude-opus-5-5", note: String(localized: "Most tasks")),
                    StartModelOption(model: "claude-fable-5-2", note: String(localized: "Hard")),
                    StartModelOption(model: "claude-sonnet-5-5", note: String(localized: "Light work"))]
        case .codex:
            return [StartModelOption(model: "gpt-6.3-astra", note: String(localized: "Everyday")),
                    StartModelOption(model: "gpt-6.2-sol", note: String(localized: "Light work"))]
        case .agy:
            return [StartModelOption(model: "gemini-4-neon-high", note: String(localized: "Most tasks")),
                    StartModelOption(model: "gemini-4-neon-xhigh", note: String(localized: "Hard")),
                    StartModelOption(model: "gemini-4-carbon-high", note: String(localized: "Everyday")),
                    StartModelOption(model: "gemini-4-hydrogen-high", note: String(localized: "Light work"))]
        }
    }

    static func seedDefaultModel(_ agent: StartAgent) -> String {
        seedModels(agent).first?.model ?? ""
    }

    static func seedModelList(_ agent: StartAgent) -> String { encodeModels(seedModels(agent)) }

    static func models(_ agent: StartAgent, _ defaults: UserDefaults = .standard) -> [StartModelOption] {
        decodeModels(defaults.string(forKey: modelListKey(agent)) ?? seedModelList(agent))
    }

    static func defaultModel(_ agent: StartAgent, _ defaults: UserDefaults = .standard) -> String? {
        let value = (defaults.string(forKey: defaultModelKey(agent)) ?? seedDefaultModel(agent))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    static func encodeModels(_ models: [StartModelOption]) -> String {
        guard let data = try? JSONEncoder().encode(models) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Rows with no model ID (half-typed in Settings) and repeats are dropped.
    static func decodeModels(_ text: String) -> [StartModelOption] {
        let raw = (try? JSONDecoder().decode([StartModelOption].self, from: Data(text.utf8))) ?? []
        var seen = Set<String>()
        return raw.compactMap { option in
            let model = option.model.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !model.isEmpty, seen.insert(model).inserted else { return nil }
            return StartModelOption(model: model, note: option.note.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// `claude` + `opus` → `claude --model opus`. Both Claude Code and Codex
    /// take `--model`. A model already in the command is replaced, so the
    /// picked one wins. Names like `opus[1m]` are quoted (zsh globs `[]`).
    static func withModel(_ command: String, _ model: String?) -> String {
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let model = model?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty,
              !command.isEmpty else { return command }
        var tokens: [String] = []
        var skipNext = false
        for token in command.split(whereSeparator: \.isWhitespace).map(String.init) {
            if skipNext { skipNext = false; continue }
            if token == "--model" || token == "-m" { skipNext = true; continue }
            if token.hasPrefix("--model=") { continue }
            tokens.append(token)
        }
        return (tokens + ["--model", shellWord(model)]).joined(separator: " ")
    }

    static func shellWord(_ text: String) -> String {
        let plain = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.:/@+=")
        return text.allSatisfy(plain.contains) ? text : quote(text)
    }

    /// Empty means the old way: prompt on the clipboard, nothing launched.
    static func savedCommand(_ agent: StartAgent = .claude, _ defaults: UserDefaults = .standard) -> String {
        switch agent {
        case .claude: return defaults.string(forKey: commandKey) ?? defaultCommand
        case .codex: return defaults.string(forKey: codexCommandKey) ?? defaultCodexCommand
        case .agy: return defaults.string(forKey: agyCommandKey) ?? defaultAgyCommand
        }
    }

    /// Codex 0.157+ runs the TUI against a shared daemon whose hooks carry
    /// the env of whichever pane started it, so Glint would never see this
    /// pane's status (AGENTS.md item 7): CX 开工 always adds `--no-daemon`.
    static let noDaemonFlag = "--no-daemon"

    static func launchCommand(_ raw: String, agent: StartAgent) -> String {
        let command = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard agent == .codex, !command.isEmpty else { return command }
        let tokens = command.split(whereSeparator: \.isWhitespace).map(String.init)
        return tokens.contains(noDaemonFlag) ? command : command + " " + noDaemonFlag
    }

    /// `179-glint-开工发提示词慢.md` → `179-glint-1a2b3c4d.md`. A short ASCII
    /// stem keeps the command compact on screen and avoids zsh metacharacters.
    /// The hash of the original stem keeps names apart.
    static func promptFileName(for url: URL, suffix: String = "") -> String {
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.isEmpty ? "md" : url.pathExtension
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        var ascii = String(stem.map { allowed.contains($0) ? $0 : "-" })
        while ascii.contains("--") { ascii = ascii.replacingOccurrences(of: "--", with: "-") }
        ascii = ascii.trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        if ascii != stem {
            var hash: UInt32 = 2_166_136_261   // FNV-1a: stable across launches
            for byte in stem.utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
            let tag = String(format: "%08x", hash)
            ascii = ascii.isEmpty ? tag : ascii + "-" + tag
        }
        return ascii + suffix + "." + ext
    }

    /// `~/'.glint/backlog/prompts/165 x.md'`: short on screen, safe in zsh.
    static func shellPath(_ url: URL) -> String {
        let path = url.path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home + "/") { return "~/" + quote(String(path.dropFirst(home.count + 1))) }
        return quote(path)
    }

    /// `claude "$(cat ~/'.glint/backlog/prompts/165-x.md')"`: the shell
    /// reads the file, so the prompt's quotes and newlines arrive intact.
    /// Antigravity CLI (`agy`) takes its interactive initial prompt via `-i`.
    static func commandLine(_ command: String, promptFile: URL, agent: StartAgent = .claude) -> String {
        switch agent {
        case .agy:
            return "\(command) -i \"$(cat \(shellPath(promptFile)))\""
        case .claude, .codex:
            return "\(command) \"$(cat \(shellPath(promptFile)))\""
        }
    }

    static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
