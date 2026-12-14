import XCTest
@testable import Glint

/// Fork: 开工 and pair start (双终端开工). Pins the parts Glint owns: CX
/// 开工 always gets `--no-daemon`, the reviewer's flags can't swallow its
/// prompt, Glint types a lost first prompt in only where it's safe, the
/// run files `glint pair run` reads, and the pair is read from the backlog.
final class PairStartTests: XCTestCase {
    func testCodexStartAlwaysCarriesNoDaemon() {
        XCTAssertEqual(BacklogStart.launchCommand("codex", agent: .codex), "codex --no-daemon")
        XCTAssertEqual(BacklogStart.launchCommand(" cx ", agent: .codex), "cx --no-daemon")
        XCTAssertEqual(BacklogStart.launchCommand("codex --no-daemon -a never", agent: .codex), "codex --no-daemon -a never")
        XCTAssertEqual(BacklogStart.launchCommand("", agent: .codex), "", "empty = copy the prompt")
        XCTAssertEqual(BacklogStart.launchCommand("cc", agent: .claude), "cc")
        XCTAssertEqual(BacklogStart.savedCommand(.codex, UserDefaults(suiteName: "pair-\(UUID().uuidString)")!), "codex")
    }

    func testReviewerPromptComesBeforeTheVariadicFlag() {
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".glint/backlog/prompts/168-glint-x-reviewer.md")
        let line = PairStart.reviewerCommandLine(PairStart.reviewerCommand(""), promptFile: file)
        XCTAssertEqual(line, #"claude "$(cat ~/'.glint/backlog/prompts/168-glint-x-reviewer.md')" --disallowedTools Edit Write NotebookEdit"#)
        XCTAssertEqual(PairStart.reviewerCommand("cc"), "cc")
        XCTAssertEqual(PairStart.logCommandLine(URL(fileURLWithPath: "/tmp/runs/168.log")),
                       "clear; tail -n +1 -F '/tmp/runs/168.log'")
    }

    func testLostStartPromptIsTypedOnlyIntoAnIdleAgent() {
        typealias C = StartPromptCheck
        XCTAssertEqual(C.decide(status: .idle, surfaceLive: true, userTyped: false, lastTry: false), .type)
        XCTAssertEqual(C.decide(status: .thinking, surfaceLive: true, userTyped: false, lastTry: false), .done)
        XCTAssertEqual(C.decide(status: .justCompleted, surfaceLive: true, userTyped: false, lastTry: false), .done)
        XCTAssertEqual(C.decide(status: .needsPermission, surfaceLive: true, userTyped: false, lastTry: false), .done)
        XCTAssertEqual(C.decide(status: .idle, surfaceLive: true, userTyped: true, lastTry: false), .done,
                       "the user took over")
        XCTAssertEqual(C.decide(status: nil, surfaceLive: true, userTyped: false, lastTry: false), .wait,
                       "no agent seen yet: may still be a shell")
        XCTAssertEqual(C.decide(status: .idle, surfaceLive: false, userTyped: false, lastTry: false), .wait)
        XCTAssertEqual(C.decide(status: nil, surfaceLive: true, userTyped: false, lastTry: true), .giveUp)
    }

    func testReviewerPromptDirectsCodexAndCommits() {
        let item = BacklogItem(url: URL(fileURLWithPath: "/tmp/165-woaideyu-拼写一轮.md"), number: 165,
                               title: "拼写一轮", project: "/tmp/woaideyu", status: .todo,
                               node: "词汇与词典/拼写背词")
        let prompt = PairStart.reviewerPrompt(item: item, logFile: URL(fileURLWithPath: "/tmp/runs/165.log"))
        for needle in ["#165", "glint todo show 165", #"glint map --feature "拼写背词""#,
                       "glint todo criteria 165", "glint pair run 165 --file -", "run_in_background",
                       "/tmp/runs/165.log", "git commit", "不推送",
                       "glint todo report 165", "glint todo prompt", "glint todo done 165", "三轮"] {
            XCTAssertTrue(prompt.contains(needle), needle)
        }
        XCTAssertFalse(prompt.contains("glint pane send"), "Codex isn't driven by typing into a pane any more")
    }

    func testPairRunFilesForTheCLI() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pairrun-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let run = PairRun(number: 165, backlogDirectory: dir)
        XCTAssertEqual(run.specFile.path, dir.appendingPathComponent("runs/165.json").path)
        XCTAssertTrue(run.prepare(project: "/tmp/woaideyu", fresh: true))
        let spec = try JSONSerialization.jsonObject(with: Data(contentsOf: run.specFile)) as? [String: String]
        XCTAssertEqual(spec?["project"], "/tmp/woaideyu")
        XCTAssertTrue(FileManager.default.fileExists(atPath: run.logFile.path))

        try Data("abc".utf8).write(to: run.sessionFile)
        XCTAssertTrue(run.prepare(project: "/tmp/woaideyu", fresh: false))
        XCTAssertTrue(FileManager.default.fileExists(atPath: run.sessionFile.path), "reopening carries on")
        XCTAssertTrue(run.prepare(project: "/tmp/woaideyu", fresh: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: run.sessionFile.path), "a fresh start, a new session")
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
