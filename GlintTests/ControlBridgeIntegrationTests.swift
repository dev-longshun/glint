import Darwin
import GhosttyKit
import XCTest
@testable import Glint

/// Uses a private control directory, the real server and the bundled CLI.
/// Never opens the user's control socket or changes their control preference.
@MainActor
final class ControlBridgeIntegrationTests: XCTestCase {
    private struct CLIResult {
        let status: Int32
        let output: String
        let error: String
    }

    private func cli(_ arguments: [String]) async throws -> CLIResult {
        let executable = ControlCLIIntegration.executableURL
        return try await Task.detached {
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            let output = Pipe(), error = Pipe()
            process.standardOutput = output
            process.standardError = error
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            let diagnostics = error.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return CLIResult(status: process.terminationStatus,
                             output: String(decoding: data, as: UTF8.self),
                             error: String(decoding: diagnostics, as: UTF8.self))
        }.value
    }

    private func directory() throws -> URL {
        let root = URL(fileURLWithPath: "/tmp/gc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private nonisolated static func connect(_ path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        path.withCString { source in
            withUnsafeMutableBytes(of: &address.sun_path) { buffer in
                _ = strlcpy(buffer.baseAddress!.assumingMemoryBound(to: CChar.self), source, buffer.count)
            }
        }
        let rc = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard rc == 0 else { close(fd); throw POSIXError(.ECONNREFUSED) }
        return fd
    }

    private nonisolated static func exchange(_ fd: Int32, _ object: [String: Any]) throws -> [String: Any] {
        var data = try JSONSerialization.data(withJSONObject: object)
        data.append(0x0A)
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let n = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                guard n > 0 else { throw POSIXError(.EIO) }
                offset += n
            }
        }
        var response = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.read(fd, &buffer, buffer.count)
            guard n > 0 else { throw POSIXError(.EIO) }
            response.append(buffer, count: n)
            if let newline = response.firstIndex(of: 0x0A) {
                return try XCTUnwrap(JSONSerialization.jsonObject(with: response.prefix(upTo: newline)) as? [String: Any])
            }
        }
    }

    func testCLIReadsAndWritesRealBackgroundTerminal() async throws {
        let root = try directory()
        let store = WorkspaceStore(activity: PaneActivityStore())
        let local = Workspace.fresh(name: "Local", accentHex: "5E5CE6", symbol: "L")
        let target = Workspace.fresh(name: "CLI", accentHex: "5E5CE6", symbol: "C")
        store.workspaces = [local, target]
        store.selectedWorkspaceID = local.id
        let pane = try XCTUnwrap(target.selectedTab?.focusedPane)
        let handle = "\(target.id.uuidString):\(pane.value)"
        let bridge = ControlBridge(runDirectory: root, isEnabled: { true })
        bridge.start()
        defer { bridge.stop() }
        XCTAssertTrue(bridge.isRunning)
        let prefix = ["--socket", bridge.socketPath]
        let listed = try await cli(prefix + ["panes", "list"])
        XCTAssertEqual(listed.status, 0, listed.error)
        XCTAssertTrue(listed.output.contains(handle))
        let firstRead = try await cli(prefix + ["pane", "read", handle])
        XCTAssertEqual(firstRead.status, 0, firstRead.error)
        XCTAssertEqual(store.selectedWorkspaceID, local.id)
        let view = store.surfaceView(workspaceID: target.id, paneID: pane, cwd: "/tmp")
        let surface = try XCTUnwrap(view.surface)
        let marker = "\u{1b}[2J\u{1b}[HCLI 你好😀\r\n"
        marker.withCString { ghostty_surface_process_output(surface, $0, UInt(marker.utf8.count)) }
        let read = try await cli(prefix + ["pane", "read", handle])
        XCTAssertEqual(read.status, 0, read.error)
        XCTAssertTrue(read.output.contains("CLI 你好😀"), read.output)
        let sent = try await cli(prefix + ["pane", "send", handle, "--text", "CLI-input-你好"])
        XCTAssertEqual(sent.status, 0, sent.error)
        let key = try await cli(prefix + ["pane", "key", handle, "left"])
        XCTAssertEqual(key.status, 0, key.error)
        XCTAssertEqual(store.selectedWorkspaceID, local.id)
        XCTAssertTrue(store.isWorkspaceRemotelyControlled(target.id))
        let focused = try await cli(prefix + ["pane", "focus", handle])
        XCTAssertEqual(focused.status, 0, focused.error)
        XCTAssertEqual(store.selectedWorkspaceID, target.id)
    }

    /// Fork: `glint map` / `glint todo` through the real CLI and socket.
    func testCLIReadsTheMapAndAddsAStage() async throws {
        let root = try directory()
        let repo = root.appendingPathComponent("repo", isDirectory: true)
        let projects = root.appendingPathComponent("projects", isDirectory: true)
        let backlog = root.appendingPathComponent("backlog", isDirectory: true)
        for folder in [repo, projects, backlog] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try "---\nname: 示例\ndirs:\n  - \(repo.path)\n---\n- 词汇\n  - 生词本：收词 [已有]\n"
            .write(to: projects.appendingPathComponent("demo.md"), atomically: true, encoding: .utf8)
        let promptFile = root.appendingPathComponent("prompt.md")
        try "做拼写练习页".write(to: promptFile, atomically: true, encoding: .utf8)
        let store = WorkspaceStore(activity: PaneActivityStore())
        _ = store
        let bridge = ControlBridge(runDirectory: root, isEnabled: { true })
        bridge.mapControl = MapControl(projectsDirectory: projects, backlogDirectory: backlog)
        bridge.start()
        defer { bridge.stop() }
        let prefix = ["--socket", bridge.socketPath]

        let added = try await cli(prefix + ["todo", "add", "--title", "拼写练习页", "--cwd", repo.path,
                                            "--node", "词汇/背单词", "--new-feature", "键盘拼写",
                                            "--file", promptFile.path])
        XCTAssertEqual(added.status, 0, added.error)
        XCTAssertTrue(added.output.contains("已记为 #1"), added.output)

        let shown = try await cli(prefix + ["map", "--cwd", repo.path])
        XCTAssertEqual(shown.status, 0, shown.error)
        XCTAssertTrue(shown.output.contains("- 背单词：键盘拼写"), shown.output)
        XCTAssertTrue(shown.output.contains("#1 拼写练习页 [待审核]"), shown.output)

        let reported = try await cli(prefix + ["todo", "report", "#1", "--file", promptFile.path])
        XCTAssertEqual(reported.status, 0, reported.error)
        XCTAssertTrue(reported.output.contains("Agent 说做完"), reported.output)

        let typo = try await cli(prefix + ["todo", "add", "--title", "x", "--cwd", repo.path,
                                           "--node", "词汇/没有", "--file", promptFile.path])
        XCTAssertEqual(typo.status, 1)
        XCTAssertTrue(typo.error.contains("生词本"), typo.error)

        let noFile = try await cli(prefix + ["todo", "prompt", "1"])
        XCTAssertEqual(noFile.status, 2)

        let guide = try await cli(["todo", "help"])
        XCTAssertEqual(guide.status, 0)
        XCTAssertTrue(guide.output.contains("glint todo report"), guide.output)
    }

    /// Fork: helper-agent commands — workspace context in `list`, named
    /// workspace creation, token requirement and path validation.
    func testCLICreatesNamedWorkspaceAndListsWorkspaceContext() async throws {
        let root = try directory()
        let project = root.appendingPathComponent("proj-项目", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let store = WorkspaceStore(activity: PaneActivityStore())
        var local = Workspace.fresh(name: "Local", accentHex: "5E5CE6", symbol: "L")
        local.isBot = true
        store.workspaces = [local]
        store.selectedWorkspaceID = local.id
        let localPane = try XCTUnwrap(local.selectedTab?.focusedPane)
        store.paneAgentState[.init(workspace: local.id, pane: localPane)] =
            PaneAgentState(kind: .claude, status: .tool, updatedAt: Date())
        let bridge = ControlBridge(runDirectory: root, isEnabled: { true })
        bridge.start()
        defer { bridge.stop() }
        let prefix = ["--socket", bridge.socketPath]

        let created = try await cli(prefix + ["workspace", "new", "--cwd", project.path, "--name", "测速超时"])
        XCTAssertEqual(created.status, 0, created.error)
        let response = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(created.output.utf8)) as? [String: Any])
        let wsID = try XCTUnwrap((response["workspace"] as? String).flatMap(UUID.init(uuidString:)))
        XCTAssertEqual(response["pane"] as? String, "\(wsID.uuidString):0")
        let ws = try XCTUnwrap(store.workspaces.first { $0.id == wsID })
        XCTAssertEqual(ws.displayName, "测速超时")
        XCTAssertEqual(store.selectedWorkspaceID, wsID)
        XCTAssertEqual(ws.panes.values.first?.workingDirectory, project.standardizedFileURL.path)

        // Same folder again: a second workspace, not a tab on the first.
        let again = try await cli(prefix + ["workspace", "new", "--cwd", project.path])
        XCTAssertEqual(again.status, 0, again.error)
        XCTAssertEqual(store.workspaces.count, 3)

        let listed = try await cli(prefix + ["panes", "list"])
        XCTAssertEqual(listed.status, 0, listed.error)
        let panes = try XCTUnwrap((try JSONSerialization.jsonObject(with: Data(listed.output.utf8)) as? [String: Any])?["panes"] as? [[String: Any]])
        let botEntry = try XCTUnwrap(panes.first { $0["workspace"] as? String == local.id.uuidString })
        XCTAssertEqual(botEntry["bot"] as? Bool, true)
        XCTAssertEqual(botEntry["agentKind"] as? String, "claude")
        XCTAssertEqual(botEntry["agent"] as? String, PaneAgentStatus.tool.rawValue)
        XCTAssertNotNil(botEntry["agentSince"] as? String)
        let newEntry = try XCTUnwrap(panes.first { $0["workspace"] as? String == wsID.uuidString })
        XCTAssertEqual(newEntry["workspaceName"] as? String, "测速超时")
        XCTAssertEqual(newEntry["bot"] as? Bool, false)

        let missing = try await cli(prefix + ["workspace", "new", "--cwd", root.appendingPathComponent("nope").path])
        XCTAssertEqual(missing.status, 1)
        XCTAssertTrue(missing.error.contains("Directory does not exist"), missing.error)
        let usage = try await cli(prefix + ["workspace", "new", "--name", "x"])
        XCTAssertEqual(usage.status, 2)

        let path = bridge.socketPath
        let unauthorized = try await Task.detached { () throws -> [String: Any] in
            let fd = try Self.connect(path)
            defer { close(fd) }
            return try Self.exchange(fd, ["cmd": "workspace-new", "cwd": "/tmp"])
        }.value
        XCTAssertEqual(unauthorized["error"] as? String, "unauthorized")
        XCTAssertEqual(store.workspaces.count, 3)
    }

    func testCLIProtectsReopensAndAdoptsByWorkspaceID() async throws {
        let defaults = UserDefaults.standard
        let old = defaults.object(forKey: AssistantWorkspace.enabledKey)
        defaults.set(false, forKey: AssistantWorkspace.enabledKey)
        defer { defaults.set(old, forKey: AssistantWorkspace.enabledKey) }
        let root = try directory()
        let store = WorkspaceStore(activity: PaneActivityStore(), backlog: BacklogStore(directory: root))
        var target = Workspace.fresh(name: "秘书", accentHex: "5E5CE6", symbol: "A")
        target.userNamed = true
        var bot = Workspace.fresh(name: "秘书", accentHex: "5E5CE6", symbol: "B")
        bot.userNamed = true
        bot.isBot = true
        bot.panes[PaneID(value: 0)]?.startupCommand = "glint-attach.sh assistant"
        let other = Workspace.fresh(name: "Other", accentHex: "5E5CE6", symbol: "O")
        store.workspaces = [target, bot, other]
        store.selectedWorkspaceID = other.id
        let bridge = ControlBridge(runDirectory: root, isEnabled: { true })
        bridge.start()
        defer { bridge.stop() }
        let path = bridge.socketPath
        let prefix = ["--socket", path, "workspace"]
        let id = target.id.uuidString
        for command in ["pin", "reopen", "assistant"] {
            let rejected = try await Task.detached {
                let fd = try Self.connect(path)
                defer { close(fd) }
                return try Self.exchange(fd, ["cmd": "workspace-\(command)", "workspace": id])
            }.value
            XCTAssertEqual(rejected["error"] as? String, "unauthorized")
        }
        let malformed = try await cli(prefix + ["pin", "秘书"])
        XCTAssertEqual(malformed.status, 2)
        let missing = try await cli(prefix + ["reopen", UUID().uuidString])
        XCTAssertEqual(missing.status, 1)
        XCTAssertTrue(missing.error.contains("unknown-workspace"))
        let pinned = try await cli(prefix + ["pin", id])
        XCTAssertEqual(pinned.status, 0, pinned.error)
        XCTAssertEqual(store.selectedWorkspaceID, other.id)
        store.closePinnedWorkspace(target.id)
        XCTAssertTrue(store.workspaces[0].isClosedPin)
        let reopened = try await cli(prefix + ["reopen", id])
        XCTAssertEqual(reopened.status, 0, reopened.error)
        XCTAssertEqual(store.selectedWorkspaceID, target.id)
        XCTAssertFalse(store.workspaces[0].archived)
        let wrong = try await cli(prefix + ["assistant", bot.id.uuidString])
        XCTAssertEqual(wrong.status, 1)
        let adopted = try await cli(prefix + ["assistant", id])
        XCTAssertEqual(adopted.status, 0, adopted.error)
        XCTAssertTrue(store.assistantEnabled)
        XCTAssertEqual(store.assistantWorkspace?.id, target.id)
        XCTAssertEqual(store.workspaces.count, 3)
        let conflict = try await cli(prefix + ["assistant", other.id.uuidString])
        XCTAssertEqual(conflict.status, 1)
        store.parkBacklogWorkspace(other.id)
        let parked = try await cli(prefix + ["reopen", other.id.uuidString])
        XCTAssertEqual(parked.status, 1)
        XCTAssertTrue(store.workspaces[2].isParkedBacklog)
        let listed = try await cli(["--socket", path, "panes", "list"])
        let obj = try JSONSerialization.jsonObject(with: Data(listed.output.utf8)) as? [String: Any]
        let panes = try XCTUnwrap(obj?["panes"] as? [[String: Any]])
        let local = try XCTUnwrap(panes.first { $0["workspace"] as? String == id })
        XCTAssertEqual(local["assistant"] as? Bool, true)
        XCTAssertEqual(local["pinned"] as? Bool, true)
        XCTAssertEqual(panes.first { $0["workspace"] as? String == bot.id.uuidString }?["telegramAssistant"] as? Bool, true)
    }

    func testOffSwitchAndRestartRevokeEveryCommandAndOldConnections() async throws {
        let root = try directory()
        let store = WorkspaceStore(activity: PaneActivityStore())
        let local = Workspace.fresh(name: "Local", accentHex: "5E5CE6", symbol: "L")
        let target = Workspace.fresh(name: "Target", accentHex: "5E5CE6", symbol: "T")
        store.workspaces = [local, target]
        store.selectedWorkspaceID = local.id
        let pane = try XCTUnwrap(target.selectedTab?.focusedPane)
        let handle = "\(target.id.uuidString):\(pane.value)"
        var enabled = true
        let bridge = ControlBridge(runDirectory: root, isEnabled: { enabled })
        bridge.start()
        defer { bridge.stop() }
        let path = bridge.socketPath
        let oldToken = try String(contentsOfFile: bridge.tokenPath)
        let connection = try await Task.detached { try Self.connect(path) }.value
        defer { close(connection) }
        let first = try await Task.detached { try Self.exchange(connection, ["cmd": "list"]) }.value
        XCTAssertEqual(first["ok"] as? Bool, true)

        // This is the dispatch-side switch guard, independently of unlinking.
        enabled = false
        for command in ["list", "focus", "read-text", "send-text", "send-key", "workspace-new",
                        "workspace-pin", "workspace-reopen", "workspace-assistant"] {
            let response = try await Task.detached {
                try Self.exchange(connection, ["cmd": command, "pane": handle, "text": "blocked",
                                               "keys": ["enter"], "cwd": "/tmp", "token": oldToken])
            }.value
            XCTAssertEqual(response["error"] as? String, "disabled", command)
        }
        XCTAssertEqual(store.selectedWorkspaceID, local.id)
        XCTAssertEqual(store.workspaces.count, 2)
        XCTAssertFalse(store.isWorkspaceRemotelyControlled(target.id))
        bridge.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: bridge.tokenPath))
        let off = try await cli(["--socket", path, "panes", "list"])
        XCTAssertEqual(off.status, 1)
        XCTAssertTrue(off.error.contains("External control"))

        enabled = true
        bridge.start()
        let oldConnection = try await Task.detached { try Self.exchange(connection, ["cmd": "list"]) }.value
        XCTAssertEqual(oldConnection["error"] as? String, "disabled")
        let freshConnection = try await Task.detached { try Self.connect(path) }.value
        defer { close(freshConnection) }
        let staleToken = try await Task.detached {
            try Self.exchange(freshConnection, ["cmd": "read-text", "pane": handle, "token": oldToken])
        }.value
        XCTAssertEqual(staleToken["error"] as? String, "unauthorized")
        let on = try await cli(["--socket", path, "panes", "list"])
        XCTAssertEqual(on.status, 0, on.error)
        XCTAssertEqual(store.selectedWorkspaceID, local.id)
    }

    func testOversizedSocketRequestReturnsExplicitError() async throws {
        let store = WorkspaceStore(activity: PaneActivityStore())
        let bridge = ControlBridge(runDirectory: try directory(), isEnabled: { true })
        bridge.start()
        defer { bridge.stop(); withExtendedLifetime(store) {} }
        let path = bridge.socketPath
        let response = try await Task.detached { () throws -> [String: Any] in
            let fd = try Self.connect(path)
            defer { close(fd) }
            // No newline: the server must reject an oversized in-progress frame.
            let payload = Data(repeating: 0x61, count: (1 << 20) + 1)
            try payload.withUnsafeBytes { raw in
                var sent = 0
                while sent < raw.count {
                    let n = Darwin.write(fd, raw.baseAddress!.advanced(by: sent), raw.count - sent)
                    guard n > 0 else { throw POSIXError(.EIO) }
                    sent += n
                }
            }
            var buffer = [UInt8](repeating: 0, count: 4096)
            let count = Darwin.read(fd, &buffer, buffer.count)
            guard count > 0 else { throw POSIXError(.EIO) }
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(buffer.prefix(count))) as? [String: Any])
        }.value
        XCTAssertEqual(response["ok"] as? Bool, false)
        XCTAssertEqual(response["error"] as? String, "request-too-large")
    }

    func testDefaultBridgeRejectsAccessWhenPreferenceIsOff() async throws {
        let store = WorkspaceStore(activity: PaneActivityStore())
        // Preserve the user's defaults; no listener is started through the toggle.
        let old = UserDefaults.standard.object(forKey: "glint.externalControlEnabled")
        UserDefaults.standard.set(false, forKey: "glint.externalControlEnabled")
        defer {
            if let old { UserDefaults.standard.set(old, forKey: "glint.externalControlEnabled") }
            else { UserDefaults.standard.removeObject(forKey: "glint.externalControlEnabled") }
        }
        // The actual gate reads the current store's switch, not CLI metadata.
        // WorkspaceStore initially reads the persisted preference; use a fresh store.
        let disabledStore = WorkspaceStore(activity: PaneActivityStore())
        let bridge = ControlBridge(runDirectory: try directory())
        bridge.start()
        defer { bridge.stop(); withExtendedLifetime(store) {} }
        XCTAssertFalse(disabledStore.externalControlEnabled)
        let result = try await cli(["--socket", bridge.socketPath, "panes", "list"])
        XCTAssertEqual(result.status, 1)
        XCTAssertTrue(result.error.contains("disabled"))
        withExtendedLifetime(disabledStore) {}
    }

    func testCLIInstallationStateRejectsRepeatInstallAndUninstallsOnlyLink() throws {
        let root = try directory()
        let tool = root.appendingPathComponent("tool")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        let bin = root.appendingPathComponent("bin")
        XCTAssertEqual(CLIInstallation.state(executable: tool, directory: bin), .notInstalled)
        let link = try CLIInstallation.install(executable: tool, directory: bin)
        XCTAssertEqual(CLIInstallation.state(executable: tool, directory: bin), .installed)
        XCTAssertThrowsError(try CLIInstallation.install(executable: tool, directory: bin))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), tool.path)
        try CLIInstallation.uninstall(executable: tool, directory: bin)
        XCTAssertEqual(CLIInstallation.state(executable: tool, directory: bin), .notInstalled)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: tool.path))
        XCTAssertThrowsError(try CLIInstallation.uninstall(executable: tool, directory: bin))
        _ = try CLIInstallation.install(executable: tool, directory: bin)
        XCTAssertEqual(CLIInstallation.state(executable: tool, directory: bin), .installed)
    }

    func testCLIInstallationDistinguishesExistingGlintFromDanglingLink() throws {
        let root = try directory()
        let executable = URL(fileURLWithPath: "/bin/sh")
        let other = root.appendingPathComponent("Other/Glint.app/Contents/Helpers/glint")
        try FileManager.default.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: other)
        let link = root.appendingPathComponent("glint")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
        XCTAssertEqual(CLIInstallation.state(executable: executable, directory: root), .linkedElsewhere)
        XCTAssertThrowsError(try CLIInstallation.install(executable: executable, directory: root))
        XCTAssertThrowsError(try CLIInstallation.uninstall(executable: executable, directory: root))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), other.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
        try FileManager.default.removeItem(at: other)
        XCTAssertEqual(CLIInstallation.state(executable: executable, directory: root), .repairable)
        _ = try CLIInstallation.install(executable: executable, directory: root)
        XCTAssertEqual(CLIInstallation.state(executable: executable, directory: root), .installed)
    }

    func testCLIUninstallRefusesReplacedFilesAndForeignLinks() throws {
        let root = try directory()
        let tool = URL(fileURLWithPath: "/bin/sh")
        let link = root.appendingPathComponent("glint")
        try Data("another command".utf8).write(to: link)
        XCTAssertEqual(CLIInstallation.state(executable: tool, directory: root), .conflict)
        XCTAssertThrowsError(try CLIInstallation.uninstall(executable: tool, directory: root))
        XCTAssertEqual(try String(contentsOf: link), "another command")
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/missing/tool")
        XCTAssertEqual(CLIInstallation.state(executable: tool, directory: root), .conflict)
        XCTAssertThrowsError(try CLIInstallation.uninstall(executable: tool, directory: root))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), "/missing/tool")
    }

    func testCopiedAgentInstructionsChooseMatchingBuildWithoutCredentials() {
        let binary = URL(fileURLWithPath: "/Applications/Glint's App.app/Contents/Helpers/glint")
        let debug = ControlCLIIntegration.agentInstructions(executable: binary, debug: true)
        let release = ControlCLIIntegration.agentInstructions(executable: binary, debug: false)
        XCTAssertTrue(debug.contains("Glint'\\''s App.app"))
        XCTAssertTrue(debug.contains("--debug panes list"))
        XCTAssertTrue(release.contains("workspace new --cwd DIR"))
        XCTAssertTrue(release.contains("pane read PANE"))
        XCTAssertFalse(release.contains("--debug"))
        XCTAssertFalse(debug.contains("control.token"))
    }
}
