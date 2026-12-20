import SQLite3
import XCTest
@testable import Glint

final class BacklogResumeTests: XCTestCase {
    private let sample = """
    ---
    id: 7
    title: demo
    status: 进行中
    closed:
    ---

    ## 原话

    hi
    """

    func testResumeFieldsRoundTripThroughTheFile() throws {
        let resume = BacklogResume(agent: "claude", session: "0b1c2d3e-aaaa-bbbb-cccc-1234567890ab",
                                   cwd: "/tmp/my #proj", flags: ["--dangerously-skip-permissions"])
        var text = sample
        for (key, value) in resume.fileFields { text = try BacklogDocument.setField(text, key, value) }
        let item = BacklogDocument.item(url: URL(fileURLWithPath: "/tmp/007-demo.md"), text: text)
        XCTAssertEqual(item.resume, resume)
    }

    func testNoResumeWithoutSession() {
        let item = BacklogDocument.item(url: URL(fileURLWithPath: "/tmp/007-demo.md"), text: sample)
        XCTAssertNil(item.resume)
    }

    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private let binding = TaskProviderBinding(app: .codex, id: "fixture", name: "Test",
                                              baseURL: "https://example.test", model: "saved-model")

    func testMalformedBindingOrOptionLikeSessionCannotResume() throws {
        let resume = BacklogResume(agent: "codex", session: "test", cwd: "/tmp", provider: binding)
        let text = try resume.writing(to: sample)
        let url = URL(fileURLWithPath: "/tmp/007-demo.md")
        for (key, value) in [("resume_provider", "invalid"), ("resume_agent", "claude"), ("resume_session", "--last")] {
            let item = BacklogDocument.item(url: url, text: try BacklogDocument.setField(text, key, value))
            XCTAssertNil(item.resume)
            XCTAssertNotNil(item.resumeProblem)
        }
    }

    @MainActor
    func testBothCompletionPathsSaveProviderAndReopenExactSession() throws {
        let store = WorkspaceStore(activity: PaneActivityStore())
        for close in [false, true] {
            let root = try directory()
            let backlog = BacklogStore(directory: root)
            let created = try store.controlCreateWorkspace(cwd: root.path, name: "demo", provider: binding).get()
            let pane = PaneID(value: 0)
            let index = try XCTUnwrap(store.workspaces.firstIndex { $0.id == created.workspace })
            let session = UUID().uuidString
            store.workspaces[index].panes[pane]?.lastAgent = "codex"
            store.workspaces[index].panes[pane]?.sessionIds["codex"] = session
            store.workspaces[index].panes[pane]?.launchFlags["codex"] = ["--no-daemon"]
            store.workspaces[index].panes[pane]?.codexHome = root.path
            let text = try BacklogDocument.setField(sample, "workspace", created.workspace.uuidString)
            try Data(text.utf8).write(to: root.appendingPathComponent("007-demo.md"))
            backlog.reload()
            let item = try XCTUnwrap(backlog.items.first)
            if close { backlog.markDoneAndCloseWorkspace(item, in: store) }
            else { XCTAssertTrue(backlog.markDone(item)) }
            let resume = try XCTUnwrap(BacklogStore.recentlyDone(in: root).first?.resume)
            let events = BacklogHistory.Entry.read(in: root)
            XCTAssertEqual(events.map(\.reason), [.done])
            XCTAssertEqual(events.first?.resume, resume)
            XCTAssertEqual(resume.provider, binding)
            XCTAssertEqual(resume.session, session)
            XCTAssertTrue(store.reopenClosedBacklog(resume, name: "restored"))
            let restored = try XCTUnwrap(store.selectedWorkspace)
            XCTAssertEqual(restored.backlogResume, resume)
            let command = try XCTUnwrap(store.initialCommand(for: .init(workspace: restored.id, pane: pane)))
            XCTAssertTrue(command.contains("provider launch codex 'fixture'"))
            XCTAssertTrue(command.contains(session))
            XCTAssertTrue(command.contains("--no-daemon"))
            XCTAssertTrue(command.contains("CODEX_HOME="))
            XCTAssertFalse(command.contains("--last"))
        }
    }

    @MainActor
    func testCompletedAfterAgentExitRetainsSessionButFreshStartClearsIt() throws {
        let root = try directory()
        let backlog = BacklogStore(directory: root)
        let store = WorkspaceStore(activity: PaneActivityStore())
        let workspace = UUID()
        let url = root.appendingPathComponent("007-demo.md")
        var text = try BacklogDocument.setField(sample, "workspace", workspace.uuidString)
        text = try BacklogDocument.setField(text, "project", root.path)
        try Data(text.utf8).write(to: url)
        let resume = BacklogResume(agent: "codex", session: UUID().uuidString, cwd: root.path, provider: binding)
        backlog.saveSession(resume, workspace: workspace)
        XCTAssertEqual(backlog.items.first?.resume, resume)
        let item = try XCTUnwrap(backlog.items.first)
        XCTAssertTrue(backlog.markDone(item))
        XCTAssertEqual(BacklogStore.recentlyDone(in: root).first?.resume, resume)
        let relaunched = try BacklogDocument.setField(resume.writing(to: text), "status", BacklogStatus.todo.rawValue)
        try Data(relaunched.utf8).write(to: url)
        backlog.reload()
        _ = try backlog.start(XCTUnwrap(backlog.items.first), in: store, launch: "", copy: { _ in }).get()
        XCTAssertNil(backlog.items.first?.resume)
        backlog.saveSession(resume, workspace: workspace)
        XCTAssertNil(backlog.items.first?.resume)
    }

    @MainActor
    func testDoneAndCloseLeavesUnconfirmedLaunchRunning() throws {
        let root = try directory()
        let backlog = BacklogStore(directory: root)
        let store = WorkspaceStore(activity: PaneActivityStore())
        let item = try backlog.add(title: "demo", project: root.path, text: "work").get()
        let id = try backlog.start(item, in: store, launch: "codex", copy: { _ in }).get()
        backlog.markDoneAndCloseWorkspace(try XCTUnwrap(backlog.items.first), in: store)
        XCTAssertTrue(store.workspaces.contains { $0.id == id })
        XCTAssertEqual(backlog.items.first?.status, .doing)
        XCTAssertNotNil(backlog.notice)
        XCTAssertTrue(BacklogHistory.Entry.read(in: root).isEmpty)
    }

    @MainActor
    func testArchiveThenDeleteKeepsBothConversationsAndReusesTheRightPane() throws {
        let root = try directory()
        let backlog = BacklogStore(directory: root)
        let store = WorkspaceStore(activity: PaneActivityStore(), backlog: backlog)
        let history = BacklogHistory(codexHome: root, claudeProjects: root)
        let created = try store.controlCreateWorkspace(cwd: root.path, name: "No to-do", provider: binding).get()
        let id = created.workspace
        let pane = PaneID(value: 0)
        let index = try XCTUnwrap(store.workspaces.firstIndex { $0.id == id })
        let first = UUID().uuidString
        store.workspaces[index].panes[pane]?.lastAgent = "codex"
        store.workspaces[index].panes[pane]?.sessionIds["codex"] = first
        store.workspaces[index].panes[pane]?.launchFlags["codex"] = ["--no-daemon"]
        store.workspaces[index].panes[pane]?.codexHome = root.path
        store.archiveWorkspace(id)
        store.archiveWorkspace(id)
        let archived = history.load(in: root, active: [], workspaces: store.workspaces.filter { $0.id == id })
        XCTAssertEqual(archived.map(\.reason), [.archived])
        let entry = try XCTUnwrap(archived.first)
        XCTAssertEqual(entry.title, "No to-do")
        XCTAssertTrue(store.openHistory(entry))
        XCTAssertEqual(store.selectedWorkspaceID, id)
        XCTAssertFalse(store.workspaces[index].archived)
        XCTAssertTrue(try XCTUnwrap(store.initialCommand(for: .init(workspace: id, pane: pane))).contains(first))

        let second = UUID().uuidString
        store.workspaces[index].panes[pane]?.sessionIds["codex"] = second
        XCTAssertNil(store.historyWorkspace(for: entry))
        store.deleteWorkspace(id, confirm: false)
        let events = history.load(in: root, active: [], workspaces: [])
        XCTAssertEqual(events.map(\.reason), [.closed, .archived])
        XCTAssertEqual(events.compactMap { $0.resume?.session }, [second, first])
        XCTAssertEqual(Set(events.map(\.id)).count, 2)
        XCTAssertTrue(store.openHistory(entry))
        let restored = try XCTUnwrap(store.selectedWorkspace)
        XCTAssertNotEqual(restored.id, id)
        XCTAssertEqual(restored.backlogResume, entry.resume)
        XCTAssertEqual(restored.backlogResume?.provider, binding)
        XCTAssertTrue(store.openHistory(entry))
        XCTAssertEqual(store.selectedWorkspaceID, restored.id)
    }

    @MainActor
    func testDirectCloseKeepsTaskAndExitedSessionEvenAfterCardIsReassigned() throws {
        let root = try directory()
        let backlog = BacklogStore(directory: root)
        let store = WorkspaceStore(activity: PaneActivityStore(), backlog: backlog)
        let created = try store.controlCreateWorkspace(cwd: root.path, name: "demo").get()
        let text = try BacklogDocument.setField(sample, "workspace", created.workspace.uuidString)
        let url = root.appendingPathComponent("007-demo.md")
        try Data(text.utf8).write(to: url)
        let resume = BacklogResume(agent: "claude", session: UUID().uuidString, cwd: root.path)
        backlog.saveSession(resume, workspace: created.workspace)
        store.deleteWorkspace(created.workspace, confirm: false)
        XCTAssertEqual(backlog.items.first?.status, .doing)
        try Data(sample.utf8).write(to: url)
        backlog.reload()
        let history = BacklogHistory(codexHome: root, claudeProjects: root)
        let events = history.load(in: root, active: backlog.items, workspaces: [])
        XCTAssertEqual(events.map(\.reason), [.closed])
        XCTAssertEqual(events.first?.number, 7)
        XCTAssertEqual(events.first?.resume, resume)
        XCTAssertTrue(store.openHistory(try XCTUnwrap(events.first)))
        XCTAssertEqual(store.selectedWorkspace?.backlogResume, resume)
    }

    @MainActor
    func testCompletedHistorySurvivesMoveBackToInProgressAndSortsByCloseInstant() throws {
        let root = try directory()
        let backlog = BacklogStore(directory: root)
        let history = BacklogHistory(codexHome: root, claudeProjects: root)
        let now = Date(timeIntervalSince1970: 1_797_000_000)
        let url = root.appendingPathComponent("007-demo.md")
        for seconds in [1.0, 2.0] {
            let resume = BacklogResume(agent: "claude", session: UUID().uuidString, cwd: root.path)
            try Data(resume.writing(to: sample).utf8).write(to: url, options: .atomic)
            backlog.reload()
            let item = try XCTUnwrap(backlog.items.first)
            XCTAssertTrue(backlog.close(item, as: .done, now: now.addingTimeInterval(seconds)))
            let done = backlog.doneDirectory.appendingPathComponent(item.id)
            try FileManager.default.moveItem(at: done, to: url)
            try Data(sample.utf8).write(to: url, options: .atomic)
            backlog.reload()
            let events = history.load(in: root, active: backlog.items, workspaces: [])
            XCTAssertEqual(events.first?.resume, resume)
            XCTAssertEqual(events.first?.closedAt, now.addingTimeInterval(seconds))
            XCTAssertEqual(events.count, Int(seconds))
        }
    }

    @MainActor
    func testLegacyHistoryIsImportedOnceAndParkingIsNotAnArchive() throws {
        let root = try directory()
        let backlog = BacklogStore(directory: root)
        let history = BacklogHistory(codexHome: root, claudeProjects: root)
        let resume = BacklogResume(agent: "claude", session: UUID().uuidString, cwd: root.path)
        let url = backlog.doneDirectory.appendingPathComponent("007-demo.md")
        try FileManager.default.createDirectory(at: backlog.doneDirectory, withIntermediateDirectories: true)
        var text = try BacklogDocument.setField(sample, "status", "完成")
        text = try BacklogDocument.setField(text, "closed", "2026-12-19 12:34")
        try Data(resume.writing(to: text).utf8).write(to: url)
        var old = Workspace.fresh(name: "old", accentHex: "5E5CE6", symbol: "1")
        old.archived = true
        var parked = Workspace.fresh(name: "parked", accentHex: "5E5CE6", symbol: "2")
        parked.archived = true
        parked.isParkedBacklog = true
        let events = history.load(in: root, active: [], workspaces: [old, parked])
        XCTAssertEqual(events.map(\.reason), [.done, .archived])
        XCTAssertEqual(events.first?.resume, resume)
        XCTAssertEqual(history.load(in: root, active: [], workspaces: [old, parked]), events)
        try FileManager.default.moveItem(at: url, to: root.appendingPathComponent(url.lastPathComponent))
        XCTAssertEqual(history.load(in: root, active: [], workspaces: []), events)
    }

    @MainActor
    func testRejectedArchiveCreatesNoHistoryAndDeletedShellReopensItsFolder() throws {
        let root = try directory()
        let store = WorkspaceStore(activity: PaneActivityStore(), backlog: BacklogStore(directory: root))
        let created = try store.controlCreateWorkspace(cwd: root.path, name: "shell").get()
        store.workspaces = [try XCTUnwrap(store.selectedWorkspace)]
        store.archiveWorkspace(created.workspace)
        XCTAssertTrue(BacklogHistory.Entry.read(in: root).isEmpty)
        store.deleteWorkspace(created.workspace, confirm: false)
        let entry = try XCTUnwrap(BacklogHistory.Entry.read(in: root).first)
        XCTAssertEqual(entry.reason, .closed)
        XCTAssertNil(entry.resume)
        XCTAssertTrue(store.openHistory(entry))
        XCTAssertEqual(store.selectedWorkspace?.displayName, "shell")
        XCTAssertEqual(store.selectedWorkspace?.panes.values.first?.workingDirectory, entry.project)
    }

    func testLegacyClaudeRequiresUniqueFirstMessageDirectoryAndLaunchTime() throws {
        let root = try directory()
        let history = BacklogHistory(codexHome: root, claudeProjects: root)
        let now = Date().addingTimeInterval(-10)
        let stamp = ISO8601DateFormatter()
        stamp.formatOptions.insert(.withFractionalSeconds)
        func write(_ prompt: String, cwd: String = "/project", seconds: Double = 0) throws -> String {
            let id = UUID().uuidString
            let folder = root.appendingPathComponent("project")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let row: [String: Any] = ["sessionId": id, "type": "user", "cwd": cwd,
                                     "timestamp": stamp.string(from: now.addingTimeInterval(seconds)),
                                     "message": ["content": prompt]]
            try JSONSerialization.data(withJSONObject: row).write(to: folder.appendingPathComponent("\(id).jsonl"))
            return id
        }
        let task = BacklogItem(url: root.appendingPathComponent("done/007-demo.md"), title: "demo", project: "/project",
                               status: .done, started: BacklogStore.minuteString(now), workspace: UUID(), prompt: "work")
        _ = try write("different")
        _ = try write("work", cwd: "/other")
        _ = try write("work", seconds: -120)
        XCTAssertNil(history.recover([task]).first?.resume)
        let id = try write("work")
        XCTAssertEqual(history.recover([task]).first?.resume?.session, id)
        XCTAssertTrue(history.recover([task, task]).allSatisfy { $0.resume == nil })
        var pair = task
        pair.isPair = true
        let file = PairStart.reviewerPromptFile(for: pair, in: root)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("review".utf8).write(to: file)
        let reviewer = try write("review")
        XCTAssertEqual(history.recover([pair]).first?.resume?.session, reviewer)
        _ = try write("work")
        XCTAssertNil(history.recover([task]).first?.resume)
        let exact = BacklogResume(agent: "codex", session: "archived", cwd: "/project", provider: binding)
        XCTAssertEqual(history.recover([task], archived: [task.workspace!: exact]).first?.resume, exact)
    }

    func testLegacyCodexRepairsMissingSessionAndMissingProviderWithoutGuessing() throws {
        let root = try directory()
        let id = UUID().uuidString
        let name = TaskProviderBinding.codexProviderName(id: binding.id)
        let rollout = root.appendingPathComponent("rollout-test-\(id).jsonl")
        try Data().write(to: rollout)
        let now = Date()
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(root.appendingPathComponent("state_5.sqlite").path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
        CREATE TABLE threads(id, cwd, created_at, first_user_message, model_provider, model, rollout_path, source, archived);
        INSERT INTO threads VALUES('\(id)', '/project', \(now.timeIntervalSince1970), 'work', '\(name)', 'old-model', '\(rollout.path)', 'cli', 0);
        """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        var task = BacklogItem(url: root.appendingPathComponent("done/007-demo.md"), title: "demo", project: "/project",
                               status: .done, started: BacklogStore.minuteString(now), workspace: UUID(), prompt: "work")
        var history = BacklogHistory(codexHome: root, claudeProjects: root) { requested in
            XCTAssertEqual(requested, name)
            return self.binding
        }
        let match = try XCTUnwrap(history.recover([task]).first?.resume)
        XCTAssertEqual(match.session, id)
        XCTAssertEqual(match.provider?.id, binding.id)
        XCTAssertEqual(match.provider?.model, "old-model")
        task.resume = BacklogResume(agent: "codex", session: id, cwd: "/project")
        task.prompt = "edited"
        XCTAssertEqual(history.recover([task]).first?.resume?.provider, match.provider)
        history.providerBinding = { _ in throw TaskProviderError.missing }
        BacklogHistory.Entry(done: task, at: now).save(in: root)
        let unresolved = try XCTUnwrap(history.load(in: root, active: [], workspaces: []).first)
        XCTAssertNil(unresolved.resume)
        XCTAssertNotNil(unresolved.resumeProblem)
        XCTAssertEqual(BacklogHistory.Entry.read(in: root).first?.resume?.session, id)
        let missing = history.recover([task])[0]
        XCTAssertNil(missing.resume)
        XCTAssertNotNil(missing.resumeProblem)
    }
}
