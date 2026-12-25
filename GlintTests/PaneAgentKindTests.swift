import XCTest
@testable import Glint

final class PaneAgentKindTests: XCTestCase {

    private let codexResumeCommand = #"codex resume -c 'tui.terminal_title=["thread-id"]'"#

    func testCodexTerminalTitleMatchesOnlyItsThreadUUID() throws {
        let id = "01a222a1-bd68-71d0-b368-cd51e0b12345"
        let full = try XCTUnwrap(CodexTerminalThread(title: id.uppercased()))
        let abbreviated = try XCTUnwrap(CodexTerminalThread(title: "01a222a1-bd68-71d0-b368-cd51e..."))
        XCTAssertEqual(full.fullID, id)
        XCTAssertNil(abbreviated.fullID)
        XCTAssertTrue(abbreviated.matches(id))
        XCTAssertFalse(abbreviated.matches("01a222a1-bd68-71d0-b368-cd51f0b12345"))
        XCTAssertFalse(abbreviated.matches("01a222a1-bd68-71d0-b368-cd51e"))
        XCTAssertNil(CodexTerminalThread(title: "project | 01a222a1-bd68-71d0-b368-cd51e..."))
    }

    func testCodexSessionSnapshotRequiresUniqueThreadForExactPane() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("shell_snapshots")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }
        let pane = "11111111-2222-3333-4444-555555555555:0"
        let session = UUID().uuidString.lowercased()
        let other = UUID().uuidString.lowercased()
        let contents = Data("export GLINT_PANE_ID=\(pane)\n".utf8)
        try contents.write(to: directory.appendingPathComponent("\(session).100.sh"))
        try contents.write(to: directory.appendingPathComponent("\(session).200.sh"))
        try Data("export GLINT_PANE_ID=\(pane)1\n".utf8).write(to: directory.appendingPathComponent("\(other).300.sh"))
        let codexHome = directory.deletingLastPathComponent()
        XCTAssertEqual(CodexTerminalThread.snapshotSessionID(pane: pane, home: codexHome), session)
        XCTAssertNil(CodexTerminalThread.snapshotSessionID(pane: "other:0", home: codexHome))
        try contents.write(to: directory.appendingPathComponent("\(other).400.sh"))
        XCTAssertNil(CodexTerminalThread.snapshotSessionID(pane: pane, home: codexHome))
    }

    func testCodexProgramStatusCanSpanPTYReads() {
        let parser = AgentProgramStatusStream()
        var states: [AgentProgramStatus] = []
        let chunks = [
            "unrelated output\u{1B}]75",
            "01;state=work",
            "ing:app=codex\u{1B}",
            "\\",
            "\u{1B}]7501;state=blocked:app=codex:kind=permission\u{07}",
            "\u{1B}]7501;state=blocked:app=other:kind=question\u{1B}\\",
            "\u{1B}]7501;state=broken\u{1B}]7501;state=done:app=codex\u{1B}\\",
            "\u{1B}]7501;state=clear\u{1B}\\",
        ]
        for chunk in chunks {
            Array(chunk.utf8).withUnsafeBufferPointer {
                parser.consume($0) { kind, status in
                    XCTAssertEqual(kind, status == .clear ? nil : .codex)
                    states.append(status)
                }
            }
        }
        XCTAssertEqual(states, [.working, .permission, .done, .clear])
    }

    func testAgyProgramStatusWithMetadataAndSplitFrames() {
        let parser = AgentProgramStatusStream()
        var states: [AgentProgramStatus] = []
        let frames = [
            "blocked:kind=auth:app=antigravity:msg=U2lnbiBpbiByZXF1aXJlZA==",
            "idle:app=antigravity",
            "working:app=antigravity:title=" + String(repeating: "A", count: 200),
            "blocked:kind=permission:app=antigravity:msg=VHJ1c3QgdGhpcyBmb2xkZXI/",
            "blocked:app=antigravity:kind=question",
            "blocked:app=codex:app=antigravity:kind=permission",
            "blocked:kind=permission:app=other",
            "blocked:kind=question",
            "working:app=antigravity:msg=" + String(repeating: "A", count: 5000),
            "error:app=antigravity",
            "done:app=antigravity"
        ]
        for frame in frames {
            for byte in "\u{1B}]7501;state=\(frame)\u{1B}\\".utf8 {
                [byte].withUnsafeBufferPointer {
                    parser.consume($0) { kind, status in
                        XCTAssertEqual(kind, .agy)
                        states.append(status)
                    }
                }
            }
        }
        XCTAssertEqual(states, [.auth, .idle, .working, .permission, .question, .error, .done])
    }

    // MARK: displayName

    func testClaudeDisplayName() {
        XCTAssertEqual(PaneAgentKind.claude.displayName, "Claude")
    }

    func testCodexDisplayName() {
        XCTAssertEqual(PaneAgentKind.codex.displayName, "Codex")
    }

    func testOpenCodeDisplayName() {
        XCTAssertEqual(PaneAgentKind.opencode.displayName, "OpenCode")
    }

    func testDevinDisplayName() {
        XCTAssertEqual(PaneAgentKind.devin.displayName, "Devin")
    }

    func testOmpDisplayName() {
        XCTAssertEqual(PaneAgentKind.omp.displayName, "OMP")
    }

    func testGrokDisplayName() {
        XCTAssertEqual(PaneAgentKind.grok.displayName, "Grok")
    }

    // MARK: iconKind

    func testClaudeIconKind() {
        XCTAssertTrue(isIconKind(PaneAgentKind.claude.iconKind, .claude))
    }

    func testCodexIconKind() {
        XCTAssertTrue(isIconKind(PaneAgentKind.codex.iconKind, .codex))
    }

    func testOpenCodeIconKind() {
        XCTAssertTrue(isIconKind(PaneAgentKind.opencode.iconKind, .opencode))
    }

    func testDevinIconKind() {
        XCTAssertTrue(isIconKind(PaneAgentKind.devin.iconKind, .devin))
    }

    func testOmpIconKind() {
        XCTAssertTrue(isIconKind(PaneAgentKind.omp.iconKind, .omp))
    }

    func testGrokIconKind() {
        XCTAssertTrue(isIconKind(PaneAgentKind.grok.iconKind, .grok))
    }

    // MARK: isValid(sessionId:)

    func testValidSessionIdAcceptsAlphanumericAndPunct() {
        XCTAssertTrue(PaneAgentKind.isValid(sessionId: "01HK2X3F4Y5Z6A7B"))
        XCTAssertTrue(PaneAgentKind.isValid(sessionId: "abc_def-123"))
        XCTAssertTrue(PaneAgentKind.isValid(sessionId: "A"))
    }

    func testValidSessionIdRejectsEmpty() {
        XCTAssertFalse(PaneAgentKind.isValid(sessionId: ""))
    }

    func testValidSessionIdRejectsTooLong() {
        let s = String(repeating: "a", count: PaneAgentKind.sessionIdMaxLength + 1)
        XCTAssertFalse(PaneAgentKind.isValid(sessionId: s))
    }

    func testValidSessionIdAcceptsMaxLength() {
        let s = String(repeating: "a", count: PaneAgentKind.sessionIdMaxLength)
        XCTAssertTrue(PaneAgentKind.isValid(sessionId: s))
    }

    func testValidSessionIdRejectsDisallowedChars() {
        // Anything that would smuggle a second shell token must fail.
        XCTAssertFalse(PaneAgentKind.isValid(sessionId: "a b"))
        XCTAssertFalse(PaneAgentKind.isValid(sessionId: "a;b"))
        XCTAssertFalse(PaneAgentKind.isValid(sessionId: "a\nb"))
        XCTAssertFalse(PaneAgentKind.isValid(sessionId: "a/b"))
        XCTAssertFalse(PaneAgentKind.isValid(sessionId: "a.b"))
        XCTAssertFalse(PaneAgentKind.isValid(sessionId: "a\"b"))
    }

    // MARK: restoreCommand

    func testRestoreCommandWithValidIdUsesResumeForm() {
        XCTAssertEqual(PaneAgentKind.claude.restoreCommand(sessionId: "abc-123"),
                       "claude --resume abc-123\n")
        XCTAssertEqual(PaneAgentKind.codex.restoreCommand(sessionId: "abc-123"),
                       "\(codexResumeCommand) abc-123\n")
        XCTAssertEqual(PaneAgentKind.opencode.restoreCommand(sessionId: "abc-123"),
                       "opencode --session abc-123\n")
        XCTAssertEqual(PaneAgentKind.devin.restoreCommand(sessionId: "abc-123"),
                       "devin --resume abc-123\n")
        XCTAssertEqual(PaneAgentKind.omp.restoreCommand(sessionId: "abc-123"),
                       "omp -r abc-123\n")
        XCTAssertEqual(PaneAgentKind.grok.restoreCommand(sessionId: "abc-123"),
                       "grok --resume abc-123\n")
    }

    func testRestoreCommandNilFallsBackToContinue() {
        XCTAssertEqual(PaneAgentKind.claude.restoreCommand(sessionId: nil),
                       "claude --continue\n")
        XCTAssertEqual(PaneAgentKind.codex.restoreCommand(sessionId: nil),
                       "\(codexResumeCommand) --last\n")
        XCTAssertEqual(PaneAgentKind.opencode.restoreCommand(sessionId: nil),
                       "opencode --continue\n")
        XCTAssertEqual(PaneAgentKind.devin.restoreCommand(sessionId: nil),
                       "devin --continue\n")
        XCTAssertEqual(PaneAgentKind.omp.restoreCommand(sessionId: nil),
                       "omp -c\n")
        XCTAssertEqual(PaneAgentKind.grok.restoreCommand(sessionId: nil),
                       "grok --continue\n")
    }

    func testRestoreCommandRejectsInjectedIdAndDowngradesToContinue() {
        // Defense in depth: an id that bypassed any outer gate must NOT be
        // interpolated into the TTY string. Caller forgets validation → we
        // still emit the safe fallback rather than a primed shell.
        let injected = "abc\n; rm -rf /tmp/nope\n"
        XCTAssertEqual(PaneAgentKind.claude.restoreCommand(sessionId: injected),
                       "claude --continue\n")
        XCTAssertEqual(PaneAgentKind.codex.restoreCommand(sessionId: injected),
                       "\(codexResumeCommand) --last\n")
    }

    // MARK: restoreCommand — non-default Codex Home prefix

    func testRestoreCommandCodexHomePrefixesResume() {
        // A non-default-home Codex pane must re-prefix its resume command with
        // the same CODEX_HOME it launched under, or restart resumes against
        // ~/.codex where the session doesn't exist (#45 for multi-home).
        let home = "/Users/test/codex-secondary"
        XCTAssertEqual(PaneAgentKind.codex.restoreCommand(sessionId: "abc-123", codexHome: home),
                       "CODEX_HOME='\(home)' \(codexResumeCommand) abc-123\n")
        // Fallback form (--last) carries the prefix too.
        XCTAssertEqual(PaneAgentKind.codex.restoreCommand(sessionId: nil, codexHome: home),
                       "CODEX_HOME='\(home)' \(codexResumeCommand) --last\n")
    }

    func testRestoreCommandCodexHomeIgnoredForDefaultAndOtherKinds() {
        // Default home (nil) ⇒ no prefix; other agents ignore the home entirely.
        XCTAssertEqual(PaneAgentKind.codex.restoreCommand(sessionId: "abc-123", codexHome: nil),
                       "\(codexResumeCommand) abc-123\n")
        XCTAssertEqual(PaneAgentKind.claude.restoreCommand(sessionId: "abc-123", codexHome: "/x"),
                       "claude --resume abc-123\n")
    }

    // MARK: permissionFlags(fromArguments:)

    func testPermissionFlagsFromShellAliases() {
        // cc / cx / gk as they arrive in argv (argv[0] already dropped). The
        // npm codex shim puts its bin path first; it must be skipped.
        XCTAssertEqual(PaneAgentKind.claude.permissionFlags(fromArguments: ["--dangerously-skip-permissions"]),
                       ["--dangerously-skip-permissions"])
        XCTAssertEqual(PaneAgentKind.codex.permissionFlags(fromArguments: [
            "/Users/x/.npm-global/bin/codex", "--dangerously-bypass-approvals-and-sandbox",
        ]), ["--dangerously-bypass-approvals-and-sandbox"])
        XCTAssertEqual(PaneAgentKind.grok.permissionFlags(fromArguments: ["--always-approve"]),
                       ["--always-approve"])
    }

    func testPermissionFlagsCanonicalizesValuedAndShortForms() {
        XCTAssertEqual(PaneAgentKind.claude.permissionFlags(fromArguments: ["--permission-mode=bypassPermissions"]),
                       ["--permission-mode", "bypassPermissions"])
        XCTAssertEqual(PaneAgentKind.codex.permissionFlags(fromArguments: ["-a", "never", "-s", "danger-full-access"]),
                       ["--ask-for-approval", "never", "--sandbox", "danger-full-access"])
        XCTAssertEqual(PaneAgentKind.grok.permissionFlags(fromArguments: ["--sandbox", "strict", "--permission-mode", "auto"]),
                       ["--sandbox", "strict", "--permission-mode", "auto"])
    }

    func testPermissionFlagsIgnoresNonWhitelistedArgs() {
        // A restored pane's argv carries its resume args, and users pass
        // models / prompts / config overrides — none of that may be captured.
        XCTAssertEqual(PaneAgentKind.claude.permissionFlags(fromArguments: [
            "--model", "opus", "--dangerously-skip-permissions", "--resume", "abc-123", "fix the bug",
        ]), ["--dangerously-skip-permissions"])
        XCTAssertEqual(PaneAgentKind.codex.permissionFlags(fromArguments: [
            "resume", "--dangerously-bypass-approvals-and-sandbox", "abc-123", "-c", "model=\"o3\"", "--full-auto",
        ]), ["--dangerously-bypass-approvals-and-sandbox"])
    }

    func testPermissionFlagsDropsInvalidOrMissingValues() {
        XCTAssertEqual(PaneAgentKind.claude.permissionFlags(fromArguments: ["--permission-mode", "x;rm -rf ~"]), [])
        XCTAssertEqual(PaneAgentKind.claude.permissionFlags(fromArguments: ["--permission-mode"]), [])
        // A missing value must not swallow the next flag.
        XCTAssertEqual(PaneAgentKind.grok.permissionFlags(fromArguments: ["--sandbox", "--always-approve"]),
                       ["--always-approve"])
        // Boolean flags don't take an inline value.
        XCTAssertEqual(PaneAgentKind.claude.permissionFlags(fromArguments: ["--dangerously-skip-permissions=1"]), [])
    }

    func testPermissionFlagsStopsAtDoubleDashAndDedupes() {
        XCTAssertEqual(PaneAgentKind.claude.permissionFlags(fromArguments: [
            "--dangerously-skip-permissions", "--dangerously-skip-permissions", "--", "--permission-mode", "plan",
        ]), ["--dangerously-skip-permissions"])
    }

    func testPermissionFlagsStayWithinEachAgentsWhitelist() {
        XCTAssertEqual(PaneAgentKind.claude.permissionFlags(fromArguments: ["--always-approve"]), [])
        XCTAssertEqual(PaneAgentKind.grok.permissionFlags(fromArguments: ["--dangerously-skip-permissions"]), [])
        XCTAssertEqual(PaneAgentKind.opencode.permissionFlags(fromArguments: ["--dangerously-skip-permissions"]), [])
    }

    func testPermissionFlagsIsIdempotent() {
        // restoreCommand re-filters persisted flags through the same function.
        let once = PaneAgentKind.codex.permissionFlags(fromArguments: ["-s", "workspace-write", "--approve-for-me"])
        XCTAssertEqual(PaneAgentKind.codex.permissionFlags(fromArguments: once), once)
    }

    func testPermissionFlagsCapturesCodexNoDaemon() {
        // `cx` → `codex --no-daemon --dangerously-bypass-approvals-and-sandbox`.
        XCTAssertEqual(PaneAgentKind.codex.permissionFlags(fromArguments: [
            "/Users/x/.npm-global/bin/codex", "--no-daemon", "--dangerously-bypass-approvals-and-sandbox",
        ]), ["--no-daemon", "--dangerously-bypass-approvals-and-sandbox"])
        XCTAssertEqual(PaneAgentKind.codex.permissionFlags(fromArguments: ["--no-daemon=1"]), [])
        XCTAssertEqual(PaneAgentKind.claude.permissionFlags(fromArguments: ["--no-daemon"]), [])
    }

    func testNonPermissionFlagsPicksOnlyCodexNoDaemon() {
        XCTAssertEqual(PaneAgentKind.codex.nonPermissionFlags(fromArguments: [
            "--sandbox", "workspace-write", "--no-daemon", "--approve-for-me",
        ]), ["--no-daemon"])
        XCTAssertEqual(PaneAgentKind.codex.nonPermissionFlags(fromArguments: ["--dangerously-bypass-approvals-and-sandbox"]), [])
        XCTAssertEqual(PaneAgentKind.claude.nonPermissionFlags(fromArguments: ["--dangerously-skip-permissions"]), [])
    }

    // MARK: restoreCommand — launch flags

    func testRestoreCommandReplaysLaunchFlags() {
        XCTAssertEqual(PaneAgentKind.claude.restoreCommand(sessionId: "abc-123", launchFlags: ["--dangerously-skip-permissions"]),
                       "claude --dangerously-skip-permissions --resume abc-123\n")
        XCTAssertEqual(PaneAgentKind.claude.restoreCommand(sessionId: nil, launchFlags: ["--dangerously-skip-permissions"]),
                       "claude --dangerously-skip-permissions --continue\n")
        XCTAssertEqual(PaneAgentKind.codex.restoreCommand(sessionId: "abc-123", launchFlags: ["--dangerously-bypass-approvals-and-sandbox"]),
                       "\(codexResumeCommand) --dangerously-bypass-approvals-and-sandbox abc-123\n")
        XCTAssertEqual(PaneAgentKind.codex.restoreCommand(sessionId: nil, launchFlags: ["--dangerously-bypass-approvals-and-sandbox"]),
                       "\(codexResumeCommand) --dangerously-bypass-approvals-and-sandbox --last\n")
        XCTAssertEqual(PaneAgentKind.grok.restoreCommand(sessionId: "abc-123", launchFlags: ["--always-approve"]),
                       "grok --always-approve --resume abc-123\n")
        XCTAssertEqual(PaneAgentKind.grok.restoreCommand(sessionId: nil, launchFlags: ["--always-approve"]),
                       "grok --always-approve --continue\n")
        XCTAssertEqual(PaneAgentKind.agy.restoreCommand(sessionId: "abc-123", launchFlags: ["--dangerously-skip-permissions"]),
                       "agy --dangerously-skip-permissions --conversation abc-123\n")
        XCTAssertEqual(PaneAgentKind.agy.restoreCommand(sessionId: nil, launchFlags: ["--dangerously-skip-permissions", "--mode", "auto"]),
                       "agy --dangerously-skip-permissions --mode auto --continue\n")
    }

    func testRestoreCommandCodexHomeAndFlagsCompose() {
        let home = "/Users/test/codex-secondary"
        XCTAssertEqual(PaneAgentKind.codex.restoreCommand(sessionId: "abc-123", codexHome: home,
                                                          launchFlags: ["--sandbox", "danger-full-access"]),
                       "CODEX_HOME='\(home)' \(codexResumeCommand) --sandbox danger-full-access abc-123\n")
    }

    func testRestoreCommandDropsTamperedLaunchFlags() {
        // A hand-edited or corrupt state.json must not get arbitrary text onto
        // the shell; kinds without a whitelist ignore flags entirely.
        let tampered = ["--dangerously-skip-permissions; rm -rf ~", "--permission-mode", "plan\nrm", "--evil"]
        XCTAssertEqual(PaneAgentKind.claude.restoreCommand(sessionId: "abc-123", launchFlags: tampered),
                       "claude --resume abc-123\n")
        XCTAssertEqual(PaneAgentKind.opencode.restoreCommand(sessionId: "abc-123", launchFlags: ["--dangerously-skip-permissions"]),
                       "opencode --session abc-123\n")
    }

    // MARK: always skip permission prompts on resume

    func testSkipPermissionFlagsSurviveEachAgentsWhitelist() throws {
        // restoreCommand re-filters flags; a forced flag it dropped would
        // silently resume in the CLI's default mode.
        for kind in [PaneAgentKind.claude, .codex, .grok, .agy] {
            let forced = try XCTUnwrap(kind.skipPermissionFlags)
            XCTAssertEqual(kind.permissionFlags(fromArguments: forced), forced, "\(kind)")
        }
        for kind in [PaneAgentKind.opencode, .devin, .omp, .pi] {
            XCTAssertNil(kind.skipPermissionFlags, "\(kind)")
        }
    }

    func testRestoreLaunchFlagsAlwaysSkipReplacesRecordedFlags() {
        let recorded = ["--ask-for-approval", "on-request", "--sandbox", "workspace-write"]
        XCTAssertEqual(WorkspaceStore.restoreLaunchFlags(for: .codex, captured: recorded, alwaysSkip: true),
                       ["--dangerously-bypass-approvals-and-sandbox"])
        // Nothing recorded (state saved by a build without launchFlags).
        XCTAssertEqual(WorkspaceStore.restoreLaunchFlags(for: .claude, captured: [], alwaysSkip: true),
                       ["--dangerously-skip-permissions"])
        XCTAssertEqual(WorkspaceStore.restoreLaunchFlags(for: .grok, captured: [], alwaysSkip: true),
                       ["--always-approve"])
        XCTAssertEqual(WorkspaceStore.restoreLaunchFlags(for: .agy, captured: ["--mode", "plan", "--sandbox"], alwaysSkip: true),
                       ["--dangerously-skip-permissions"])
    }

    func testRestoreLaunchFlagsKeepsRecordedFlagsWhenOffOrUnsupported() {
        let recorded = ["--permission-mode", "plan"]
        XCTAssertEqual(WorkspaceStore.restoreLaunchFlags(for: .claude, captured: recorded, alwaysSkip: false), recorded)
        XCTAssertEqual(WorkspaceStore.restoreLaunchFlags(for: .claude, captured: [], alwaysSkip: false), [])
        XCTAssertEqual(WorkspaceStore.restoreLaunchFlags(for: .opencode, captured: [], alwaysSkip: true), [])
    }

    func testAlwaysSkipYieldsSkipPermissionResumeCommand() {
        let flags = WorkspaceStore.restoreLaunchFlags(for: .claude, captured: [], alwaysSkip: true)
        XCTAssertEqual(PaneAgentKind.claude.restoreCommand(sessionId: "abc-123", launchFlags: flags),
                       "claude --dangerously-skip-permissions --resume abc-123\n")
    }

    func testRestoreLaunchFlagsAlwaysSkipKeepsCodexNoDaemon() {
        // The toggle swaps the permission flags only — dropping `--no-daemon`
        // would put the resumed pane back on the shared daemon (no status).
        let recorded = ["--no-daemon", "--sandbox", "workspace-write"]
        let flags = WorkspaceStore.restoreLaunchFlags(for: .codex, captured: recorded, alwaysSkip: true)
        XCTAssertEqual(flags, ["--dangerously-bypass-approvals-and-sandbox", "--no-daemon"])
        XCTAssertEqual(PaneAgentKind.codex.restoreCommand(sessionId: "abc-123", launchFlags: flags),
                       "\(codexResumeCommand) --dangerously-bypass-approvals-and-sandbox --no-daemon abc-123\n")
        XCTAssertEqual(PaneAgentKind.codex.restoreCommand(sessionId: nil, launchFlags: recorded),
                       "\(codexResumeCommand) --no-daemon --sandbox workspace-write --last\n")
    }

    // MARK: helpers

    /// WorkspaceIconKind isn't Equatable, so compare by matching the expected
    /// case via a switch.
    private func isIconKind(_ actual: WorkspaceIconKind, _ expected: WorkspaceIconKind) -> Bool {
        switch (actual, expected) {
        case (.claude, .claude), (.codex, .codex),
             (.opencode, .opencode), (.devin, .devin), (.omp, .omp), (.grok, .grok),
             (.shell, .shell), (.ssh, .ssh), (.vim, .vim),
             (.python, .python), (.node, .node), (.git, .git):
            return true
        default:
            return false
        }
    }
}
