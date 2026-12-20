import XCTest
@testable import Glint

/// Fork: `glint map` / `glint todo` are how agents keep the project map
/// true. These pin what they write: a new stage lands on the right feature
/// and in the right place in the chain, the user is still the only one who
/// closes a to-do, and a typo in `--node` is refused instead of dropping the
/// to-do into 未归类.
final class MapControlTests: XCTestCase {
    private var root: URL!
    private var repo: URL!
    private var control: MapControl!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("map-\(UUID().uuidString)")
        repo = root.appendingPathComponent("woaideyu", isDirectory: true)
        let projects = root.appendingPathComponent("projects", isDirectory: true)
        let backlog = root.appendingPathComponent("backlog", isDirectory: true)
        for folder in [repo!, projects, backlog.appendingPathComponent("done")] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try """
        ---
        name: 我爱德语
        dirs:
          - \(repo.path)
        ---

        - 词汇与词典
          - 生词本：收词 [已有]
            现状：表 saved_word，一人一词一行
            代码：src/app/api/words/route.ts、src/lib/words-query.ts
            依赖：点词查词、无
          - 刷高频词：按间隔复习

        - 账号与付费
          - 付费墙与会员
        """.write(to: projects.appendingPathComponent("woaideyu.md"), atomically: true, encoding: .utf8)
        try todo(31, status: "完成", node: "词汇与词典/刷高频词", extra: "closed: 2026-12-01 10:00")
            .write(to: backlog.appendingPathComponent("done/031-woaideyu-刷词.md"), atomically: true, encoding: .utf8)
        control = MapControl(projectsDirectory: projects, backlogDirectory: backlog,
                             now: { Date(timeIntervalSince1970: 1_797_000_000) })
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    private func todo(_ number: Int, status: String, node: String, extra: String = "") -> String {
        """
        ---
        id: \(number)
        title: 我爱德语 事情 \(number)
        project: \(repo.path)
        status: \(status)
        node: \(node)
        \(extra)
        ---

        ## 原话

        原话 \(number)

        ## 交接提示词

        提示词 \(number)
        """
    }

    private func item(_ number: Int) throws -> BacklogItem {
        try XCTUnwrap(control.items().first { $0.number == number })
    }

    private func add(_ title: String, node: String? = "词汇与词典/刷高频词", newFeature: String? = nil,
                     after: Int? = nil, before: Int? = nil) throws -> String {
        try control.add(.init(title: title, cwd: repo.path, node: node, newFeature: newFeature,
                              after: after, before: before, said: "用户原话", prompt: "去做 \(title)"))
    }

    func testFeatureFactsAreReadFromTheLinesUnderIt() {
        let features = control.projects()[0].areas[0].features
        XCTAssertEqual(features[0].detail, "表 saved_word，一人一词一行")
        XCTAssertEqual(features[0].code, "src/app/api/words/route.ts、src/lib/words-query.ts")
        XCTAssertEqual(features[0].needs, ["点词查词"])
        XCTAssertEqual(features[0].state, .existing)
        XCTAssertEqual(features[1], MapFeature(name: "刷高频词", note: "按间隔复习"))
        XCTAssertEqual(control.projects()[0].areas.map(\.name), ["词汇与词典", "账号与付费"])
    }

    func testAddWritesAReviewTodoOnTheMapWithTheFooter() throws {
        let message = try add("拼写练习页", after: 31)
        XCTAssertTrue(message.contains("#32"), message)
        let made = try item(32)
        XCTAssertEqual(made.status, .review)
        XCTAssertEqual(made.node, "词汇与词典/刷高频词")
        XCTAssertEqual(made.after, 31)
        XCTAssertEqual(made.original, "用户原话")
        XCTAssertEqual(made.project, repo.path)
        XCTAssertTrue(made.prompt.hasPrefix("去做 拼写练习页"))
        XCTAssertTrue(made.prompt.contains("【地图】这条待办是 #32"))
        XCTAssertTrue(made.prompt.contains("glint todo help"))
        XCTAssertEqual(made.url.lastPathComponent, "032-woaideyu-拼写练习页.md")
    }

    func testMappedTodosStayOnTheMapUnlessAskedIntoTheInbox() throws {
        _ = try add("留在地图上", after: 31)
        let planned = try item(32)
        XCTAssertNil(planned.inbox)
        XCTAssertFalse(planned.inPanel, "a planned stage stays off the to-do panel")

        let added = try control.handle(command: "todo-add", request: [
            "title": "马上要做", "cwd": repo.path, "node": "刷高频词", "text": "提示词", "inbox": true,
        ])
        XCTAssertTrue(added.contains("收件箱"), added)
        let now = try item(33)
        XCTAssertNotNil(now.inbox)
        XCTAssertTrue(now.inPanel)
    }

    func testFooterSplitsOffTheLastParagraphOnly() {
        let footer = MapControl.footer(number: 9, node: "词汇与词典/刷高频词")
        let split = MapControl.splitFooter("第一段\n\n第二段\n\n" + footer)
        XCTAssertEqual(split.body, "第一段\n\n第二段")
        XCTAssertEqual(split.footer, footer)
        let none = MapControl.splitFooter("提到【地图】两个字的普通句子")
        XCTAssertNil(none.footer, "the mark has to start a line")
        XCTAssertEqual(none.body, "提到【地图】两个字的普通句子")
    }

    func testNewFeatureGoesIntoTheProjectFileAtTheEndOfItsArea() throws {
        _ = try add("阶段一", node: "词汇与词典/背单词（拼写）", newFeature: "看中文敲德语\n键盘拼写")
        let project = control.projects()[0]
        XCTAssertEqual(project.areas[0].features.map(\.name), ["生词本", "刷高频词", "背单词（拼写）"])
        XCTAssertEqual(project.areas[0].features[2].note, "看中文敲德语 键盘拼写")
        XCTAssertEqual(project.areas[1].features.map(\.name), ["付费墙与会员"])
        // The facts under 生词本 survive the rewrite.
        XCTAssertEqual(project.areas[0].features[0].needs, ["点词查词"])
        let tree = MapTree(project: project, items: control.items())
        XCTAssertEqual(tree.areas[0].features[2].todos.map(\.item.number), [32])
        XCTAssertTrue(tree.unsorted.isEmpty)
    }

    func testShortNameNamesTheFileAndNeedsAreRecorded() throws {
        _ = try control.add(.init(title: "键盘拼写一轮（电脑端）", cwd: repo.path, node: "词汇与词典/拼写背词",
                                  newFeature: "键盘拼写", needs: "生词本、刷高频词", shortName: "拼写一轮",
                                  prompt: "做"))
        XCTAssertEqual(try item(32).url.lastPathComponent, "032-woaideyu-拼写一轮.md")
        XCTAssertEqual(try item(32).title, "键盘拼写一轮（电脑端）")
        XCTAssertEqual(control.projects()[0].areas[0].features[2].needs, ["生词本", "刷高频词"])
        let detail = try control.outline(project: nil, cwd: repo.path, area: nil, feature: "拼写背词")
        XCTAssertTrue(detail.contains("现状：（还没开始做）"), detail)
        XCTAssertTrue(detail.contains("依赖：生词本、刷高频词"), detail)
    }

    func testTypoInNodeIsRefusedAndNamesWhatExists() throws {
        XCTAssertThrowsError(try add("x", node: "词汇与词典/背单词")) { error in
            let message = (error as? MapControl.Failure)?.message ?? ""
            XCTAssertTrue(message.contains("生词本、刷高频词"), message)
            XCTAssertTrue(message.contains("--new-feature"), message)
        }
        XCTAssertThrowsError(try add("x", node: "词汇/刷高频词")) { error in
            XCTAssertTrue(((error as? MapControl.Failure)?.message ?? "").contains("词汇与词典、账号与付费"))
        }
        XCTAssertThrowsError(try add("x", after: 99))
        XCTAssertThrowsError(try add("x", after: 31, before: 31))
        XCTAssertEqual(control.items().count, 1)
        XCTAssertEqual(control.projects()[0].areas[0].features.count, 2)
    }

    func testBeforeSlotsANewStageIntoTheChain() throws {
        _ = try add("阶段一")                 // #32
        _ = try add("阶段三", after: 32)      // #33
        let message = try add("阶段二", before: 33)   // #34 between them
        XCTAssertTrue(message.contains("#33 改成接着 #34"), message)
        XCTAssertEqual(try item(34).after, 32)
        XCTAssertEqual(try item(33).after, 34)
        let tree = MapTree(project: control.projects()[0], items: control.items())
        let chain = tree.areas[0].features[1].todos.flatMap(\.flattened).compactMap(\.item.number)
        XCTAssertEqual(chain, [31, 32, 34, 33])
    }

    func testPhasesFollowTheChainAndTheReport() throws {
        _ = try add("阶段一")
        _ = try add("阶段二", after: 32)
        let backlog = control.backlogDirectory
        func set(_ number: Int, _ key: String, _ value: String) throws {
            let url = try item(number).url
            let text = try String(contentsOf: url, encoding: .utf8)
            try BacklogDocument.setField(text, key, value).write(to: url, atomically: true, encoding: .utf8)
        }
        func phase(_ number: Int) throws -> MapPhase {
            MapTree(project: control.projects()[0], items: control.items()).phase(of: try item(number))
        }
        XCTAssertEqual(try phase(32), .review)
        try set(32, "status", "待办")
        try set(33, "status", "待办")
        XCTAssertEqual(try phase(32), .ready)
        XCTAssertEqual(try phase(33), .waiting(32))

        try set(32, "status", "进行中")
        XCTAssertEqual(try phase(32), .doing)
        let reply = try control.report(32, "做成了拼写页\n代码在 src/drill/spell.tsx")
        XCTAssertTrue(reply.contains("Agent 说做完"), reply)
        XCTAssertEqual(try phase(32), .reported)
        XCTAssertEqual(try item(32).status, .doing, "only the user closes a to-do")
        XCTAssertEqual(try item(32).summary, "做成了拼写页\n代码在 src/drill/spell.tsx")
        XCTAssertTrue(try item(32).prompt.hasPrefix("去做 阶段一"), "the prompt stays the last section")
        XCTAssertEqual(try phase(33), .waiting(32))

        // Accepted by the user: closed and moved, the next stage opens up.
        try set(32, "status", "完成")
        try FileManager.default.moveItem(at: try item(32).url,
                                         to: backlog.appendingPathComponent("done/032.md"))
        XCTAssertEqual(try phase(33), .ready)
    }

    func testPromptRewriteKeepsTheFooterAndRefusesClosedTodos() throws {
        _ = try add("阶段一")
        let reply = try control.setPrompt(32, "按实际情况重写的提示词")
        XCTAssertTrue(reply.contains("#32"), reply)
        let prompt = try item(32).prompt
        XCTAssertTrue(prompt.hasPrefix("按实际情况重写的提示词"))
        XCTAssertEqual(prompt.components(separatedBy: MapControl.footerMark).count, 2)
        XCTAssertEqual(try item(32).original, "用户原话")
        XCTAssertThrowsError(try control.setPrompt(31, "x"))
        XCTAssertThrowsError(try control.report(31, "x"))
        XCTAssertThrowsError(try control.setPrompt(32, "  "))
    }

    func testSummaryIsReplacedInPlace() throws {
        let text = todo(7, status: "进行中", node: "a/b")
        let once = try BacklogDocument.replaceSummary(text, with: "第一版")
        let twice = try BacklogDocument.replaceSummary(once, with: "第二版\n两行")
        let parsed = try BacklogDocument.parse(twice)
        XCTAssertEqual(parsed.summary, "第二版\n两行")
        XCTAssertEqual(parsed.prompt, "提示词 7")
        XCTAssertEqual(parsed.original, "原话 7")
        XCTAssertEqual(twice.components(separatedBy: BacklogDocument.summaryHeading).count, 2)
    }

    func testOutlineListsOpenWorkAndDetailShowsWhatIsBuilt() throws {
        _ = try add("阶段一", node: "词汇与词典/背单词（拼写）", newFeature: "看中文敲德语")
        _ = try add("阶段二", node: "词汇与词典/背单词（拼写）", after: 32)
        let brief = try control.outline(project: nil, cwd: repo.appendingPathComponent("src").path,
                                        area: nil, feature: nil)
        XCTAssertTrue(brief.contains("# 我爱德语 · 项目地图"), brief)
        XCTAssertTrue(brief.contains("待办：待审核 2 · 完成 1"), brief)
        XCTAssertTrue(brief.contains("- 生词本 [已有]：收词"), brief)
        XCTAssertTrue(brief.contains("- 刷高频词：按间隔复习（做完 1 条）"), brief)
        XCTAssertTrue(brief.contains("    #32 阶段1 阶段一 [待审核]"), brief)
        XCTAssertTrue(brief.contains("    #33 阶段2 阶段二 [待审核]"), brief)
        XCTAssertFalse(brief.contains("#31"), "finished to-dos stay out of the overview")
        XCTAssertFalse(brief.contains("现状：表"), brief)

        let detail = try control.outline(project: "我爱德语", cwd: nil, area: "词汇与词典", feature: nil)
        XCTAssertTrue(detail.contains("    现状：表 saved_word，一人一词一行"), detail)
        XCTAssertTrue(detail.contains("    依赖：点词查词"), detail)
        XCTAssertTrue(detail.contains("    #31 事情 31 [完成] 2026-12-01"), detail)
        XCTAssertFalse(detail.contains("付费墙与会员"), detail)

        let one = try control.outline(project: nil, cwd: repo.path, area: nil, feature: "背单词")
        XCTAssertTrue(one.contains("- 背单词（拼写）：看中文敲德语"), one)
        XCTAssertFalse(one.contains("生词本"), one)

        XCTAssertThrowsError(try control.outline(project: nil, cwd: "/tmp", area: nil, feature: nil)) { error in
            XCTAssertTrue(((error as? MapControl.Failure)?.message ?? "").contains("我爱德语"))
        }
        XCTAssertThrowsError(try control.outline(project: nil, cwd: repo.path, area: "没有", feature: nil))
    }

    func testRequestsAreDecodedAndValidated() throws {
        let shown = try control.handle(command: "map-show", request: ["cwd": repo.path])
        XCTAssertTrue(shown.contains("词汇与词典"))
        let added = try control.handle(command: "todo-add", request: [
            "title": "阶段一", "cwd": repo.path, "node": "刷高频词", "after": 31, "text": "提示词",
        ])
        XCTAssertTrue(added.contains("挂在：词汇与词典/刷高频词"), added)
        XCTAssertTrue(try control.handle(command: "todo-show", request: ["number": 32]).contains("status: 待审核"))
        XCTAssertThrowsError(try control.handle(command: "todo-show", request: ["number": "32"]))
        XCTAssertThrowsError(try control.handle(command: "todo-prompt", request: ["text": "x"]))
        XCTAssertThrowsError(try control.handle(command: "todo-add", request: ["title": "x", "cwd": repo.path]))
    }
    // MARK: Pair start (双终端开工)

    private func writeTodo(_ number: Int, status: String, extra: String) throws -> URL {
        let backlog = control.backlogDirectory
        let url = backlog.appendingPathComponent(String(format: "%03d", number) + "-woaideyu-事情.md")
        try todo(number, status: status, node: "词汇与词典/刷高频词", extra: extra)
            .write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func testTodoDoneOnlyClosesAPairTodoInProgressWithItsSummary() throws {
        _ = try writeTodo(40, status: "进行中", extra: "after: 31")
        _ = try writeTodo(41, status: "待办", extra: "mode: pair")
        _ = try writeTodo(42, status: "进行中", extra: "mode: pair")
        _ = try writeTodo(43, status: "待办", extra: "after: 42")

        for number in [40, 41] {
            XCTAssertThrowsError(try control.handle(command: "todo-done", request: ["number": number]),
                                 "#\(number) is not a pair to-do in progress")
        }
        XCTAssertThrowsError(try control.handle(command: "todo-done", request: ["number": 42])) { error in
            XCTAssertTrue(((error as? MapControl.Failure)?.message ?? "").contains("glint todo report 42"))
        }
        XCTAssertEqual(try item(40).status, .doing)
        XCTAssertEqual(try item(41).status, .todo)

        _ = try control.handle(command: "todo-report", request: ["number": 42, "text": "做成了拼写页"])
        let message = try control.handle(command: "todo-done", request: ["number": 42])
        XCTAssertTrue(message.contains("#43"), message)
        let closed = try item(42)
        XCTAssertEqual(closed.status, .done)
        XCTAssertEqual(closed.closedBy, "claude")
        XCTAssertEqual(closed.closed, BacklogStore.minuteString(Date(timeIntervalSince1970: 1_797_000_000)))
        XCTAssertEqual(closed.url.deletingLastPathComponent().lastPathComponent, "done")
        XCTAssertEqual(RecapEntry(closed)?.closedBy, "claude")
        // Closed now: a second call is refused like any closed to-do.
        XCTAssertThrowsError(try control.handle(command: "todo-done", request: ["number": 42]))
    }

    func testFinishedPairTakesFollowUpsWhileItsWorkspaceIsOpen() throws {
        let workspace = UUID()
        let resume = BacklogResume(agent: "claude", session: UUID().uuidString, cwd: repo.path)
        control.resumeForWorkspace = { $0 == workspace ? resume : nil }
        _ = try writeTodo(45, status: "进行中", extra: "mode: pair\nworkspace: \(workspace.uuidString)")
        _ = try control.handle(command: "todo-report", request: ["number": 45, "text": "第一轮小结"])
        _ = try control.handle(command: "todo-done", request: ["number": 45])

        // Workspace closed: closed like any other to-do.
        XCTAssertThrowsError(try control.handle(command: "todo-report", request: ["number": 45, "text": "x"]))
        XCTAssertThrowsError(try control.handle(command: "todo-done", request: ["number": 45]))

        let open: Set<UUID> = [workspace]
        let reply = try control.handle(command: "todo-report", request: ["number": 45, "text": "追加的调研结论"],
                                       openWorkspaces: open)
        XCTAssertTrue(reply.contains("glint pair run 45"), reply)
        let item = try item(45)
        XCTAssertEqual(item.resume, resume)
        let events = BacklogHistory.Entry.read(in: control.backlogDirectory)
        XCTAssertEqual(events.map(\.reason), [.done])
        XCTAssertEqual(events.first?.resume, resume)
        XCTAssertEqual(item.status, .done, "a follow-up doesn't reopen it")
        XCTAssertTrue(item.summary.hasPrefix("第一轮小结"), item.summary)
        XCTAssertTrue(item.summary.hasSuffix("追加的调研结论"), item.summary)
        XCTAssertTrue(item.summary.contains("**追加 · "), item.summary)
        XCTAssertEqual(item.url.deletingLastPathComponent().lastPathComponent, "done")
        XCTAssertNoThrow(try control.handle(command: "todo-done", request: ["number": 45], openWorkspaces: open),
                         "marking it done again is a no-op, not an error")
        // Only the open workspace counts, and only for pair to-dos.
        XCTAssertThrowsError(try control.report(45, "x", openWorkspaces: [UUID()]))
        XCTAssertThrowsError(try control.report(31, "x", openWorkspaces: [workspace]))
    }

    func testCriteriaSitAboveTheHandoffPrompt() throws {
        let url = try writeTodo(44, status: "进行中", extra: "mode: pair")
        _ = try control.handle(command: "todo-report", request: ["number": 44, "text": "小结"])
        _ = try control.handle(command: "todo-criteria", request: ["number": 44, "text": "- 编译通过\n- 测试全过"])
        _ = try control.handle(command: "todo-criteria", request: ["number": 44, "text": "- 编译通过"])
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertEqual(text.components(separatedBy: "## 验收标准").count, 2, text)
        let criteria = try XCTUnwrap(text.range(of: "## 验收标准")).lowerBound
        let prompt = try XCTUnwrap(text.range(of: "## 交接提示词")).lowerBound
        XCTAssertLessThan(criteria, prompt, "the handoff prompt has to stay last")
        let parsed = try item(44)
        XCTAssertEqual(parsed.criteria, "- 编译通过")
        XCTAssertEqual(parsed.summary, "小结")
        XCTAssertEqual(parsed.prompt, "提示词 44")
        XCTAssertThrowsError(try control.handle(command: "todo-criteria", request: ["number": 44, "text": " "]))
    }

    func testAddCanMarkATodoDeterministic() throws {
        let message = try control.handle(command: "todo-add", request: [
            "title": "拼写页", "cwd": repo.path, "node": "刷高频词", "text": "提示词", "pair": true,
        ])
        XCTAssertTrue(message.contains("mode: pair"), message)
        XCTAssertTrue(try item(32).isPair)
        _ = try add("普通的")
        XCTAssertFalse(try item(33).isPair)
    }
}
