import AppKit
import CryptoKit
import Foundation
import UserNotifications

// MARK: - Models

struct RelayMember: Codable, Equatable, Identifiable {
    var id: String
    var name: String
}

struct RelayAssetRef: Codable, Equatable {
    var sha256: String
    var filename: String
}

struct RelayTaskRecord: Codable, Equatable {
    var syncId: String
    var project: String
    var repo: String
    var title: String
    var status: String
    var node: String?
    var originBy: String?
    var assignee: String?
    var filename: String
    var markdown: String
    var assets: [RelayAssetRef]
    var rev: Int
    var updatedBy: String?
    var updatedAt: String?
}

struct RelayMapRecord: Codable, Equatable {
    var rev: Int
    var body: String
    var nodes: [String: String]
    var updatedBy: String?
    var updatedAt: String?
    var addedNodes: [String]?
    var updatedNodes: [String]?
}

struct RelayEvent: Codable, Equatable {
    var seq: Int?
    var ts: String?
    var type: String
    var project: String?
    var actor: String?
    var syncId: String?
    var rev: Int?
    var title: String?
    var taskStatus: String?
    var node: String?
    var assignee: String?
    var originBy: String?
    var addedNodes: [String]?
    var updatedNodes: [String]?
    var member: RelayMember?
    var latestSeq: Int?
}

// MARK: - Token file (~/.glint/relay-auth.json, chmod 600, no Keychain prompts)

enum TeamRelayAuth {
    private struct FilePayload: Codable {
        var token: String
    }

    static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".glint/relay-auth.json", isDirectory: false)
    }

    static func loadToken(from url: URL = defaultURL) -> String {
        guard let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(FilePayload.self, from: data) else {
            return ""
        }
        return payload.token.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @discardableResult
    static func saveToken(_ token: String, to url: URL = defaultURL) -> Bool {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(FilePayload(token: trimmed))
            try data.write(to: url, options: [.atomic])
            try fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o600))], ofItemAtPath: url.path)
            return true
        } catch {
            NSLog("[glint-relay] failed to save auth file: %@", error.localizedDescription)
            return false
        }
    }
}

// MARK: - Pure Document Transforms (Path & Asset Rewriting)

enum TeamRelayDocument {
    static let projectPlaceholder = "{{PROJECT_ROOT}}"
    static let assetsPlaceholder = "{{ASSETS_DIR}}"

    private static let machineLocalKeys: Set<String> = [
        "workspace", "quadrant", "rank",
        "resume_agent", "resume_session", "resume_cwd", "resume_flags",
        "resume_codex_home", "resume_provider",
    ]

    struct ExportResult: Equatable {
        var markdown: String
        var repo: String
        var localAssetPaths: [String]
    }

    /// Rewrites local project & asset paths to relay placeholders and strips
    /// machine-local keys (`workspace`, `quadrant`, `rank`, `resume_*`).
    static func exportForRelay(
        markdown: String,
        projectDirs: [String],
        assetsDir: String
    ) -> ExportResult {
        let normalizedAssets = MapProject.normalize(assetsDir)
        let normalizedDirs = projectDirs
            .map(MapProject.normalize)
            .filter { !$0.isEmpty }
            .sorted { $0.count > $1.count }

        var repo = "main"
        var matchedDir: String?
        if let parsed = try? BacklogDocument.parse(markdown),
           let rawProj = parsed.fields["project"], !rawProj.isEmpty {
            let normProj = MapProject.normalize(rawProj)
            if normProj.lowercased().hasSuffix("-marketing") || normProj.lowercased().contains("-marketing/") {
                repo = "marketing"
            }
            matchedDir = normalizedDirs.first { dir in
                normProj == dir || normProj.hasPrefix(dir + "/")
            }
            if let dir = matchedDir, dir.lowercased().hasSuffix("-marketing") {
                repo = "marketing"
            }
        }

        // Collect local asset paths referenced inside `images:` frontmatter or body.
        var foundAssets: [String] = []
        var seenAssets: Set<String> = []
        func noteAsset(_ raw: String) {
            let expanded = MapProject.normalize(raw)
            guard !expanded.isEmpty, expanded.hasPrefix(normalizedAssets + "/") else { return }
            if seenAssets.insert(expanded).inserted {
                foundAssets.append(expanded)
            }
        }
        if let parsed = try? BacklogDocument.parse(markdown) {
            for img in parsed.images { noteAsset(img) }
        }
        let tildeAssets = "~/.glint/backlog/assets"
        let pattern = NSRegularExpression.escapedPattern(for: normalizedAssets) + "/[^\\s\\)\\]\"'`,;]+"
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let range = NSRange(markdown.startIndex..., in: markdown)
            for match in regex.matches(in: markdown, range: range) {
                if let r = Range(match.range, in: markdown) {
                    noteAsset(String(markdown[r]))
                }
            }
        }
        let tildePattern = NSRegularExpression.escapedPattern(for: tildeAssets) + "/[^\\s\\)\\]\"'`,;]+"
        if let regex = try? NSRegularExpression(pattern: tildePattern) {
            let range = NSRange(markdown.startIndex..., in: markdown)
            for match in regex.matches(in: markdown, range: range) {
                if let r = Range(match.range, in: markdown) {
                    noteAsset(String(markdown[r]))
                }
            }
        }

        var text = (try? BacklogDocument.removeFields(markdown, machineLocalKeys)) ?? markdown
        if let dir = matchedDir {
            text = text.replacingOccurrences(of: dir, with: projectPlaceholder)
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            if dir.hasPrefix(home + "/") {
                let tildeDir = "~/" + dir.dropFirst(home.count + 1)
                text = text.replacingOccurrences(of: tildeDir, with: projectPlaceholder)
            }
        }
        text = text.replacingOccurrences(of: normalizedAssets, with: assetsPlaceholder)
        text = text.replacingOccurrences(of: tildeAssets, with: assetsPlaceholder)

        return ExportResult(markdown: text, repo: repo, localAssetPaths: foundAssets)
    }

    /// Rewrites relay placeholders to local paths and stamps sync metadata.
    /// Preserves local `workspace`, `quadrant`, `rank`, and `resume_*` when updating an existing file.
    static func importFromRelay(
        markdown: String,
        localProjectRoot: String,
        localAssetsDir: String,
        syncID: String,
        originBy: String?,
        assignee: String?,
        rev: Int,
        existingLocalText: String? = nil
    ) -> String {
        let normProj = MapProject.normalize(localProjectRoot)
        let normAssets = MapProject.normalize(localAssetsDir)

        var text = markdown
            .replacingOccurrences(of: projectPlaceholder, with: normProj)
            .replacingOccurrences(of: assetsPlaceholder, with: normAssets)

        text = (try? BacklogDocument.setField(text, "sync_id", syncID)) ?? text
        if let originBy, !originBy.isEmpty {
            text = (try? BacklogDocument.setField(text, "origin_by", originBy)) ?? text
        }
        if let assignee, !assignee.isEmpty {
            text = (try? BacklogDocument.setField(text, "assignee", assignee)) ?? text
        }
        text = (try? BacklogDocument.setField(text, "sync_rev", String(rev))) ?? text

        // Preserve machine-local placement & session fields on non-closed updates.
        if let existingLocalText, let localParsed = try? BacklogDocument.parse(existingLocalText) {
            let remoteStatus = (try? BacklogDocument.parse(text))?.fields["status"].flatMap(BacklogStatus.init(rawValue:))
            let keepAll = !(remoteStatus?.isClosed ?? false)
            let preserveKeys = keepAll
                ? ["workspace", "quadrant", "rank", "resume_agent", "resume_session", "resume_cwd", "resume_flags", "resume_codex_home", "resume_provider"]
                : ["workspace", "resume_agent", "resume_session", "resume_cwd", "resume_flags", "resume_codex_home", "resume_provider"]
            for key in preserveKeys {
                if let val = localParsed.fields[key], !val.isEmpty {
                    text = (try? BacklogDocument.setField(text, key, val)) ?? text
                }
            }
        }

        return text
    }

    static func sha256Hex(_ string: String) -> String {
        let digest = SHA256.hash(data: Data(string.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Decides whether a local to-do file should be pushed during background sync.
    /// - Already-synced items (`sync_id` present) always sync across both `backlog/` and `done/`
    ///   so completions and edits propagate bidirectionally.
    /// - Unsynced items auto-sync ONLY when active (in `backlog/`, not closed) and their
    ///   project directory matches the shared project's `sync_dirs` (or `dirs`).
    static func shouldSyncTask(
        hasSyncID: Bool,
        isClosed: Bool,
        inDoneFolder: Bool,
        matchesProject: Bool,
        matchesSyncDirs: Bool
    ) -> Bool {
        if hasSyncID { return matchesProject }
        return !inDoneFolder && !isClosed && matchesSyncDirs
    }
}

// MARK: - Pure Map Transforms (Frontmatter Preservation & Node Hashing)

enum TeamRelayMap {
    static func splitFrontmatter(_ text: String) -> (frontmatter: String, body: String) {
        let lines = BacklogDocument.lines(text)
        guard let end = try? BacklogDocument.frontmatterEnd(lines) else {
            return ("", text)
        }
        let fm = lines[0...end].joined(separator: "\n") + "\n"
        let body = lines[(end + 1)...].joined(separator: "\n")
        return (fm, body)
    }

    /// Maps each `"Area/Feature"` node key to a deterministic SHA256 hash of
    /// its definition line plus any indented `现状:` / `代码:` / `依赖:` lines.
    static func extractNodes(_ body: String) -> [String: String] {
        let lines = BacklogDocument.lines(body)
        var currentArea = ""
        var currentFeatureKey: String?
        var chunks: [String: [String]] = [:]

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                let text = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty else { continue }
                let indented = line.first?.isWhitespace == true
                if indented, !currentArea.isEmpty {
                    let feature = MapDocument.feature(text)
                    let key = "\(currentArea)/\(feature.name)"
                    currentFeatureKey = key
                    chunks[key] = [trimmed]
                } else {
                    let area = MapDocument.feature(text).name
                    currentArea = area
                    currentFeatureKey = nil
                }
            } else if let key = currentFeatureKey, line.first?.isWhitespace == true, !trimmed.isEmpty {
                chunks[key, default: []].append(trimmed)
            } else if !trimmed.isEmpty {
                currentFeatureKey = nil
            }
        }

        var hashes: [String: String] = [:]
        for (key, lines) in chunks {
            hashes[key] = TeamRelayDocument.sha256Hex(lines.joined(separator: "\n"))
        }
        return hashes
    }

    /// Replaces only the map body while preserving existing local frontmatter (`dirs:`).
    static func mergeIncomingBody(
        _ body: String,
        into existingText: String?,
        projectName: String,
        fallbackDirs: [String]
    ) -> String {
        if let existingText {
            let (fm, _) = splitFrontmatter(existingText)
            if !fm.isEmpty {
                return fm + body
            }
        }
        let dirLines = fallbackDirs.map { "  - \($0)" }.joined(separator: "\n")
        let fm = """
        ---
        name: \(projectName)
        dirs:
        \(dirLines)
        ---
        """
        return fm + "\n" + body
    }
}

// MARK: - Relay Store

@MainActor
final class TeamRelayStore: ObservableObject {
    static let shared = TeamRelayStore()

    static let enabledKey = "glint.relay.enabled"
    static let serverURLKey = "glint.relay.serverURL"
    static let sharedProjectsKey = "glint.relay.sharedProjects"
    static let lastSeqKey = "glint.relay.lastSeq"
    static let unreadTasksKey = "glint.relay.unreadTasks"
    static let unreadMapNodesKey = "glint.relay.unreadMapNodes"
    static let defaultServerURL = "https://glint.longjinapi.com"

    enum ConnectionState: Equatable {
        case disabled
        case connecting
        case connected(String)
        case error(String)
    }

    @Published var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
            if enabled { start() } else { stop() }
        }
    }
    @Published var serverURL: String {
        didSet {
            let clean = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
            UserDefaults.standard.set(clean, forKey: Self.serverURLKey)
        }
    }
    @Published var sharedProjects: Set<String> {
        didSet {
            if let data = try? JSONEncoder().encode(sharedProjects.sorted()),
               let json = String(data: data, encoding: .utf8) {
                UserDefaults.standard.set(json, forKey: Self.sharedProjectsKey)
            }
        }
    }
    @Published private(set) var connectionState: ConnectionState = .disabled
    @Published private(set) var me: RelayMember?
    @Published private(set) var members: [RelayMember] = []
    @Published private(set) var unreadTaskSyncIDs: Set<String> = []
    @Published private(set) var unreadMapNodes: [String: Set<String>] = [:]
    @Published private(set) var lastSyncMessage: String?

    var teammates: [RelayMember] {
        members.filter { $0.id != me?.id }
    }

    var unreadTaskCount: Int { unreadTaskSyncIDs.count }

    var unreadMapCount: Int {
        unreadMapNodes.values.reduce(0) { $0 + $1.count }
    }

    private var lastSeq: Int {
        get { UserDefaults.standard.integer(forKey: Self.lastSeqKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.lastSeqKey) }
    }

    private var wsTask: URLSessionWebSocketTask?
    private var reconnectTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var pollTimer: Timer?
    private var taskPushDebounce: Task<Void, Never>?
    private var mapPushDebounce: Task<Void, Never>?
    private var reconnectDelay: TimeInterval = 2
    private var isRunning = false
    private var suppressLocalPush = false
    private var isPushingTasks = false

    private var lastSyncedTaskHashes: [String: String] = [:]
    private var lastSyncedMapBodyHashes: [String: String] = [:]
    private var lastKnownMapRevs: [String: Int] = [:]

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 60
        return URLSession(configuration: cfg)
    }()

    private init() {
        enabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        serverURL = UserDefaults.standard.string(forKey: Self.serverURLKey) ?? Self.defaultServerURL
        if let json = UserDefaults.standard.string(forKey: Self.sharedProjectsKey),
           let data = json.data(using: .utf8),
           let arr = try? JSONDecoder().decode([String].self, from: data) {
            sharedProjects = Set(arr)
        } else {
            sharedProjects = []
        }
        if let json = UserDefaults.standard.string(forKey: Self.unreadTasksKey),
           let data = json.data(using: .utf8),
           let arr = try? JSONDecoder().decode([String].self, from: data) {
            unreadTaskSyncIDs = Set(arr)
        }
        if let json = UserDefaults.standard.string(forKey: Self.unreadMapNodesKey),
           let data = json.data(using: .utf8),
           let dict = try? JSONDecoder().decode([String: [String]].self, from: data) {
            unreadMapNodes = dict.mapValues(Set.init)
        }
        connectionState = enabled ? .connecting : .disabled
    }

    // MARK: - Unread Helpers

    private func persistUnread() {
        if let data = try? JSONEncoder().encode(unreadTaskSyncIDs.sorted()),
           let json = String(data: data, encoding: .utf8) {
            UserDefaults.standard.set(json, forKey: Self.unreadTasksKey)
        }
        let mapDict = unreadMapNodes.filter { !$0.value.isEmpty }.mapValues { $0.sorted() }
        if let data = try? JSONEncoder().encode(mapDict),
           let json = String(data: data, encoding: .utf8) {
            UserDefaults.standard.set(json, forKey: Self.unreadMapNodesKey)
        }
    }

    func unreadNodes(forProjectSlug slug: String) -> Set<String> {
        unreadMapNodes[slug] ?? []
    }

    func isTaskUnread(_ item: BacklogItem) -> Bool {
        guard let syncID = item.syncID, !syncID.isEmpty else { return false }
        return unreadTaskSyncIDs.contains(syncID)
    }

    func markTaskRead(_ syncID: String) {
        if unreadTaskSyncIDs.remove(syncID) != nil {
            persistUnread()
        }
    }

    func markMapNodeRead(projectSlug: String, node: String) {
        guard var set = unreadMapNodes[projectSlug], set.remove(node) != nil else { return }
        unreadMapNodes[projectSlug] = set.isEmpty ? nil : set
        persistUnread()
    }

    func markAllMapNodesRead(projectSlug: String) {
        guard unreadMapNodes.removeValue(forKey: projectSlug) != nil else { return }
        persistUnread()
    }

    func projectSlug(for item: BacklogItem) -> String? {
        guard let projectPath = item.project, !projectPath.isEmpty else { return nil }
        for project in ProjectMapStore.shared.projects where project.owns(projectPath) {
            return project.url.deletingPathExtension().lastPathComponent
        }
        return nil
    }

    func syncableProjectSlug(for item: BacklogItem) -> String? {
        guard let projectPath = item.project, !projectPath.isEmpty else { return nil }
        for project in ProjectMapStore.shared.projects where project.ownsForSync(projectPath) {
            return project.url.deletingPathExtension().lastPathComponent
        }
        return nil
    }

    func projectSlug(for mapProject: MapProject) -> String {
        mapProject.url.deletingPathExtension().lastPathComponent
    }

    func isProjectShared(_ slug: String) -> Bool {
        sharedProjects.contains(slug)
    }

    func setProjectShared(_ slug: String, _ on: Bool) {
        if on {
            sharedProjects.insert(slug)
            if enabled {
                Task {
                    await syncProjectTasks(slug: slug)
                    await syncProjectMap(slug: slug)
                    await pushLocalTaskUpdates()
                }
            }
        } else {
            sharedProjects.remove(slug)
        }
    }

    // MARK: - Lifecycle

    func start() {
        guard enabled else {
            connectionState = .disabled
            return
        }
        let token = TeamRelayAuth.loadToken()
        guard !token.isEmpty else {
            connectionState = .error(String(localized: "Missing relay token (~/.glint/relay-auth.json)"))
            return
        }
        guard !isRunning else { return }
        isRunning = true
        connectionState = .connecting
        reconnectDelay = 2

        if pollTimer == nil {
            let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.isRunning, self.enabled else { return }
                    self.notifyLocalBacklogChanged()
                    self.notifyLocalMapChanged()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            pollTimer = timer
        }

        Task {
            await connectAndCatchUp()
        }
    }

    func stop() {
        isRunning = false
        reconnectTask?.cancel(); reconnectTask = nil
        pingTask?.cancel(); pingTask = nil
        taskPushDebounce?.cancel(); taskPushDebounce = nil
        mapPushDebounce?.cancel(); mapPushDebounce = nil
        pollTimer?.invalidate(); pollTimer = nil
        wsTask?.cancel(with: .goingAway, reason: nil)
        wsTask = nil
        connectionState = .disabled
    }

    func testConnection() async {
        let token = TeamRelayAuth.loadToken()
        guard !token.isEmpty else {
            connectionState = .error(String(localized: "Missing relay token (~/.glint/relay-auth.json)"))
            return
        }
        connectionState = .connecting
        do {
            let info = try await fetchMe()
            me = info.member
            members = info.members
            connectionState = .connected(info.member.name)
            lastSyncMessage = String(localized: "Connected as \(info.member.name)")
            if enabled && !isRunning {
                start()
            } else if enabled && wsTask == nil {
                openWebSocket()
            }
        } catch {
            connectionState = .error(error.localizedDescription)
        }
    }

    func syncNow() async {
        guard enabled else { return }
        do {
            let info = try await fetchMe()
            me = info.member
            members = info.members
            connectionState = .connected(info.member.name)
            await catchUpEvents()
            for slug in sharedProjects.sorted() {
                await syncProjectTasks(slug: slug)
                await syncProjectMap(slug: slug)
            }
            await pushLocalTaskUpdates()
            lastSyncMessage = String(localized: "Synced")
        } catch {
            connectionState = .error(error.localizedDescription)
        }
    }

    // MARK: - Connection & WebSocket

    private func connectAndCatchUp() async {
        do {
            let info = try await fetchMe()
            me = info.member
            members = info.members
            connectionState = .connected(info.member.name)
            reconnectDelay = 2
            await catchUpEvents()
            for slug in sharedProjects.sorted() {
                await syncProjectTasks(slug: slug)
                await syncProjectMap(slug: slug)
            }
            await pushLocalTaskUpdates()
            openWebSocket()
        } catch {
            connectionState = .error(error.localizedDescription)
            scheduleReconnect()
        }
    }

    private func scheduleReconnect() {
        guard isRunning, enabled else { return }
        reconnectTask?.cancel()
        let delay = reconnectDelay
        reconnectDelay = min(30, reconnectDelay * 1.8)
        reconnectTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, self.isRunning, self.enabled else { return }
            await self.connectAndCatchUp()
        }
    }

    private func openWebSocket() {
        wsTask?.cancel(with: .goingAway, reason: nil)
        pingTask?.cancel()
        guard let wsURL = makeWebSocketURL() else { return }
        var req = URLRequest(url: wsURL)
        req.setValue("Bearer \(TeamRelayAuth.loadToken())", forHTTPHeaderField: "Authorization")
        let task = session.webSocketTask(with: req)
        wsTask = task
        task.resume()
        receiveNext(from: task)
        pingTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard !Task.isCancelled else { break }
                task.sendPing { [weak self] err in
                    if err != nil {
                        Task { @MainActor in self?.scheduleReconnect() }
                    }
                }
            }
        }
    }

    private func receiveNext(from task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            Task { @MainActor in
                guard let self, self.wsTask === task else { return }
                switch result {
                case .success(let message):
                    if case let .string(text) = message,
                       let data = text.data(using: .utf8),
                       let event = try? JSONDecoder().decode(RelayEvent.self, from: data) {
                        await self.handleEvent(event, live: true)
                    }
                    self.receiveNext(from: task)
                case .failure:
                    self.wsTask = nil
                    self.scheduleReconnect()
                }
            }
        }
    }

    // MARK: - Event Handling

    private func catchUpEvents() async {
        do {
            let res: EventsResponse = try await getJSON("/v1/events?since=\(lastSeq)")
            for event in res.events {
                await handleEvent(event, live: false)
            }
            if res.latestSeq > lastSeq {
                lastSeq = res.latestSeq
            }
        } catch {
            NSLog("[glint-relay] catchUpEvents failed: %@", error.localizedDescription)
        }
    }

    private func handleEvent(_ event: RelayEvent, live: Bool) async {
        if let seq = event.seq, seq > lastSeq {
            lastSeq = seq
        }
        guard event.type != "hello" else {
            if let m = event.member { me = m; connectionState = .connected(m.name) }
            return
        }
        guard let slug = event.project, sharedProjects.contains(slug) else { return }
        if event.actor == me?.id { return }

        switch event.type {
        case "task.dispatched", "task.updated":
            await syncProjectTasks(slug: slug)
            if let syncID = event.syncId {
                unreadTaskSyncIDs.insert(syncID)
                persistUnread()
            }
            if live {
                let actor = event.actor ?? String(localized: "Teammate")
                let title = event.title ?? ""
                let body: String
                if event.type == "task.dispatched" {
                    body = (event.assignee == me?.id)
                        ? String(localized: "\(actor) assigned: \(title)")
                        : String(localized: "\(actor) added: \(title)")
                } else {
                    body = String(localized: "\(actor) updated (\(event.taskStatus ?? "")): \(title)")
                }
                postNotification(title: String(localized: "Glint Team Sync"), body: body)
            }
        case "map.updated":
            await syncProjectMap(slug: slug, markNewNodes: true)
            if live {
                let added = event.addedNodes?.count ?? 0
                let updated = event.updatedNodes?.count ?? 0
                let actor = event.actor ?? String(localized: "Teammate")
                postNotification(
                    title: String(localized: "Project Map Updated"),
                    body: String(localized: "\(actor) updated \(slug) (+\(added) / ~\(updated))")
                )
            }
        default:
            break
        }
    }

    // MARK: - Task Dispatch & Sync

    func dispatch(_ item: BacklogItem, to teammate: RelayMember) async {
        guard let slug = projectSlug(for: item) else {
            BacklogStore.shared.flash(String(localized: "Assign this to-do to a shared project first."))
            return
        }
        guard sharedProjects.contains(slug) else {
            BacklogStore.shared.flash(String(localized: "Enable syncing for \(slug) in Settings → Team Sync first."))
            return
        }
        do {
            let result = try await pushTaskItem(item, slug: slug, assignee: teammate.id)
            BacklogStore.shared.flash(String(localized: "Forwarded #\(item.number ?? 0) to \(teammate.name) (rev \(result.rev))"))
        } catch {
            BacklogStore.shared.flash(String(localized: "Forward failed: \(error.localizedDescription)"))
        }
    }

    func notifyLocalBacklogChanged() {
        guard enabled, !suppressLocalPush else { return }
        taskPushDebounce?.cancel()
        taskPushDebounce = Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled, self.enabled, !self.suppressLocalPush else { return }
            await self.pushLocalTaskUpdates()
        }
    }

    private func pushLocalTaskUpdates() async {
        guard enabled, !suppressLocalPush, !isPushingTasks, me != nil else { return }
        isPushingTasks = true
        defer { isPushingTasks = false }

        let backlogDir = BacklogStore.defaultDirectory
        let folders: [(URL, Bool)] = [
            (backlogDir, false),
            (backlogDir.appendingPathComponent("done", isDirectory: true), true),
        ]
        for (folder, inDoneFolder) in folders {
            let urls = (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            for url in urls where url.pathExtension.lowercased() == "md" {
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                let item = BacklogDocument.item(url: url, text: text)
                guard item.problem == nil else { continue }

                let syncID = item.syncID?.isEmpty == false ? item.syncID : nil
                let hasSyncID = syncID != nil
                let projectSlugValue = projectSlug(for: item)
                let syncSlugValue = syncableProjectSlug(for: item)
                let matchesProject = projectSlugValue.map { sharedProjects.contains($0) } ?? false
                let matchesSyncDirs = syncSlugValue.map { sharedProjects.contains($0) } ?? false

                guard TeamRelayDocument.shouldSyncTask(
                    hasSyncID: hasSyncID,
                    isClosed: item.status.isClosed,
                    inDoneFolder: inDoneFolder,
                    matchesProject: matchesProject,
                    matchesSyncDirs: matchesSyncDirs
                ) else { continue }

                guard let slug = hasSyncID ? projectSlugValue : syncSlugValue else { continue }

                if let syncID {
                    let hash = normalizedTaskHash(markdown: text, slug: slug)
                    if lastSyncedTaskHashes[syncID] == hash { continue }
                }

                do {
                    _ = try await pushTaskItem(item, slug: slug, assignee: item.assignee)
                } catch RelayHTTPError.conflict {
                    await syncProjectTasks(slug: slug)
                } catch {
                    NSLog("[glint-relay] task push failed (%@): %@", syncID ?? url.lastPathComponent, error.localizedDescription)
                }
            }
        }
    }

    private func pushTaskItem(_ item: BacklogItem, slug: String, assignee: String?) async throws -> RelayTaskRecord {
        let rawText = try String(contentsOf: item.url, encoding: .utf8)
        let projectDirs = ProjectMapStore.shared.projects
            .first { projectSlug(for: $0) == slug }?.dirs ?? []
        let assetsDir = BacklogStore.defaultDirectory.appendingPathComponent("assets", isDirectory: true).path
        let exported = TeamRelayDocument.exportForRelay(
            markdown: rawText,
            projectDirs: projectDirs,
            assetsDir: assetsDir
        )

        var assetRefs: [RelayAssetRef] = []
        for path in exported.localAssetPaths {
            let fileURL = URL(fileURLWithPath: path)
            guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { continue }
            let uploaded = try await uploadAsset(data: data, filename: fileURL.lastPathComponent)
            assetRefs.append(RelayAssetRef(sha256: uploaded.sha256, filename: uploaded.filename))
        }

        let syncID = item.syncID ?? UUID().uuidString.lowercased()
        let originBy = item.originBy ?? me?.id
        let payload: [String: Any?] = [
            "syncId": syncID,
            "repo": exported.repo,
            "title": item.title,
            "status": item.status.rawValue,
            "node": item.node,
            "originBy": originBy,
            "assignee": assignee,
            "filename": item.url.lastPathComponent,
            "markdown": exported.markdown,
            "assets": assetRefs.map { ["sha256": $0.sha256, "filename": $0.filename] },
            "expectedRev": item.syncRev,
        ]
        let response: TaskUpsertResponse = try await sendJSON(
            method: "POST",
            path: "/v1/projects/\(slug)/tasks",
            body: payload.compactMapValues { $0 }
        )

        // Stamp sync metadata back onto the local file without triggering a re-push loop.
        suppressLocalPush = true
        defer { suppressLocalPush = false }
        var updated = rawText
        updated = (try? BacklogDocument.setField(updated, "sync_id", response.task.syncId)) ?? updated
        if let ob = response.task.originBy {
            updated = (try? BacklogDocument.setField(updated, "origin_by", ob)) ?? updated
        }
        if let asg = response.task.assignee {
            updated = (try? BacklogDocument.setField(updated, "assignee", asg)) ?? updated
        }
        updated = (try? BacklogDocument.setField(updated, "sync_rev", String(response.task.rev))) ?? updated
        if updated != rawText {
            try? Data(updated.utf8).write(to: item.url, options: .atomic)
        }
        lastSyncedTaskHashes[response.task.syncId] = normalizedTaskHash(markdown: updated, slug: slug)
        BacklogStore.shared.reload()
        return response.task
    }

    private func syncProjectTasks(slug: String) async {
        do {
            let res: TasksResponse = try await getJSON("/v1/projects/\(slug)/tasks")
            for task in res.tasks {
                await applyIncomingTask(task, slug: slug)
            }
        } catch {
            NSLog("[glint-relay] syncProjectTasks failed (%@): %@", slug, error.localizedDescription)
        }
    }

    private func applyIncomingTask(_ task: RelayTaskRecord, slug: String) async {
        let fm = FileManager.default
        let backlogDir = BacklogStore.defaultDirectory
        let doneDir = backlogDir.appendingPathComponent("done", isDirectory: true)
        let assetsDir = backlogDir.appendingPathComponent("assets", isDirectory: true)
        try? fm.createDirectory(at: doneDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: assetsDir, withIntermediateDirectories: true)

        // Locate existing local file with the same sync_id (in backlog/ or done/).
        let existingURL = findLocalTask(syncID: task.syncId, in: [backlogDir, doneDir])
        if let existingURL, let existingText = try? String(contentsOf: existingURL, encoding: .utf8) {
            let existingItem = BacklogDocument.item(url: existingURL, text: existingText)
            if let localRev = existingItem.syncRev, localRev >= task.rev {
                lastSyncedTaskHashes[task.syncId] = normalizedTaskHash(markdown: existingText, slug: slug)
                return
            }
        }

        // Download referenced assets locally first so the AI agent can view them immediately.
        for ref in task.assets {
            let dest = assetsDir.appendingPathComponent(ref.filename)
            if !fm.fileExists(atPath: dest.path) {
                try? await downloadAsset(sha256: ref.sha256, to: dest)
            }
        }

        let localProjectRoot = resolveLocalProjectRoot(slug: slug, repo: task.repo)
        let existingText = existingURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        let merged = TeamRelayDocument.importFromRelay(
            markdown: task.markdown,
            localProjectRoot: localProjectRoot,
            localAssetsDir: assetsDir.path,
            syncID: task.syncId,
            originBy: task.originBy,
            assignee: task.assignee,
            rev: task.rev,
            existingLocalText: existingText
        )

        let remoteStatus = BacklogStatus(rawValue: task.status) ?? .todo
        let targetDir = remoteStatus.isClosed ? doneDir : backlogDir
        let targetURL: URL
        if let existingURL {
            if existingURL.deletingLastPathComponent().standardizedFileURL == targetDir.standardizedFileURL {
                targetURL = existingURL
            } else {
                let candidate = targetDir.appendingPathComponent(existingURL.lastPathComponent)
                targetURL = fm.fileExists(atPath: candidate.path)
                    ? targetDir.appendingPathComponent(task.syncId.prefix(8) + "-" + existingURL.lastPathComponent)
                    : candidate
            }
        } else {
            let nextNum = BacklogStore.highestNumber(in: backlogDir) + 1
            let name = BacklogDocument.fileName(number: nextNum, project: localProjectRoot, title: task.title)
            let candidate = targetDir.appendingPathComponent(name)
            targetURL = fm.fileExists(atPath: candidate.path)
                ? targetDir.appendingPathComponent("\(nextNum)-\(task.syncId.prefix(6)).md")
                : candidate
        }

        suppressLocalPush = true
        defer { suppressLocalPush = false }
        try? Data(merged.utf8).write(to: targetURL, options: .atomic)
        if let existingURL, existingURL.standardizedFileURL != targetURL.standardizedFileURL {
            try? fm.trashItem(at: existingURL, resultingItemURL: nil)
        }
        lastSyncedTaskHashes[task.syncId] = normalizedTaskHash(markdown: merged, slug: slug)
        BacklogStore.shared.reload()
        ProjectMapStore.shared.reloadIfChanged()
    }

    private func findLocalTask(syncID: String, in dirs: [URL]) -> URL? {
        for dir in dirs {
            let urls = (try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            for url in urls where url.pathExtension.lowercased() == "md" {
                guard let text = try? String(contentsOf: url, encoding: .utf8),
                      let parsed = try? BacklogDocument.parse(text),
                      parsed.fields["sync_id"] == syncID else { continue }
                return url
            }
        }
        return nil
    }

    private func resolveLocalProjectRoot(slug: String, repo: String) -> String {
        let project = ProjectMapStore.shared.projects.first { projectSlug(for: $0) == slug }
        let dirs = (project?.dirs ?? []).map(MapProject.normalize)
        if repo == "marketing" {
            if let match = dirs.first(where: { $0.lowercased().hasSuffix("-marketing") }) {
                return match
            }
        }
        if let match = dirs.first(where: { !$0.lowercased().hasSuffix("-marketing") && FileManager.default.fileExists(atPath: $0) }) {
            return match
        }
        return dirs.first ?? FileManager.default.homeDirectoryForCurrentUser.path
    }

    private func normalizedTaskHash(markdown: String, slug: String) -> String {
        let projectDirs = ProjectMapStore.shared.projects
            .first { projectSlug(for: $0) == slug }?.dirs ?? []
        let assetsDir = BacklogStore.defaultDirectory.appendingPathComponent("assets", isDirectory: true).path
        let stripped = (try? BacklogDocument.removeFields(markdown, ["sync_rev"])) ?? markdown
        let exported = TeamRelayDocument.exportForRelay(markdown: stripped, projectDirs: projectDirs, assetsDir: assetsDir)
        return TeamRelayDocument.sha256Hex(exported.markdown)
    }

    // MARK: - Bidirectional Map Sync

    func notifyLocalMapChanged() {
        guard enabled, !suppressLocalPush else { return }
        mapPushDebounce?.cancel()
        mapPushDebounce = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, self.enabled, !self.suppressLocalPush else { return }
            for slug in self.sharedProjects.sorted() {
                await self.pushLocalMapIfChanged(slug: slug)
            }
        }
    }

    private func syncProjectMap(slug: String, markNewNodes: Bool = false) async {
        let fileURL = ProjectMapStore.defaultDirectory.appendingPathComponent("\(slug).md")
        do {
            let remote: RelayMapRecord = try await getJSON("/v1/projects/\(slug)/map")
            if remote.rev == 0 {
                // Server has no map yet; seed it from local if present.
                await pushLocalMapIfChanged(slug: slug, force: true)
                return
            }
            let localText = try? String(contentsOf: fileURL, encoding: .utf8)
            let localBody = localText.map { TeamRelayMap.splitFrontmatter($0).body } ?? ""
            let localHash = TeamRelayDocument.sha256Hex(localBody)
            let remoteHash = TeamRelayDocument.sha256Hex(remote.body)
            let knownRev = lastKnownMapRevs[slug] ?? 0

            if remote.rev > knownRev && localHash != remoteHash {
                if markNewNodes || (knownRev > 0) {
                    let localNodes = TeamRelayMap.extractNodes(localBody)
                    var changed = Set(remote.addedNodes ?? [])
                    changed.formUnion(remote.updatedNodes ?? [])
                    for (key, hash) in remote.nodes where localNodes[key] != hash {
                        changed.insert(key)
                    }
                    if !changed.isEmpty {
                        unreadMapNodes[slug, default: []].formUnion(changed)
                        persistUnread()
                    }
                }
                let fallbackDirs = ProjectMapStore.shared.projects
                    .first { projectSlug(for: $0) == slug }?.dirs ?? []
                let merged = TeamRelayMap.mergeIncomingBody(
                    remote.body,
                    into: localText,
                    projectName: slug,
                    fallbackDirs: fallbackDirs
                )
                suppressLocalPush = true
                defer { suppressLocalPush = false }
                try? FileManager.default.createDirectory(at: ProjectMapStore.defaultDirectory, withIntermediateDirectories: true)
                try? Data(merged.utf8).write(to: fileURL, options: .atomic)
                lastSyncedMapBodyHashes[slug] = remoteHash
                lastKnownMapRevs[slug] = remote.rev
                ProjectMapStore.shared.reload()
            } else {
                lastSyncedMapBodyHashes[slug] = localHash
                lastKnownMapRevs[slug] = remote.rev
            }
        } catch {
            NSLog("[glint-relay] syncProjectMap failed (%@): %@", slug, error.localizedDescription)
        }
    }

    private func pushLocalMapIfChanged(slug: String, force: Bool = false) async {
        guard enabled, !suppressLocalPush, me != nil else { return }
        let fileURL = ProjectMapStore.defaultDirectory.appendingPathComponent("\(slug).md")
        guard let localText = try? String(contentsOf: fileURL, encoding: .utf8) else { return }
        let (_, body) = TeamRelayMap.splitFrontmatter(localText)
        let hash = TeamRelayDocument.sha256Hex(body)
        if !force && lastSyncedMapBodyHashes[slug] == hash { return }
        let nodes = TeamRelayMap.extractNodes(body)
        let baseRev = lastKnownMapRevs[slug]

        do {
            var payload: [String: Any] = ["body": body, "nodes": nodes]
            if let baseRev { payload["baseRev"] = baseRev }
            let res: MapPutResponse = try await sendJSON(
                method: "PUT",
                path: "/v1/projects/\(slug)/map",
                body: payload
            )
            lastSyncedMapBodyHashes[slug] = hash
            lastKnownMapRevs[slug] = res.map.rev
        } catch RelayHTTPError.conflict {
            await syncProjectMap(slug: slug, markNewNodes: true)
        } catch {
            NSLog("[glint-relay] pushLocalMap failed (%@): %@", slug, error.localizedDescription)
        }
    }

    // MARK: - Networking

    private enum RelayHTTPError: LocalizedError {
        case badURL
        case unauthorized
        case conflict
        case status(Int, String)

        var errorDescription: String? {
            switch self {
            case .badURL: return String(localized: "Invalid relay server URL")
            case .unauthorized: return String(localized: "Invalid relay token (401)")
            case .conflict: return String(localized: "Sync conflict (409)")
            case let .status(code, msg): return "HTTP \(code): \(msg)"
            }
        }
    }

    private struct MeResponse: Codable {
        var member: RelayMember
        var members: [RelayMember]
        var projects: [String]
        var latestSeq: Int
    }

    private struct EventsResponse: Codable {
        var latestSeq: Int
        var events: [RelayEvent]
    }

    private struct TasksResponse: Codable {
        var tasks: [RelayTaskRecord]
    }

    private struct TaskUpsertResponse: Codable {
        var task: RelayTaskRecord
        var event: RelayEvent
    }

    private struct MapPutResponse: Codable {
        var map: RelayMapRecord
        var event: RelayEvent
    }

    private struct AssetUploadResponse: Codable {
        var sha256: String
        var filename: String
        var size: Int
    }

    private func makeURL(_ path: String) -> URL? {
        let base = serverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ \n\t"))
        guard !base.isEmpty else { return nil }
        return URL(string: base + path)
    }

    private func makeWebSocketURL() -> URL? {
        guard var comps = URLComponents(string: serverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ \n\t"))) else {
            return nil
        }
        comps.scheme = (comps.scheme == "http") ? "ws" : "wss"
        comps.path = "/v1/stream"
        return comps.url
    }

    private func fetchMe() async throws -> MeResponse {
        try await getJSON("/v1/me")
    }

    private func getJSON<T: Decodable>(_ path: String) async throws -> T {
        guard let url = makeURL(path) else { throw RelayHTTPError.badURL }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(TeamRelayAuth.loadToken())", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await session.data(for: req)
        try validate(resp, data: data)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func sendJSON<T: Decodable>(method: String, path: String, body: [String: Any]) async throws -> T {
        guard let url = makeURL(path) else { throw RelayHTTPError.badURL }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(TeamRelayAuth.loadToken())", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await session.data(for: req)
        try validate(resp, data: data)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func uploadAsset(data: Data, filename: String) async throws -> AssetUploadResponse {
        guard let url = makeURL("/v1/assets") else { throw RelayHTTPError.badURL }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(TeamRelayAuth.loadToken())", forHTTPHeaderField: "Authorization")
        let encoded = filename.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? filename
        req.setValue(encoded, forHTTPHeaderField: "X-Filename")
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.httpBody = data
        let (respData, resp) = try await session.data(for: req)
        try validate(resp, data: respData)
        return try JSONDecoder().decode(AssetUploadResponse.self, from: respData)
    }

    private func downloadAsset(sha256: String, to destination: URL) async throws {
        guard let url = makeURL("/v1/assets/\(sha256)") else { throw RelayHTTPError.badURL }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(TeamRelayAuth.loadToken())", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await session.data(for: req)
        try validate(resp, data: data)
        try data.write(to: destination, options: .atomic)
    }

    private func validate(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        if (200..<300).contains(http.statusCode) { return }
        if http.statusCode == 401 { throw RelayHTTPError.unauthorized }
        if http.statusCode == 409 { throw RelayHTTPError.conflict }
        let msg = String(data: data, encoding: .utf8) ?? ""
        throw RelayHTTPError.status(http.statusCode, msg)
    }

    // MARK: - Notifications

    private func postNotification(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let req = UNNotificationRequest(
            identifier: "glint-relay-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req)
    }
}
