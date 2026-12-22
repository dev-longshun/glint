import SwiftUI
import XCTest
@testable import Glint

/// Fork: the to-do panel reads and rewrites files the Assistant agent owns,
/// so every edit must touch only its own lines.
@MainActor
final class BacklogTests: XCTestCase {
    private let sample = """
    ---
    id: 7
    title: newapi 测速超时 #2 误判
    project: /tmp
    weight: 轻            # 重 / 轻
    status: 待审核        # 待审核 / 待办 / 进行中 / 搁置
    created: 2026-12-01
    started:              # 开工日期
    workspace:
    images:
      - /Users/me/.glint/backlog/assets/007-1.png
      - "/Users/me/.glint/backlog/assets/007-2.png"
    extra: keep me
    ---

    ## 原话

    测速超时了还显示成功

    ## 备注

    在做 Glint 时想到的

    ## 交接提示词

    查一下测速超时为什么判成功。

    相关截图（先看一下）：
    - /Users/me/.glint/backlog/assets/007-1.png

    """

    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("backlog-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    func testParsesFieldsSectionsAndStripsTemplateComments() throws {
        let url = URL(fileURLWithPath: "/x/007-newapi-测速超时.md")
        let item = BacklogDocument.item(url: url, text: sample)
        XCTAssertNil(item.problem)
        XCTAssertEqual(item.number, 7)
        XCTAssertEqual(item.title, "newapi 测速超时 #2 误判", "free-text keys keep their #")
        XCTAssertEqual(item.status, .review)
        XCTAssertNil(item.started, "a comment-only value is empty")
        XCTAssertEqual(item.images, ["/Users/me/.glint/backlog/assets/007-1.png",
                                     "/Users/me/.glint/backlog/assets/007-2.png"])
        XCTAssertEqual(item.original, "测速超时了还显示成功")
        XCTAssertTrue(item.prompt.hasPrefix("查一下测速超时为什么判成功。"))
        XCTAssertTrue(item.prompt.hasSuffix("007-1.png"), "prompt runs to the end of the file")
        XCTAssertEqual(item.workspaceName, "newapi-测速超时")
    }

    func testUnreadableFileIsKeptWithAReason() {
        let item = BacklogDocument.item(url: URL(fileURLWithPath: "/x/003-坏的.md"), text: "随便写的\n")
        XCTAssertNotNil(item.problem)
        XCTAssertEqual(item.number, 3)
        let open = BacklogDocument.item(url: URL(fileURLWithPath: "/x/004.md"), text: "---\ntitle: a\n")
        XCTAssertNotNil(open.problem)
    }

    func testSetFieldReplacesOnlyThatLine() throws {
        let updated = try BacklogDocument.setField(sample, "status", "待办")
        let before = BacklogDocument.lines(sample)
        let after = BacklogDocument.lines(updated)
        XCTAssertEqual(before.count, after.count)
        let changed = zip(before, after).filter { $0 != $1 }
        XCTAssertEqual(changed.map { $0.1 }, ["status: 待办"])

        let added = try BacklogDocument.setField(sample, "reviewer", "me")
        XCTAssertTrue(added.contains("extra: keep me\nreviewer: me\n---"))
        XCTAssertEqual(try BacklogDocument.parse(added).fields["reviewer"], "me")
    }

    func testReplacePromptKeepsEverythingAboveTheSection() throws {
        let updated = try BacklogDocument.replacePrompt(sample, with: "  新的提示词\n第二行  \n")
        let head = sample.components(separatedBy: "## 交接提示词")[0]
        XCTAssertTrue(updated.hasPrefix(head + "## 交接提示词\n"))
        XCTAssertEqual(try BacklogDocument.parse(updated).prompt, "新的提示词\n第二行")

        let bare = "---\ntitle: a\n---\n\n## 原话\n\nhi\n"
        let appended = try BacklogDocument.replacePrompt(bare, with: "p")
        XCTAssertEqual(appended, "---\ntitle: a\n---\n\n## 原话\n\nhi\n\n## 交接提示词\n\np\n")
    }

    func testCapacityCountsOnlyInProgressAgainstTheTotal() {
        func item(_ status: BacklogStatus) -> BacklogItem {
            BacklogItem(url: URL(fileURLWithPath: "/x/\(UUID().uuidString).md"), number: nil,
                        title: "t", status: status)
        }
        var cap = BacklogCapacity([item(.doing), item(.todo), item(.review)])
        XCTAssertEqual(cap.doing, 1)
        XCTAssertFalse(cap.isFull)
        XCTAssertEqual(cap.left, 1)
        cap = BacklogCapacity([item(.doing), item(.doing)])
        XCTAssertTrue(cap.isFull, "two at a time by default")
        XCTAssertEqual(cap.left, 0)

        let three = BacklogCapacity([item(.doing), item(.doing)], limits: BacklogLimits(total: 3))
        XCTAssertFalse(three.isFull)
        let unlimited = BacklogCapacity(Array(repeating: item(.doing), count: 9), limits: BacklogLimits(total: 0))
        XCTAssertFalse(unlimited.isFull, "no limit never fills")
        XCTAssertNil(unlimited.left)
    }

    func testLimitsFileKeepsOnlyTheTotal() throws {
        let dir = try directory()
        XCTAssertEqual(BacklogLimits.load(from: dir), .standard, "missing file → default")

        let url = dir.appendingPathComponent(BacklogLimits.fileName)
        try Data(#"{"heavy": 1, "light": 2, "total": 3}"#.utf8).write(to: url)
        XCTAssertEqual(BacklogLimits.load(from: dir), BacklogLimits(total: 3), "old per-kind keys are ignored")
        try BacklogLimits(total: 4).save(to: dir)
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        XCTAssertEqual(saved?.keys.sorted(), ["total"], "next save drops them")

        try Data(#"{"total": 0}"#.utf8).write(to: url)
        XCTAssertTrue(BacklogLimits.load(from: dir).isUnlimited)
        try Data(#"{"total": 40}"#.utf8).write(to: url)
        XCTAssertEqual(BacklogLimits.load(from: dir), BacklogLimits(total: 6), "clamped")
        try Data(#"{"total": -2}"#.utf8).write(to: url)
        XCTAssertTrue(BacklogLimits.load(from: dir).isUnlimited)
        try Data("not json".utf8).write(to: url)
        XCTAssertEqual(BacklogLimits.load(from: dir), .standard)

        let backlog = BacklogStore(directory: dir)
        XCTAssertTrue(backlog.setLimits(BacklogLimits(total: 5)))
        XCTAssertEqual(backlog.capacity.limits, BacklogLimits(total: 5))
        XCTAssertTrue(backlog.items.isEmpty, "limits.json is not a to-do")
    }

    func testStartCreatesNamedWorkspaceCopiesPromptAndMarksInProgress() throws {
        let dir = try directory()
        let project = try directory()
        let text = sample
            .replacingOccurrences(of: "project: /tmp", with: "project: \(project.path)")
            .replacingOccurrences(of: "status: 待审核        # 待审核 / 待办 / 进行中 / 搁置", with: "status: 待办")
        try Data(text.utf8).write(to: dir.appendingPathComponent("007-newapi-测速超时.md"))
        try Data(sample.utf8).write(to: dir.appendingPathComponent("008-review.md"))

        let backlog = BacklogStore(directory: dir)
        backlog.reload()
        let store = WorkspaceStore(activity: PaneActivityStore())
        let before = store.workspaces.count
        var copied: [String] = []

        let review = try XCTUnwrap(backlog.item(id: "008-review.md"))
        XCTAssertEqual(backlog.start(review, in: store, launch: "", copy: { copied.append($0) }), .failure(.needsReview))
        XCTAssertEqual(store.workspaces.count, before)

        let todo = try XCTUnwrap(backlog.item(id: "007-newapi-测速超时.md"))
        let day = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-03T04:00:00Z"))
        let id = try backlog.start(todo, in: store, today: day, launch: "", copy: { copied.append($0) }).get()
        XCTAssertEqual(store.workspaces.count, before + 1)
        XCTAssertEqual(store.workspaces.first { $0.id == id }?.displayName, "newapi-测速超时")
        XCTAssertEqual(copied, [todo.prompt])

        let started = try XCTUnwrap(backlog.item(id: todo.id))
        XCTAssertEqual(started.status, .doing)
        XCTAssertEqual(started.workspace, id)
        XCTAssertEqual(started.started, BacklogStore.minuteString(day))
        let saved = try String(contentsOf: started.url, encoding: .utf8)
        XCTAssertTrue(saved.contains("extra: keep me"))
        XCTAssertTrue(saved.contains("## 备注\n\n在做 Glint 时想到的"))
    }

    private func mapped(_ number: Int, status: String, inbox: String = "") -> String {
        """
        ---
        id: \(number)
        title: 阶段 \(number)
        project: /tmp
        status: \(status)
        node: 词汇与词典/拼写背词
        \(inbox.isEmpty ? "" : "inbox: \(inbox)")
        ---

        ## 交接提示词

        做第 \(number) 步，提示词里有 "引号" 和 'it''s'。
        """
    }

    func testStagesOnTheMapStayOffThePanelUntilMovedToTheInbox() throws {
        let dir = try directory()
        try Data(sample.utf8).write(to: dir.appendingPathComponent("007-plain.md"))
        try Data(mapped(20, status: "待办").utf8).write(to: dir.appendingPathComponent("020-planned.md"))
        try Data(mapped(21, status: "待办", inbox: "2026-12-12 09:00").utf8).write(to: dir.appendingPathComponent("021-inbox.md"))
        try Data(mapped(22, status: "进行中").utf8).write(to: dir.appendingPathComponent("022-doing.md"))
        let backlog = BacklogStore(directory: dir)
        backlog.reload()

        func panel() -> [String] {
            ([nil] + BacklogQuadrant.allCases.map(Optional.some))
                .flatMap { BacklogBoard.lane($0, in: backlog.items) }.map(\.id).sorted()
        }
        XCTAssertEqual(panel(), ["007-plain.md", "021-inbox.md", "022-doing.md"])
        XCTAssertEqual(backlog.onlyOnMap.map(\.id), ["020-planned.md"])

        let planned = try XCTUnwrap(backlog.item(id: "020-planned.md"))
        let now = try XCTUnwrap(BacklogStore.parseStamp("2026-12-14 13:50")?.date)
        XCTAssertTrue(backlog.moveToInbox(planned, now: now))
        let added = try XCTUnwrap(backlog.item(id: planned.id))
        XCTAssertEqual(added.inbox, "2026-12-14 13:50")
        XCTAssertEqual(added.node, planned.node)
        XCTAssertTrue(panel().contains("020-planned.md"))
        XCTAssertTrue(backlog.place("020-planned.md", in: .important, before: nil))

        XCTAssertTrue(backlog.removeFromInbox(try XCTUnwrap(backlog.item(id: "020-planned.md"))))
        let back = try XCTUnwrap(backlog.item(id: "020-planned.md"))
        XCTAssertEqual(back, planned)
        XCTAssertEqual(try String(contentsOf: back.url, encoding: .utf8), mapped(20, status: "待办"))
        XCTAssertFalse(panel().contains("020-planned.md"))
        XCTAssertFalse(backlog.removeFromInbox(try XCTUnwrap(backlog.item(id: "022-doing.md"))),
                       "one being worked on stays in the panel")
        XCTAssertFalse(backlog.removeFromInbox(try XCTUnwrap(backlog.item(id: "007-plain.md"))),
                       "a to-do that isn't on the map has nowhere to go back to")
    }

    func testInboxRemovalChecksCurrentStatusAndKeepsAcceptanceOnMap() throws {
        let dir = try directory()
        let url = dir.appendingPathComponent("020-planned.md")
        let stamp = "2026-12-14 13:50"
        try Data(mapped(20, status: "待办", inbox: stamp).utf8).write(to: url)
        let backlog = BacklogStore(directory: dir)
        backlog.reload()
        let snapshot = try XCTUnwrap(backlog.item(id: url.lastPathComponent))
        try Data(mapped(20, status: "进行中", inbox: stamp).utf8).write(to: url)
        XCTAssertFalse(backlog.removeFromInbox(snapshot))

        let reported = try BacklogDocument.setField(mapped(20, status: "待办", inbox: stamp), "reported", stamp)
        try Data(reported.utf8).write(to: url)
        XCTAssertTrue(backlog.removeFromInbox(snapshot))
        let removed = try XCTUnwrap(backlog.item(id: snapshot.id))
        XCTAssertFalse(removed.inPanel)
        XCTAssertEqual(MapPhase(removed, statuses: [:]), .reported)
    }

    func testWaitingStageIsBlockedUntilPredecessorCloses() throws {
        let dir = try directory()
        try Data(mapped(20, status: "进行中").utf8).write(to: dir.appendingPathComponent("020-first.md"))
        let next = try BacklogDocument.setField(mapped(21, status: "待办"), "after", "20")
        try Data(next.utf8).write(to: dir.appendingPathComponent("021-next.md"))
        let backlog = BacklogStore(directory: dir)
        backlog.reload()
        let stage = try XCTUnwrap(backlog.item(id: "021-next.md"))
        XCTAssertEqual(backlog.waitingFor(stage), 20)
        XCTAssertTrue(backlog.markDone(try XCTUnwrap(backlog.item(id: "020-first.md"))))
        XCTAssertNil(backlog.waitingFor(stage))
    }

    func testStartLaunchesTheCommandWithThePromptFile() throws {
        let dir = try directory()
        try Data(mapped(20, status: "待办").utf8).write(to: dir.appendingPathComponent("020-planned.md"))
        let backlog = BacklogStore(directory: dir)
        backlog.reload()
        let store = WorkspaceStore(activity: PaneActivityStore())
        var copied: [String] = []
        let item = try XCTUnwrap(backlog.item(id: "020-planned.md"))

        let id = try backlog.start(item, in: store, launch: "cc", copy: { copied.append($0) }).get()
        XCTAssertEqual(copied, [item.prompt], "the agent gets the prompt, and it's on the clipboard in case it doesn't")
        let file = backlog.promptFile(for: item)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), item.prompt + "\n")
        let started = try XCTUnwrap(backlog.item(id: "020-planned.md"))
        XCTAssertEqual(started.status, .doing)
        XCTAssertEqual(started.workspace, id)
        XCTAssertNotNil(started.inbox, "started from the map: on today's list from now on")
        XCTAssertTrue(started.inPanel)
    }

    func testStartCommandLineQuotesThePath() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let file = home.appendingPathComponent(".glint/backlog/prompts/165-拼写 一轮's.md")
        XCTAssertEqual(BacklogStart.commandLine("cc", promptFile: file),
                       #"cc "$(cat ~/'.glint/backlog/prompts/165-拼写 一轮'\''s.md')""#)
        XCTAssertEqual(BacklogStart.commandLine("claude", promptFile: URL(fileURLWithPath: "/tmp/a b.md")),
                       #"claude "$(cat '/tmp/a b.md')""#)
        XCTAssertEqual(BacklogStart.commandLine("agy --dangerously-skip-permissions --model gemini-4-neon-high",
                                                promptFile: URL(fileURLWithPath: "/tmp/a b.md"), agent: .agy),
                       #"agy --dangerously-skip-permissions --model gemini-4-neon-high -i "$(cat '/tmp/a b.md')""#)
    }

    /// ghostty's initial_input garbles non-ASCII, so a Chinese prompt file
    /// name left the agent with an empty prompt until the 20 s retype.
    func testStartPromptFileNamesStayASCII() throws {
        let dir = try directory()
        let backlog = BacklogStore(directory: dir)
        func name(_ file: String, suffix: String = "") -> String {
            BacklogStart.promptFileName(for: dir.appendingPathComponent(file), suffix: suffix)
        }
        XCTAssertEqual(name("020-planned.md"), "020-planned.md", "ASCII names are kept as they were")
        let chinese = name("179-glint-开工发提示词慢.md")
        XCTAssertTrue(chinese.hasPrefix("179-glint-"))
        XCTAssertTrue(chinese.hasSuffix(".md"))
        XCTAssertFalse(chinese.utf8.contains { $0 >= 0x80 })
        XCTAssertEqual(chinese, name("179-glint-开工发提示词慢.md"), "the same file every time")
        XCTAssertNotEqual(chinese, name("179-glint-开工发提示词快.md"))
        XCTAssertFalse(name("审核.md").isEmpty)
        XCTAssertTrue(name("179-glint-开工发提示词慢.md", suffix: "-reviewer").hasSuffix("-reviewer.md"))

        let item = BacklogItem(url: dir.appendingPathComponent("179-glint-开工发提示词慢.md"),
                               number: 179, title: "开工发提示词慢", status: .todo)
        let line = BacklogStart.commandLine("cc", promptFile: backlog.promptFile(for: item))
        XCTAssertFalse(line.utf8.contains { $0 >= 0x80 }, line)
        let reviewer = PairStart.reviewerPromptFile(for: item, in: dir)
        XCTAssertFalse(reviewer.lastPathComponent.utf8.contains { $0 >= 0x80 })
    }

    func testApproveSavesPromptAndLeavingInProgressClearsWorkspace() throws {
        let dir = try directory()
        let url = dir.appendingPathComponent("007-a.md")
        try Data(sample.utf8).write(to: url)
        let backlog = BacklogStore(directory: dir)
        backlog.reload()

        XCTAssertTrue(backlog.approve(try XCTUnwrap(backlog.item(id: "007-a.md")), prompt: "改过的"))
        var item = try XCTUnwrap(backlog.item(id: "007-a.md"))
        XCTAssertEqual(item.status, .todo)
        XCTAssertEqual(item.prompt, "改过的")

        let ws = UUID()
        try Data(try BacklogDocument.setField(
            try BacklogDocument.setField(try String(contentsOf: url, encoding: .utf8), "status", "进行中"),
            "workspace", ws.uuidString).utf8).write(to: url)
        backlog.reload()
        item = try XCTUnwrap(backlog.item(id: "007-a.md"))
        XCTAssertEqual(item.workspace, ws)
        XCTAssertTrue(backlog.setStatus(item, .todo))
        item = try XCTUnwrap(backlog.item(id: "007-a.md"))
        XCTAssertNil(item.workspace)
        XCTAssertEqual(item.status, .todo)
    }

    func testDoneMovesIntoDoneFolderWithoutOverwriting() throws {
        let dir = try directory()
        let done = dir.appendingPathComponent("done", isDirectory: true)
        try FileManager.default.createDirectory(at: done, withIntermediateDirectories: true)
        try Data("older".utf8).write(to: done.appendingPathComponent("007-a.md"))
        try Data(sample.utf8).write(to: dir.appendingPathComponent("007-a.md"))
        let backlog = BacklogStore(directory: dir)
        backlog.reload()

        XCTAssertTrue(backlog.markDone(try XCTUnwrap(backlog.item(id: "007-a.md"))))
        XCTAssertTrue(backlog.items.isEmpty)
        XCTAssertEqual(try String(contentsOf: done.appendingPathComponent("007-a.md"), encoding: .utf8), "older")
        let moved = try String(contentsOf: done.appendingPathComponent("007-a-2.md"), encoding: .utf8)
        XCTAssertTrue(moved.contains("status: 完成"))
    }

    func testDoneAndCloseRemovesBothPanesOfTheLinkedWorkspace() throws {
        let dir = try directory()
        let store = WorkspaceStore(activity: PaneActivityStore())
        let other = Workspace.fresh(name: "Keep Open", accentHex: "5E5CE6", symbol: "1")
        store.workspaces = [other]
        let run = PairRun(number: 20, backlogDirectory: dir)
        let id = try store.controlCreatePairWorkspace(cwd: dir.path, name: "Pair", run: run, reviewerInput: "").get()
        let linked = try XCTUnwrap(store.workspaces.first { $0.id == id })
        XCTAssertEqual(Set(linked.panes.keys), [PairStart.logPane, PairStart.reviewerPane])
        let text = try BacklogDocument.setField(mapped(20, status: "进行中"), "workspace", id.uuidString)
        try Data(text.utf8).write(to: dir.appendingPathComponent("020-pair.md"))
        let backlog = BacklogStore(directory: dir)
        backlog.reload()

        backlog.markDoneAndCloseWorkspace(try XCTUnwrap(backlog.item(id: "020-pair.md")), in: store)

        XCTAssertTrue(backlog.items.isEmpty)
        XCTAssertEqual(store.workspaces.map(\.id), [other.id])
        let done = try String(contentsOf: dir.appendingPathComponent("done/020-pair.md"), encoding: .utf8)
        XCTAssertTrue(done.contains("status: 完成"))
    }

    func testDoneAndCloseKeepsWorkspaceWhenCompletionFails() throws {
        let dir = try directory()
        let url = dir.appendingPathComponent("020-planned.md")
        try Data(mapped(20, status: "待办").utf8).write(to: url)
        let backlog = BacklogStore(directory: dir)
        backlog.reload()
        let store = WorkspaceStore(activity: PaneActivityStore())
        let item = try XCTUnwrap(backlog.item(id: "020-planned.md"))
        let id = try backlog.start(item, in: store, launch: "", copy: { _ in }).get()
        let started = try XCTUnwrap(backlog.item(id: item.id))
        try FileManager.default.removeItem(at: url)

        backlog.markDoneAndCloseWorkspace(started, in: store)

        XCTAssertTrue(store.workspaces.contains { $0.id == id })
    }

    func testDoneAndCloseRemovesSingleWorkspaceButDoneAloneKeepsIt() throws {
        let dir = try directory()
        let backlog = BacklogStore(directory: dir)
        let store = WorkspaceStore(activity: PaneActivityStore())
        let keep = Workspace.fresh(name: "Keep Open", accentHex: "5E5CE6", symbol: "1")
        store.workspaces = [keep]

        for (number, close) in [(20, false), (21, true)] {
            let url = dir.appendingPathComponent("\(number)-single.md")
            try Data(mapped(number, status: "待办").utf8).write(to: url)
            backlog.reload()
            let item = try XCTUnwrap(backlog.item(id: url.lastPathComponent))
            let id = try backlog.start(item, in: store, launch: "", copy: { _ in }).get()
            let started = try XCTUnwrap(backlog.item(id: item.id))
            if close {
                backlog.markDoneAndCloseWorkspace(started, in: store)
            } else {
                XCTAssertTrue(backlog.markDone(started))
            }
            XCTAssertEqual(store.workspaces.contains { $0.id == id }, !close)
            XCTAssertNil(backlog.item(id: item.id))
        }
        XCTAssertTrue(store.workspaces.contains { $0.id == keep.id })
    }

    func testPinPreventsLinkedToDoFromClosingOrParkingWorkspace() throws {
        let dir = try directory()
        let url = dir.appendingPathComponent("020-planned.md")
        try Data(mapped(20, status: "待办").utf8).write(to: url)
        let backlog = BacklogStore(directory: dir)
        backlog.reload()
        let store = WorkspaceStore(activity: PaneActivityStore(), backlog: backlog)
        let item = try XCTUnwrap(backlog.item(id: url.lastPathComponent))
        let id = try backlog.start(item, in: store, launch: "", copy: { _ in }).get()
        let started = try XCTUnwrap(backlog.item(id: item.id))
        store.setWorkspacePinned(id, true)
        XCTAssertEqual(backlog.park(started, in: store), .failed)
        backlog.markDoneAndCloseWorkspace(started, in: store)
        XCTAssertEqual(backlog.item(id: item.id)?.status, .doing)
        XCTAssertTrue(store.activeWorkspaces.contains { $0.id == id })
    }

    func testParkingLastWorkspacePersistsExactSessionAndReleasesCapacity() throws {
        let dir = try directory()
        let url = dir.appendingPathComponent("020-planned.md")
        try Data(mapped(20, status: "待办").utf8).write(to: url)
        let backlog = BacklogStore(directory: dir)
        backlog.reload()
        XCTAssertTrue(backlog.setLimits(.init(total: 1)))
        let store = WorkspaceStore(activity: PaneActivityStore())
        let item = try XCTUnwrap(backlog.item(id: url.lastPathComponent))
        let id = try backlog.start(item, in: store, launch: "claude", copy: { _ in }).get()
        let pane = PaneID(value: 0)
        let key = WorkspaceStore.WorkspacePaneKey(workspace: id, pane: pane)
        var workspace = try XCTUnwrap(store.selectedWorkspace)
        workspace.panes[pane]?.lastAgent = "claude"
        let session = UUID().uuidString
        workspace.panes[pane]?.sessionIds["claude"] = session
        workspace.panes[pane]?.startupCommand = "echo must-not-replay"
        store.workspaces = [workspace]
        let started = try XCTUnwrap(backlog.item(id: item.id))
        XCTAssertTrue(backlog.capacity.isFull)
        XCTAssertEqual(backlog.park(started, in: store), .parked)
        let parked = try XCTUnwrap(backlog.item(id: item.id))
        XCTAssertEqual(parked.status, .parked)
        XCTAssertEqual(parked.workspace, id)
        XCTAssertEqual(parked.started, started.started)
        XCTAssertEqual(backlog.capacity.doing, 0)
        XCTAssertEqual(store.activeWorkspaces.count, 1)
        XCTAssertNotEqual(store.selectedWorkspaceID, id)
        XCTAssertEqual(store.controlFocus(pane: WorkspaceStore.paneHandle(key), activateApp: false),
                       "pane-requires-local-open")
        store.unarchiveWorkspace(id)
        XCTAssertTrue(store.workspaces.contains { $0.id == id && $0.isParkedBacklog })

        let saved = try JSONEncoder().encode(store.workspaces)
        let reloaded = WorkspaceStore(activity: PaneActivityStore())
        reloaded.workspaces = try JSONDecoder().decode([Workspace].self, from: saved)
        let diskBacklog = BacklogStore(directory: dir)
        diskBacklog.reload()
        let diskParked = try XCTUnwrap(diskBacklog.item(id: item.id))
        XCTAssertTrue(reloaded.workspaces.contains { $0.id == id && $0.isParkedBacklog })
        XCTAssertEqual(diskBacklog.unpark(diskParked, in: reloaded), .restored(id, missingSession: false))
        XCTAssertEqual(reloaded.selectedWorkspaceID, id)
        XCTAssertEqual(reloaded.selectedWorkspace?.displayName, workspace.displayName)
        XCTAssertEqual(reloaded.selectedWorkspace?.panes[pane]?.workingDirectory, workspace.panes[pane]?.workingDirectory)
        XCTAssertEqual(reloaded.initialCommand(for: key)?.split(separator: " ").first, "claude")
        XCTAssertTrue(reloaded.initialCommand(for: key)?.hasSuffix("--resume \(session)\n") == true)
        XCTAssertEqual(diskBacklog.item(id: item.id)?.status, .doing)
        XCTAssertEqual(diskBacklog.capacity.doing, 1)
    }

    func testParkingClosesTheLiveSurfaceAndPreventsItFromWaking() throws {
        let dir = try directory()
        let url = dir.appendingPathComponent("020-planned.md")
        try Data(mapped(20, status: "待办").utf8).write(to: url)
        let backlog = BacklogStore(directory: dir)
        backlog.reload()
        let store = WorkspaceStore(activity: PaneActivityStore())
        let item = try XCTUnwrap(backlog.item(id: url.lastPathComponent))
        let id = try backlog.start(item, in: store, launch: "", copy: { _ in }).get()
        let pane = PaneID(value: 0)
        let view = store.surfaceView(workspaceID: id, paneID: pane, cwd: dir.path)
        XCTAssertTrue(view.ensureLiveForWebRemoteControl())
        XCTAssertEqual(backlog.park(item, in: store), .parked)
        XCTAssertFalse(view.hasLiveSurface)
        XCTAssertFalse(view.ensureLiveForWebRemoteControl())
        XCTAssertEqual(store.controlSendKeys(pane: "\(id.uuidString):0", keys: ["enter"]),
                       "pane-requires-local-open")
    }

    func testParkingKeepsWorkspaceOpenWhenAgentSessionCannotBeResolved() throws {
        let dir = try directory()
        let url = dir.appendingPathComponent("020-planned.md")
        try Data(mapped(20, status: "待办").utf8).write(to: url)
        let backlog = BacklogStore(directory: dir)
        backlog.reload()
        let store = WorkspaceStore(activity: PaneActivityStore())
        let item = try XCTUnwrap(backlog.item(id: url.lastPathComponent))
        let id = try backlog.start(item, in: store, agent: .codex, launch: "codex", copy: { _ in }).get()
        let index = try XCTUnwrap(store.workspaces.firstIndex { $0.id == id })
        let pane = PaneID(value: 0)
        XCTAssertEqual(backlog.park(item, in: store), .missingSession)
        let view = store.surfaceView(workspaceID: id, paneID: pane, cwd: dir.path)
        XCTAssertTrue(view.hasPendingInitialInput)
        XCTAssertEqual(backlog.park(item, in: store), .missingSession)
        store.workspaces[index].panes[pane]?.lastAgent = "codex"
        XCTAssertEqual(backlog.park(item, in: store), .missingSession)
        XCTAssertEqual(backlog.item(id: item.id)?.status, .doing)
        XCTAssertFalse(store.workspaces[index].archived)
        XCTAssertTrue(store.surfaceView(workspaceID: id, paneID: pane, cwd: dir.path) === view)
    }

    func testInitialShellIsTransientOnlyUntilAgentOrCommandEnd() throws {
        for agent in [PaneAgentKind.codex, nil] {
            let view = GhosttySurfaceView(frame: .zero, initialCwd: try directory().path, initialInput: "read answer\n")
            XCTAssertTrue(view.ensureLiveForWebRemoteControl())
            defer { view.closeForBacklogPark() }
            XCTAssertTrue(view.awaitingInitialAgent(foregroundAgent: nil))
            if let agent {
                XCTAssertFalse(view.awaitingInitialAgent(foregroundAgent: agent))
            } else {
                view.noteCommandEndedForIdleTracking()
            }
            XCTAssertFalse(view.awaitingInitialAgent(foregroundAgent: nil))
        }
    }

    func testCodexLiveSessionRequiresUniqueWritableRolloutInPaneHome() throws {
        let home = try directory()
        let sessions = home.appendingPathComponent("sessions/2026/12/15")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let id = UUID().uuidString.lowercased()
        let first = sessions.appendingPathComponent("rollout-2026-12-15T13-02-49-\(id).jsonl")
        let other = sessions.appendingPathComponent("rollout-2026-12-15T23-52-56-\(UUID().uuidString).jsonl")
        try Data().write(to: first)
        try Data().write(to: other)
        let reader = try FileHandle(forReadingFrom: other)
        let writer = try FileHandle(forWritingTo: first)
        defer { try? reader.close(); try? writer.close() }
        XCTAssertEqual(GhosttySurfaceView.codexSessionID(pid: getpid(), home: home, thread: nil), id)
        XCTAssertNil(GhosttySurfaceView.codexSessionID(pid: getpid(), home: try directory(), thread: nil))
        let second = try FileHandle(forWritingTo: other)
        defer { try? second.close() }
        XCTAssertNil(GhosttySurfaceView.codexSessionID(pid: getpid(), home: home, thread: nil))
        let title = try XCTUnwrap(CodexTerminalThread(title: String(id.prefix(29)) + "..."))
        XCTAssertEqual(GhosttySurfaceView.codexSessionID(pid: getpid(), home: home, thread: title), id)
    }

    func testClaudeSessionRejectsStalePIDRecord() throws {
        let root = try directory()
        let pid = getpid()
        let id = UUID().uuidString
        let file = root.appendingPathComponent("\(pid).json")
        func writeSession(startedAt: Int) throws {
            try JSONSerialization.data(withJSONObject: ["pid": pid, "startedAt": startedAt, "sessionId": id]).write(to: file)
        }
        try writeSession(startedAt: 1)
        XCTAssertNil(GhosttySurfaceView.claudeSessionID(pid: pid, directory: root))
        try writeSession(startedAt: Int(Date().timeIntervalSince1970 * 1000))
        XCTAssertEqual(GhosttySurfaceView.claudeSessionID(pid: pid, directory: root), id)
    }

    func testUnparkRecoversLegacyCodexIDOnlyForInProcessPane() throws {
        let home = try directory()
        let snapshots = home.appendingPathComponent("shell_snapshots")
        try FileManager.default.createDirectory(at: snapshots, withIntermediateDirectories: true)
        let store = WorkspaceStore(activity: PaneActivityStore())
        var workspace = Workspace.fresh(name: "Parked", accentHex: "5E5CE6", symbol: "•")
        let pane = PaneID(value: 0)
        let key = WorkspaceStore.WorkspacePaneKey(workspace: workspace.id, pane: pane)
        let session = UUID().uuidString.lowercased()
        let marker = "export GLINT_PANE_ID=\(WorkspaceStore.paneHandle(key))\n"
        try Data(marker.utf8).write(to: snapshots.appendingPathComponent("\(session).100.sh"))
        workspace.archived = true
        workspace.isParkedBacklog = true
        workspace.panes[pane]?.lastAgent = "codex"
        workspace.panes[pane]?.codexHome = home.path
        store.workspaces = [workspace]
        XCTAssertTrue(store.restoreBacklogWorkspace(workspace.id, pairRun: nil))
        XCTAssertNil(store.initialCommand(for: key))
        workspace.panes[pane]?.launchFlags["codex"] = ["--no-daemon"]
        store.workspaces = [workspace]
        XCTAssertFalse(store.restoreBacklogWorkspace(workspace.id, pairRun: nil))
        XCTAssertEqual(store.selectedWorkspace?.panes[pane]?.sessionIds["codex"], session)
        let command = try XCTUnwrap(store.initialCommand(for: key))
        XCTAssertTrue(command.hasSuffix("--no-daemon \(session)\n"))
    }

    func testUnparkBuildsExactCodexAndPiCommands() throws {
        let store = WorkspaceStore(activity: PaneActivityStore())
        var workspace = Workspace.fresh(name: "Parked", accentHex: "5E5CE6", symbol: "•")
        let pane = PaneID(value: 0)
        let key = WorkspaceStore.WorkspacePaneKey(workspace: workspace.id, pane: pane)
        let session = UUID().uuidString
        workspace.archived = true
        workspace.panes[pane]?.lastAgent = "codex"
        workspace.panes[pane]?.sessionIds["codex"] = session
        workspace.panes[pane]?.codexHome = "/tmp/codex test"
        workspace.panes[pane]?.launchFlags["codex"] = ["--no-daemon"]
        store.workspaces = [workspace]
        XCTAssertFalse(store.restoreBacklogWorkspace(workspace.id, pairRun: nil))
        let command = try XCTUnwrap(store.initialCommand(for: key))
        XCTAssertTrue(command.hasPrefix("CODEX_HOME='/tmp/codex test' codex resume "))
        XCTAssertTrue(command.contains("--no-daemon "))
        XCTAssertTrue(command.hasSuffix(" \(session)\n"))

        workspace.panes[pane]?.lastAgent = "pi"
        workspace.panes[pane]?.sessionIds["pi"] = session
        store.workspaces = [workspace]
        XCTAssertFalse(store.restoreBacklogWorkspace(workspace.id, pairRun: nil))
        XCTAssertEqual(store.initialCommand(for: key), "pi --session \(session)\n")
    }

    func testUnparkAtCapacityKeepsWorkspaceClosedUntilConfirmed() throws {
        let dir = try directory()
        let url = dir.appendingPathComponent("020-planned.md")
        try Data(mapped(20, status: "待办").utf8).write(to: url)
        let backlog = BacklogStore(directory: dir)
        backlog.reload()
        XCTAssertTrue(backlog.setLimits(.init(total: 1)))
        let store = WorkspaceStore(activity: PaneActivityStore())
        let item = try XCTUnwrap(backlog.item(id: url.lastPathComponent))
        let id = try backlog.start(item, in: store, launch: "codex", copy: { _ in }).get()
        let key = WorkspaceStore.WorkspacePaneKey(workspace: id, pane: PaneID(value: 0))
        let index = try XCTUnwrap(store.workspaces.firstIndex { $0.id == id })
        store.workspaces[index].panes[key.pane]?.lastAgent = "codex"
        store.workspaces[index].panes[key.pane]?.sessionIds["codex"] = "--last"
        XCTAssertEqual(backlog.park(item, in: store), .parked)
        try Data(mapped(21, status: "进行中").utf8).write(to: dir.appendingPathComponent("021-doing.md"))
        let parked = try XCTUnwrap(backlog.item(id: item.id))
        XCTAssertFalse(backlog.place(item.id, in: .important, before: nil))
        XCTAssertEqual(backlog.unpark(parked, in: store), .atCapacity)
        XCTAssertEqual(backlog.item(id: item.id)?.status, .parked)
        XCTAssertTrue(store.workspaces[index].archived)
        XCTAssertEqual(backlog.unpark(parked, in: store, allowOverCapacity: true), .restored(id, missingSession: true))
        XCTAssertNil(store.initialCommand(for: key), "no fallback to --last or the original prompt")
        XCTAssertEqual(backlog.capacity.doing, 2)
    }

    func testUnparkWithoutWorkspaceDoesNotOpenTerminalOrUseCapacity() throws {
        let dir = try directory()
        let backlog = BacklogStore(directory: dir)
        let store = WorkspaceStore(activity: PaneActivityStore())
        let before = store.workspaces.map(\.id)
        try BacklogLimits(total: 1).save(to: dir)
        try Data(mapped(22, status: "进行中").utf8).write(to: dir.appendingPathComponent("022-doing.md"))
        for (number, workspace) in [(20, nil), (21, UUID())] {
            let url = dir.appendingPathComponent("\(number)-planned.md")
            let contents = try BacklogDocument.setField(mapped(number, status: "待办"), "workspace", workspace?.uuidString ?? "")
            try Data(contents.utf8).write(to: url)
            backlog.reload()
            XCTAssertEqual(backlog.park(try XCTUnwrap(backlog.item(id: url.lastPathComponent)), in: store), .parked)
            let parked = try XCTUnwrap(backlog.item(id: url.lastPathComponent))
            XCTAssertEqual(backlog.unpark(parked, in: store), .returnedToTodo(missingWorkspace: workspace != nil))
            XCTAssertEqual(backlog.item(id: parked.id)?.status, .todo)
            XCTAssertNil(backlog.item(id: parked.id)?.workspace)
            XCTAssertEqual(store.workspaces.map(\.id), before)
            XCTAssertEqual(backlog.capacity.doing, 1)
        }
    }

    func testPairWorkerDrivesWorkspaceUntilBothAgentsStop() throws {
        let dir = try directory()
        let url = dir.appendingPathComponent("020-pair.md")
        try Data(mapped(20, status: "待办").utf8).write(to: url)
        let backlog = BacklogStore(directory: dir)
        backlog.reload()
        let store = WorkspaceStore(activity: PaneActivityStore())
        store.workspaces = []
        let id = try backlog.startPair(XCTUnwrap(backlog.item(id: url.lastPathComponent)), in: store).get()
        let ws = try XCTUnwrap(store.selectedWorkspace)
        let tab = try XCTUnwrap(ws.selectedTab)
        let left = WorkspaceStore.WorkspacePaneKey(workspace: id, pane: PairStart.logPane)
        let right = WorkspaceStore.WorkspacePaneKey(workspace: id, pane: PairStart.reviewerPane)
        let registry = PairRegistry(directory: dir)
        let run = try XCTUnwrap(registry.run(for: id))
        XCTAssertEqual(run.number, 20)
        let fd = open(run.lockFile.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return XCTFail("open lock") }
        defer { close(fd) }
        XCTAssertEqual(flock(fd, LOCK_EX | LOCK_NB), 0)
        try Data("1".utf8).write(to: run.roundFile)
        store.refreshPairWorkers(registry: registry)
        let start = try XCTUnwrap(store.agentSummary(for: ws)?.since)
        for status: PaneAgentStatus in [.idle, .justCompleted, .needsReply, .failed, .needsPermission, .thinking] {
            store.paneAgentState[right] = .init(kind: .claude, status: status, updatedAt: Date())
            store.refreshPairWorkers(registry: registry)
            XCTAssertEqual(store.workingWorkspaceIDs(now: Date()), [id])
            XCTAssertEqual(store.agentSummary(for: ws)?.since, start)
            XCTAssertEqual(store.agentStatusSummary(for: ws), .tool)
            XCTAssertEqual(store.tabAgentStatus(tab, in: ws), .tool)
            XCTAssertEqual(store.attentionRank(for: ws), PaneAgentStatus.sinkAttentionRank)
            guard case .codex = store.iconKind(for: ws) else { return XCTFail("wrong workspace icon") }
        }
        XCTAssertNil(store.paneAgentState[left], "worker must not create a hook session")
        XCTAssertEqual(store.workspacePaneSummary(ws).count, 2)
        let log = try XCTUnwrap(store.controlListPanes().first { $0["pane"] as? String == WorkspaceStore.paneHandle(left) })
        XCTAssertEqual(log["agentKind"] as? String, "codex")
        XCTAssertEqual(log["agent"] as? String, "tool")
        XCTAssertEqual(log["agentSince"] as? String, ISO8601DateFormatter().string(from: start))
        let remote = try XCTUnwrap(store.webRemoteWorkspacePayload().first?["panes"] as? [[String: Any]])
        XCTAssertEqual(remote.first?["agent"] as? String, "tool")
        XCTAssertTrue(store.lidAwakePanes().contains { $0.agentAlive && $0.status == .tool })
        XCTAssertEqual(backlog.capacity.doing, 1)

        XCTAssertEqual(flock(fd, LOCK_UN), 0)
        store.refreshPairWorkers(registry: registry)
        XCTAssertEqual(store.agentStatusSummary(for: ws), .thinking)
        guard case .claude = store.iconKind(for: ws) else { return XCTFail("reviewer still working") }
        store.paneAgentState[right]?.status = .needsReply
        XCTAssertEqual(store.agentStatusSummary(for: ws), .needsReply)
        XCTAssertEqual(store.attentionRank(for: ws), PaneAgentStatus.needsReply.attentionRank)
        XCTAssertTrue(store.workingWorkspaceIDs(now: Date()).isEmpty)
        XCTAssertTrue(registry.isActive(id), "waiting pair must remain protected from hibernation")
        XCTAssertFalse(store.controlListPanes().contains { $0["agentKind"] as? String == "codex" })
        XCTAssertEqual(backlog.capacity.doing, 1)

        // A follow-up round takes over from the waiting reviewer, even if
        // the app missed the gap between the two rounds.
        XCTAssertEqual(flock(fd, LOCK_EX | LOCK_NB), 0)
        try Data("2".utf8).write(to: run.roundFile, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: start.addingTimeInterval(60)],
                                              ofItemAtPath: run.roundFile.path)
        store.refreshPairWorkers(registry: registry)
        XCTAssertGreaterThan(try XCTUnwrap(store.agentSummary(for: ws)?.since), start)
        store.workspaces = []
        store.refreshPairWorkers(registry: registry)
        XCTAssertTrue(store.activity.pairWorkers.isEmpty)
    }

    func testUnparkPairRestoresBothPanesWithoutResettingCodexRun() throws {
        let dir = try directory()
        let url = dir.appendingPathComponent("020-pair.md")
        try Data(mapped(20, status: "待办").utf8).write(to: url)
        let backlog = BacklogStore(directory: dir)
        backlog.reload()
        let store = WorkspaceStore(activity: PaneActivityStore())
        let item = try XCTUnwrap(backlog.item(id: url.lastPathComponent))
        let id = try backlog.startPair(item, in: store).get()
        let run = PairRun(number: 20, backlogDirectory: dir)
        try Data("previous-codex-session".utf8).write(to: run.sessionFile)
        let index = try XCTUnwrap(store.workspaces.firstIndex { $0.id == id })
        store.workspaces[index].panes[PairStart.reviewerPane]?.lastAgent = "claude"
        let session = UUID().uuidString
        store.workspaces[index].panes[PairStart.reviewerPane]?.sessionIds["claude"] = session
        XCTAssertEqual(store.workspaces[index].panes[PairStart.logPane]?.pairRun?.statusFile, run.statusFile)
        XCTAssertEqual(backlog.park(item, in: store), .parked)
        // Reloading a parked workspace loses the transient binding.
        store.workspaces[index].panes[PairStart.logPane]?.pairRun = nil
        XCTAssertEqual(backlog.unpark(try XCTUnwrap(backlog.item(id: item.id)), in: store), .restored(id, missingSession: false))
        XCTAssertEqual(store.workspaces[index].panes[PairStart.logPane]?.pairRun?.statusFile, run.statusFile)
        XCTAssertEqual(store.selectedWorkspace?.selectedTab?.root.leaves, [PairStart.logPane, PairStart.reviewerPane])
        XCTAssertEqual(store.initialCommand(for: .init(workspace: id, pane: PairStart.logPane)),
                       PairStart.logCommandLine(run.logFile) + "\n")
        let reviewer = try XCTUnwrap(store.initialCommand(for: .init(workspace: id, pane: PairStart.reviewerPane)))
        XCTAssertTrue(reviewer.contains("--resume \(session) --disallowedTools "))
        XCTAssertEqual(try String(contentsOf: run.sessionFile, encoding: .utf8), "previous-codex-session")
    }

    func testAddWritesATodoInTheUsersOwnWordsWithTheNextNumber() throws {
        let dir = try directory()
        let done = dir.appendingPathComponent("done", isDirectory: true)
        try FileManager.default.createDirectory(at: done, withIntermediateDirectories: true)
        try Data(sample.utf8).write(to: dir.appendingPathComponent("007-a.md"))
        try Data("x".utf8).write(to: done.appendingPathComponent("011-old.md"))
        let backlog = BacklogStore(directory: dir)
        backlog.reload()
        XCTAssertEqual(backlog.highestNumber(), 11, "done/ counts too")

        let day = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-03T04:00:00Z"))
        let item = try backlog.add(title: "  修一下: 拖动 #3 ", project: "/Users/me/Program/glint",
                                   text: "\n拖动时窗口跟着走\n第二行\n", today: day).get()
        XCTAssertEqual(item.id, "012-glint-修一下-拖动-3.md")
        XCTAssertEqual(item.workspaceName, "glint-修一下-拖动-3")
        XCTAssertEqual(item.number, 12)
        XCTAssertEqual(item.title, "修一下: 拖动 #3", "quoted title reads back exactly")
        XCTAssertEqual(item.project, "/Users/me/Program/glint")
        XCTAssertEqual(item.status, .todo, "the user's own words skip review")
        XCTAssertEqual(item.created, BacklogStore.dayString(day))
        XCTAssertEqual(item.prompt, "拖动时窗口跟着走\n第二行", "prompt is the text as typed")
        XCTAssertEqual(item.original, item.prompt)
        let saved = try String(contentsOf: item.url, encoding: .utf8)
        XCTAssertTrue(saved.contains(BacklogDocument.manualNote))

        let bare = try backlog.add(title: "小改动", project: "/p/x", text: "  ").get()
        XCTAssertEqual(bare.prompt, "小改动", "empty text falls back to the title")
        XCTAssertEqual(bare.number, 13)
        XCTAssertEqual(backlog.add(title: " ", project: "/p/x", text: "t"), .failure(.emptyTitle))
    }

    func testAddSkipsANumberTakenAtTheSameMomentAndNeverOverwrites() throws {
        let dir = try directory()
        let backlog = BacklogStore(directory: dir)
        let taken = dir.appendingPathComponent(BacklogDocument.fileName(number: 1, project: "/p/x", title: "同名"))
        // The Assistant wrote #1 between our scan and our write.
        try Data("theirs".utf8).write(to: taken)
        let item = try backlog.add(title: "同名", project: "/p/x", text: "", firstNumber: 1).get()
        XCTAssertEqual(item.number, 2)
        XCTAssertEqual(try String(contentsOf: taken, encoding: .utf8), "theirs")
    }

    func testSlugAndQuotingRoundTrip() throws {
        XCTAssertEqual(BacklogDocument.slug(" a/b: c*d  e_f ", limit: 20), "ab-cd-e-f")
        XCTAssertEqual(BacklogDocument.slug("---", limit: 5), "")
        XCTAssertEqual(BacklogDocument.fileName(number: 3, project: "/", title: "?"), "003-待办.md")
        for title in ["plain", "a: b", "\"引号\" 和 \\", "- 开头", "#1 修"] {
            let text = BacklogDocument.newDocument(number: 1, title: title, project: "/p",
                                                   text: "", created: "2026-12-03")
            XCTAssertEqual(try BacklogDocument.parse(text).fields["title"], title, title)
        }
    }
    // MARK: Four-quadrant board

    private func card(_ id: String, _ status: BacklogStatus = .todo, _ quadrant: BacklogQuadrant? = nil,
                      rank: Int? = nil, number: Int? = nil) -> BacklogItem {
        var item = BacklogItem(url: URL(fileURLWithPath: "/x/\(id)"), number: number,
                               title: id, status: status)
        item.quadrant = quadrant
        item.rank = rank
        return item
    }

    func testParsesQuadrantAndRankAndTheDroppedStatus() {
        let url = URL(fileURLWithPath: "/x/007-a.md")
        let text = sample.replacingOccurrences(of: "extra: keep me",
                                               with: "extra: keep me\nquadrant: 重要不紧急   # 面板写\nrank: 20  # 面板写")
        let item = BacklogDocument.item(url: url, text: text)
        XCTAssertEqual(item.quadrant, .important)
        XCTAssertEqual(item.rank, 20)
        XCTAssertNil(BacklogDocument.item(url: url, text: sample).quadrant, "no line = inbox")

        XCTAssertEqual(BacklogQuadrant(fileValue: "Q1"), .urgentImportant)
        XCTAssertEqual(BacklogQuadrant(fileValue: "重要 不紧急"), .important)
        XCTAssertNil(BacklogQuadrant(fileValue: "随便"))
        let dropped = BacklogDocument.item(url: url, text: sample.replacingOccurrences(
            of: "status: 待审核        # 待审核 / 待办 / 进行中 / 搁置", with: "status: 放弃"))
        XCTAssertEqual(dropped.status, .dropped)
        XCTAssertTrue(dropped.status.isClosed)
    }

    func testLaneShowsInProgressFirstThenByRankAndLeavesOthersOut() {
        let items = [
            card("a", .todo, .urgentImportant, rank: 10),
            card("b", .doing, .urgentImportant, rank: 30),
            card("c", .review, .urgentImportant, rank: 20),
            card("d", .todo, .urgentImportant),
            card("e", .parked, .urgentImportant, rank: 5),
            card("f", .todo, .important, rank: 1),
            card("g", .todo, nil, number: 9),
            card("h", .review, nil, number: 2),
        ]
        XCTAssertEqual(BacklogBoard.lane(.urgentImportant, in: items).map(\.title), ["b", "a", "c", "d"],
                       "parked leaves the quadrant; unranked go last")
        XCTAssertEqual(BacklogBoard.lane(nil, in: items).map(\.title), ["h", "g"],
                       "inbox goes by number; parked ones are on their own page")
    }

    func testInboxPagesSplitPlannedToAcceptAndParked() {
        var waitingLong = card("v1", .verifying, .urgentImportant, rank: 10, number: 5)
        waitingLong.verifying = "2026-12-10 09:00"
        var waitingShort = card("v2", .verifying, nil, number: 3)
        waitingShort.verifying = "2026-12-14 18:00"
        var onMapOnly = card("m", .verifying, nil, number: 1)
        onMapOnly.node = "板块/功能"
        onMapOnly.verifying = "2026-12-01 08:00"
        let items = [
            card("a", .todo, nil, number: 4),
            card("b", .doing, .urgentImportant, rank: 20, number: 6),
            card("p", .parked, .important, number: 2),
            waitingShort, waitingLong, onMapOnly,
        ]
        XCTAssertEqual(BacklogBoard.shelf(.planned, in: items).map(\.title), ["a"])
        XCTAssertEqual(BacklogBoard.shelf(.parked, in: items).map(\.title), ["p"])
        XCTAssertEqual(BacklogBoard.shelf(.verifying, in: items).map(\.title), ["m", "v1", "v2"],
                       "longest waiting first; a map stage waiting to be accepted still shows")
        XCTAssertEqual(BacklogBoard.lane(.urgentImportant, in: items).map(\.title), ["b"],
                       "待验收 leaves its quadrant while keeping the field")
        XCTAssertEqual(BacklogCapacity(items).doing, 1, "待验收 doesn't take an in-progress slot")
    }

    func testToAcceptKeepsTheWorkspaceAndSendingBackRestoresInProgress() throws {
        let dir = try directory()
        let workspace = UUID()
        let doing = sample
            .replacingOccurrences(of: "status: 待审核        # 待审核 / 待办 / 进行中 / 搁置", with: "status: 进行中")
            .replacingOccurrences(of: "started:              # 开工日期", with: "started: 2026-12-14 10:00")
            .replacingOccurrences(of: "workspace:", with: "workspace: \(workspace.uuidString)\nquadrant: 重要且紧急\nrank: 10\nreported: 2026-12-15 09:00")
        let url = dir.appendingPathComponent("007-a.md")
        try Data(doing.utf8).write(to: url)
        let backlog = BacklogStore(directory: dir)
        backlog.reload()
        let now = try XCTUnwrap(BacklogStore.parseStamp("2026-12-15 11:30")?.date)

        XCTAssertTrue(backlog.setStatus(try XCTUnwrap(backlog.item(id: "007-a.md")), .verifying, now: now))
        var item = try XCTUnwrap(backlog.item(id: "007-a.md"))
        XCTAssertEqual(item.status, .verifying)
        XCTAssertEqual(item.workspace, workspace, "the terminal stays linked")
        XCTAssertEqual(item.started, "2026-12-14 10:00")
        XCTAssertEqual(item.verifying, "2026-12-15 11:30")
        XCTAssertEqual(item.quadrant, .urgentImportant, "kept for the way back")
        XCTAssertNil(item.reported, "the agent's report is dealt with")
        XCTAssertEqual(backlog.capacity.doing, 0)
        XCTAssertFalse(backlog.place(item.id, in: .important, before: nil), "can't be dragged onto the board")

        XCTAssertTrue(backlog.setStatus(item, .doing))
        item = try XCTUnwrap(backlog.item(id: "007-a.md"))
        XCTAssertEqual(item.status, .doing)
        XCTAssertEqual(item.workspace, workspace)
        XCTAssertNil(item.verifying)
        XCTAssertEqual(BacklogBoard.lane(.urgentImportant, in: backlog.items).map(\.id), ["007-a.md"])

        XCTAssertTrue(backlog.setStatus(item, .verifying, now: now))
        item = try XCTUnwrap(backlog.item(id: "007-a.md"))
        XCTAssertTrue(backlog.setStatus(item, .todo))
        item = try XCTUnwrap(backlog.item(id: "007-a.md"))
        XCTAssertNil(item.workspace, "leaving both 进行中 and 待验收 lets the workspace go")
        XCTAssertNil(item.verifying)
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("extra: keep me"))
    }

    func testMapShowsToAcceptApartFromTheAgentReport() {
        var verifying = card("v", .verifying, number: 3)
        verifying.verifying = "2026-12-15 10:00"
        var reported = card("r", .doing, number: 4)
        reported.reported = "2026-12-15 10:00"
        XCTAssertEqual(MapPhase(verifying, statuses: [:]).label, "待验收")
        XCTAssertEqual(MapPhase(reported, statuses: [:]).label, "Agent 说做完")
        XCTAssertEqual(MapStatus(.verifying), .doing, "not finished: the next stage keeps waiting")
    }

    func testPlacementsRenumberTheLaneAndReturnOnlyWhatChanged() {
        let items = [
            card("a", .todo, .important, rank: 10),
            card("b", .todo, .important, rank: 20),
            card("c", .todo, .important, rank: 30),
            card("n", .review, nil),
            card("p", .doing, .important, rank: 5),
        ]
        // p (in progress) shows first: p a b c. Drop the new one above b.
        let into = BacklogBoard.placements(moving: "n", to: .important, before: "b", in: items)
        XCTAssertEqual(into.sortedByRank(), [
            .init(id: "p", quadrant: .important, rank: 10),
            .init(id: "a", quadrant: .important, rank: 20),
            .init(id: "n", quadrant: .important, rank: 30),
            .init(id: "b", quadrant: .important, rank: 40),
            .init(id: "c", quadrant: .important, rank: 50),
        ])

        // Reorder inside the lane: c to the top still leaves p above it.
        let reorder = BacklogBoard.placements(moving: "c", to: .important, before: "p", in: items)
        XCTAssertEqual(reorder.sortedByRank().map(\.id), ["p", "c", "a", "b"])

        // Back to the inbox clears both fields; already there → nothing.
        XCTAssertEqual(BacklogBoard.placements(moving: "a", to: nil, before: nil, in: items),
                       [.init(id: "a", quadrant: nil, rank: nil)])
        XCTAssertEqual(BacklogBoard.placements(moving: "n", to: nil, before: nil, in: items), [])
        // Dropping where it already is writes nothing.
        let settled = [card("a", .todo, .neither, rank: 10), card("b", .todo, .neither, rank: 20)]
        XCTAssertEqual(BacklogBoard.placements(moving: "b", to: .neither, before: nil, in: settled), [])
    }

    func testPlaceWritesOnlyQuadrantAndRank() throws {
        let dir = try directory()
        let parked = sample.replacingOccurrences(of: "status: 待审核        # 待审核 / 待办 / 进行中 / 搁置",
                                                 with: "status: 搁置")
        try Data(sample.utf8).write(to: dir.appendingPathComponent("007-a.md"))
        try Data(parked.utf8).write(to: dir.appendingPathComponent("008-b.md"))
        let backlog = BacklogStore(directory: dir)
        backlog.reload()

        XCTAssertTrue(backlog.place("007-a.md", in: .urgentImportant, before: nil))
        let saved = try String(contentsOf: dir.appendingPathComponent("007-a.md"), encoding: .utf8)
        let before = BacklogDocument.lines(sample)
        let after = BacklogDocument.lines(saved)
        XCTAssertEqual(after.count, before.count + 2)
        XCTAssertEqual(Array(after.filter { !before.contains($0) }), ["quadrant: 重要且紧急", "rank: 10"])
        XCTAssertTrue(saved.contains("extra: keep me\nquadrant: 重要且紧急\nrank: 10\n---"))
        XCTAssertEqual(backlog.item(id: "007-a.md")?.status, .review, "sorting doesn't approve it")

        XCTAssertTrue(backlog.place("008-b.md", in: nil, before: nil))
        XCTAssertEqual(backlog.item(id: "008-b.md")?.status, .parked, "moving within the inbox keeps it parked")
        let parkedItem = try XCTUnwrap(backlog.item(id: "008-b.md"))
        let store = WorkspaceStore(activity: PaneActivityStore())
        XCTAssertEqual(backlog.unpark(parkedItem, in: store), .returnedToTodo(missingWorkspace: false))
        XCTAssertTrue(backlog.place("008-b.md", in: .urgentImportant, before: "007-a.md"))
        let b = try XCTUnwrap(backlog.item(id: "008-b.md"))
        XCTAssertEqual(b.status, .todo)
        XCTAssertEqual(BacklogBoard.lane(.urgentImportant, in: backlog.items).map(\.id), ["008-b.md", "007-a.md"])

        XCTAssertTrue(backlog.place("007-a.md", in: nil, before: nil))
        let a = try XCTUnwrap(backlog.item(id: "007-a.md"))
        XCTAssertNil(a.quadrant)
        XCTAssertNil(a.rank)
    }

    func testDroppedMovesIntoDone() throws {
        let dir = try directory()
        try Data(sample.utf8).write(to: dir.appendingPathComponent("007-a.md"))
        let backlog = BacklogStore(directory: dir)
        backlog.reload()
        XCTAssertTrue(backlog.place("007-a.md", in: .urgent, before: nil))

        XCTAssertTrue(backlog.close(try XCTUnwrap(backlog.item(id: "007-a.md")), as: .dropped))
        XCTAssertTrue(backlog.items.isEmpty)
        let moved = try String(contentsOf: backlog.doneDirectory.appendingPathComponent("007-a.md"), encoding: .utf8)
        XCTAssertTrue(moved.contains("status: 放弃"))
        XCTAssertTrue(moved.contains("quadrant: 紧急不重要"), "the rest of the file is kept")
    }

    func testAQuadrantLostToAnOverwriteIsPutBack() throws {
        let dir = try directory()
        let url = dir.appendingPathComponent("007-a.md")
        try Data(sample.utf8).write(to: url)
        let backlog = BacklogStore(directory: dir)
        backlog.reload()
        XCTAssertTrue(backlog.place("007-a.md", in: .important, before: nil))

        // Something rewrote the whole file from an old copy.
        let rewritten = sample.replacingOccurrences(of: "status: 待审核        # 待审核 / 待办 / 进行中 / 搁置",
                                                    with: "status: 待办")
        try Data(rewritten.utf8).write(to: url)
        backlog.reload()
        let item = try XCTUnwrap(backlog.item(id: "007-a.md"))
        XCTAssertEqual(item.quadrant, .important)
        XCTAssertEqual(item.rank, 10)
        XCTAssertEqual(item.status, .todo, "their change stays")
        XCTAssertNotNil(backlog.notice)

        // Taken out on purpose from the panel → stays out.
        XCTAssertTrue(backlog.place("007-a.md", in: nil, before: nil))
        backlog.reload()
        XCTAssertNil(backlog.item(id: "007-a.md")?.quadrant)
    }

    func testToolbarFitsBesidePanelWithLongWorkspaceName() {
        let store = WorkspaceStore(activity: PaneActivityStore())
        let updater = UpdaterController()
        var workspace = Workspace.fresh(name: UUID().uuidString, accentHex: "5E5CE6", symbol: "terminal")
        workspace.userNamed = true
        let originalGlass = store.glassEffect
        defer { store.glassEffect = originalGlass }
        store.workspaces = [workspace]
        store.selectedWorkspaceID = workspace.id
        for worktree in [false, true] {
            if worktree {
                store.workspaces[0].source = WorkspaceSource(kind: .localWorktree, branch: UUID().uuidString)
                store.newTab()
            }
            for glass in [false, true] {
                store.glassEffect = glass
                for collapsed in [false, true] {
                    store.sidebarCollapsed = collapsed
                    let host = NSHostingController(rootView: ToolbarHeader()
                        .environmentObject(store).environmentObject(store.activity).environmentObject(updater))
                    for width in [SidePanel.terminalMinWidth, 684, 960] {
                        let size = host.sizeThatFits(in: CGSize(width: width, height: 52))
                        XCTAssertEqual(size, CGSize(width: width, height: 52),
                                       "worktree=\(worktree), glass=\(glass), collapsed=\(collapsed)")
                    }
                }
            }
        }
    }

    func testPanelWidthKeepsRoomForTheTerminal() {
        XCTAssertEqual(SidePanel.effectiveWidth(stored: 560, window: 0, sidebar: 244), 560, "not measured yet")
        XCTAssertEqual(SidePanel.effectiveWidth(stored: 560, window: 1512, sidebar: 244), 560)
        XCTAssertEqual(SidePanel.effectiveWidth(stored: 560, window: 1200, sidebar: 244), 536)
        XCTAssertEqual(SidePanel.effectiveWidth(stored: 560, window: 980, sidebar: 244), 316,
                       "smallest window: below the grid width, so the board stacks")
        XCTAssertEqual(SidePanel.effectiveWidth(stored: 560, window: 700, sidebar: 244), 300, "never below the minimum")
        XCTAssertEqual(SidePanel.effectiveWidth(stored: 5000, window: 3000, sidebar: 0), 900)
        XCTAssertEqual(SidePanel.effectiveWidth(stored: 10, window: 3000, sidebar: 0), 300)
    }

    func testBoardHeightsFollowTheSharesButKeepEveryAreaUsable() {
        let even = SidePanel.boardHeights(total: 1002, inboxShare: 0.3, topRowShare: 0.5)
        XCTAssertEqual(even, .init(inbox: 300, top: 350, bottom: 350), "2pt of rules come off first")

        let tall = SidePanel.boardHeights(total: 1002, inboxShare: 0.1, topRowShare: 0.8)
        XCTAssertEqual(tall, .init(inbox: 100, top: 720, bottom: 180))

        // Dragged too far either way: every area keeps 60pt.
        let squeezed = SidePanel.boardHeights(total: 1002, inboxShare: 0.99, topRowShare: 0.01)
        XCTAssertEqual(squeezed, .init(inbox: 880, top: 60, bottom: 60))
        let empty = SidePanel.boardHeights(total: 1002, inboxShare: 0, topRowShare: 1)
        XCTAssertEqual(empty, .init(inbox: 60, top: 880, bottom: 60))

        // A tiny panel splits evenly instead of going negative.
        let tiny = SidePanel.boardHeights(total: 92, inboxShare: 0.9, topRowShare: 0.9)
        XCTAssertEqual(tiny.inbox + tiny.top + tiny.bottom, 90)
        XCTAssertTrue([tiny.inbox, tiny.top, tiny.bottom].allSatisfy { $0 >= 30 })
    }
}

private extension Array where Element == BacklogBoard.Placement {
    func sortedByRank() -> [BacklogBoard.Placement] { sorted { ($0.rank ?? 0) < ($1.rank ?? 0) } }
}
