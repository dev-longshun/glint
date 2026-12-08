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
    case todo = "待办"
    case parked = "搁置"
    case done = "完成"
    /// Decided not to do it after all. Closed like 完成: moved into done/.
    case dropped = "放弃"

    /// Can sit in a quadrant. Parked stays in the inbox; closed ones live
    /// in done/.
    var isOnBoard: Bool { self == .review || self == .todo || self == .doing }
    var isClosed: Bool { self == .done || self == .dropped }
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

    struct Parsed: Equatable {
        var fields: [String: String] = [:]
        var images: [String] = []
        var original = ""
        var prompt = ""
    }

    enum ParseError: Error, Equatable {
        case missingFrontmatter
        case unterminatedFrontmatter
    }

    /// Keys whose values are short scalars that may carry a trailing
    /// `# comment` (the template annotates them). Free-text keys like
    /// `title` keep any `#` they contain.
    private static let commentedKeys: Set<String> = ["id", "weight", "status", "created", "started", "closed", "workspace",
                                                     "images", "quadrant", "rank"]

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
        for line in lines[(end + 1)...] {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if section == promptHeading { prompt.append(line); continue }
            if trimmed.hasPrefix("## ") {
                section = trimmed == promptHeading ? promptHeading : trimmed
                continue
            }
            if section == originalHeading { original.append(line) }
        }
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
            rank: nonEmpty("rank").flatMap { Int($0) }
        )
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

    /// Quote a value only when a YAML reader would misread it bare.
    static func yamlScalar(_ value: String) -> String {
        let risky = value.contains(": ") || value.contains(" #") || value.hasSuffix(":")
            || value.first.map { "\"'[]{}&*!|>%@`,#-?".contains($0) } == true
        guard risky else { return value }
        return "\"" + value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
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
    /// The inbox has no ranks: by number, with parked ones (wherever their
    /// file says they were) at the bottom.
    static func lane(_ quadrant: BacklogQuadrant?, in items: [BacklogItem]) -> [BacklogItem] {
        let readable = items.filter { $0.problem == nil }
        guard quadrant != nil else {
            let open = readable.filter { $0.status.isOnBoard && $0.quadrant == nil }.sorted(by: byNumber)
            let parked = readable.filter { $0.status == .parked }.sorted(by: byNumber)
            return open + parked
        }
        let cards = readable.filter { $0.status.isOnBoard && $0.quadrant == quadrant }
        return cards.sorted { a, b in
            if (a.status == .doing) != (b.status == .doing) { return a.status == .doing }
            let ra = a.rank ?? .max, rb = b.rank ?? .max
            return ra != rb ? ra < rb : byNumber(a, b)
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
        // A parked card dropped on the board comes back as 待办; in-progress
        // stays on top whatever spot it was dropped on.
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

    private static func read(_ url: URL) -> BacklogItem {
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

    // MARK: Editing

    /// Read the file fresh (the agent may have just written it), apply the
    /// transform, write it back atomically.
    @discardableResult
    private func rewrite(_ item: BacklogItem, _ transform: (String) throws -> String) -> Bool {
        do {
            try writeInPlace(item.url, transform)
            reload()
            return true
        } catch {
            reload()
            return false
        }
    }

    /// Drop a card into a quadrant (nil = back to the inbox) above
    /// `beforeID`. Writes `quadrant` / `rank` on just the cards that move; a
    /// parked card dropped into a quadrant comes back as 待办.
    @discardableResult
    func place(_ id: String, in quadrant: BacklogQuadrant?, before beforeID: String?) -> Bool {
        guard let moving = item(id: id), moving.problem == nil else { return false }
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
        if moving.status == .parked, quadrant != nil {
            ok = (try? writeInPlace(moving.url) {
                try BacklogDocument.setField($0, "status", BacklogStatus.todo.rawValue)
            }) != nil && ok
        }
        reload()
        return ok
    }

    @discardableResult
    func setStatus(_ item: BacklogItem, _ status: BacklogStatus) -> Bool {
        if status.isClosed { return close(item, as: status) }
        NSLog("%@", "📖 [BacklogStore.setStatus] id=\(item.id) \(item.status.rawValue) → \(status.rawValue) 文件里的象限=\(self.item(id: item.id)?.quadrant?.rawValue ?? "nil") 已知象限=\(knownPlacement[item.id]?.quadrant?.rawValue ?? "nil")")
        return rewrite(item) { text in
            var text = try BacklogDocument.setField(text, "status", status.rawValue)
            if status != .doing, item.status == .doing {
                text = try BacklogDocument.setField(text, "started", "")
                text = try BacklogDocument.setField(text, "workspace", "")
            }
            return text
        }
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

    /// Mark 完成 and move the file into done/ (never overwriting a file there).
    @discardableResult
    func markDone(_ item: BacklogItem) -> Bool { close(item, as: .done) }

    /// 完成 or 放弃: set the status and the `closed` time, then move the
    /// file into done/.
    @discardableResult
    func close(_ item: BacklogItem, as status: BacklogStatus, now: Date = Date()) -> Bool {
        precondition(status.isClosed)
        knownPlacement[item.id] = nil
        guard rewrite(item, { text in
            let text = try BacklogDocument.setField(text, "status", status.rawValue)
            return try BacklogDocument.setField(text, "closed", Self.minuteString(now))
        }) else {
            return false
        }
        let moved = (try? Self.move(item.url, into: doneDirectory)) != nil
        reload()
        return moved
    }

    /// Move into `folder` under the same name, or `name-2.md`, `-3`… when
    /// taken.
    private static func move(_ url: URL, into folder: URL) throws {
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
    }

    // MARK: Adding

    /// Largest number among the to-dos here and in done/, from the
    /// `007-` file-name prefix the Assistant and the panel both use.
    func highestNumber() -> Int {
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
        case noProject
        case projectMissing(String)
        case createFailed
        case writeFailed

        var message: String {
            switch self {
            case .needsReview: return String(localized: "Review the prompt before starting this to-do.")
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

    /// New workspace in the project folder, named after the to-do, prompt on
    /// the clipboard, file marked 进行中. The capacity warning is the
    /// caller's job (it's a question for the user, not a refusal).
    func start(_ item: BacklogItem, in store: WorkspaceStore, today: Date = Date(),
               copy: (String) -> Void = BacklogStore.copyToPasteboard) -> Result<UUID, StartError> {
        guard item.status != .review else { return .failure(.needsReview) }
        guard let project = item.project else { return .failure(.noProject) }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: project, isDirectory: &isDir), isDir.boolValue else {
            return .failure(.projectMissing(project))
        }
        let workspaceID: UUID
        switch store.controlCreateWorkspace(cwd: project, name: item.workspaceName) {
        case let .success(created): workspaceID = created.workspace
        case .failure: return .failure(.createFailed)
        }
        copy(item.prompt)
        let wrote = rewrite(item) { text in
            var text = try BacklogDocument.setField(text, "status", BacklogStatus.doing.rawValue)
            text = try BacklogDocument.setField(text, "started", Self.minuteString(today))
            return try BacklogDocument.setField(text, "workspace", workspaceID.uuidString)
        }
        guard wrote else { return .failure(.writeFailed) }
        flash(String(localized: "Prompt copied. Paste it into the new workspace."))
        return .success(workspaceID)
    }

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
