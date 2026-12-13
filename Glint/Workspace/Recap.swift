import AppKit
import Foundation

/// Fork: the right panel's Recap page — what got finished each day, by
/// quadrant, with how long each took. Built on the spot from the files in
/// ~/.glint/backlog/done/ (their `closed` time puts them on a day) plus
/// the agent seconds in worklog.json; nothing else is stored.

/// One closed to-do in done/.
struct RecapEntry: Identifiable, Equatable {
    let url: URL
    var id: String { url.lastPathComponent }
    var number: Int?
    var title: String
    var project: String?
    /// `.done` or `.dropped`.
    var status: BacklogStatus
    var quadrant: BacklogQuadrant?
    var started: String?
    var closed: String
    var original: String = ""
    var prompt: String = ""
    /// `claude` when the reviewer of a pair start closed it.
    var closedBy: String?

    var day: String { String(closed.prefix(10)) }

    var projectName: String? {
        project.map { ($0 as NSString).lastPathComponent }.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// `18:20` when `closed` carries a time.
    var closedTime: String? {
        guard closed.count >= 16 else { return nil }
        return String(closed.dropFirst(11).prefix(5))
    }

    init(url: URL, number: Int?, title: String, project: String? = nil, status: BacklogStatus,
         quadrant: BacklogQuadrant? = nil, started: String? = nil, closed: String,
         original: String = "", prompt: String = "") {
        self.url = url
        self.number = number
        self.title = title
        self.project = project
        self.status = status
        self.quadrant = quadrant
        self.started = started
        self.closed = closed
        self.original = original
        self.prompt = prompt
    }

    /// nil for a file without a readable `closed` (backfill writes one
    /// first) or one that can't be parsed.
    init?(_ item: BacklogItem) {
        guard item.problem == nil, let closed = item.closed,
              BacklogStore.parseStamp(closed) != nil else { return nil }
        self.init(url: item.url, number: item.number, title: item.title, project: item.project,
                  status: item.status == .dropped ? .dropped : .done,
                  quadrant: item.quadrant, started: item.started, closed: closed,
                  original: item.original, prompt: item.prompt)
        closedBy = item.closedBy
    }
}

/// A to-do that got agent time on the day but wasn't closed that day.
struct RecapOngoing: Identifiable, Equatable {
    let number: Int
    var id: Int { number }
    var title: String
    var project: String?
    var seconds: Int
}

struct RecapDay: Equatable {
    let day: String
    var done: [RecapEntry] = []
    var dropped: [RecapEntry] = []
    var ongoing: [RecapOngoing] = []
    /// Agent time on this day across every to-do, finished or not.
    var agentSeconds = 0

    func done(in quadrant: BacklogQuadrant?) -> [RecapEntry] {
        done.filter { $0.quadrant == quadrant }
    }
}

/// Start → close, for the "took" column.
enum RecapSpan: Equatable {
    /// Same day, both times known.
    case seconds(Int)
    /// Ran over this many calendar days (2 = closed the day after).
    case days(Int)
}

enum Recap {
    static func day(_ day: String, entries: [RecapEntry], open: [BacklogItem], log: WorkLog) -> RecapDay {
        var out = RecapDay(day: day)
        let closedToday = entries.filter { $0.day == day }.sorted { ($0.closed, $0.id) < ($1.closed, $1.id) }
        out.done = closedToday.filter { $0.status == .done }
        out.dropped = closedToday.filter { $0.status == .dropped }
        out.agentSeconds = log.seconds(on: day)

        let closedNumbers = Set(closedToday.compactMap(\.number))
        var titles: [Int: (String, String?)] = [:]
        for entry in entries { if let n = entry.number { titles[n] = (entry.title, entry.project) } }
        for item in open where item.problem == nil {
            if let n = item.number { titles[n] = (item.title, item.project) }
        }
        out.ongoing = log.items.compactMap { number, days -> RecapOngoing? in
            guard let seconds = days[day], seconds > 0, !closedNumbers.contains(number) else { return nil }
            let known = titles[number]
            return RecapOngoing(number: number, title: known?.0 ?? "#\(number)",
                                project: known?.1, seconds: seconds)
        }
        .sorted { ($0.seconds, $1.number) > ($1.seconds, $0.number) }
        return out
    }

    /// Days with anything to show: something closed, or agent time.
    static func activeDays(entries: [RecapEntry], log: WorkLog) -> Set<String> {
        Set(entries.map(\.day)).union(log.days)
    }

    /// Completed (not dropped) to-dos per day.
    static func doneCounts(_ entries: [RecapEntry]) -> [String: Int] {
        entries.reduce(into: [:]) { counts, entry in
            if entry.status == .done { counts[entry.day, default: 0] += 1 }
        }
    }

    static func span(started: String?, closed: String, calendar: Calendar = .current) -> RecapSpan? {
        guard let start = BacklogStore.parseStamp(started), let end = BacklogStore.parseStamp(closed) else {
            return nil
        }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: start.date),
                                           to: calendar.startOfDay(for: end.date)).day ?? 0
        if days > 0 { return .days(days + 1) }
        guard days == 0, start.hasTime, end.hasTime else { return nil }
        return .seconds(max(0, Int(end.date.timeIntervalSince(start.date))))
    }

    /// `<1m`, `25m`, `1h20m`, `3h`.
    static func duration(_ seconds: Int) -> String {
        let minutes = seconds / 60
        if minutes < 1 { return "<1m" }
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m)m" }
        return m == 0 ? "\(h)h" : "\(h)h\(m)m"
    }

    /// Fill in `closed` for a done/ file that has none, from the file's
    /// modification time: closing rewrites `status` right before the move,
    /// so that time is when it was closed. Returns the new text, or nil when
    /// there's nothing to add.
    static func backfilledText(_ text: String, modified: Date) -> String? {
        guard let parsed = try? BacklogDocument.parse(text) else { return nil }
        if let closed = parsed.fields["closed"], !closed.isEmpty { return nil }
        return try? BacklogDocument.setField(text, "closed", BacklogStore.minuteString(modified))
    }
}

/// Loads done/, the open to-dos and the work log while the Recap page is
/// on screen, re-reading when any of them changes.
@MainActor
final class RecapStore: ObservableObject {
    static let shared = RecapStore()

    let directory: URL
    @Published private(set) var entries: [RecapEntry] = []
    @Published private(set) var open: [BacklogItem] = []
    @Published private(set) var log = WorkLog()

    private var signature: [String] = []
    private var timer: Timer?
    private var watchers = 0

    init(directory: URL = BacklogStore.defaultDirectory) {
        self.directory = directory
    }

    var doneDirectory: URL { directory.appendingPathComponent("done", isDirectory: true) }
    private var logURL: URL { directory.appendingPathComponent(WorkLog.fileName) }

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

    private static func modified(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    private func currentSignature(done: [URL], open: [URL]) -> [String] {
        (done + open + [logURL]).map { url in
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let mtime = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
            return "\(url.path)|\(mtime)|\(values?.fileSize ?? -1)"
        }
    }

    func reloadIfChanged() {
        let done = Self.markdown(in: doneDirectory), open = Self.markdown(in: directory)
        if currentSignature(done: done, open: open) != signature { reload() }
    }

    func reload() {
        var loaded: [RecapEntry] = []
        for url in Self.markdown(in: doneDirectory) {
            guard var text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            if let modified = Self.modified(url), let filled = Recap.backfilledText(text, modified: modified) {
                do {
                    try Data(filled.utf8).write(to: url, options: .atomic)
                    text = filled
                } catch {
                    NSLog("[glint] recap backfill failed %@: %@", url.lastPathComponent, error.localizedDescription)
                }
            }
            if let entry = RecapEntry(BacklogDocument.item(url: url, text: text)) { loaded.append(entry) }
        }
        let openItems = Self.markdown(in: directory).compactMap { url -> BacklogItem? in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            let item = BacklogDocument.item(url: url, text: text)
            return item.status.isClosed ? nil : item
        }
        let newLog = WorkLog.load(from: directory)
        signature = currentSignature(done: Self.markdown(in: doneDirectory), open: Self.markdown(in: directory))
        if loaded != entries { entries = loaded }
        if openItems != open { open = openItems }
        if newLog != log { log = newLog }
    }

    func day(_ day: String) -> RecapDay {
        Recap.day(day, entries: entries, open: open, log: log)
    }

    var activeDays: Set<String> { Recap.activeDays(entries: entries, log: log) }
    var doneCounts: [String: Int] { Recap.doneCounts(entries) }

    /// Total agent time on a to-do, all days.
    func agentSeconds(_ number: Int?) -> Int {
        number.map { log.seconds(for: $0) } ?? 0
    }

    static func openFile(_ url: URL) { NSWorkspace.shared.open(url) }
    static func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
}
