import XCTest
@testable import Glint

/// Fork: the Recap page — `closed` times, agent seconds in worklog.json,
/// and the per-day summary built from them.
@MainActor
final class RecapTests: XCTestCase {
    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("recap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func local(_ stamp: String) throws -> Date {
        try XCTUnwrap(BacklogStore.parseStamp(stamp)?.date)
    }

    private func doc(id: Int, status: String, quadrant: String? = nil, started: String? = nil,
                     closed: String? = nil, workspace: UUID? = nil) -> String {
        """
        ---
        id: \(id)
        title: 任务 \(id)
        project: /tmp/proj
        status: \(status)
        created: 2026-12-01
        started: \(started ?? "")
        \(closed.map { "closed: \($0)\n" } ?? "")workspace: \(workspace?.uuidString ?? "")
        \(quadrant.map { "quadrant: \($0)\n" } ?? "")---

        ## 原话

        原话 \(id)

        ## 交接提示词

        提示词 \(id)
        """
    }

    // MARK: Stamps

    func testParseStampAcceptsMinutesOrBareDay() throws {
        let full = try XCTUnwrap(BacklogStore.parseStamp("2026-12-08 14:30"))
        XCTAssertTrue(full.hasTime)
        XCTAssertEqual(BacklogStore.minuteString(full.date), "2026-12-08 14:30")
        let day = try XCTUnwrap(BacklogStore.parseStamp("2026-12-08"))
        XCTAssertFalse(day.hasTime)
        XCTAssertNil(BacklogStore.parseStamp(""))
        XCTAssertNil(BacklogStore.parseStamp("someday"))
        XCTAssertEqual(BacklogRow.daysSince("2026-12-08 14:30"), BacklogRow.daysSince("2026-12-08"))
    }

    func testCloseWritesClosedTime() throws {
        let dir = try directory()
        try Data(doc(id: 7, status: "进行中", quadrant: "重要且紧急").utf8)
            .write(to: dir.appendingPathComponent("007-a.md"))
        let backlog = BacklogStore(directory: dir)
        backlog.reload()
        let now = try local("2026-12-08 18:20")
        XCTAssertTrue(backlog.close(try XCTUnwrap(backlog.item(id: "007-a.md")), as: .done, now: now))
        let moved = try String(contentsOf: backlog.doneDirectory.appendingPathComponent("007-a.md"), encoding: .utf8)
        XCTAssertTrue(moved.contains("status: 完成"))
        XCTAssertTrue(moved.contains("closed: 2026-12-08 18:20"))
        XCTAssertTrue(moved.contains("quadrant: 重要且紧急"))
    }

    // MARK: Spans and durations

    func testSpanSameDayCrossDayAndDateOnly() {
        XCTAssertEqual(Recap.span(started: "2026-12-08 14:30", closed: "2026-12-08 15:10"), .seconds(40 * 60))
        XCTAssertEqual(Recap.span(started: "2026-12-07 23:00", closed: "2026-12-08 00:30"), .days(2))
        XCTAssertEqual(Recap.span(started: "2026-12-06", closed: "2026-12-08 10:00"), .days(3))
        XCTAssertNil(Recap.span(started: "2026-12-08", closed: "2026-12-08 10:00"), "no start time, same day")
        XCTAssertNil(Recap.span(started: nil, closed: "2026-12-08 10:00"))
    }

    func testDurationFormatting() {
        XCTAssertEqual(Recap.duration(30), "<1m")
        XCTAssertEqual(Recap.duration(25 * 60), "25m")
        XCTAssertEqual(Recap.duration(80 * 60), "1h20m")
        XCTAssertEqual(Recap.duration(3 * 3600), "3h")
    }

    // MARK: Work log

    func testWorkLogRoundTripsAndMerges() throws {
        let dir = try directory()
        try WorkLog.merge([121: ["2026-12-08": 60]], into: dir)
        try WorkLog.merge([121: ["2026-12-08": 30, "2026-12-09": 10], 7: ["2026-12-09": 5]], into: dir)
        let log = WorkLog.load(from: dir)
        XCTAssertEqual(log.items[121], ["2026-12-08": 90, "2026-12-09": 10])
        XCTAssertEqual(log.seconds(for: 121), 100)
        XCTAssertEqual(log.seconds(on: "2026-12-09"), 15)
        XCTAssertEqual(log.days, ["2026-12-08", "2026-12-09"])
        XCTAssertEqual(WorkLog(data: Data("not json".utf8)), WorkLog())
    }

    func testSplitAcrossMidnight() throws {
        let parts = WorkLog.split(from: try local("2026-12-08 23:58"), to: try local("2026-12-09 00:03"))
        XCTAssertEqual(parts, ["2026-12-08": 120, "2026-12-09": 180])
    }

    func testWorkingWorkspacesSkipsIdleAndStale() {
        let now = Date()
        let busy = UUID(), idle = UUID(), stuck = UUID()
        let states: [WorkspaceStore.WorkspacePaneKey: PaneAgentState] = [
            .init(workspace: busy, pane: PaneID(value: 1)): PaneAgentState(kind: .claude, status: .tool, updatedAt: now),
            .init(workspace: busy, pane: PaneID(value: 2)): PaneAgentState(kind: .codex, status: .thinking, updatedAt: now),
            .init(workspace: idle, pane: PaneID(value: 3)): PaneAgentState(kind: .claude, status: .needsReply, updatedAt: now),
            .init(workspace: stuck, pane: PaneID(value: 4)): PaneAgentState(
                kind: .claude, status: .thinking, updatedAt: now.addingTimeInterval(-WorkLogTracker.staleAfter - 1)),
        ]
        XCTAssertEqual(WorkLogTracker.workingWorkspaces(states, now: now), [busy])
    }

    func testTrackerAddsTimeToTheInProgressTodoOfAWorkingWorkspace() throws {
        let dir = try directory()
        let ws = UUID()
        try Data(doc(id: 9, status: "进行中", workspace: ws).utf8).write(to: dir.appendingPathComponent("009-a.md"))
        try Data(doc(id: 10, status: "待办", workspace: UUID()).utf8).write(to: dir.appendingPathComponent("010-b.md"))
        let tracker = WorkLogTracker(directory: dir)
        let t0 = try local("2026-12-08 10:00")
        tracker.tick(working: [ws], now: t0)   // first tick only sets the clock
        tracker.tick(working: [ws], now: t0.addingTimeInterval(30))
        tracker.tick(working: [], now: t0.addingTimeInterval(60))
        tracker.tick(working: [ws, UUID()], now: t0.addingTimeInterval(90))
        // A long gap (missed sleep) is capped.
        tracker.tick(working: [ws], now: t0.addingTimeInterval(90 + 3600))
        let log = WorkLog.load(from: dir)
        XCTAssertEqual(log.items.keys.sorted(), [9])
        XCTAssertEqual(log.seconds(for: 9), 30 + 30 + Int(WorkLogTracker.maxStep))
    }

    // MARK: Day summary

    func testDayGroupsByQuadrantAndKeepsDroppedAndOngoingApart() throws {
        let url = { (name: String) in URL(fileURLWithPath: "/tmp/done/\(name)") }
        let entries = [
            RecapEntry(url: url("1.md"), number: 1, title: "a", status: .done, quadrant: .urgentImportant,
                       closed: "2026-12-08 10:00"),
            RecapEntry(url: url("2.md"), number: 2, title: "b", status: .done, quadrant: nil,
                       closed: "2026-12-08 09:00"),
            RecapEntry(url: url("3.md"), number: 3, title: "c", status: .dropped, quadrant: .important,
                       closed: "2026-12-08 11:00"),
            RecapEntry(url: url("4.md"), number: 4, title: "d", status: .done, quadrant: .important,
                       closed: "2026-12-09 11:00"),
        ]
        let open = [BacklogItem(url: url("5.md"), number: 5, title: "e", status: .doing)]
        let log = WorkLog(items: [1: ["2026-12-08": 600], 4: ["2026-12-08": 120, "2026-12-09": 60],
                                  5: ["2026-12-08": 300]])

        let day = Recap.day("2026-12-08", entries: entries, open: open, log: log)
        XCTAssertEqual(day.done.map(\.number), [2, 1], "in closing order")
        XCTAssertEqual(day.done(in: .urgentImportant).map(\.number), [1])
        XCTAssertEqual(day.done(in: nil).map(\.number), [2])
        XCTAssertEqual(day.done(in: .important), [], "dropped isn't counted as done")
        XCTAssertEqual(day.dropped.map(\.number), [3])
        XCTAssertEqual(day.ongoing.map(\.number), [5, 4], "most time first; #1 closed that day")
        XCTAssertEqual(day.ongoing.first?.title, "e")
        XCTAssertEqual(day.agentSeconds, 1020)

        XCTAssertEqual(Recap.doneCounts(entries), ["2026-12-08": 2, "2026-12-09": 1])
        XCTAssertEqual(Recap.activeDays(entries: entries, log: log), ["2026-12-08", "2026-12-09"])
    }

    func testReloadBackfillsClosedFromModificationTime() throws {
        let dir = try directory()
        let done = dir.appendingPathComponent("done", isDirectory: true)
        try FileManager.default.createDirectory(at: done, withIntermediateDirectories: true)
        let old = done.appendingPathComponent("003-old.md")
        try Data(doc(id: 3, status: "完成", started: "2026-12-05").utf8).write(to: old)
        let modified = try local("2026-12-06 21:15")
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: old.path)
        let kept = done.appendingPathComponent("004-new.md")
        try Data(doc(id: 4, status: "放弃", closed: "2026-12-07 08:00").utf8).write(to: kept)

        let recap = RecapStore(directory: dir)
        recap.reload()
        XCTAssertTrue(try String(contentsOf: old, encoding: .utf8).contains("closed: 2026-12-06 21:15"))
        XCTAssertEqual(recap.entries.map(\.number), [3, 4])
        XCTAssertEqual(recap.entries.map(\.status), [.done, .dropped])
        XCTAssertEqual(recap.day("2026-12-06").done.first?.original, "原话 3")
        XCTAssertEqual(Recap.backfilledText(try String(contentsOf: kept, encoding: .utf8), modified: modified), nil)
    }
}
