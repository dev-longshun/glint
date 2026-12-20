import Foundation

/// Fork: what `glint map` and `glint todo` do. The project map is only
/// useful if the agents keep it true: the Assistant has to see what a
/// project already has before deciding where a new idea goes, and the agent
/// doing the work has to be able to add a stage, rewrite the next stage's
/// handoff prompt and say "this one is finished" without hand-editing files
/// (a wrong `node:` silently drops a to-do into 未归类). Everything here is
/// plain file work on ~/.glint/projects and ~/.glint/backlog, so it runs on
/// the control connection's thread and tests can point it at a temp folder.
struct MapControl {
    var projectsDirectory = ProjectMapStore.defaultDirectory
    var backlogDirectory = BacklogStore.defaultDirectory
    var now: () -> Date = { Date() }
    var resumeForWorkspace: (UUID) -> BacklogResume? = { _ in nil }

    struct Failure: Error, Equatable {
        let message: String
        init(_ message: String) { self.message = message }
    }

    static let commands: Set<String> = ["map-show", "todo-show", "todo-add", "todo-prompt", "todo-report",
                                        "todo-criteria", "todo-done"]

    /// The line `todo add` puts under a prompt so the agent that picks it
    /// up knows the map exists.
    static let footerMark = "【地图】"

    // MARK: Requests

    /// One control request → the text the CLI prints. `openWorkspaces`: the
    /// workspaces Glint has open right now. A pair to-do already 完成 whose
    /// workspace is among them is still being worked on (the user added a
    /// request in the reviewer's pane), so `todo report` / `todo done` take it.
    func handle(command: String, request: [String: Any], openWorkspaces: Set<UUID> = []) throws -> String {
        func string(_ key: String) -> String? {
            (request[key] as? String).flatMap { $0.isEmpty ? nil : $0 }
        }
        func number(_ key: String) throws -> Int? {
            guard let value = request[key] else { return nil }
            guard let number = value as? Int, number > 0 else {
                throw Failure("\(key) must be a to-do number / \(key) 要写待办编号")
            }
            return number
        }
        func required(_ key: String) throws -> Int {
            guard let value = try number(key) else {
                throw Failure("Missing to-do number / 缺少待办编号")
            }
            return value
        }
        switch command {
        case "map-show":
            return try outline(project: string("project"), cwd: string("cwd"),
                               area: string("area"), feature: string("feature"))
        case "todo-show":
            return try show(required("number"))
        case "todo-add":
            return try add(NewTodo(title: string("title") ?? "", cwd: string("cwd") ?? "",
                                   node: string("node"), newFeature: string("newFeature"),
                                   needs: string("needs"), shortName: string("name"),
                                   after: number("after"), before: number("before"),
                                   said: string("said") ?? "", note: string("note") ?? "",
                                   prompt: string("text") ?? "",
                                   inbox: request["inbox"] as? Bool ?? false,
                                   pair: request["pair"] as? Bool ?? false))
        case "todo-prompt":
            return try setPrompt(required("number"), string("text") ?? "")
        case "todo-report":
            return try report(required("number"), string("text") ?? "", openWorkspaces: openWorkspaces)
        case "todo-criteria":
            return try setCriteria(required("number"), string("text") ?? "")
        case "todo-done":
            return try closeAsReviewer(required("number"), openWorkspaces: openWorkspaces)
        default:
            throw Failure("Unknown command / 未知命令: \(command)")
        }
    }

    // MARK: Reading

    private static func markdown(in folder: URL) -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return urls.filter { $0.pathExtension.lowercased() == "md" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func projects() -> [MapProject] {
        Self.markdown(in: projectsDirectory).compactMap { url in
            (try? String(contentsOf: url, encoding: .utf8)).map { MapDocument.parse(url: url, text: $0) }
        }
    }

    private var doneDirectory: URL { backlogDirectory.appendingPathComponent("done", isDirectory: true) }

    /// Open to-dos first, then done/: with a duplicated number the open one wins.
    func items() -> [BacklogItem] {
        (Self.markdown(in: backlogDirectory) + Self.markdown(in: doneDirectory)).compactMap { url in
            (try? String(contentsOf: url, encoding: .utf8)).map { BacklogDocument.item(url: url, text: $0) }
        }
    }

    private func item(_ number: Int, openOnly: Bool = false) throws -> BacklogItem {
        guard let hit = items().first(where: { $0.number == number && $0.problem == nil }) else {
            throw Failure("No to-do #\(number) / 没有 #\(number) 这条待办")
        }
        if openOnly, hit.status.isClosed {
            throw Failure("#\(number) is already closed / #\(number) 已经关闭（\(hit.status.rawValue)），不能再改")
        }
        return hit
    }

    func project(named name: String?, cwd: String?) throws -> MapProject {
        let all = projects()
        let known = all.isEmpty ? "（还没有任何项目地图）" : all.map(\.name).joined(separator: "、")
        if let name {
            if let hit = all.first(where: {
                $0.name == name || $0.url.deletingPathExtension().lastPathComponent == name
            }) { return hit }
            throw Failure("No project map named \(name) / 没有叫「\(name)」的项目地图。现有：\(known)")
        }
        if let cwd, let hit = all.first(where: { $0.owns(cwd) }) { return hit }
        throw Failure("This folder has no project map / 这个目录不属于任何项目地图。现有：\(known)。"
            + "用 --project 名字 指定，或用 --cwd 给出项目目录")
    }

    // MARK: glint map

    /// The map as text. Without a filter: every area and feature in one
    /// line each, plus the to-dos that are still open. With `area` or
    /// `feature`: what is built (现状 / 代码 / 依赖) and every to-do,
    /// finished ones with their 阶段小结.
    func outline(project name: String?, cwd: String?, area: String?, feature: String?) throws -> String {
        let project = try project(named: name, cwd: cwd)
        let tree = MapTree(project: project, items: items())
        let detailed = area != nil || feature != nil

        var areas = tree.areas
        if let area {
            areas = areas.filter { $0.name == area }
            guard !areas.isEmpty else {
                throw Failure("No area named \(area) / 没有「\(area)」这个板块。现有："
                    + tree.areas.map(\.name).joined(separator: "、"))
            }
        }
        if let feature {
            let exact = areas.contains { $0.features.contains { $0.feature.name == feature } }
            areas = areas.compactMap { area in
                var area = area
                area.features = area.features.filter {
                    exact ? $0.feature.name == feature : $0.feature.name.contains(feature)
                }
                return area.features.isEmpty ? nil : area
            }
            guard !areas.isEmpty else {
                throw Failure("No feature named \(feature) / 没有「\(feature)」这个功能。先运行 glint map 看有哪些功能")
            }
        }

        var out: [String] = ["# \(project.name) · 项目地图"]
        if !detailed {
            out.append("目录：" + project.dirs.joined(separator: "、"))
            out.append("待办：" + tally(tree))
        }
        for area in areas {
            out.append("")
            out.append("## \(area.name)")
            for entry in area.features {
                out.append(contentsOf: lines(for: entry, in: tree, detailed: detailed))
            }
        }
        if !detailed {
            let open = tree.unsorted.flatMap { todoLines($0, in: tree, detailed: false, depth: 0, staged: !$0.children.isEmpty) }
            if !open.isEmpty {
                out.append("")
                out.append("## 未归类（还没挂到功能上的待办）")
                out.append(contentsOf: open)
            }
            out.append("")
            out.append("标 [已有] 的功能是记待办之前就做好的。看一个板块或功能的细节（现状、代码在哪、依赖谁、做过的每条待办和小结）：")
            out.append("  glint map --area 板块名    glint map --feature 功能名")
        }
        return out.joined(separator: "\n")
    }

    private func tally(_ tree: MapTree) -> String {
        let all = (tree.areas.flatMap { $0.features.flatMap(\.todos) } + tree.unsorted).flatMap(\.flattened)
        var counts: [String: Int] = [:]
        for todo in all {
            let phase = tree.phase(of: todo.item)
            let key: String
            if case .waiting = phase { key = "等前一步" } else { key = phase.label }
            counts[key, default: 0] += 1
        }
        let order = ["可开工", "等前一步", "待审核", "进行中", "Agent 说做完", "待验收", "搁置", "完成", "放弃"]
        let parts = order.compactMap { key in counts[key].map { "\(key) \($0)" } }
        return parts.isEmpty ? "还没有" : parts.joined(separator: " · ")
    }

    private func lines(for entry: MapTree.Feature, in tree: MapTree, detailed: Bool) -> [String] {
        let feature = entry.feature
        var head = "- \(feature.name)"
        if feature.state != .normal { head += " [\(feature.state.rawValue)]" }
        if !feature.note.isEmpty { head += "：\(feature.note)" }
        let counts = entry.counts
        if !detailed, counts.done > 0 { head += "（做完 \(counts.done) 条）" }
        var out = [head]
        if detailed {
            let unbuilt = feature.state == .normal && counts.done == 0
            out.append("    现状：" + (feature.detail.isEmpty
                ? (unbuilt ? "（还没开始做）" : "（档案里没写，看下面做完的待办和小结）") : feature.detail))
            if !feature.code.isEmpty { out.append("    代码：\(feature.code)") }
            out.append("    依赖：" + (feature.needs.isEmpty ? "无" : feature.needs.joined(separator: "、")))
        }
        for todo in entry.todos {
            out.append(contentsOf: todoLines(todo, in: tree, detailed: detailed, depth: 0,
                                             staged: !todo.children.isEmpty))
        }
        return out
    }

    /// `staged`: the to-do is part of a chain, so its place in it is worth
    /// printing (阶段 2).
    private func todoLines(_ todo: MapTodo, in tree: MapTree, detailed: Bool, depth: Int, staged: Bool) -> [String] {
        var out: [String] = []
        let phase = tree.phase(of: todo.item)
        let closed = phase == .done || phase == .dropped
        if detailed || !closed {
            var line = "    #\(todo.item.number.map(String.init) ?? "?")"
            if staged { line += " 阶段\(depth + 1)" }
            line += " \(tree.project.displayTitle(todo.item.title)) [\(phase.label)]"
            if closed, let day = todo.item.closed?.prefix(10) { line += " \(day)" }
            out.append(line)
            if detailed, !todo.item.summary.isEmpty {
                let summary = todo.item.summary.split(separator: "\n", omittingEmptySubsequences: true)
                out.append(contentsOf: summary.prefix(12).map { "        \($0)" })
                if summary.count > 12 { out.append("        …（全文：glint todo show \(todo.item.number ?? 0)）") }
            }
        }
        for child in todo.children {
            out.append(contentsOf: todoLines(child, in: tree, detailed: detailed, depth: depth + 1, staged: true))
        }
        return out
    }

    // MARK: glint todo

    func show(_ number: Int) throws -> String {
        let item = try item(number)
        let text = (try? String(contentsOf: item.url, encoding: .utf8)) ?? ""
        return "文件：\(item.url.path)\n\n\(text)"
    }

    struct NewTodo {
        var title: String
        /// Where the work happens; becomes the to-do's `project:`.
        var cwd: String
        var node: String?
        /// One-line description; lets `node` name a feature that isn't in
        /// the project file yet.
        var newFeature: String?
        /// The features a new feature builds on, `、`-separated.
        var needs: String?
        /// Short name for the file, which becomes the workspace's name.
        var shortName: String?
        var after: Int?
        var before: Int?
        var said: String = ""
        var note: String = ""
        var prompt: String
        /// 待审核 for agents; the user's own words from the map go straight to 待办.
        var status = BacklogStatus.review
        /// Also put it in the to-do panel's inbox. Without it a to-do on
        /// the map stays on the map until the user moves it.
        var inbox = false
        /// `mode: pair`: a deterministic to-do that can be started on two
        /// terminals and closed by its reviewer.
        var pair = false
    }

    /// A new to-do, waiting for review. With `node` it lands on the map;
    /// `after` / `before` put it in a chain of stages.
    func add(_ new: NewTodo) throws -> String { try create(new).message }

    /// `add`, also giving back what was written.
    func create(_ new: NewTodo) throws -> (url: URL, number: Int, message: String) {
        let title = new.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw Failure("--title is required / 必须写 --title") }
        var prompt = new.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else {
            throw Failure("The handoff prompt is empty; pass it with --file or stdin / 交接提示词是空的，用 --file 或标准输入给出")
        }
        guard new.after == nil || new.before == nil else {
            throw Failure("Use --after or --before, not both / --after 和 --before 只能用一个")
        }
        let directory = MapProject.normalize(new.cwd)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw Failure("Directory does not exist / 目录不存在: \(new.cwd)")
        }

        var node: String?
        var pendingFeature: (project: MapProject, area: String, name: String, note: String)?
        let shortName = new.shortName?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let wanted = new.node {
            let project = try project(named: nil, cwd: directory)
            let path = MapDocument.nodePath(wanted)
            var areaName = path.area
            if areaName == nil {
                let hits = project.areas.filter { $0.features.contains { $0.name == path.feature } }
                if hits.count == 1 { areaName = hits[0].name }
            }
            guard let areaName, let area = project.areas.first(where: { $0.name == areaName }) else {
                throw Failure("--node must be 板块/功能 / --node 要写成「板块/功能」。「\(project.name)」的板块："
                    + project.areas.map(\.name).joined(separator: "、"))
            }
            if !area.features.contains(where: { $0.name == path.feature }) {
                guard let note = new.newFeature else {
                    throw Failure("「\(area.name)」下没有「\(path.feature)」这个功能。现有："
                        + area.features.map(\.name).joined(separator: "、")
                        + "。确实是新功能就加 --new-feature \"一句话说明\"")
                }
                pendingFeature = (project, area.name, path.feature, note)
            }
            node = "\(area.name)/\(path.feature)"
        } else if new.newFeature != nil {
            throw Failure("--new-feature needs --node / --new-feature 要和 --node 一起用")
        }

        let all = items()
        if let after = new.after, !all.contains(where: { $0.number == after }) {
            throw Failure("No to-do #\(after) / 没有 #\(after) 这条待办")
        }
        var follows = new.after
        var pushed: BacklogItem?
        if let before = new.before {
            let target = try item(before, openOnly: true)
            pushed = target
            follows = target.after
        }

        // The feature goes into the project file first: a to-do pointing at
        // a feature that isn't there would show up as 未归类.
        if let pending = pendingFeature {
            guard let text = try? String(contentsOf: pending.project.url, encoding: .utf8),
                  let updated = MapDocument.insertingFeature(text, area: pending.area, name: pending.name,
                                                             note: pending.note, needs: new.needs ?? ""),
                  (try? Data(updated.utf8).write(to: pending.project.url, options: .atomic)) != nil else {
                throw Failure("Couldn't update the project file / 写不进项目文件: \(pending.project.url.path)")
            }
        }

        do {
            try FileManager.default.createDirectory(at: backlogDirectory, withIntermediateDirectories: true)
        } catch {
            throw Failure("Couldn't write the to-do / 待办写入失败")
        }
        var number = BacklogStore.highestNumber(in: backlogDirectory) + 1
        for _ in 0..<20 {
            let url = backlogDirectory.appendingPathComponent(
                BacklogDocument.fileName(number: number, project: directory,
                                         title: shortName.flatMap { $0.isEmpty ? nil : $0 } ?? title))
            if let node, !prompt.contains(Self.footerMark) {
                prompt += "\n\n" + Self.footer(number: number, node: node)
            }
            let document = BacklogDocument.newMappedDocument(
                number: number, title: title, project: directory, created: BacklogStore.dayString(now()),
                node: node, after: follows, said: new.said, note: new.note, prompt: prompt,
                status: new.status, inbox: new.inbox ? BacklogStore.minuteString(now()) : nil,
                pair: new.pair)
            do {
                try Data(document.utf8).write(to: url, options: .withoutOverwriting)
            } catch CocoaError.fileWriteFileExists {
                // The footer names the number, so drop it and try the next one.
                prompt = new.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
                number += 1
                continue
            } catch {
                throw Failure("Couldn't write the to-do / 待办写入失败")
            }
            if let pushed {
                let made = number
                try rewrite(pushed.url) { try BacklogDocument.setField($0, "after", String(made)) }
            }
            var message = new.status == .review
                ? "已记为 #\(number)（待审核，等用户在 Glint 里通过）：\(url.path)"
                : "已记为 #\(number)（\(new.status.rawValue)）：\(url.path)"
            if let node { message += "\n挂在：\(node)" + (pendingFeature == nil ? "" : "（新功能，已加进项目文件）") }
            if new.pair { message += "\n标为确定性任务（mode: pair），可以双终端开工" }
            if let follows { message += "\n接着 #\(follows) 做" }
            if let pushed { message += "\n#\(pushed.number ?? 0) 改成接着 #\(number) 做" }
            if node != nil {
                message += new.inbox ? "\n已放进待办面板的收件箱" : "\n只在项目地图上，用户在地图里放进收件箱或开工"
            }
            return (url, number, message)
        }
        throw Failure("Couldn't write the to-do / 待办写入失败")
    }

    /// The prompt without its 【地图】 footer, and the footer (always the
    /// last paragraph) when there is one.
    static func splitFooter(_ prompt: String) -> (body: String, footer: String?) {
        guard let range = prompt.range(of: footerMark, options: .backwards),
              range.lowerBound == prompt.startIndex || prompt[prompt.index(before: range.lowerBound)].isNewline
        else { return (prompt.trimmingCharacters(in: .whitespacesAndNewlines), nil) }
        let body = prompt[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        let footer = prompt[range.lowerBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return (body, footer)
    }

    static func footer(number: Int, node: String) -> String {
        let path = MapDocument.nodePath(node)
        return "\(footerMark)这条待办是 #\(number)，挂在项目地图的「\(node)」下。"
            + "开工先运行 `glint map --feature \"\(path.feature)\"`，看这个功能的现状和前面各阶段的小结；"
            + "交接或收尾前运行 `glint todo help`，照着写阶段小结、更新下一阶段的提示词。"
    }

    private func rewrite(_ url: URL, _ transform: (String) throws -> String) throws {
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            let updated = try transform(text)
            if updated != text { try Data(updated.utf8).write(to: url, options: .atomic) }
        } catch {
            throw Failure("Couldn't update the to-do / 待办改写失败: \(url.lastPathComponent)")
        }
    }

    /// Replace a to-do's handoff prompt: how the agent finishing one stage
    /// hands the next one what it actually needs to know.
    func setPrompt(_ number: Int, _ prompt: String) throws -> String {
        var prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else {
            throw Failure("The handoff prompt is empty; pass it with --file or stdin / 交接提示词是空的，用 --file 或标准输入给出")
        }
        let item = try item(number, openOnly: true)
        if let node = item.node, !prompt.contains(Self.footerMark) {
            prompt += "\n\n" + Self.footer(number: number, node: node)
        }
        try rewrite(item.url) { try BacklogDocument.replacePrompt($0, with: prompt) }
        return "已更新 #\(number) 的交接提示词（\(item.status.rawValue)）：\(item.url.path)"
    }

    /// A pair to-do the reviewer (or the user) closed while its workspace is
    /// still open: the pair goes on, follow-ups land on the same number.
    private static func isFinishedPairStillOpen(_ item: BacklogItem, _ openWorkspaces: Set<UUID>) -> Bool {
        item.isPair && item.status == .done && item.workspace.map(openWorkspaces.contains) == true
    }

    /// The agent's "this stage is finished": keeps the status (only the
    /// user closes a to-do) and records what was built. On a finished pair
    /// to-do whose workspace is still open, adds the follow-up's summary
    /// under the old one instead.
    func report(_ number: Int, _ summary: String, openWorkspaces: Set<UUID> = []) throws -> String {
        let summary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty else {
            throw Failure("The summary is empty; pass it with --file or stdin / 阶段小结是空的，用 --file 或标准输入给出")
        }
        let stamp = BacklogStore.minuteString(now())
        if let finished = try? item(number), Self.isFinishedPairStillOpen(finished, openWorkspaces) {
            let old = finished.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            let added = "**追加 · \(stamp)**\n\n" + summary
            try rewrite(finished.url) { text in
                let text = try BacklogDocument.replaceSummary(text, with: old.isEmpty ? added : old + "\n\n" + added)
                return try BacklogDocument.setField(text, "reported", stamp)
            }
            return "#\(number) 已完成，追加的小结已写在原小结后面（状态不变）。工作区还开着，用户再追加要求也照这样：glint pair run \(number) 交给 Codex，验收后 glint todo report \(number)。"
        }
        let item = try item(number, openOnly: true)
        try rewrite(item.url) { text in
            let text = try BacklogDocument.replaceSummary(text, with: summary)
            return try BacklogDocument.setField(text, "reported", stamp)
        }
        if item.isPair, item.status == .doing {
            return "#\(number) 的阶段小结已写入（Agent 说做完）。你是双终端的负责人的话：验收标准都过了、已经提交，重写下一阶段的提示词后 glint todo done \(number)；要交给用户的，到这里停下。"
        }
        return "#\(number) 的阶段小结已写入，面板会显示「Agent 说做完」。提醒用户：在 Glint 里验收后点「完成」，下一阶段才会变成可开工。"
    }

    /// The 验收标准 section: how the reviewer of a pair start will judge
    /// the work. Kept above the handoff prompt, which has to stay last.
    func setCriteria(_ number: Int, _ criteria: String) throws -> String {
        let criteria = criteria.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !criteria.isEmpty else {
            throw Failure("The criteria are empty; pass them with --file or stdin / 验收标准是空的，用 --file 或标准输入给出")
        }
        let item = try item(number, openOnly: true)
        try rewrite(item.url) { try BacklogDocument.replaceCriteria($0, with: criteria) }
        return "已写入 #\(number) 的验收标准：\(item.url.path)"
    }

    /// `glint todo done`: only the reviewer of a pair start may close a
    /// to-do, and only a `mode: pair` one in progress that already has its
    /// 阶段小结. Everything else is still the user's to close.
    func closeAsReviewer(_ number: Int, openWorkspaces: Set<UUID> = []) throws -> String {
        if let finished = try? item(number), Self.isFinishedPairStillOpen(finished, openWorkspaces) {
            return "#\(number) 已经是完成，不用再标。追加的要求验收后用 glint todo report \(number) 补小结就行。"
        }
        let item = try item(number, openOnly: true)
        guard item.isPair else {
            throw Failure("#\(number) is not a pair to-do / #\(number) 不是确定性任务（没有 mode: pair），"
                + "只有用户能在 Glint 里标完成。glint todo done 只给双终端开工的负责人用")
        }
        guard item.status == .doing else {
            throw Failure("#\(number) is not in progress / #\(number) 不在进行中（\(item.status.rawValue)），"
                + "glint todo done 只能关正在双终端开工的那一条")
        }
        guard item.reported != nil, !item.summary.isEmpty else {
            throw Failure("Write the stage summary first / 先用 glint todo report \(number) 写阶段小结，再标完成")
        }
        let closedAt = now()
        let stamp = BacklogStore.minuteString(closedAt)
        let resume = item.workspace.flatMap(resumeForWorkspace)
        try rewrite(item.url) { text in
            var text = try BacklogDocument.setField(text, "status", BacklogStatus.done.rawValue)
            text = try BacklogDocument.setField(text, "closed", stamp)
            text = try BacklogDocument.setField(text, "closed_by", "claude")
            return try resume?.writing(to: text) ?? text
        }
        do {
            try BacklogStore.move(item.url, into: doneDirectory, closedAt: closedAt)
        } catch {
            throw Failure("Marked done but couldn't move it into done/ / 已标完成，但没能移到 done/：\(item.url.path)")
        }
        var message = "#\(number) 已标完成（Claude 验收），移到了 done/。"
        let next = items().filter { $0.after == number && !$0.status.isClosed }.compactMap(\.number)
        if !next.isEmpty {
            message += "下一阶段 " + next.map { "#\($0)" }.joined(separator: "、") + " 现在可开工，不要替用户开工。"
        }
        return message
    }
}

extension MapDocument {
    /// The project file with one more feature at the end of `area`; nil when
    /// the file has no such area.
    static func insertingFeature(_ text: String, area: String, name: String, note: String,
                                 needs: String = "") -> String? {
        var lines = BacklogDocument.lines(text)
        let start = ((try? BacklogDocument.frontmatterEnd(lines)) ?? -1) + 1
        func topLevel(_ index: Int) -> String? {
            let line = lines[index]
            guard line.first?.isWhitespace != true, line.hasPrefix("- ") || line.hasPrefix("* ") else { return nil }
            return parse(url: URL(fileURLWithPath: "/x.md"), text: line).areas.first?.name
        }
        guard let head = (start..<lines.count).first(where: { topLevel($0) == area }) else { return nil }
        var stop = ((head + 1)..<lines.count).first(where: { topLevel($0) != nil }) ?? lines.count
        while stop > head + 1, lines[stop - 1].trimmingCharacters(in: .whitespaces).isEmpty { stop -= 1 }
        let cleanName = name.replacingOccurrences(of: "/", with: "·").trimmingCharacters(in: .whitespaces)
        let cleanNote = note.components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        var added = [cleanNote.isEmpty ? "  - \(cleanName)" : "  - \(cleanName)：\(cleanNote)"]
        let cleanNeeds = needs.components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        if !cleanNeeds.isEmpty { added.append("    依赖：\(cleanNeeds)") }
        lines.insert(contentsOf: added, at: stop)
        return lines.joined(separator: "\n")
    }
}
