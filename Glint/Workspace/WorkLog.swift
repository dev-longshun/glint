import AppKit
import Foundation

/// Fork: how long agents worked on each to-do, per day, for the Recap page.
/// Lives in `~/.glint/backlog/worklog.json`, keyed by to-do number so a
/// to-do restarted in a new workspace keeps adding to the same total:
///
///     {"version": 1, "items": {"121": {"2026-12-08": 4800}}}
///
/// Glint owns this file; the Assistant never writes it. Kept apart from the
/// to-do files because it changes every 30 seconds while an agent runs, and
/// rewriting the Markdown that often would race the Assistant's edits.
struct WorkLog: Equatable {
    static let fileName = "worklog.json"

    /// to-do number → day (`yyyy-MM-dd`) → seconds.
    var items: [Int: [String: Int]] = [:]

    init(items: [Int: [String: Int]] = [:]) {
        self.items = items
    }

    /// Anything unreadable comes back empty rather than failing: the page
    /// still shows what was completed, just without agent time.
    init(data: Data) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = root["items"] as? [String: Any] else { return }
        for (key, value) in raw {
            guard let number = Int(key), let days = value as? [String: Any] else { continue }
            var parsed: [String: Int] = [:]
            for (day, seconds) in days {
                if let n = seconds as? Int, n > 0 { parsed[day] = n }
                else if let d = seconds as? Double, d > 0 { parsed[day] = Int(d) }
            }
            if !parsed.isEmpty { items[number] = parsed }
        }
    }

    func encoded() -> Data {
        let raw = Dictionary(uniqueKeysWithValues: items.map { (String($0.key), $0.value) })
        let root: [String: Any] = ["version": 1, "items": raw]
        return (try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]))
            ?? Data()
    }

    func seconds(for number: Int) -> Int {
        items[number]?.values.reduce(0, +) ?? 0
    }

    func seconds(for number: Int, on day: String) -> Int {
        items[number]?[day] ?? 0
    }

    func seconds(on day: String) -> Int {
        items.values.reduce(0) { $0 + ($1[day] ?? 0) }
    }

    /// Every day with any agent time.
    var days: Set<String> {
        Set(items.values.flatMap(\.keys))
    }

    mutating func add(_ deltas: [Int: [String: Int]]) {
        for (number, days) in deltas {
            for (day, seconds) in days where seconds > 0 {
                items[number, default: [:]][day, default: 0] += seconds
            }
        }
    }

    static func load(from directory: URL) -> WorkLog {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(fileName)) else { return WorkLog() }
        return WorkLog(data: data)
    }

    /// Re-read, add, write. The release and Debug builds both track their
    /// own panes into this one file; reading fresh each time keeps either
    /// from wiping the other's seconds.
    static func merge(_ deltas: [Int: [String: Int]], into directory: URL) throws {
        guard !deltas.isEmpty else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var log = load(from: directory)
        log.add(deltas)
        try log.encoded().write(to: directory.appendingPathComponent(fileName), options: .atomic)
    }

    /// Seconds of `[from, to)` on each local day it touches.
    static func split(from: Date, to: Date, calendar: Calendar = .current) -> [String: Int] {
        var out: [String: Int] = [:]
        var cursor = from
        while cursor < to {
            let nextDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: cursor)) ?? to
            let end = min(nextDay, to)
            let seconds = Int(end.timeIntervalSince(cursor).rounded())
            if seconds > 0 { out[BacklogStore.dayString(cursor), default: 0] += seconds }
            cursor = end
        }
        return out
    }
}

/// Adds agent time to the work log on WorkspaceStore's 30-second timer.
/// A to-do's time grows while any pane of its workspace has an agent
/// thinking, running a tool or compacting — parallel panes count once.
@MainActor
final class WorkLogTracker {
    static let shared = WorkLogTracker()

    /// The most one tick may add. Covers a timer that App Nap held back,
    /// without counting a whole night when a sleep notification was missed.
    static let maxStep: TimeInterval = 5 * 60
    /// A "working" pane with no hook event for this long is treated as
    /// stuck (agent killed mid-turn), not as working. Long enough for a
    /// slow build inside one tool call.
    static let staleAfter: TimeInterval = 30 * 60

    let directory: URL
    private var lastTick: Date?
    private var observers: [NSObjectProtocol] = []

    init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            // The test host is Glint.app: never touch the real ~/.glint there.
            self.directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("glint-worklog-\(UUID().uuidString)", isDirectory: true)
        } else {
            self.directory = BacklogStore.defaultDirectory
        }
        // Time asleep never counts: the first tick after waking starts over.
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.lastTick = nil }
            })
        }
    }

    /// Workspaces with an agent at work right now.
    static func workingWorkspaces(_ states: [WorkspaceStore.WorkspacePaneKey: PaneAgentState],
                                  now: Date) -> Set<UUID> {
        var out: Set<UUID> = []
        for (key, state) in states {
            switch state.status {
            case .thinking, .tool, .compacting:
                if now.timeIntervalSince(state.updatedAt) < staleAfter { out.insert(key.workspace) }
            case .idle, .needsPermission, .justCompleted, .failed, .needsReply:
                break
            }
        }
        return out
    }

    /// In-progress to-dos by the workspace they were started in.
    static func doingTodos(in directory: URL) -> [UUID: Int] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        var out: [UUID: Int] = [:]
        for url in urls where url.pathExtension.lowercased() == "md" {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let item = BacklogDocument.item(url: url, text: text)
            guard item.problem == nil, item.status.holdsWorkspace,
                  let workspace = item.workspace, let number = item.number else { continue }
            out[workspace] = number
        }
        return out
    }

    /// The seconds since the last tick go to every in-progress to-do whose
    /// workspace has a working agent now.
    func tick(working: Set<UUID>, now: Date = Date()) {
        defer { lastTick = now }
        guard let last = lastTick, !working.isEmpty else { return }
        let from = max(last, now.addingTimeInterval(-Self.maxStep))
        guard now > from else { return }
        let todos = Self.doingTodos(in: directory)
        let numbers = Set(working.compactMap { todos[$0] })
        guard !numbers.isEmpty else { return }
        let perDay = WorkLog.split(from: from, to: now)
        var deltas: [Int: [String: Int]] = [:]
        for number in numbers { deltas[number] = perDay }
        do {
            try WorkLog.merge(deltas, into: directory)
        } catch {
            NSLog("[glint] worklog write failed: %@", error.localizedDescription)
        }
    }
}

extension WorkspaceStore {
    /// Called from the 30-second fallback timer, whether or not Glint is
    /// the active app.
    func workLogTick(now: Date = Date()) {
        WorkLogTracker.shared.tick(working: workingWorkspaceIDs(now: now), now: now)
    }

    func workingWorkspaceIDs(now: Date) -> Set<UUID> {
        // Live locks don't go stale like hooks do during a long, quiet build.
        WorkLogTracker.workingWorkspaces(paneAgentState, now: now).union(activity.pairWorkers.keys)
    }
}
