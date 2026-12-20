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
        let missing = history.recover([task])[0]
        XCTAssertNil(missing.resume)
        XCTAssertNotNil(missing.resumeProblem)
    }
}
