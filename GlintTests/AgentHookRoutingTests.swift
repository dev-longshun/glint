import Darwin
import XCTest
@testable import Glint

final class AgentHookRoutingTests: XCTestCase {
    @MainActor
    private func codexRoutingFixture() throws -> (WorkspaceStore, WorkspaceStore.WorkspacePaneKey, WorkspaceStore.WorkspacePaneKey) {
        var c1 = Workspace.fresh(name: "C1Slim", accentHex: "5E5CE6", symbol: "C")
        var glint = Workspace.fresh(name: "Glint", accentHex: "5E5CE6", symbol: "G")
        let c1Pane = try XCTUnwrap(c1.selectedTab?.focusedPane)
        let glintPane = try XCTUnwrap(glint.selectedTab?.focusedPane)
        c1.panes[c1Pane]?.workingDirectory = "/tmp/C1Slim"
        glint.panes[glintPane]?.workingDirectory = "/tmp/glint"
        let store = WorkspaceStore(activity: PaneActivityStore())
        store.workspaces = [c1, glint]
        let c1Key = WorkspaceStore.WorkspacePaneKey(workspace: c1.id, pane: c1Pane)
        let glintKey = WorkspaceStore.WorkspacePaneKey(workspace: glint.id, pane: glintPane)
        store.paneProcesses[c1Key] = "zsh"
        store.paneProcesses[glintKey] = "codex"
        return (store, c1Key, glintKey)
    }

    @MainActor
    func testCodexDaemonHookRoutesToUniqueActivePaneByEventCwd() throws {
        let (store, c1, glint) = try codexRoutingFixture()
        for hook in ["UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop"] {
            let decoded = try XCTUnwrap(runReporter(
                hook: hook, agent: "codex",
                pane: "\(c1.workspace.uuidString):\(c1.pane.value)",
                stdinJSON: #"{"session_id":"glint-session","cwd":"/tmp/glint"}"#,
                extraEnv: nil, expectSocketTraffic: true
            ))
            store.handleAgentEvent(decoded)
            XCTAssertNil(store.paneAgentState[c1])
            XCTAssertNotNil(store.paneAgentState[glint])
            XCTAssertNil(store.workspaces[0].panes[c1.pane]?.sessionIds["codex"])
            XCTAssertEqual(store.workspaces[1].panes[glint.pane]?.sessionIds["codex"], "glint-session")
        }
        XCTAssertFalse(WorkspaceStore.isBusyStatus(try XCTUnwrap(store.paneAgentState[glint]).status))
    }

    @MainActor
    func testCodexSessionBindingSurvivesToolWorkingDirectoryChange() throws {
        let (store, c1, glint) = try codexRoutingFixture()
        store.workspaces[1].panes[glint.pane]?.sessionIds = ["codex": "glint-session"]
        store.handleAgentEvent([
            "pane": "\(c1.workspace.uuidString):\(c1.pane.value)",
            "agent": "codex", "hook": "PreToolUse", "session": "glint-session", "cwd": "/tmp/elsewhere",
        ])
        XCTAssertNil(store.paneAgentState[c1])
        XCTAssertEqual(store.paneAgentState[glint]?.status, .tool)
    }

    @MainActor
    func testCodexSameCwdAmbiguityDoesNotGuessFromDaemonPaneEnvironment() throws {
        let (store, c1, glint) = try codexRoutingFixture()
        store.paneProcesses[c1] = "codex"
        store.workspaces[0].panes[c1.pane]?.workingDirectory = "/tmp/glint"
        store.handleAgentEvent([
            "pane": "\(c1.workspace.uuidString):\(c1.pane.value)",
            "agent": "codex", "hook": "UserPromptSubmit", "session": "new-session", "cwd": "/tmp/glint",
        ])
        XCTAssertNil(store.paneAgentState[c1])
        XCTAssertNil(store.paneAgentState[glint])
        store.workspaces[1].panes[glint.pane]?.sessionIds = ["codex": "new-session"]
        store.handleAgentEvent([
            "pane": "\(c1.workspace.uuidString):\(c1.pane.value)",
            "agent": "codex", "hook": "UserPromptSubmit", "session": "new-session", "cwd": "/tmp/glint",
        ])
        XCTAssertNil(store.paneAgentState[c1])
        XCTAssertEqual(store.paneAgentState[glint]?.status, .thinking)
    }

    @MainActor
    func testLegacyCodexHookStillWorksInAttachedPane() throws {
        let (store, _, glint) = try codexRoutingFixture()
        store.handleAgentEvent([
            "pane": "\(glint.workspace.uuidString):\(glint.pane.value)",
            "agent": "codex", "hook": "UserPromptSubmit", "session": "glint-session",
        ])
        XCTAssertEqual(store.paneAgentState[glint]?.status, .thinking)
    }

    @MainActor
    func testAddresslessCodexHookRequiresLiveBinding() throws {
        let (store, _, glint) = try codexRoutingFixture()
        let session = "019eed23-2baa-7043-be10-c1254064dbee"
        store.workspaces[1].panes[glint.pane]?.sessionIds = ["codex": session]
        store.handleAgentEvent([
            "pane": "", "agent": "codex", "hook": "UserPromptSubmit",
            "session": session, "cwd": "/tmp/glint",
        ])
        XCTAssertNil(store.paneAgentState[glint])
    }

    @MainActor
    func testNoDaemonCodexHookTrustsAddressedPaneInSharedCwd() throws {
        let (store, c1, glint) = try codexRoutingFixture()
        store.paneProcesses[c1] = "codex"
        store.workspaces[0].panes[c1.pane]?.workingDirectory = "/tmp/glint"
        // Fork: `--no-daemon` runs hooks in-process, so the pane env is the
        // CLI's own and a same-cwd tie must not drop the unbound session.
        store.workspaces[0].panes[c1.pane]?.launchFlags = ["codex": ["--no-daemon"]]
        store.handleAgentEvent([
            "pane": "\(c1.workspace.uuidString):\(c1.pane.value)",
            "agent": "codex", "hook": "UserPromptSubmit", "session": "new-session", "cwd": "/tmp/glint",
        ])
        XCTAssertEqual(store.paneAgentState[c1]?.status, .thinking)
        XCTAssertNil(store.paneAgentState[glint])
        XCTAssertEqual(store.workspaces[0].panes[c1.pane]?.sessionIds["codex"], "new-session")
        XCTAssertNil(store.workspaces[1].panes[glint.pane]?.sessionIds["codex"])
    }

    @MainActor
    func testReturningToShellClearsBusyStateButKeepsCompletionAttention() throws {
        let (store, c1, _) = try codexRoutingFixture()
        for status in [PaneAgentStatus.idle, .thinking, .tool, .compacting, .needsPermission] {
            store.paneAgentState[c1] = PaneAgentState(kind: .codex, status: status, detail: nil, updatedAt: Date())
            store.reconcileAgentState(key: c1, processName: "zsh")
            XCTAssertNil(store.paneAgentState[c1], "\(status) must not outlive its CLI")
        }
        for status in [PaneAgentStatus.justCompleted, .failed, .needsReply] {
            store.paneAgentState[c1] = PaneAgentState(kind: .codex, status: status, detail: nil, updatedAt: Date())
            store.reconcileAgentState(key: c1, processName: "zsh")
            XCTAssertEqual(store.paneAgentState[c1]?.status, status)
        }
        store.paneAgentState[c1] = PaneAgentState(kind: .codex, status: .thinking, detail: nil, updatedAt: Date())
        store.reconcileAgentState(key: c1, processName: "python3")
        XCTAssertEqual(store.paneAgentState[c1]?.status, .thinking)
    }

    @MainActor
    func testDetachedCodexHooksDoNotMarkShellPaneThinkingOrReplaceSession() throws {
        var workspace = Workspace.fresh(name: "C1Slim", accentHex: "5E5CE6", symbol: "C")
        let pane = try XCTUnwrap(workspace.selectedTab?.focusedPane)
        workspace.panes[pane]?.workingDirectory = "/tmp/C1Slim"
        workspace.panes[pane]?.sessionIds = ["codex": "c1-session"]
        let store = WorkspaceStore(activity: PaneActivityStore())
        store.workspaces = [workspace]
        let key = WorkspaceStore.WorkspacePaneKey(workspace: workspace.id, pane: pane)
        store.paneProcesses[key] = "zsh"

        // A shared Codex daemon keeps the environment of the terminal that
        // started it, even when another client starts a different session.
        for hook in ["UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop"] {
            store.handleAgentEvent([
                "pane": "\(workspace.id.uuidString):\(pane.value)",
                "agent": "codex", "hook": hook, "session": "glint-session",
            ])
            XCTAssertNil(store.paneAgentState[key], "\(hook) must not target a detached shell pane")
            XCTAssertEqual(store.workspaces[0].panes[pane]?.sessionIds["codex"], "c1-session")
            XCTAssertNil(store.agentSummary(for: store.workspaces[0]))
        }
    }

    func testLegacyCanonicalRebindCannotStrandActiveBridge() throws {
        let root = URL(fileURLWithPath: "/tmp/gb-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let activePath = AgentBridge.processSocketPath(in: root, processID: 101)
        let activeFD = AgentBridge.createListeningSocket(at: activePath)
        XCTAssertGreaterThanOrEqual(activeFD, 0)
        guard activeFD >= 0 else { return }
        defer { close(activeFD) }

        // Simulate a legacy/same-bundle Glint that still unlinks and rebinds the
        // old stable name while this process remains alive.
        let canonical = root.appendingPathComponent("agent-debug.sock").path
        unlink(canonical)
        let replacementFD = AgentBridge.createListeningSocket(at: canonical)
        XCTAssertGreaterThanOrEqual(replacementFD, 0)
        guard replacementFD >= 0 else { return }
        defer { close(replacementFD) }

        let clientFD = try connectUnixSocket(at: activePath)
        defer { close(clientFD) }
        let flags = fcntl(activeFD, F_GETFL)
        XCTAssertGreaterThanOrEqual(flags, 0)
        XCTAssertEqual(fcntl(activeFD, F_SETFL, flags | O_NONBLOCK), 0)
        let acceptedFD = accept(activeFD, nil, nil)
        if acceptedFD >= 0 { close(acceptedFD) }
        XCTAssertGreaterThanOrEqual(
            acceptedFD,
            0,
            "rebinding the legacy canonical path must not strand the active bridge"
        )
    }

    func testListeningSocketIsCloseOnExec() throws {
        let root = URL(fileURLWithPath: "/tmp/gb-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let path = AgentBridge.processSocketPath(in: root, processID: 101)
        let listenerFD = AgentBridge.createListeningSocket(at: path)
        XCTAssertGreaterThanOrEqual(listenerFD, 0)
        guard listenerFD >= 0 else { return }
        defer { close(listenerFD) }

        let descriptorFlags = fcntl(listenerFD, F_GETFD)
        XCTAssertGreaterThanOrEqual(descriptorFlags, 0)
        XCTAssertNotEqual(descriptorFlags & FD_CLOEXEC, 0)
    }

    /// Regression: a bind that fails at launch (EMFILE under launchd's
    /// 256-fd soft limit) must not leave the bridge dead — panes already
    /// carry the path, so the bridge keeps retrying that same path.
    func testBridgeRetriesSamePathAfterFailedBind() throws {
        let root = URL(fileURLWithPath: "/tmp/gb-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        var attempts: [String] = []
        let bridge = AgentBridge(runDirectory: root, retryDelay: 0.05, maxRetries: 5) { path in
            attempts.append(path)
            if attempts.count < 3 { errno = EMFILE; return -1 }
            return AgentBridge.createListeningSocket(at: path)
        }
        defer { bridge.stop() }

        bridge.start()
        let advertised = bridge.socketPath
        XCTAssertFalse(advertised.isEmpty, "path is published before the first bind succeeds")
        XCTAssertFalse(bridge.isListening)

        let deadline = Date().addingTimeInterval(3)
        while !bridge.isListening && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertTrue(bridge.isListening)
        XCTAssertEqual(attempts.count, 3)
        XCTAssertEqual(Set(attempts), [advertised])
        let client = try connectUnixSocket(at: advertised)
        close(client)
    }

    func testBridgeStopsRetryingAfterLimit() throws {
        let root = URL(fileURLWithPath: "/tmp/gb-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        var attempts = 0
        let bridge = AgentBridge(runDirectory: root, retryDelay: 0.01, maxRetries: 2) { _ in
            attempts += 1
            return -1
        }
        bridge.start()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertFalse(bridge.isListening)
        XCTAssertEqual(attempts, 3, "one initial attempt plus maxRetries")
    }

    func testEachBridgeUsesProcessScopedSocketPath() throws {
        let root = URL(fileURLWithPath: "/tmp/gb-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let first = AgentBridge.processSocketPath(in: root, processID: 101)
        let second = AgentBridge.processSocketPath(in: root, processID: 202)

        XCTAssertNotEqual(first, second)
        XCTAssertTrue(first.hasSuffix("-101.sock"))
        XCTAssertTrue(second.hasSuffix("-202.sock"))
    }

    func testAttentionRankDoesNotLetThinkingHideCompletedSibling() {
        XCTAssertEqual(
            PaneAgentStatus.bestAttentionRank(in: [.thinking, .justCompleted]),
            PaneAgentStatus.justCompleted.attentionRank
        )
    }

    func testDirectPaneEnvelopeDecodes() throws {
        let line = try XCTUnwrap(
            #"{"pane":"12345678-1234-1234-1234-123456789ABC:7","hook":"Stop","agent":"claude"}"#
                .data(using: .utf8)
        )

        XCTAssertEqual(AgentBridge.decodeHookLine(line), [
            "pane": "12345678-1234-1234-1234-123456789ABC:7",
            "hook": "Stop",
            "agent": "claude",
        ])
    }

    func testEnvelopeWithSessionB64DecodesSession() throws {
        let session = Data("019eed23-2baa-7043-be10-c1254064dbee".utf8).base64EncodedString()
        let line = try JSONSerialization.data(withJSONObject: [
            "pane": "12345678-1234-1234-1234-123456789ABC:7",
            "hook": "UserPromptSubmit",
            "agent": "codex",
            "session_b64": session,
        ])

        XCTAssertEqual(AgentBridge.decodeHookLine(line), [
            "pane": "12345678-1234-1234-1234-123456789ABC:7",
            "hook": "UserPromptSubmit",
            "agent": "codex",
            "session": "019eed23-2baa-7043-be10-c1254064dbee",
        ])
    }

    func testEnvelopeWithoutPaneIsRejected() throws {
        let line = try XCTUnwrap(#"{"hook":"Stop","agent":"codex"}"#.data(using: .utf8))
        XCTAssertNil(AgentBridge.decodeHookLine(line))
    }

    func testCodexReporterSendsSessionWhenDaemonHasNoPaneEnvironment() throws {
        let decoded = try XCTUnwrap(runReporter(
            hook: "UserPromptSubmit", agent: "codex", pane: "",
            stdinJSON: #"{"session_id":"019eed23-2baa-7043-be10-c1254064dbee"}"#,
            extraEnv: ["GLINT_AGENT_SOCK": ""], expectSocketTraffic: true
        ))
        XCTAssertEqual(decoded, [
            "pane": "", "hook": "UserPromptSubmit", "agent": "codex",
            "session": "019eed23-2baa-7043-be10-c1254064dbee",
        ])
    }

    func testReporterScriptParses() throws {
        let body = AgentHookInstaller.scriptBody
        XCTAssertTrue(body.contains("plutil -extract session_id"))
        // Grok's hook payload uses camelCase sessionId; also GROK_SESSION_ID env.
        XCTAssertTrue(body.contains("plutil -extract sessionId"))
        XCTAssertTrue(body.contains("GROK_SESSION_ID"))
        // Dual-hook suppression: Claude-compat entry under Grok must no-op.
        XCTAssertTrue(body.contains("[ \"$AGENT\" != \"grok\" ]"))
        // ask_user_question / exit_plan_mode → NeedsReply for agent=grok.
        XCTAssertTrue(body.contains("ask_user_question"))
        XCTAssertTrue(body.contains("exit_plan_mode"))
        XCTAssertTrue(body.contains("NeedsReply"))
        XCTAssertFalse(body.contains("agent-debug.sock"),
                       "broadcast fallback should be gone after the direct-route revert")

        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("glint-reporter-\(UUID().uuidString)")
        try body.write(to: temp, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: temp) }

        let check = Process()
        check.executableURL = URL(fileURLWithPath: "/bin/sh")
        check.arguments = ["-n", temp.path]
        try check.run()
        check.waitUntilExit()
        XCTAssertEqual(check.terminationStatus, 0)
    }

    /// End-to-end: the reporter inherits PANE+SOCK from env (the only path
    /// supported now that codex and claude share the direct route) and emits
    /// a pane-addressed envelope carrying the extracted session_id.
    func testReporterForwardsPaneAddressedEnvelopeOverUnixSocket() throws {
        // Unix-domain socket paths are capped at 104 bytes on Darwin; XCTest's
        // default temporary directory is already too deep.
        let root = URL(fileURLWithPath: "/tmp/gr-\(UUID().uuidString)", isDirectory: true)
        let socket = root.appendingPathComponent("agent.sock")
        let script = root.appendingPathComponent("glint-report.sh")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try AgentHookInstaller.scriptBody.write(to: script, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: root) }

        let listenerOutput = Pipe()
        let listener = Process()
        listener.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
        listener.arguments = ["-lU", socket.path]
        listener.standardOutput = listenerOutput
        try listener.run()
        defer { if listener.isRunning { listener.terminate() } }
        let socketDeadline = Date().addingTimeInterval(1)
        while !FileManager.default.fileExists(atPath: socket.path), Date() < socketDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: socket.path))

        let reporter = Process()
        reporter.executableURL = URL(fileURLWithPath: "/bin/sh")
        reporter.arguments = [script.path, "PermissionRequest", "codex"]
        var environment = ProcessInfo.processInfo.environment
        environment["GLINT_PANE_ID"] = "12345678-1234-1234-1234-123456789ABC:7"
        environment["GLINT_AGENT_SOCK"] = socket.path
        reporter.environment = environment
        let input = Pipe()
        reporter.standardInput = input
        try reporter.run()
        input.fileHandleForWriting.write(
            Data(#"{"session_id":"session-123","turn_id":"turn-123","transcript_path":"/tmp/codex.jsonl","cwd":"/tmp/repo"}"#.utf8)
        )
        try input.fileHandleForWriting.close()
        reporter.waitUntilExit()
        XCTAssertEqual(reporter.terminationStatus, 0)

        let deadline = Date().addingTimeInterval(3)
        while listener.isRunning && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertFalse(listener.isRunning, "reporter did not connect to the Unix socket")
        let line = listenerOutput.fileHandleForReading.readDataToEndOfFile()
        XCTAssertEqual(AgentBridge.decodeHookLine(line), [
            "pane": "12345678-1234-1234-1234-123456789ABC:7",
            "hook": "PermissionRequest",
            "agent": "codex",
            "session": "session-123",
            "turn": "turn-123",
            "transcript": "/tmp/codex.jsonl",
            "cwd": "/tmp/repo",
        ])
    }

    /// Grok's ask_user_question blocks waiting for the user — the shared
    /// reporter remaps PreToolUse + toolName=ask_user_question → NeedsReply
    /// and accepts camelCase sessionId from Grok's hook payload.
    func testReporterRemapsGrokAskUserQuestionToNeedsReply() throws {
        let decoded = try runReporter(
            hook: "PreToolUse",
            agent: "grok",
            pane: "12345678-1234-1234-1234-123456789ABC:9",
            stdinJSON: #"{"sessionId":"019f6966-b5a8-77f0-89a4-109ba759b539","toolName":"ask_user_question","cwd":"/tmp/repo"}"#,
            extraEnv: nil,
            expectSocketTraffic: true
        )
        XCTAssertEqual(decoded, [
            "pane": "12345678-1234-1234-1234-123456789ABC:9",
            "hook": "NeedsReply",
            "agent": "grok",
            "session": "019f6966-b5a8-77f0-89a4-109ba759b539",
        ])
    }

    /// Plan approval via exit_plan_mode is the same "blocked on user" surface.
    func testReporterRemapsGrokExitPlanModeToNeedsReply() throws {
        let decoded = try runReporter(
            hook: "PreToolUse",
            agent: "grok",
            pane: "12345678-1234-1234-1234-123456789ABC:a",
            stdinJSON: #"{"sessionId":"sess-plan-1","toolName":"exit_plan_mode"}"#,
            extraEnv: nil,
            expectSocketTraffic: true
        )
        XCTAssertEqual(decoded?["hook"] as? String, "NeedsReply")
        XCTAssertEqual(decoded?["agent"] as? String, "grok")
        XCTAssertEqual(decoded?["session"] as? String, "sess-plan-1")
    }

    /// Fork: a Claude question reads as "waiting for you", not a running tool.
    func testReporterRemapsClaudeQuestionToolsToNeedsReply() throws {
        for tool in ["AskUserQuestion", "ExitPlanMode"] {
            let decoded = try runReporter(
                hook: "PreToolUse",
                agent: "claude",
                pane: "12345678-1234-1234-1234-123456789ABC:b",
                stdinJSON: #"{"session_id":"sess-ask","tool_name":"\#(tool)"}"#,
                extraEnv: nil,
                expectSocketTraffic: true
            )
            XCTAssertEqual(decoded?["hook"] as? String, "NeedsReply", tool)
        }
    }

    /// Payloads as captured from Claude Code 2.1.319: a suggestion fork's
    /// denied tool call fires PreToolUse after Stop and nothing after it.
    func testReporterDropsToolEventsFromClaudeInternalForks() throws {
        for (hook, tool) in [("PreToolUse", "mcp__flexnote__list_notes"),
                             ("PostToolUse", "Read"),
                             ("PreToolUse", "AskUserQuestion")] {
            try runReporter(
                hook: hook,
                agent: "claude",
                pane: "12345678-1234-1234-1234-123456789ABC:5",
                stdinJSON: #"{"session_id":"s","agent_id":"a2d9114b","tool_name":"\#(tool)"}"#,
                extraEnv: nil,
                expectSocketTraffic: false
            )
        }
    }

    func testReporterKeepsToolEventsFromRealSubagents() throws {
        let decoded = try runReporter(
            hook: "PreToolUse",
            agent: "claude",
            pane: "12345678-1234-1234-1234-123456789ABC:5",
            stdinJSON: #"{"session_id":"s","agent_id":"a0d164d3","agent_type":"Explore","tool_name":"Read"}"#,
            extraEnv: nil,
            expectSocketTraffic: true
        )
        XCTAssertEqual(decoded?["hook"], "PreToolUse")
    }

    func testReporterKeepsMainAgentToolEvents() throws {
        let decoded = try runReporter(
            hook: "PreToolUse",
            agent: "claude",
            pane: "12345678-1234-1234-1234-123456789ABC:5",
            stdinJSON: #"{"session_id":"s","tool_name":"Read"}"#,
            extraEnv: nil,
            expectSocketTraffic: true
        )
        XCTAssertEqual(decoded?["hook"], "PreToolUse")
    }

    func testReporterMapsAgyToolAndTurnEvents() throws {
        let pane = "\(UUID().uuidString):0"
        for (hook, field, expected) in [
            ("PreInvocation", #""invocationNum":0"#, "UserPromptSubmit"),
            ("PreInvocation", #""invocationNum":1"#, "PreInvocation"),
            ("PreToolUse", #""toolCall":{"name":"ask_question"}"#, "NeedsReply"),
            ("PostToolUse", #""toolCall":{"name":"ask_question"}"#, "PostToolUse"),
            ("PreToolUse", #""toolCall":{"name":"run_command"}"#, "PreToolUse"),
            ("Stop", #""terminationReason":"ERROR""#, "StopFailure"),
            ("Stop", #""terminationReason":"NO_TOOL_CALL""#, "Stop")
        ] {
            let decoded = try runReporter(
                hook: hook, agent: "agy", pane: pane,
                stdinJSON: #"{"conversationId":"agy-session",\#(field)}"#,
                extraEnv: nil, expectSocketTraffic: true
            )
            XCTAssertEqual(decoded, ["agent": "agy", "pane": pane, "session": "agy-session", "hook": expected])
        }
    }

    func testReporterRemapsCodexRequestUserInputToNeedsReply() throws {
        let decoded = try runReporter(
            hook: "PreToolUse",
            agent: "codex",
            pane: "12345678-1234-1234-1234-123456789ABC:c",
            stdinJSON: #"{"session_id":"sess-ask","tool_name":"request_user_input"}"#,
            extraEnv: nil,
            expectSocketTraffic: true
        )
        XCTAssertEqual(decoded?["hook"] as? String, "NeedsReply")
    }

    func testReporterLeavesOrdinaryClaudeToolsAsPreToolUse() throws {
        let decoded = try runReporter(
            hook: "PreToolUse",
            agent: "claude",
            pane: "12345678-1234-1234-1234-123456789ABC:d",
            stdinJSON: #"{"session_id":"sess-ask","tool_name":"Bash"}"#,
            extraEnv: nil,
            expectSocketTraffic: true
        )
        XCTAssertEqual(decoded?["hook"] as? String, "PreToolUse")
    }

    /// When the payload lacks session fields, GROK_SESSION_ID still captures id.
    func testReporterFallsBackToGrokSessionIdEnv() throws {
        let decoded = try runReporter(
            hook: "UserPromptSubmit",
            agent: "grok",
            pane: "12345678-1234-1234-1234-123456789ABC:b",
            stdinJSON: #"{"cwd":"/tmp/repo"}"#,
            extraEnv: ["GROK_SESSION_ID": "from-env-session-id"],
            expectSocketTraffic: true
        )
        XCTAssertEqual(decoded?["hook"] as? String, "UserPromptSubmit")
        XCTAssertEqual(decoded?["agent"] as? String, "grok")
        XCTAssertEqual(decoded?["session"] as? String, "from-env-session-id")
    }

    /// Claude-compat dual-fire under Grok must not reach Glint — otherwise
    /// agent=claude + PreToolUse overwrites NeedsReply from the Grok entry.
    func testReporterSkipsClaudeEntryWhenGrokSessionIdPresent() throws {
        let decoded = try runReporter(
            hook: "PreToolUse",
            agent: "claude",
            pane: "12345678-1234-1234-1234-123456789ABC:c",
            stdinJSON: #"{"sessionId":"should-not-matter","toolName":"ask_user_question"}"#,
            extraEnv: ["GROK_SESSION_ID": "active-grok-session"],
            expectSocketTraffic: false
        )
        XCTAssertNil(decoded, "Claude-compat report under Grok must be suppressed")
    }

    /// Ordinary Claude sessions (no GROK_SESSION_ID) still report normally.
    func testReporterStillForwardsClaudeWithoutGrokSessionId() throws {
        let decoded = try runReporter(
            hook: "UserPromptSubmit",
            agent: "claude",
            pane: "12345678-1234-1234-1234-123456789ABC:d",
            stdinJSON: #"{"session_id":"claude-sess-1"}"#,
            extraEnv: nil,
            expectSocketTraffic: true
        )
        XCTAssertEqual(decoded, [
            "pane": "12345678-1234-1234-1234-123456789ABC:d",
            "hook": "UserPromptSubmit",
            "agent": "claude",
            "session": "claude-sess-1",
        ])
    }

    private func connectUnixSocket(at path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        guard fd >= 0 else { return fd }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        path.withCString { source in
            withUnsafeMutableBytes(of: &address.sun_path) { destination in
                _ = strlcpy(
                    destination.baseAddress!.assumingMemoryBound(to: CChar.self),
                    source,
                    destination.count
                )
            }
        }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if result != 0 {
            close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return fd
    }

    /// Shared helper: spin up a Unix-domain listener, run the reporter once,
    /// return the decoded envelope (or nil when nothing was sent).
    @discardableResult
    /// Fork (Telegram remote confirm): Claude's Stop forwards its final
    /// message so Glint can push it to the user's phone.
    func testReporterForwardsClaudeStopMessage() throws {
        let message = "方案如下：\n1. 改 \"A\"\n2. 100% 完成 $HOME `x`\n\n回「执行」我就开始。"
        let payload = try JSONSerialization.data(withJSONObject: [
            "session_id": "claude-session",
            "last_assistant_message": message,
            "stop_hook_active": false,
        ])
        let decoded = try runReporter(
            hook: "Stop",
            agent: "claude",
            pane: "12345678-1234-1234-1234-123456789ABC:3",
            stdinJSON: String(decoding: payload, as: UTF8.self),
            extraEnv: nil,
            expectSocketTraffic: true
        )
        XCTAssertEqual(decoded?["hook"], "Stop")
        XCTAssertEqual(decoded?["session"], "claude-session")
        XCTAssertEqual(decoded?["message"], message)
    }

    /// Only the tail travels: the question sits at the end, and the socket
    /// line stays small. The cut lands mid-character on purpose.
    func testReporterKeepsTailOfLongClaudeStopMessage() throws {
        let message = String(repeating: "前", count: 10_000) + "END"
        let payload = try JSONSerialization.data(withJSONObject: ["last_assistant_message": message])
        let decoded = try runReporter(
            hook: "Stop",
            agent: "claude",
            pane: "12345678-1234-1234-1234-123456789ABC:4",
            stdinJSON: String(decoding: payload, as: UTF8.self),
            extraEnv: nil,
            expectSocketTraffic: true
        )
        let forwarded = try XCTUnwrap(decoded?["message"])
        XCTAssertTrue(forwarded.hasSuffix("前前END"))
        XCTAssertLessThanOrEqual(forwarded.utf8.count, 16_384)
        XCTAssertGreaterThan(forwarded.utf8.count, 16_000)
        XCTAssertFalse(forwarded.contains("\u{FFFD}"))
    }

    func testReporterOmitsMessageOutsideClaudeStop() throws {
        let decoded = try runReporter(
            hook: "UserPromptSubmit",
            agent: "claude",
            pane: "12345678-1234-1234-1234-123456789ABC:5",
            stdinJSON: #"{"session_id":"s","last_assistant_message":"hi"}"#,
            extraEnv: nil,
            expectSocketTraffic: true
        )
        XCTAssertNil(decoded?["message"])
    }

    func testUTF8TailDropsOrphanedContinuationBytes() {
        let full = Data("前后".utf8)            // e5 89 8d e5 90 8e
        XCTAssertEqual(AgentBridge.utf8DroppingLeadingPartial(full.dropFirst(1)), "后")
        XCTAssertEqual(AgentBridge.utf8DroppingLeadingPartial(full.dropFirst(2)), "后")
        XCTAssertEqual(AgentBridge.utf8DroppingLeadingPartial(full), "前后")
        let emoji = Data("😀a".utf8)            // f0 9f 98 80 61
        XCTAssertEqual(AgentBridge.utf8DroppingLeadingPartial(emoji.dropFirst(1)), "a")
    }

    private func runReporter(
        hook: String,
        agent: String,
        pane: String,
        stdinJSON: String,
        extraEnv: [String: String]?,
        expectSocketTraffic: Bool
    ) throws -> [String: String]? {
        let root = URL(fileURLWithPath: "/tmp/gr-\(UUID().uuidString)", isDirectory: true)
        let script = root.appendingPathComponent("glint-report.sh")
        let run = root.appendingPathComponent(".glint/run", isDirectory: true)
        let socket = run.appendingPathComponent("agent-\(getpid()).sock")
        try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true)
        try AgentHookInstaller.scriptBody.write(to: script, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: root) }

        let listenerOutput = Pipe()
        let listener = Process()
        listener.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
        listener.arguments = ["-lU", socket.path]
        listener.standardOutput = listenerOutput
        try listener.run()
        defer { if listener.isRunning { listener.terminate() } }
        let socketDeadline = Date().addingTimeInterval(1)
        while !FileManager.default.fileExists(atPath: socket.path), Date() < socketDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: socket.path))

        let reporter = Process()
        reporter.executableURL = URL(fileURLWithPath: "/bin/sh")
        reporter.arguments = [script.path, hook, agent]
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = root.path
        environment["GLINT_PANE_ID"] = pane
        environment["GLINT_AGENT_SOCK"] = socket.path
        environment.removeValue(forKey: "GLINT_PANE_FILE")
        // Clear any ambient GROK_SESSION_ID from the test runner's env so
        // Claude-path tests don't inherit a real Grok session.
        environment.removeValue(forKey: "GROK_SESSION_ID")
        if let extraEnv {
            for (k, v) in extraEnv { environment[k] = v }
        }
        reporter.environment = environment
        let input = Pipe()
        reporter.standardInput = input
        try reporter.run()
        input.fileHandleForWriting.write(Data(stdinJSON.utf8))
        try input.fileHandleForWriting.close()
        reporter.waitUntilExit()
        XCTAssertEqual(reporter.terminationStatus, 0)

        if expectSocketTraffic {
            let deadline = Date().addingTimeInterval(3)
            while listener.isRunning && Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            }
            XCTAssertFalse(listener.isRunning, "reporter did not connect to the Unix socket")
            let line = listenerOutput.fileHandleForReading.readDataToEndOfFile()
            return AgentBridge.decodeHookLine(line)
        } else {
            // Suppression path: no connect. Don't wait for nc -l to exit —
            // kill after a brief grace period and assert empty output.
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            if listener.isRunning { listener.terminate() }
            let line = listenerOutput.fileHandleForReading.readDataToEndOfFile()
            XCTAssertTrue(line.isEmpty, "expected no socket traffic, got: \(String(data: line, encoding: .utf8) ?? "<bin>")")
            return nil
        }
    }

    func testCodexApprovalReviewerComesFromMatchingTurnContext() throws {
        let transcript = FileManager.default.temporaryDirectory
            .appendingPathComponent("codex-rollout-\(UUID().uuidString).jsonl")
        let fixture = """
        {"type":"turn_context","payload":{"turn_id":"turn-user","approvals_reviewer":"user"}}
        {"type":"turn_context","payload":{"turn_id":"turn-auto","approvals_reviewer":"auto_review"}}
        """
        try fixture.write(to: transcript, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: transcript) }

        XCTAssertEqual(
            AgentBridge.codexApprovalReviewer(
                transcriptPath: transcript.path,
                turnID: "turn-auto"
            ),
            "auto_review"
        )
        XCTAssertEqual(
            AgentBridge.codexApprovalReviewer(
                transcriptPath: transcript.path,
                turnID: "turn-user"
            ),
            "user"
        )
        XCTAssertNil(
            AgentBridge.codexApprovalReviewer(
                transcriptPath: transcript.path,
                turnID: "turn-missing"
            )
        )
    }

    /// The tail window must drop turn_context lines older than `maxTailBytes`,
    /// including a matching one, so a multi-MB session can't stall routing. A
    /// tiny window keeps the fixture cheap while still exercising the
    /// partial-first-line drop the production 8 MB cap relies on.
    func testCodexApprovalReviewerIgnoresTurnContextBeyondTailWindow() throws {
        let transcript = FileManager.default.temporaryDirectory
            .appendingPathComponent("codex-tail-\(UUID().uuidString).jsonl")
        let decoy = #"{"type":"turn_context","payload":{"turn_id":"turn-x","approvals_reviewer":"user"}}"#
        let live = #"{"type":"turn_context","payload":{"turn_id":"turn-x","approvals_reviewer":"auto_review"}}"#
        // One long newline-free line pushes the decoy out of the window; the
        // read offset lands inside it, so this also covers the
        // drop-up-to-first-newline branch.
        let filler = String(repeating: "x", count: 512)
        let window: UInt64 = 128

        // Decoy sits beyond the window → only the tail `live` line is visible,
        // so we resolve auto_review rather than the head's user.
        try "\(decoy)\n\(filler)\n\(live)\n".write(to: transcript, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: transcript) }
        XCTAssertEqual(
            AgentBridge.codexApprovalReviewer(
                transcriptPath: transcript.path,
                turnID: "turn-x",
                maxTailBytes: window
            ),
            "auto_review"
        )

        // With no match in the tail, the head decoy must not be seen — a
        // broken window would return "user" here.
        try "\(decoy)\n\(filler)\n".write(to: transcript, atomically: true, encoding: .utf8)
        XCTAssertNil(
            AgentBridge.codexApprovalReviewer(
                transcriptPath: transcript.path,
                turnID: "turn-x",
                maxTailBytes: window
            )
        )
    }

    @MainActor
    func testCodexAutoReviewPermissionRequestDoesNotWaitForUser() {
        XCTAssertEqual(
            WorkspaceStore.permissionRequestStatus(
                kind: .codex,
                approvalsReviewer: "auto_review"
            ),
            .thinking
        )
        // Any reviewer other than auto_review (incl. future/unknown values)
        // still surfaces as needs-permission: a false alert is safe, silently
        // suppressing a real prompt is not.
        XCTAssertEqual(
            WorkspaceStore.permissionRequestStatus(
                kind: .codex,
                approvalsReviewer: "some_future_reviewer"
            ),
            .needsPermission
        )
        XCTAssertEqual(
            WorkspaceStore.permissionRequestStatus(kind: .codex, approvalsReviewer: "user"),
            .needsPermission
        )
        XCTAssertEqual(
            WorkspaceStore.permissionRequestStatus(kind: .codex, approvalsReviewer: nil),
            .needsPermission
        )
        XCTAssertEqual(
            WorkspaceStore.permissionRequestStatus(
                kind: .claude,
                approvalsReviewer: "auto_review"
            ),
            .needsPermission
        )
    }

    /// Without PANE/SOCK the reporter must still exit 0 and drain stdin —
    /// blocking the agent on a missing bridge would freeze the CLI.
    func testReporterExitsCleanlyWhenPaneEnvIsMissing() throws {
        let root = URL(fileURLWithPath: "/tmp/grm-\(UUID().uuidString)", isDirectory: true)
        let script = root.appendingPathComponent("glint-report.sh")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try AgentHookInstaller.scriptBody.write(to: script, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: root) }

        let reporter = Process()
        reporter.executableURL = URL(fileURLWithPath: "/bin/sh")
        reporter.arguments = [script.path, "PreToolUse", "codex"]
        var environment = ProcessInfo.processInfo.environment
        environment.removeValue(forKey: "GLINT_PANE_ID")
        environment.removeValue(forKey: "GLINT_AGENT_SOCK")
        reporter.environment = environment
        let input = Pipe()
        reporter.standardInput = input
        try reporter.run()
        input.fileHandleForWriting.write(Data(#"{"session_id":"s"}"#.utf8))
        try input.fileHandleForWriting.close()
        reporter.waitUntilExit()
        XCTAssertEqual(reporter.terminationStatus, 0)
    }
}
