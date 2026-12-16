import XCTest
@testable import Glint

final class QuickCommitTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("glint-quick-commit-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory { try FileManager.default.removeItem(at: directory) }
    }

    @discardableResult
    private func git(_ args: String..., in repo: URL) throws -> String {
        let output = try QuickCommitShell.git(args, cwd: repo.path)
        XCTAssertEqual(output.code, 0, output.stderr)
        return output.stdout
    }

    private func makeRepo() throws -> URL {
        let repo = directory.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try git("init", "-q", in: repo)
        try git("config", "user.email", "test@example.test", in: repo)
        try git("config", "user.name", "Test", in: repo)
        try "one\n".write(to: repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try git("add", "a.txt", in: repo)
        try git("commit", "-qm", "init", in: repo)
        return repo
    }

    private func result(_ text: String, isError: Bool = false, status: Int32 = 0) -> QuickCommitResult {
        let json = try! JSONSerialization.data(withJSONObject: ["result": text, "is_error": isError])
        return QuickCommitResultParser.parse(
            output: QuickCommitProcessResult(terminationStatus: status, stdout: json, stderr: Data(), timedOut: false),
            provider: "subscription", model: "haiku", elapsedMs: 1)
    }

    // MARK: - Result parsing

    func testParsesOKLineEvenWithTrailingRemark() {
        let parsed = result("OK 42780219 fix(geoip): 🐛 下载失败时提示（已推送）\n\n已提交 13 个文件。")
        XCTAssertEqual(parsed.status, .ok)
        XCTAssertEqual(parsed.hash, "42780219")
        XCTAssertEqual(parsed.title, "fix(geoip): 🐛 下载失败时提示")
        XCTAssertTrue(parsed.pushed)
    }

    func testParsesSkipAndFailures() {
        XCTAssertEqual(result("说明\nSKIP 工作区干净").status, .skip)
        XCTAssertEqual(result("SKIP 工作区干净").detail, "工作区干净")
        XCTAssertEqual(result("我做完了").status, .failed)
        XCTAssertEqual(result("OK abc x", isError: true).status, .failed)
        XCTAssertEqual(result("OK abc x", status: 1).status, .failed)
        XCTAssertFalse(result("OK abc1234 feat: ✨ x（未推送）").pushed)
        XCTAssertEqual(result("OK abc1234 feat: ✨ x（未推送）").title, "feat: ✨ x")
        XCTAssertEqual(result("OK abc1234 feat: ✨ 提交并推送按钮，已推送到 origin/main").title, "feat: ✨ 提交并推送按钮")
        XCTAssertEqual(result("OK abc1234 feat: ✨ 一键提交并推送").title, "feat: ✨ 一键提交并推送")
        XCTAssertFalse(result("OK abc1234 feat: x (not pushed)").pushed)
    }

    // MARK: - Prompt

    func testPromptSingleWorkspaceForbidsSplitting() {
        let prompt = QuickCommitPrompt.make(mode: .commit, repoRoot: "/r", status: "S", groups: [], guide: "G")
        XCTAssertTrue(prompt.contains("所有改动合成一个提交，不要拆分"))
        XCTAssertTrue(prompt.contains("提交当前改动（不推送）"))
        XCTAssertFalse(prompt.contains("工作区分组"))
    }

    func testPromptGroupsSplitPerWorkspace() {
        let groups = [QuickCommitGroup(name: "glint-甲", files: ["a.swift"]), QuickCommitGroup(name: "glint-乙", files: [])]
        let prompt = QuickCommitPrompt.make(mode: .push, repoRoot: "/r", status: "S", groups: groups, guide: "G")
        XCTAssertTrue(prompt.contains("按工作区分开提交"))
        XCTAssertTrue(prompt.contains("工作区「glint-甲」：可能改了 a.swift"))
        XCTAssertTrue(prompt.contains("工作区「glint-乙」：可能改了 （会话记录里没有线索"))
        XCTAssertTrue(prompt.contains("然后推送到远程"))
        XCTAssertFalse(prompt.contains("不要拆分。"))
    }

    func testCommitGuidePrefersRepositoryCopy() throws {
        XCTAssertEqual(QuickCommitPrompt.commitGuide(repoRoot: directory.path), QuickCommitPrompt.embeddedCommitGuide)
        let guide = directory.appendingPathComponent(".claude/skills/protocol-dev/references")
        try FileManager.default.createDirectory(at: guide, withIntermediateDirectories: true)
        try "项目规范".write(to: guide.appendingPathComponent("commit-guide.md"), atomically: true, encoding: .utf8)
        XCTAssertEqual(QuickCommitPrompt.commitGuide(repoRoot: directory.path), "项目规范")
    }

    // MARK: - Settings JSON

    func testSettingsDenyDangerousCommands() throws {
        let text = try QuickCommitSettingsJSON.make()
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let deny = try XCTUnwrap((object["permissions"] as? [String: Any])?["deny"] as? [String])
        for rule in ["Bash(git reset:*)", "Bash(git push --force:*)", "Bash(git push -f:*)", "Bash(git rebase:*)",
                     "Bash(git clean:*)", "Bash(git commit --amend:*)", "Bash(rm:*)"] {
            XCTAssertTrue(deny.contains(rule), rule)
        }
    }

    func testProviderSettingsCarryHelperNotSecret() throws {
        let binding = TaskProviderBinding(app: .claude, id: "relay", name: "Relay", baseURL: "https://relay.example.test")
        let configuration = TaskProviderLaunch.claudeConfiguration(
            binding: binding, inherited: ["ANTHROPIC_API_KEY": "sk-should-not-leak", "PATH": "/usr/bin"],
            helper: "/Applications/Glint.app/Contents/Helpers/glint")
        let text = try QuickCommitSettingsJSON.make(extra: configuration.settings)
        XCTAssertTrue(text.contains("provider key claude"))
        XCTAssertTrue(text.contains("Bash(git reset:*)"))
        XCTAssertFalse(text.contains("sk-should-not-leak"))
        XCTAssertNil(configuration.environment["ANTHROPIC_API_KEY"])
        XCTAssertEqual(configuration.environment["PATH"], "/usr/bin")
        XCTAssertNotNil(configuration.environment[TaskProviderBinding.environmentKey])
    }

    // MARK: - Gathering

    func testGatherDoesNotTouchTheIndex() throws {
        let repo = try makeRepo()
        try "two\n".write(to: repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "staged\n".write(to: repo.appendingPathComponent("staged.txt"), atomically: true, encoding: .utf8)
        try git("add", "staged.txt", in: repo)
        try "新文件\n".write(to: repo.appendingPathComponent("新建.txt"), atomically: true, encoding: .utf8)
        let before = try git("diff", "--cached", "--name-only", in: repo)

        let status = try QuickCommitGather.status(repoRoot: repo.path)

        XCTAssertEqual(try git("diff", "--cached", "--name-only", in: repo), before)
        XCTAssertTrue(status.contains("+two"))
        XCTAssertTrue(status.contains("未跟踪文件 新建.txt"))
        XCTAssertTrue(status.contains("+新文件"))
        XCTAssertEqual(Set(try QuickCommitShell.changedFiles(root: repo.path)), ["a.txt", "staged.txt", "新建.txt"])
    }

    func testGatherReportsCleanTree() throws {
        let repo = try makeRepo()
        let status = try QuickCommitGather.status(repoRoot: repo.path)
        XCTAssertTrue(status.contains("工作区干净"))
        XCTAssertFalse(status.contains("## diff"))
    }

    func testGatherTruncatesLargeDiffs() throws {
        let repo = try makeRepo()
        let big = String(repeating: "0123456789abcdef\n", count: 6000)
        try big.write(to: repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let status = try QuickCommitGather.status(repoRoot: repo.path)
        XCTAssertTrue(status.contains("diff 已截断"))
        XCTAssertLessThan(status.utf8.count, QuickCommitGather.diffLimit + 5_000)
    }

    // MARK: - Workspace clues

    func testTranscriptCluesMatchChangedPaths() throws {
        let home = directory.appendingPathComponent("home")
        let project = home.appendingPathComponent(".claude/projects/-tmp-repo")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let session = "11111111-2222-3333-4444-555555555555"
        try #"{"type":"tool_use","input":{"command":"sed -i '' s/a/b/ /tmp/repo/Glint/A.swift"}}"#
            .write(to: project.appendingPathComponent("\(session).jsonl"), atomically: true, encoding: .utf8)
        let codexDay = home.appendingPathComponent(".codex/sessions/2026/12/15")
        try FileManager.default.createDirectory(at: codexDay, withIntermediateDirectories: true)
        let codexID = "01a27a14-bd3c-7873-99cd-3ca58370d4d0"
        try #"{"payload":{"arguments":"*** Update File: docs/B.md"}}"#
            .write(to: codexDay.appendingPathComponent("rollout-2026-12-15T22-21-49-\(codexID).jsonl"),
                   atomically: true, encoding: .utf8)

        let claude = QuickCommitClues.claudeTranscripts(sessionID: session, home: home)
        XCTAssertEqual(claude.count, 1)
        XCTAssertEqual(QuickCommitClues.filesMentioned(changedFiles: ["Glint/A.swift", "docs/B.md"], transcripts: claude),
                       ["Glint/A.swift"])
        let codex = QuickCommitClues.codexTranscripts(sessionID: codexID, home: home.appendingPathComponent(".codex"))
        XCTAssertEqual(codex.count, 1)
        XCTAssertEqual(QuickCommitClues.filesMentioned(changedFiles: ["Glint/A.swift", "docs/B.md"], transcripts: codex),
                       ["docs/B.md"])
    }

    func testAnalysisSplitsOnlyWhenAnotherWorkspaceHasEvidence() throws {
        let repo = try makeRepo()
        try "two\n".write(to: repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "b\n".write(to: repo.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        let home = directory.appendingPathComponent("home")
        let project = home.appendingPathComponent(".claude/projects/x")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try "edit \(repo.path)/b.txt".write(to: project.appendingPathComponent("other.jsonl"), atomically: true, encoding: .utf8)
        try "nothing here".write(to: project.appendingPathComponent("quiet.jsonl"), atomically: true, encoding: .utf8)

        let current = UUID(), other = UUID(), unrelated = UUID()
        let base = [
            QuickCommitCandidate(id: current, name: "当前", path: repo.path, sessions: []),
            QuickCommitCandidate(id: unrelated, name: "别的仓库", path: directory.path, sessions: []),
        ]
        let quiet = base + [QuickCommitCandidate(id: other, name: "另一个", path: repo.path,
                                                 sessions: [.init(kind: .claude, id: "quiet")])]
        let single = try QuickCommitAnalysis.analyze(currentID: current, candidates: quiet, home: home)
        XCTAssertTrue(single.groups.isEmpty)
        XCTAssertEqual(Set(single.sharedWorkspaceIDs), [current, other])

        let busy = base + [QuickCommitCandidate(id: other, name: "另一个", path: repo.path,
                                                sessions: [.init(kind: .claude, id: "other")])]
        let split = try QuickCommitAnalysis.analyze(currentID: current, candidates: busy, home: home)
        XCTAssertEqual(split.otherNames, ["另一个"])
        XCTAssertEqual(split.groups.map(\.name), ["当前", "另一个"])
        XCTAssertEqual(split.groups.last?.files, ["b.txt"])
    }

    func testChoiceArguments() {
        let relay = CCSwitchProviderName(id: "r1", name: "Relay")
        var choice = QuickCommitChoice(model: "haiku", provider: nil, backup: relay)
        XCTAssertEqual(choice.arguments(mode: .push, repo: "/r", groupsFile: nil),
                       ["commit", "--mode", "push", "--repo", "/r", "--model", "haiku", "--backup-provider", "r1"])
        choice.provider = relay
        XCTAssertFalse(choice.arguments(mode: .commit, repo: "/r", groupsFile: "/g").contains("--backup-provider"))
        XCTAssertTrue(choice.arguments(mode: .commit, repo: "/r", groupsFile: "/g").contains("/g"))
    }

    func testCancelledRunCannotStartAnotherProcess() throws {
        let run = QuickCommitRun()
        run.cancel()
        try QuickCommitRun.$current.withValue(run) {
            XCTAssertThrowsError(try QuickCommitProcess.run(executable: "/bin/echo", arguments: [], cwd: nil)) {
                XCTAssertTrue($0 is CancellationError)
            }
        }
    }

    func testCancelAndTimeoutStopDescendants() async throws {
        for manual in [true, false] {
            let run = QuickCommitRun()
            let marker = directory.appendingPathComponent(manual ? "cancel" : "timeout")
            let task = Task.detached {
                try QuickCommitRun.$current.withValue(run) {
                    try QuickCommitProcess.run(executable: "/bin/sh",
                        arguments: ["-c", "sleep 15 & echo $! > \"$1\"; wait", "helper", marker.path],
                        cwd: nil, timeout: manual ? 5 : 1)
                }
            }
            for _ in 0..<100 where !FileManager.default.fileExists(atPath: marker.path) {
                try await Task.sleep(for: .milliseconds(10))
            }
            if manual { run.cancel() }
            let output = try await task.value
            XCTAssertEqual(output.timedOut, !manual)
            XCTAssertNotEqual(output.terminationStatus, 0)
            let pid = try XCTUnwrap(pid_t(String(contentsOf: marker).trimmingCharacters(in: .whitespacesAndNewlines)))
            for _ in 0..<100 where kill(pid, 0) == 0 {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(kill(pid, 0), -1)
        }
    }
}
