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
        XCTAssertEqual(BacklogStart.launchCommand("agy --dangerously-skip-permissions", agent: .agy),
                       "agy --dangerously-skip-permissions")
        XCTAssertEqual(BacklogStart.savedCommand(.codex, UserDefaults(suiteName: "pair-\(UUID().uuidString)")!), "codex")
        XCTAssertEqual(BacklogStart.savedCommand(.agy, UserDefaults(suiteName: "pair-\(UUID().uuidString)")!),
                       "agy --dangerously-skip-permissions")
    }

    func testReviewerPromptComesBeforeTheVariadicFlag() {
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".glint/backlog/prompts/168-glint-x-reviewer.md")
        let line = PairStart.reviewerCommandLine(PairStart.reviewerCommand(""), promptFile: file)
        XCTAssertEqual(line, #"claude "$(cat ~/'.glint/backlog/prompts/168-glint-x-reviewer.md')" --disallowedTools Edit Write NotebookEdit Agent Task Grep Glob"#)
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
                       "glint todo report 165", "glint todo prompt", "glint todo done 165", "三轮",
                       "只调查、不改代码", "git diff --stat", "tail -n 30",
                       "不开子代理", "工作区还开着", "标完成之后也一样", "不新建待办"] {
            XCTAssertTrue(prompt.contains(needle), needle)
        }
        XCTAssertFalse(prompt.contains("glint pane send"), "Codex isn't driven by typing into a pane any more")
    }

    func testPairRunProbesTheLiveLockWithoutTakingIt() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pair-lock-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let run = PairRun(number: 7, backlogDirectory: dir)
        XCTAssertTrue(run.prepare(project: dir.path, fresh: true))
        XCTAssertFalse(run.isRunning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: run.lockFile.path))
        let fd = open(run.lockFile.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return XCTFail("open lock") }
        XCTAssertFalse(run.isRunning)
        XCTAssertEqual(flock(fd, LOCK_EX | LOCK_NB), 0)
        XCTAssertTrue(run.isRunning)
        XCTAssertTrue(run.isRunning, "polling must not release the CLI's lock")
        close(fd)
        XCTAssertFalse(run.isRunning, "an abrupt exit leaves a file, not a live round")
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

        let status = PairRunStatus(phase: .completed, round: 2)
        status.write(to: run.statusFile)
        try Data("abc".utf8).write(to: run.sessionFile)
        XCTAssertTrue(run.prepare(project: "/tmp/woaideyu", fresh: false))
        XCTAssertTrue(FileManager.default.fileExists(atPath: run.sessionFile.path), "reopening carries on")
        XCTAssertEqual(try JSONDecoder().decode(PairRunStatus.self, from: Data(contentsOf: run.statusFile)).phase, .completed)
        XCTAssertTrue(run.prepare(project: "/tmp/woaideyu", fresh: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: run.sessionFile.path), "a fresh start, a new session")
        XCTAssertEqual(try JSONDecoder().decode(PairRunStatus.self, from: Data(contentsOf: run.statusFile)).phase, .waiting)
    }

    func testPickedModelGoesIntoTheCommandAndThePairRunSpec() throws {
        XCTAssertEqual(BacklogStart.withModel("claude", "opus"), "claude --model opus")
        XCTAssertEqual(BacklogStart.withModel("codex --no-daemon", "gpt-5.5"), "codex --no-daemon --model gpt-5.5")
        XCTAssertEqual(BacklogStart.withModel("cc --model sonnet --verbose", "opus"), "cc --verbose --model opus",
                       "the picked model replaces one already in the command")
        XCTAssertEqual(BacklogStart.withModel("cx -m a", "b"), "cx --model b")
        XCTAssertEqual(BacklogStart.withModel("claude", "opus[1m]"), "claude --model 'opus[1m]'", "zsh globs []")
        XCTAssertEqual(BacklogStart.withModel("claude", nil), "claude")
        XCTAssertEqual(BacklogStart.withModel("", "opus"), "", "empty = copy the prompt")

        let list = BacklogStart.encodeModels([
            StartModelOption(model: " claude-opus-5-5 ", note: "大部分任务"),
            StartModelOption(model: "", note: "half typed"),
            StartModelOption(model: "claude-opus-5-5", note: "repeat"),
            StartModelOption(model: "claude-sonnet-5-5", note: ""),
        ])
        XCTAssertEqual(BacklogStart.decodeModels(list), [
            StartModelOption(model: "claude-opus-5-5", note: "大部分任务"),
            StartModelOption(model: "claude-sonnet-5-5", note: ""),
        ])

        let defaults = UserDefaults(suiteName: "models-\(UUID().uuidString)")!
        XCTAssertEqual(BacklogStart.models(.claude, defaults).map(\.model),
                       ["claude-opus-5-5", "claude-fable-5-2", "claude-sonnet-5-5"], "exact IDs until edited")
        XCTAssertEqual(BacklogStart.models(.codex, defaults).map(\.model), ["gpt-6.3-astra", "gpt-6.2-sol"])
        XCTAssertEqual(BacklogStart.models(.agy, defaults).map(\.model),
                       ["gemini-4-neon-high", "gemini-4-neon-xhigh", "gemini-4-carbon-high", "gemini-4-hydrogen-high"])
        XCTAssertEqual(StartModels().resolved(.claude, defaults), "claude-opus-5-5")
        XCTAssertEqual(StartModels().resolved(.agy, defaults), "gemini-4-neon-high")
        XCTAssertEqual(StartModels(agy: "gemini-4-carbon-high").resolved(.agy, defaults), "gemini-4-carbon-high")
        XCTAssertNil(try StartModels().providerBinding(.agy, defaults: defaults), "MN Start never binds CC Switch providers")
        defaults.set("", forKey: BacklogStart.claudeDefaultModelKey)
        XCTAssertNil(StartModels().resolved(.claude, defaults), "not set = the agent's own setting")
        defaults.set("sonnet", forKey: BacklogStart.claudeDefaultModelKey)
        XCTAssertEqual(StartModels().resolved(.claude, defaults), "sonnet")
        XCTAssertEqual(StartModels(claude: "opus").resolved(.claude, defaults), "opus")
        XCTAssertEqual(StartModels(claude: "opus").resolved(.codex, defaults), "gpt-6.3-astra")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pairmodel-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let run = PairRun(number: 7, backlogDirectory: dir)
        XCTAssertTrue(run.prepare(project: "/tmp/x", fresh: true, codexModel: "gpt-5.5"))
        let spec = try JSONSerialization.jsonObject(with: Data(contentsOf: run.specFile)) as? [String: String]
        XCTAssertEqual(spec?["model"], "gpt-5.5", "glint pair run reads it from N.json")
        XCTAssertTrue(run.prepare(project: "/tmp/x", fresh: false))
        let plain = try JSONSerialization.jsonObject(with: Data(contentsOf: run.specFile)) as? [String: String]
        XCTAssertNil(plain?["model"])
    }

    @MainActor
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

        // Finished but its workspace may still be open: the user can add a
        // request there, so the reviewer must stay awake for Codex.
        let finished = UUID(), dropped = UUID()
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("done"), withIntermediateDirectories: true)
        try write("done/004-d.md", status: "完成", workspace: finished, pair: true)
        try write("done/005-e.md", status: "放弃", workspace: dropped, pair: true)
        try write("done/006-f.md", status: "完成", workspace: UUID(), pair: false)
        XCTAssertEqual(PairRegistry.scan(dir), [running, finished])
        let registry = PairRegistry(directory: dir)
        XCTAssertEqual(registry.run(for: running)?.number, 1)
        XCTAssertEqual(registry.run(for: finished)?.number, 1)
        XCTAssertNil(registry.run(for: plain))
        XCTAssertTrue(registry.isActive(finished))
        XCTAssertFalse(registry.isActive(dropped))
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
