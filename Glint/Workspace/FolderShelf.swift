import AppKit
import Foundation

/// Fork: the folder shelf behind the right panel's "Folders" tab. Two lists:
/// favorites the user adds and orders by hand, and recent folders learned
/// from the workspaces they open, switch to, archive or close. Lets the
/// sidebar be cleared without losing track of where work happens.
///
/// Stored in ~/.glint/folders.json (next to the backlog, not UserDefaults):
/// release and Debug builds share one list, and the Assistant can read it.

struct FavoriteFolder: Codable, Equatable, Identifiable {
    var path: String
    /// Optional label; nil shows the folder name.
    var name: String?

    var id: String { path }
    var label: String { FolderShelfData.label(name: name, path: path) }
}

struct RecentFolder: Codable, Equatable, Identifiable {
    var path: String
    var lastUsed: Date
    var count: Int

    var id: String { path }
    var label: String { FolderShelfData.label(name: nil, path: path) }
}

/// Pure model; every rule lives here so it can be tested without disk.
struct FolderShelfData: Codable, Equatable {
    var favorites: [FavoriteFolder] = []
    var recent: [RecentFolder] = []

    /// Recent folders kept on disk; the panel shows fewer.
    static let recentKept = 40
    static let recentShown = 12

    init(favorites: [FavoriteFolder] = [], recent: [RecentFolder] = []) {
        self.favorites = favorites
        self.recent = recent
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        favorites = (try? c.decode([FavoriteFolder].self, forKey: .favorites)) ?? []
        recent = (try? c.decode([RecentFolder].self, forKey: .recent)) ?? []
    }

    func isFavorite(_ path: String) -> Bool {
        favorites.contains { $0.path == path }
    }

    /// Add `path` to favorites before `target` (at the end when nil or
    /// unknown). An existing favorite is moved instead of duplicated.
    mutating func pin(_ path: String, before target: String? = nil) {
        let path = Self.normalize(path)
        var entry = FavoriteFolder(path: path, name: nil)
        if let i = favorites.firstIndex(where: { $0.path == path }) {
            if target == path { return }
            entry = favorites.remove(at: i)
        }
        if let target, let j = favorites.firstIndex(where: { $0.path == target }) {
            favorites.insert(entry, at: j)
        } else {
            favorites.append(entry)
        }
    }

    mutating func unpin(_ path: String) {
        favorites.removeAll { $0.path == path }
    }

    mutating func rename(_ path: String, to name: String) {
        guard let i = favorites.firstIndex(where: { $0.path == path }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        favorites[i].name = trimmed.isEmpty ? nil : trimmed
    }

    /// Learn one use of a folder. Returns false when nothing was recorded.
    @discardableResult
    mutating func noteUsed(_ path: String, at date: Date = Date(),
                           home: String = NSHomeDirectory()) -> Bool {
        let path = Self.normalize(path)
        guard Self.isWorthRemembering(path, home: home) else { return false }
        if let i = recent.firstIndex(where: { $0.path == path }) {
            recent[i].lastUsed = date
            recent[i].count += 1
        } else {
            recent.append(RecentFolder(path: path, lastUsed: date, count: 1))
        }
        recent.sort { $0.lastUsed > $1.lastUsed }
        if recent.count > Self.recentKept { recent.removeLast(recent.count - Self.recentKept) }
        return true
    }

    mutating func forgetRecent(_ path: String) {
        recent.removeAll { $0.path == path }
    }

    /// Most recent first, favorites left out (they already have a row).
    var recentShown: [RecentFolder] {
        Array(recent.filter { !isFavorite($0.path) }
            .sorted { $0.lastUsed > $1.lastUsed }
            .prefix(Self.recentShown))
    }

    // MARK: Helpers

    static func normalize(_ path: String) -> String {
        var p = ((path as NSString).expandingTildeInPath as NSString).standardizingPath
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        return p
    }

    /// Home itself, the filesystem root, Glint's own state and temp
    /// directories say nothing about where the user works.
    static func isWorthRemembering(_ path: String, home: String) -> Bool {
        guard path.hasPrefix("/"), path != "/", path != home else { return false }
        let noise = [home + "/.glint", "/tmp", "/private/tmp", "/private/var/folders", "/var/folders"]
        return !noise.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    static func label(name: String?, path: String) -> String {
        if let name, !name.isEmpty { return name }
        let leaf = (path as NSString).lastPathComponent
        return leaf.isEmpty ? path : leaf
    }

    /// `~/Desktop/x` for paths under home.
    static func abbreviate(_ path: String, home: String = NSHomeDirectory()) -> String {
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }
}

@MainActor
final class FolderShelf: ObservableObject {
    static let shared = FolderShelf()
    static let fileName = "folders.json"

    @Published private(set) var data = FolderShelfData()
    /// Folders on the shelf that no longer exist on disk.
    @Published private(set) var missing: Set<String> = []
    /// Set by the shortcut / palette; the panel moves focus to its filter.
    @Published var wantsFocus = false
    /// Mirrored from the panel so the shortcut can close a panel that
    /// already has focus.
    var filterFocused = false

    let directory: URL
    private var fileURL: URL { directory.appendingPathComponent(Self.fileName) }
    private var loadedStamp: Date?
    private var fileExisted = false
    private var saveWork: DispatchWorkItem?
    private var timer: Timer?

    init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            // The test host is Glint.app: never touch the real ~/.glint there.
            self.directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("glint-folder-shelf-\(UUID().uuidString)", isDirectory: true)
        } else {
            self.directory = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".glint", isDirectory: true)
        }
        load()
    }

    // MARK: Disk

    private func modificationDate() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
    }

    private func load() {
        guard let raw = try? Data(contentsOf: fileURL) else {
            fileExisted = false
            return
        }
        fileExisted = true
        loadedStamp = modificationDate()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode(FolderShelfData.self, from: raw), decoded != data {
            data = decoded
        }
        refreshMissing()
    }

    /// Pick up edits made outside Glint (the Assistant, another build).
    func reloadIfChanged() {
        guard saveWork == nil else { return }   // our own write is pending
        if modificationDate() != loadedStamp { load() } else { refreshMissing() }
    }

    private func mutate(_ change: (inout FolderShelfData) -> Void) {
        var next = data
        change(&next)
        guard next != data else { return }
        data = next
        refreshMissing()
        scheduleSave()
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    func saveNow() {
        saveWork?.cancel()
        saveWork = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        guard let raw = try? encoder.encode(data) else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try raw.write(to: fileURL, options: .atomic)
            fileExisted = true
            loadedStamp = modificationDate()
        } catch {
            NSLog("[glint] folder shelf save failed: %@", error.localizedDescription)
        }
    }

    private func refreshMissing() {
        let paths = data.favorites.map(\.path) + data.recentShown.map(\.path)
        let gone = Set(paths.filter { !FileManager.default.fileExists(atPath: $0) })
        if gone != missing { missing = gone }
    }

    /// While the panel is on screen, watch for outside edits and folders
    /// disappearing.
    func startWatching() {
        reloadIfChanged()
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadIfChanged() }
        }
    }

    func stopWatching() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: Changes

    /// First run only: learn from the workspaces already open (and archived)
    /// so the recent list isn't empty on day one.
    func seedIfNeeded(_ paths: [String]) {
        guard !fileExisted else { return }
        let now = Date()
        mutate { shelf in
            for (i, path) in paths.enumerated() {
                shelf.noteUsed(path, at: now.addingTimeInterval(-Double(i)))
            }
        }
        if saveWork == nil { saveNow() }   // nothing learned: still mark seeded
    }

    func noteUsed(_ path: String) { mutate { $0.noteUsed(path) } }
    func pin(_ path: String, before target: String? = nil) { mutate { $0.pin(path, before: target) } }
    func unpin(_ path: String) { mutate { $0.unpin(path) } }
    func rename(_ path: String, to name: String) { mutate { $0.rename(path, to: name) } }
    func forgetRecent(_ path: String) { mutate { $0.forgetRecent(path) } }
    func isFavorite(_ path: String) -> Bool { data.isFavorite(FolderShelfData.normalize(path)) }

    /// Favorites from a drop (Finder folders, or a dragged shelf row).
    /// Returns false when nothing in it was a directory.
    @discardableResult
    func pinDropped(_ paths: [String], before target: String?) -> Bool {
        var dirs: [String] = []
        for raw in paths {
            let path = FolderShelfData.normalize(raw)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
                dirs.append(path)
            }
        }
        guard !dirs.isEmpty else { return false }
        mutate { shelf in for dir in dirs { shelf.pin(dir, before: target) } }
        return true
    }

    func promptAdd() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Add to Favorites")
        guard panel.runModal() == .OK else { return }
        pinDropped(panel.urls.map(\.path), before: nil)
    }

    func promptRename(_ folder: FavoriteFolder) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Rename Favorite")
        alert.informativeText = String(localized: "Shown in the Folders list. Leave empty to use the folder name.")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = folder.name ?? ""
        field.placeholderString = (folder.path as NSString).lastPathComponent
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        rename(folder.path, to: field.stringValue)
    }

    func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func copyPath(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }
}

// MARK: - Right panel tabs

/// Which page the right-hand panel shows. The panel's open flag stays
/// `BacklogStore.panelOpenKey` so existing installs keep their state.
enum SidePanelTab: String {
    case backlog
    case folders
    /// Daily recap of finished to-dos (RecapPanel).
    case recap
    /// Fork: recently finished to-dos, to reopen their conversations.
    case history
}

@MainActor
enum SidePanel {
    static let tabKey = "glint.sidePanelTab"

    /// Width the user dragged the panel to; both pages share it so switching
    /// pages never reflows the terminal.
    nonisolated static let widthKey = "glint.sidePanelWidth"
    nonisolated static let defaultWidth: Double = 560
    nonisolated static let minWidth: Double = 300
    nonisolated static let maxWidth: Double = 900
    /// Below this the to-do board stacks its quadrants in one column.
    nonisolated static let matrixMinWidth: CGFloat = 520
    /// Wide board: the inbox's share of the height, and the top quadrant
    /// row's share of what's left. The user drags the rules between them;
    /// cards never resize the areas.
    nonisolated static let inboxShareKey = "glint.backlogInboxShare"
    nonisolated static let topRowShareKey = "glint.backlogTopRowShare"
    nonisolated static let defaultInboxShare: Double = 0.3
    nonisolated static let defaultTopRowShare: Double = 0.5
    /// No area is dragged smaller than this (a header and about one card).
    nonisolated static let minAreaHeight: CGFloat = 60

    struct BoardHeights: Equatable {
        var inbox: CGFloat
        var top: CGFloat
        var bottom: CGFloat
    }

    /// Exact heights for the inbox and the two quadrant rows. `rules` is
    /// the two 1pt dividers. Shares are clamped so every area keeps at
    /// least `minAreaHeight` (or a third each when the panel is tiny).
    nonisolated static func boardHeights(total: CGFloat, inboxShare: Double, topRowShare: Double,
                                         rules: CGFloat = 2) -> BoardHeights {
        let room = max(0, total - rules)
        let least = min(minAreaHeight, (room / 3).rounded(.down))
        func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            min(max(value, low), max(low, high))
        }
        let inbox = clamp((room * CGFloat(inboxShare)).rounded(), least, room - 2 * least)
        let grid = room - inbox
        let top = clamp((grid * CGFloat(topRowShare)).rounded(), least, grid - least)
        return BoardHeights(inbox: inbox, top: top, bottom: grid - top)
    }
    /// The panel gives way before the terminal gets narrower than this.
    nonisolated static let terminalMinWidth: CGFloat = 420

    /// Stored width, clamped to its range and to what the window can spare
    /// next to the sidebar and a usable terminal (never below `minWidth`).
    /// `window` 0 = not measured yet.
    nonisolated static func effectiveWidth(stored: Double, window: CGFloat, sidebar: CGFloat) -> CGFloat {
        let wanted = CGFloat(min(max(stored, minWidth), maxWidth))
        guard window > 0 else { return wanted }
        let room = window - sidebar - terminalMinWidth
        return max(CGFloat(minWidth), min(wanted, room))
    }

    static var isOpen: Bool { UserDefaults.standard.bool(forKey: BacklogStore.panelOpenKey) }
    static var tab: SidePanelTab {
        SidePanelTab(rawValue: UserDefaults.standard.string(forKey: tabKey) ?? "") ?? .backlog
    }

    static func show(_ tab: SidePanelTab) {
        WorkspaceStore.current?.terminalDocument = nil
        UserDefaults.standard.set(tab.rawValue, forKey: tabKey)
        UserDefaults.standard.set(true, forKey: BacklogStore.panelOpenKey)
    }

    static func close() {
        UserDefaults.standard.set(false, forKey: BacklogStore.panelOpenKey)
    }

    /// Toolbar buttons: close when already showing `tab`, else show it.
    static func toggle(_ tab: SidePanelTab) {
        if isOpen && self.tab == tab && WorkspaceStore.current?.terminalDocument == nil { close() } else { show(tab) }
    }

    static func showFoldersWithFocus() {
        show(.folders)
        FolderShelf.shared.wantsFocus = true
    }

    /// The Folders shortcut: open the page with its filter focused, or close
    /// it when that's already where the keyboard is.
    static func toggleFoldersWithFocus() {
        if isOpen && tab == .folders && FolderShelf.shared.filterFocused {
            close()
            return
        }
        showFoldersWithFocus()
    }
}
