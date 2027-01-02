import AppKit
import Foundation

/// Fork: the project map (地图). One Markdown file per project under
/// ~/.glint/projects/ lists what the product is made of: areas (板块) and
/// the features (功能) inside them. A to-do hangs on a feature through a
/// `node: 板块/功能` line in its own file, so the map is one more way to
/// look at ~/.glint/backlog/ (done/ included) and stores nothing about the
/// to-dos itself. Lives outside UserDefaults for the same reason the backlog
/// does: the Assistant agent reads and writes it, and the Debug and release
/// builds must agree.

/// One feature line in a project file: `  - 播放器：音量、字幕 [已有]`.
struct MapFeature: Equatable {
    enum State: String, CaseIterable {
        case normal = ""
        /// Built before the backlog existed, so no to-do records it.
        case existing = "已有"
        /// Was built, then removed.
        case cut = "已砍"
    }

    var name: String
    var note: String = ""
    var state: State = .normal
    /// 现状: how far it is actually built. Written by an agent that read
    /// the code, so the next agent can tell what a new idea can reuse.
    var detail: String = ""
    /// 代码: the files that matter, as free text.
    var code: String = ""
    /// 依赖: names of the other features it builds on.
    var needs: [String] = []
}

struct MapArea: Equatable {
    var name: String
    var features: [MapFeature] = []
}

struct MapProject: Equatable, Identifiable {
    let url: URL
    var id: String { url.lastPathComponent }
    var name: String
    /// Folders whose to-dos belong to this project (a project can span
    /// several repositories).
    var dirs: [String] = []
    /// Optional subset of `dirs` eligible for automatic team to-do sync.
    /// When empty, all `dirs` participate in automatic sync.
    var syncDirs: [String] = []
    var areas: [MapArea] = []

    /// `/System/Volumes/Data/Users/me/x/` and `~/x` both become `/Users/me/x`.
    static func normalize(_ path: String) -> String {
        var p = (path.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
        let firmlink = "/System/Volumes/Data"
        if p.hasPrefix(firmlink + "/") { p.removeFirst(firmlink.count) }
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        return p
    }

    /// True when a to-do's `project:` is one of `dirs` or sits inside one.
    func owns(_ path: String?) -> Bool {
        guard let path, !path.isEmpty else { return false }
        let target = Self.normalize(path).lowercased()
        return dirs.contains { dir in
            let root = Self.normalize(dir).lowercased()
            return target == root || target.hasPrefix(root + "/")
        }
    }

    /// True when a to-do's `project:` is eligible for automatic team sync.
    /// Falls back to `dirs` when `sync_dirs:` is not set in frontmatter.
    func ownsForSync(_ path: String?) -> Bool {
        let roots = syncDirs.isEmpty ? dirs : syncDirs
        guard let path, !path.isEmpty else { return false }
        let target = Self.normalize(path).lowercased()
        return roots.contains { dir in
            let root = Self.normalize(dir).lowercased()
            return target == root || target.hasPrefix(root + "/")
        }
    }

    /// Titles all start with the project's name ("我爱德语后台…"); on its own
    /// map that prefix is noise.
    func displayTitle(_ title: String) -> String {
        var text = title.trimmingCharacters(in: .whitespaces)
        let prefixes = ([name] + dirs.map { (Self.normalize($0) as NSString).lastPathComponent })
            .filter { !$0.isEmpty }
            .sorted { $0.count > $1.count }
        for prefix in prefixes where text.lowercased().hasPrefix(prefix.lowercased()) {
            let rest = text.dropFirst(prefix.count)
                .drop(while: { " 　:：-—·的".contains($0) })
            if !rest.isEmpty { text = String(rest) }
            break
        }
        return text
    }
}

/// Pure text transforms over a project file. No I/O, so tests can pin them.
enum MapDocument {
    static func parse(url: URL, text: String) -> MapProject {
        let lines = BacklogDocument.lines(text)
        var project = MapProject(url: url, name: url.deletingPathExtension().lastPathComponent)
        var body = lines[...]
        if let end = try? BacklogDocument.frontmatterEnd(lines) {
            var key: String?
            for line in lines[1..<end] {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
                if trimmed.hasPrefix("- ") || trimmed == "-" {
                    if key == "dirs" {
                        let value = BacklogDocument.unquote(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces))
                        if !value.isEmpty { project.dirs.append(value) }
                    } else if key == "sync_dirs" {
                        let value = BacklogDocument.unquote(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces))
                        if !value.isEmpty { project.syncDirs.append(value) }
                    }
                    continue
                }
                guard let colon = line.firstIndex(of: ":") else { continue }
                key = line[..<colon].trimmingCharacters(in: .whitespaces)
                let value = BacklogDocument.unquote(
                    String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces))
                if key == "name", !value.isEmpty { project.name = value }
                if key == "dirs", !value.isEmpty { project.dirs.append(value) }
                if key == "sync_dirs", !value.isEmpty { project.syncDirs.append(value) }
            }
            body = lines[(end + 1)...]
        }
        var inFeature = false
        for line in body {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") else {
                // 现状 / 代码 / 依赖 lines under a feature describe it.
                if inFeature, line.first?.isWhitespace == true, let fact = fact(trimmed),
                   let a = project.areas.indices.last, let f = project.areas[a].features.indices.last {
                    switch fact.key {
                    case "现状": project.areas[a].features[f].detail = fact.value
                    case "代码": project.areas[a].features[f].code = fact.value
                    default: project.areas[a].features[f].needs = names(fact.value)
                    }
                }
                continue
            }
            let text = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            let indented = line.first?.isWhitespace == true
            if indented, !project.areas.isEmpty {
                project.areas[project.areas.count - 1].features.append(feature(text))
                inFeature = true
            } else {
                project.areas.append(MapArea(name: name(of: text)))
                inFeature = false
            }
        }
        return project
    }

    /// `播放器：音量、字幕 [已有]` → name, note, state.
    static func feature(_ text: String) -> MapFeature {
        var rest = text
        var state = MapFeature.State.normal
        for candidate in MapFeature.State.allCases where candidate != .normal {
            let tag = "[\(candidate.rawValue)]"
            if let range = rest.range(of: tag) {
                state = candidate
                rest.removeSubrange(range)
                break
            }
        }
        rest = rest.trimmingCharacters(in: .whitespaces)
        let separator = rest.firstIndex(where: { $0 == "：" || $0 == ":" })
        guard let separator else { return MapFeature(name: clean(rest), state: state) }
        return MapFeature(name: clean(String(rest[..<separator])),
                          note: String(rest[rest.index(after: separator)...]).trimmingCharacters(in: .whitespaces),
                          state: state)
    }

    static let factKeys = ["现状", "代码", "依赖"]

    /// `现状：……` → key and value; nil for any other line.
    private static func fact(_ line: String) -> (key: String, value: String)? {
        for key in factKeys where line.hasPrefix(key) {
            let rest = line.dropFirst(key.count)
            guard let first = rest.first, first == "：" || first == ":" else { continue }
            return (key, rest.dropFirst().trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    /// `生词本、刷高频词` → names; 「无」 means none.
    private static func names(_ value: String) -> [String] {
        value.split(whereSeparator: { "、，,;；".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != "无" }
    }

    private static func name(of text: String) -> String {
        let separator = text.firstIndex(where: { $0 == "：" || $0 == ":" })
        return clean(separator.map { String(text[..<$0]) } ?? text)
    }

    /// `/` separates area from feature in `node:`, so a name can't hold one.
    private static func clean(_ name: String) -> String {
        name.replacingOccurrences(of: "/", with: "·").trimmingCharacters(in: .whitespaces)
    }

    /// `板块/功能` (spaces and a full-width slash tolerated) → both halves;
    /// a bare `功能` → area nil.
    static func nodePath(_ node: String) -> (area: String?, feature: String) {
        let parts = node.replacingOccurrences(of: "／", with: "/")
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let last = parts.last else { return (nil, "") }
        return (parts.count > 1 ? parts[parts.count - 2] : nil, last)
    }
}

enum MapStatus: Equatable {
    case done, doing, open, dropped

    init(_ status: BacklogStatus) {
        switch status {
        case .done: self = .done
        case .doing, .verifying: self = .doing
        case .dropped: self = .dropped
        case .review, .todo, .parked: self = .open
        }
    }
}

/// Where a to-do stands for planning: what can happen to it next.
enum MapPhase: Equatable {
    case done, dropped
    /// The agent says it is finished; the user hasn't looked yet.
    case reported
    case doing
    /// Fork: done in its workspace, the user checks it once it's deployed.
    case verifying
    /// Waiting for the user to approve the prompt.
    case review
    case parked
    /// Approved, and whatever it follows is finished.
    case ready
    /// Approved, but the to-do it follows (`after`) isn't finished.
    case waiting(Int)

    init(_ item: BacklogItem, statuses: [Int: BacklogStatus]) {
        switch item.status {
        case .done: self = .done
        case .dropped: self = .dropped
        case .doing: self = item.reported == nil ? .doing : .reported
        case .verifying: self = .verifying
        case .review: self = .review
        case .parked: self = .parked
        case .todo:
            // Reported without ever being started from the panel.
            if item.reported != nil {
                self = .reported
            } else if let after = item.after, let status = statuses[after], status != .done, status != .dropped {
                self = .waiting(after)
            } else {
                self = .ready
            }
        }
    }

    var label: String {
        switch self {
        case .done: return "完成"
        case .dropped: return "放弃"
        case .reported: return "Agent 说做完"
        case .doing: return "进行中"
        case .verifying: return "待验收"
        case .review: return "待审核"
        case .parked: return "搁置"
        case .ready: return "可开工"
        case let .waiting(number): return "等 #\(number)"
        }
    }
}

struct MapCounts: Equatable {
    var done = 0
    var doing = 0
    var open = 0
    var dropped = 0

    var total: Int { done + doing + open + dropped }

    static func + (a: MapCounts, b: MapCounts) -> MapCounts {
        MapCounts(done: a.done + b.done, doing: a.doing + b.doing,
                  open: a.open + b.open, dropped: a.dropped + b.dropped)
    }
}

/// A to-do on the map, with the follow-ups (`after: 142`) branching off it.
struct MapTodo: Equatable, Identifiable {
    var item: BacklogItem
    var children: [MapTodo] = []
    var id: String { item.id }
    var status: MapStatus { MapStatus(item.status) }

    var counts: MapCounts {
        var own = MapCounts()
        switch status {
        case .done: own.done = 1
        case .doing: own.doing = 1
        case .open: own.open = 1
        case .dropped: own.dropped = 1
        }
        return children.reduce(own) { $0 + $1.counts }
    }

    var flattened: [MapTodo] { [self] + children.flatMap(\.flattened) }
}

/// A project's skeleton with its to-dos hung on it.
struct MapTree: Equatable {
    struct Feature: Equatable {
        var feature: MapFeature
        var todos: [MapTodo] = []
        var counts: MapCounts { todos.reduce(MapCounts()) { $0 + $1.counts } }
    }

    struct Area: Equatable {
        var name: String
        var features: [Feature] = []
        var counts: MapCounts { features.reduce(MapCounts()) { $0 + $1.counts } }
    }

    var project: MapProject
    var areas: [Area] = []
    /// To-dos of this project with no `node`, or one that names a feature
    /// the file doesn't list. Shown in their own lane so nothing gets lost.
    var unsorted: [MapTodo] = []
    /// Status of every numbered to-do, this project's or not: `after` may
    /// point anywhere.
    var statuses: [Int: BacklogStatus] = [:]

    func phase(of item: BacklogItem) -> MapPhase { MapPhase(item, statuses: statuses) }

    var counts: MapCounts {
        areas.reduce(unsorted.reduce(MapCounts()) { $0 + $1.counts }) { $0 + $1.counts }
    }

    init(project: MapProject, items: [BacklogItem]) {
        self.project = project
        areas = project.areas.map { Area(name: $0.name, features: $0.features.map { Feature(feature: $0) }) }

        var byPath: [String: (Int, Int)] = [:]
        var byFeature: [String: [(Int, Int)]] = [:]
        for (a, area) in project.areas.enumerated() {
            for (f, feature) in area.features.enumerated() {
                byPath["\(area.name)/\(feature.name)"] = (a, f)
                byFeature[feature.name, default: []].append((a, f))
            }
        }

        for item in items where item.problem == nil {
            if let number = item.number, statuses[number] == nil { statuses[number] = item.status }
        }

        var grouped: [String: [BacklogItem]] = [:]
        var loose: [BacklogItem] = []
        for item in items where item.problem == nil && project.owns(item.project) {
            let path = MapDocument.nodePath(item.node ?? "")
            var slot = path.area.flatMap { byPath["\($0)/\(path.feature)"] }
            // A bare feature name is enough when only one area has it.
            if slot == nil, path.area == nil, let hits = byFeature[path.feature], hits.count == 1 {
                slot = hits[0]
            }
            if let slot {
                grouped["\(slot.0)/\(slot.1)", default: []].append(item)
            } else {
                loose.append(item)
            }
        }
        for (key, members) in grouped {
            let parts = key.split(separator: "/").compactMap { Int($0) }
            areas[parts[0]].features[parts[1]].todos = Self.chain(members)
        }
        unsorted = Self.chain(loose)
    }

    /// Oldest first; a to-do whose `after` names another one in the same
    /// group becomes that one's child.
    static func chain(_ items: [BacklogItem]) -> [MapTodo] {
        let sorted = items.sorted { ($0.number ?? .max, $0.id) < ($1.number ?? .max, $1.id) }
        var parent: [String: String] = [:]
        var idByNumber: [Int: String] = [:]
        for item in sorted { if let n = item.number, idByNumber[n] == nil { idByNumber[n] = item.id } }
        for item in sorted {
            guard let after = item.after, let target = idByNumber[after], target != item.id else { continue }
            // Walk up from the target: if we come back to this item the
            // files form a loop, and this link is the one to drop.
            var cursor: String? = target
            var loops = false
            var seen: Set<String> = []
            while let current = cursor, seen.insert(current).inserted {
                if current == item.id { loops = true; break }
                cursor = parent[current]
            }
            if !loops { parent[item.id] = target }
        }
        var children: [String: [BacklogItem]] = [:]
        for item in sorted { if let p = parent[item.id] { children[p, default: []].append(item) } }
        func build(_ item: BacklogItem) -> MapTodo {
            MapTodo(item: item, children: (children[item.id] ?? []).map(build))
        }
        return sorted.filter { parent[$0.id] == nil }.map(build)
    }

    /// `会员支付 › 收款渠道` for a to-do on the tree; nil in the unsorted lane.
    func location(of id: String) -> (area: String, feature: MapFeature)? {
        for area in areas {
            for feature in area.features where feature.todos.contains(where: { $0.flattened.contains { $0.id == id } }) {
                return (area.name, feature.feature)
            }
        }
        return nil
    }

    func todo(id: String) -> MapTodo? {
        let all = areas.flatMap { $0.features.flatMap(\.todos) } + unsorted
        return all.flatMap(\.flattened).first { $0.id == id }
    }

    func todo(number: Int) -> MapTodo? {
        let all = areas.flatMap { $0.features.flatMap(\.todos) } + unsorted
        return all.flatMap(\.flattened).first { $0.item.number == number }
    }
}

/// Loads the project files and every to-do (open and closed) while the map
/// window is on screen, re-reading when a file changes.
@MainActor
final class ProjectMapStore: ObservableObject {
    static let shared = ProjectMapStore()
    static let selectedKey = "glint.map.project"

    nonisolated static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".glint/projects", isDirectory: true)
    }

    let directory: URL
    let backlogDirectory: URL
    @Published private(set) var projects: [MapProject] = []
    @Published private(set) var tree: MapTree?
    @Published var selectedID: String? {
        didSet {
            guard selectedID != oldValue else { return }
            UserDefaults.standard.set(selectedID, forKey: Self.selectedKey)
            rebuild()
        }
    }

    private var items: [BacklogItem] = []
    private var signature: [String] = []
    private var timer: Timer?
    private var watchers = 0

    init(directory: URL = ProjectMapStore.defaultDirectory,
         backlogDirectory: URL = BacklogStore.defaultDirectory) {
        self.directory = directory
        self.backlogDirectory = backlogDirectory
        selectedID = UserDefaults.standard.string(forKey: Self.selectedKey)
    }

    func startWatching() {
        watchers += 1
        reload()
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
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

    private static func markdown(in folder: URL) -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles])) ?? []
        return urls.filter { $0.pathExtension.lowercased() == "md" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func files() -> (projects: [URL], todos: [URL]) {
        (Self.markdown(in: directory),
         Self.markdown(in: backlogDirectory)
            + Self.markdown(in: backlogDirectory.appendingPathComponent("done", isDirectory: true)))
    }

    private func signature(_ urls: [URL]) -> [String] {
        urls.map { url in
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let mtime = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
            return "\(url.path)|\(mtime)|\(values?.fileSize ?? -1)"
        }
    }

    func reloadIfChanged() {
        let found = files()
        if signature(found.projects + found.todos) != signature { reload() }
    }

    func reload() {
        let found = files()
        signature = signature(found.projects + found.todos)
        let loadedProjects = found.projects.compactMap { url -> MapProject? in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return MapDocument.parse(url: url, text: text)
        }
        items = found.todos.compactMap { url -> BacklogItem? in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return BacklogDocument.item(url: url, text: text)
        }
        if loadedProjects != projects { projects = loadedProjects }
        if selectedID == nil || !projects.contains(where: { $0.id == selectedID }) {
            selectedID = projects.first?.id   // didSet rebuilds
        }
        rebuild()
    }

    private func rebuild() {
        let project = projects.first { $0.id == selectedID }
        let built = project.map { MapTree(project: $0, items: items) }
        if built != tree { tree = built }
    }
}
