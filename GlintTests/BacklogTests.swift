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
        XCTAssertEqual(item.weight, .light)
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

    func testCapacityCountsOnlyInProgressAndTreatsUnsizedAsHeavy() {
        func item(_ status: BacklogStatus, _ weight: BacklogWeight?) -> BacklogItem {
            BacklogItem(url: URL(fileURLWithPath: "/x/\(UUID().uuidString).md"), number: nil,
                        title: "t", weight: weight, status: status)
        }
        let light = item(.todo, .light)
        let heavy = item(.todo, .heavy)
        var cap = BacklogCapacity([item(.doing, nil), item(.todo, .heavy), item(.review, .heavy)])
        XCTAssertEqual(cap, { var c = BacklogCapacity([]); c.doing = 1; c.heavy = 1; return c }())
        XCTAssertFalse(cap.wouldExceed(adding: light))
        XCTAssertTrue(cap.wouldExceed(adding: heavy), "one heavy at a time")
        cap = BacklogCapacity([item(.doing, .light), item(.doing, .light)])
        XCTAssertTrue(cap.wouldExceed(adding: light), "two at a time")
    }

    func testCapacityFollowsConfiguredLimits() {
        func item(_ status: BacklogStatus, _ weight: BacklogWeight?) -> BacklogItem {
            BacklogItem(url: URL(fileURLWithPath: "/x/\(UUID().uuidString).md"), number: nil,
                        title: "t", weight: weight, status: status)
        }
        let light = item(.todo, .light)
        let heavy = item(.todo, .heavy)
        let twoHeavy = BacklogLimits(total: 3, heavy: 2, light: 1)
        var cap = BacklogCapacity([item(.doing, .heavy)], limits: twoHeavy)
        XCTAssertFalse(cap.wouldExceed(adding: heavy), "second heavy allowed")
        XCTAssertFalse(cap.wouldExceed(adding: light))
        cap = BacklogCapacity([item(.doing, .heavy), item(.doing, .light)], limits: twoHeavy)
        XCTAssertTrue(cap.wouldExceed(adding: light), "light limit is 1")
        XCTAssertFalse(cap.wouldExceed(adding: heavy))
        cap = BacklogCapacity([item(.doing, .heavy), item(.doing, .heavy), item(.doing, .light)], limits: twoHeavy)
        XCTAssertTrue(cap.isFull)
        XCTAssertEqual(cap.heavyLeft + cap.lightLeft, 0)

        let noHeavy = BacklogLimits(total: 2, heavy: 0, light: 2)
        XCTAssertTrue(BacklogCapacity([], limits: noHeavy).wouldExceed(adding: item(.todo, nil)),
                      "unsized counts as heavy")
    }

    func testLimitsFileRoundTripsDefaultsAndClamps() throws {
        let dir = try directory()
        XCTAssertEqual(BacklogLimits.load(from: dir), .standard, "missing file → defaults")

        try BacklogLimits(total: 3, heavy: 2, light: 3).save(to: dir)
        XCTAssertEqual(BacklogLimits.load(from: dir), BacklogLimits(total: 3, heavy: 2, light: 3))

        let url = dir.appendingPathComponent(BacklogLimits.fileName)
        try Data(#"{"total": 1, "heavy": 5}"#.utf8).write(to: url)
        XCTAssertEqual(BacklogLimits.load(from: dir), BacklogLimits(total: 1, heavy: 1, light: 1),
                       "each kind clamped to total, missing key → default")
        try Data("not json".utf8).write(to: url)
        XCTAssertEqual(BacklogLimits.load(from: dir), .standard)

        let backlog = BacklogStore(directory: dir)
        XCTAssertTrue(backlog.setLimits(BacklogLimits(total: 4, heavy: 1, light: 3)))
        XCTAssertEqual(backlog.capacity.limits, BacklogLimits(total: 4, heavy: 1, light: 3))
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
        XCTAssertEqual(backlog.start(review, in: store, copy: { copied.append($0) }), .failure(.needsReview))
        XCTAssertEqual(store.workspaces.count, before)

        let todo = try XCTUnwrap(backlog.item(id: "007-newapi-测速超时.md"))
        let day = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-03T04:00:00Z"))
        let id = try backlog.start(todo, in: store, today: day, copy: { copied.append($0) }).get()
        XCTAssertEqual(store.workspaces.count, before + 1)
        XCTAssertEqual(store.workspaces.first { $0.id == id }?.displayName, "newapi-测速超时")
        XCTAssertEqual(copied, [todo.prompt])

        let started = try XCTUnwrap(backlog.item(id: todo.id))
        XCTAssertEqual(started.status, .doing)
        XCTAssertEqual(started.workspace, id)
        XCTAssertEqual(started.started, BacklogStore.dayString(day))
        let saved = try String(contentsOf: started.url, encoding: .utf8)
        XCTAssertTrue(saved.contains("extra: keep me"))
        XCTAssertTrue(saved.contains("## 备注\n\n在做 Glint 时想到的"))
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
                                   weight: .light, text: "\n拖动时窗口跟着走\n第二行\n", today: day).get()
        XCTAssertEqual(item.id, "012-glint-修一下-拖动-3.md")
        XCTAssertEqual(item.workspaceName, "glint-修一下-拖动-3")
        XCTAssertEqual(item.number, 12)
        XCTAssertEqual(item.title, "修一下: 拖动 #3", "quoted title reads back exactly")
        XCTAssertEqual(item.project, "/Users/me/Program/glint")
        XCTAssertEqual(item.weight, .light)
        XCTAssertEqual(item.status, .todo, "the user's own words skip review")
        XCTAssertEqual(item.created, BacklogStore.dayString(day))
        XCTAssertEqual(item.prompt, "拖动时窗口跟着走\n第二行", "prompt is the text as typed")
        XCTAssertEqual(item.original, item.prompt)
        let saved = try String(contentsOf: item.url, encoding: .utf8)
        XCTAssertTrue(saved.contains(BacklogDocument.manualNote))

        let bare = try backlog.add(title: "小改动", project: "/p/x", weight: .heavy, text: "  ").get()
        XCTAssertEqual(bare.prompt, "小改动", "empty text falls back to the title")
        XCTAssertEqual(bare.number, 13)
        XCTAssertEqual(backlog.add(title: " ", project: "/p/x", weight: .light, text: "t"), .failure(.emptyTitle))
    }

    func testAddSkipsANumberTakenAtTheSameMomentAndNeverOverwrites() throws {
        let dir = try directory()
        let backlog = BacklogStore(directory: dir)
        let taken = dir.appendingPathComponent(BacklogDocument.fileName(number: 1, project: "/p/x", title: "同名"))
        // The Assistant wrote #1 between our scan and our write.
        try Data("theirs".utf8).write(to: taken)
        let item = try backlog.add(title: "同名", project: "/p/x", weight: .light, text: "", firstNumber: 1).get()
        XCTAssertEqual(item.number, 2)
        XCTAssertEqual(try String(contentsOf: taken, encoding: .utf8), "theirs")
    }

    func testSlugAndQuotingRoundTrip() throws {
        XCTAssertEqual(BacklogDocument.slug(" a/b: c*d  e_f ", limit: 20), "ab-cd-e-f")
        XCTAssertEqual(BacklogDocument.slug("---", limit: 5), "")
        XCTAssertEqual(BacklogDocument.fileName(number: 3, project: "/", title: "?"), "003-待办.md")
        for title in ["plain", "a: b", "\"引号\" 和 \\", "- 开头", "#1 修"] {
            let text = BacklogDocument.newDocument(number: 1, title: title, project: "/p", weight: .light,
                                                   text: "", created: "2026-12-03")
            XCTAssertEqual(try BacklogDocument.parse(text).fields["title"], title, title)
        }
    }
}
