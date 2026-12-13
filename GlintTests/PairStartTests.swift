import XCTest
@testable import Glint

/// Fork: pair start (双终端开工). Pins the parts Glint owns: the executor
/// always gets `--no-daemon` (else Glint never hears Codex stop), the
/// reviewer's flags can't swallow its prompt, the "executor stopped" line
/// fires on the right transitions, and the pair is read from the backlog.
final class PairStartTests: XCTestCase {
    func testExecutorCommandAlwaysCarriesNoDaemonForCodex() {
        XCTAssertEqual(PairStart.executorCommand(""), "codex --no-daemon")
        XCTAssertEqual(PairStart.executorCommand("codex"), "codex --no-daemon")
        XCTAssertEqual(PairStart.executorCommand(" cx "), "cx --no-daemon")
        XCTAssertEqual(PairStart.executorCommand("codex --no-daemon -a never"), "codex --no-daemon -a never")
        XCTAssertEqual(PairStart.executorCommand("claude --dangerously-skip-permissions"),
                       "claude --dangerously-skip-permissions", "other agents don't take the flag")
    }

    func testReviewerPromptComesBeforeTheVariadicFlag() {
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".glint/backlog/prompts/168-glint-x-reviewer.md")
        let line = PairStart.reviewerCommandLine(PairStart.reviewerCommand(""), promptFile: file)
        XCTAssertEqual(line, #"claude "$(cat ~/'.glint/backlog/prompts/168-glint-x-reviewer.md')" --disallowedTools Edit Write NotebookEdit"#)
        XCTAssertEqual(PairStart.reviewerCommand("cc"), "cc")
    }

    func testExecutorStoppedOnlyAfterWorking() {
        XCTAssertTrue(PairStart.executorStopped(from: .thinking, to: .justCompleted))
        XCTAssertTrue(PairStart.executorStopped(from: .tool, to: .needsReply))
        XCTAssertTrue(PairStart.executorStopped(from: .thinking, to: .needsPermission))
        XCTAssertTrue(PairStart.executorStopped(from: .compacting, to: .failed))
        XCTAssertFalse(PairStart.executorStopped(from: nil, to: .idle), "Codex coming up isn't a stop")
        XCTAssertFalse(PairStart.executorStopped(from: .idle, to: .justCompleted))
        XCTAssertFalse(PairStart.executorStopped(from: .thinking, to: .tool))
        XCTAssertTrue(PairStart.reviewerCanTakeNotice(.idle))
        XCTAssertTrue(PairStart.reviewerCanTakeNotice(.justCompleted))
        XCTAssertFalse(PairStart.reviewerCanTakeNotice(.thinking))
        XCTAssertFalse(PairStart.reviewerCanTakeNotice(.needsPermission))
    }

    func testReviewerPromptNamesThePanesAndTheRules() {
        let item = BacklogItem(url: URL(fileURLWithPath: "/tmp/165-woaideyu-拼写一轮.md"), number: 165,
                               title: "拼写一轮", project: "/tmp/woaideyu", status: .todo,
                               node: "词汇与词典/拼写背词")
        let prompt = PairStart.reviewerPrompt(item: item, executorPane: "WS:0", reviewerPane: "WS:1")
        for needle in ["#165", "WS:0", "glint todo show 165", #"glint map --feature "拼写背词""#,
                       "glint todo criteria 165", "glint pane send WS:0", "glint pane read WS:0",
                       "glint todo report 165", "glint todo prompt", "glint todo done 165", "三轮"] {
            XCTAssertTrue(prompt.contains(needle), needle)
        }
        XCTAssertEqual(PairStart.stoppedNotice(executorPane: "WS:0").hasPrefix("【执行者停下了】用 glint pane read WS:0"), true)
    }

    func testPairIsReadFromTheBacklog() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pair-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let running = UUID(), plain = UUID(), waiting = UUID()
        func write(_ name: String, status: String, workspace: UUID, pair: Bool) throws {
            try """
            ---
            id: 1
            title: x
            status: \(status)
            workspace: \(workspace.uuidString)
            \(pair ? "mode: pair  # 双终端" : "")
            ---

            ## 交接提示词

            x
            """.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        try write("001-a.md", status: "进行中", workspace: running, pair: true)
        try write("002-b.md", status: "进行中", workspace: plain, pair: false)
        try write("003-c.md", status: "待办", workspace: waiting, pair: true)
        XCTAssertEqual(PairRegistry.scan(dir), [running])
    }

    func testStartingAsPairMarksTheFile() throws {
        let text = """
        ---
        id: 7
        title: x
        status: 待办
        ---

        ## 交接提示词

        x
        """
        let url = URL(fileURLWithPath: "/tmp/007-x.md")
        XCTAssertFalse(BacklogDocument.item(url: url, text: text).isPair)
        let marked = try BacklogDocument.setField(text, "mode", BacklogDocument.pairMode)
        XCTAssertTrue(BacklogDocument.item(url: url, text: marked).isPair)
        let cleared = try BacklogDocument.setField(marked, "mode", "")
        XCTAssertFalse(BacklogDocument.item(url: url, text: cleared).isPair)
    }
}
