import XCTest
@testable import Glint

/// Fork: built-in Assistant workspace — template seeding never overwrites the
/// user's rules, and the pinned workspace stays out of ⌘1…⌘9.
@MainActor
final class AssistantWorkspaceTests: XCTestCase {
    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("assistant-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func withAssistantEnabled(_ body: () throws -> Void) rethrows {
        let keys = [AssistantWorkspace.enabledKey, AssistantWorkspace.placementKey]
        let old = keys.map { UserDefaults.standard.object(forKey: $0) }
        UserDefaults.standard.set(true, forKey: AssistantWorkspace.enabledKey)
        defer {
            for (key, value) in zip(keys, old) {
                if let value { UserDefaults.standard.set(value, forKey: key) }
                else { UserDefaults.standard.removeObject(forKey: key) }
            }
        }
        try body()
    }

    func testSeedWritesRulesOnceAndLinksClaudeToAgents() throws {
        let dir = try directory()
        XCTAssertTrue(try AssistantWorkspace.seedIfNeeded(at: dir))
        let agents = dir.appendingPathComponent("AGENTS.md")
        let claude = dir.appendingPathComponent("CLAUDE.md")
        XCTAssertEqual(try String(contentsOf: agents, encoding: .utf8), AssistantWorkspace.rulesTemplate)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: claude.path), "AGENTS.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent(".claude/settings.json").path))
        let script = dir.appendingPathComponent("bin/save-clipboard-image")
        XCTAssertEqual(try String(contentsOf: script, encoding: .utf8), AssistantWorkspace.clipboardImageScript)
        let mode = try FileManager.default.attributesOfItem(atPath: script.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o755)
        XCTAssertTrue(AssistantWorkspace.claudeSettingsTemplate.contains("save-clipboard-image"))

        let memory = dir.appendingPathComponent("memory.md")
        XCTAssertEqual(try String(contentsOf: memory, encoding: .utf8), AssistantWorkspace.memoryTemplate)
        XCTAssertTrue(AssistantWorkspace.claudeSettingsTemplate.contains("Edit(~/.glint/assistant/memory.md)"))
        XCTAssertTrue(AssistantWorkspace.rulesTemplate.contains("memory.md"))

        try Data("mine".utf8).write(to: agents)
        try Data("remembered".utf8).write(to: memory)
        XCTAssertFalse(try AssistantWorkspace.seedIfNeeded(at: dir))
        XCTAssertEqual(try String(contentsOf: agents, encoding: .utf8), "mine")
        XCTAssertEqual(try String(contentsOf: memory, encoding: .utf8), "remembered", "the agent's notes are never reset")
    }

    func testSeedLeavesExistingClaudeOnlyLayoutAndSettingsAlone() throws {
        let dir = try directory()
        try FileManager.default.createDirectory(at: dir.appendingPathComponent(".claude"),
                                                withIntermediateDirectories: true)
        try Data("old rules".utf8).write(to: dir.appendingPathComponent("CLAUDE.md"))
        try Data("{}".utf8).write(to: dir.appendingPathComponent(".claude/settings.json"))
        XCTAssertFalse(try AssistantWorkspace.seedIfNeeded(at: dir))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("AGENTS.md").path))
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent(".claude/settings.json"), encoding: .utf8), "{}")
    }

    func testAssistantIsPinnedOutsideNumberingAndComesBack() throws {
        try withAssistantEnabled {
            let dir = try directory()
            let store = WorkspaceStore(activity: PaneActivityStore(), backlog: BacklogStore(directory: dir))
            let first = Workspace.fresh(name: "One", accentHex: "5E5CE6", symbol: "1")
            let second = Workspace.fresh(name: "Two", accentHex: "5E5CE6", symbol: "2")
            store.workspaces = [first, second]
            store.selectedWorkspaceID = second.id

            XCTAssertTrue(store.ensureAssistantWorkspace(directory: dir))
            let assistant = try XCTUnwrap(store.assistantWorkspace)
            XCTAssertEqual(assistant.displayName, String(localized: "Assistant"))
            XCTAssertEqual(assistant.panes.values.first?.workingDirectory, dir.standardizedFileURL.path)
            XCTAssertEqual(store.selectedWorkspaceID, second.id, "launch must not steal the selection")
            XCTAssertEqual(store.regularWorkspaces.map(\.id), [first.id, second.id])
            store.assistantPlacement = .top
            XCTAssertEqual(store.activeWorkspaces.map(\.id), [assistant.id, first.id, second.id])
            store.assistantPlacement = .aboveBots
            XCTAssertEqual(store.activeWorkspaces.map(\.id), [first.id, second.id, assistant.id])
            store.assistantPlacement = .bottom
            XCTAssertEqual(store.activeWorkspaces.last?.id, assistant.id)
            store.selectWorkspace(at: 0)
            XCTAssertEqual(store.selectedWorkspaceID, first.id, "⌘1 still selects the first regular workspace")

            XCTAssertFalse(store.ensureAssistantWorkspace(directory: dir), "no duplicate")
            XCTAssertEqual(store.workspaces.filter(\.isAssistant).count, 1)

            XCTAssertTrue(assistant.isPinned)
            store.archiveWorkspace(assistant.id)
            store.deleteWorkspace(assistant.id, confirm: false)
            XCTAssertEqual(store.assistantWorkspace?.id, assistant.id)
            store.setWorkspacePinned(assistant.id, false)
            store.archiveWorkspace(assistant.id)
            XCTAssertNil(store.assistantWorkspace)
            XCTAssertFalse(store.ensureAssistantWorkspace(directory: dir))
            XCTAssertEqual(store.assistantWorkspace?.id, assistant.id, "archived assistant is brought back")

            store.deleteWorkspace(assistant.id, confirm: false)
            XCTAssertTrue(store.ensureAssistantWorkspace(directory: dir), "closed assistant is recreated")

            store.assistantEnabled = false
            XCTAssertNil(store.assistantWorkspace)
            XCTAssertEqual(store.regularWorkspaces.count, 3, "unpinned into the main list")
            XCTAssertFalse(store.ensureAssistantWorkspace(directory: dir))
        }
    }

    func testTelegramAssistantIsPinnedBelowAssistant() throws {
        try withAssistantEnabled {
            let dir = try directory()
            let store = WorkspaceStore(activity: PaneActivityStore(), backlog: BacklogStore(directory: dir))
            let first = Workspace.fresh(name: "One", accentHex: "5E5CE6", symbol: "1")
            var telegram = Workspace.fresh(name: "Assistant · TG", accentHex: "5E5CE6", symbol: "T")
            let pane = try XCTUnwrap(telegram.selectedTab?.focusedPane)
            telegram.panes[pane]?.startupCommand = "~/.claude/channels/tgbots/glint-attach.sh assistant"
            let second = Workspace.fresh(name: "Two", accentHex: "5E5CE6", symbol: "2")
            var bot = Workspace.fresh(name: "Ledger", accentHex: "5E5CE6", symbol: "L")
            bot.isBot = true
            let botPane = try XCTUnwrap(bot.selectedTab?.focusedPane)
            bot.panes[botPane]?.startupCommand = "~/.claude/channels/tgbots/glint-attach.sh ledger"
            store.workspaces = [first, telegram, second, bot]
            store.selectedWorkspaceID = first.id

            XCTAssertTrue(telegram.isTelegramAssistant)
            XCTAssertFalse(bot.isTelegramAssistant)
            XCTAssertTrue(store.ensureAssistantWorkspace(directory: dir))
            let assistant = try XCTUnwrap(store.assistantWorkspace)
            XCTAssertEqual(store.telegramAssistantWorkspace?.id, telegram.id)
            XCTAssertEqual(store.regularWorkspaces.map(\.id), [first.id, second.id])
            XCTAssertEqual(store.numberedWorkspaces.map(\.id), [first.id, second.id, bot.id],
                           "neither Assistant takes a ⌘n number")

            store.assistantPlacement = .top
            XCTAssertEqual(store.activeWorkspaces.map(\.id), [assistant.id, telegram.id, first.id, second.id, bot.id])
            store.assistantPlacement = .aboveBots
            XCTAssertEqual(store.activeWorkspaces.map(\.id), [first.id, second.id, assistant.id, telegram.id, bot.id])
            store.assistantPlacement = .bottom
            XCTAssertEqual(store.activeWorkspaces.map(\.id), [first.id, second.id, bot.id, assistant.id, telegram.id])

            store.assistantEnabled = false
            XCTAssertEqual(store.pinnedAssistantWorkspaces.map(\.id), [telegram.id],
                           "the Telegram twin stays pinned without the Assistant")
            XCTAssertFalse(store.regularWorkspaces.contains { $0.id == telegram.id })

            XCTAssertTrue(telegram.isPinned)
            store.archiveWorkspace(telegram.id)
            XCTAssertEqual(store.telegramAssistantWorkspace?.id, telegram.id)
            store.closePinnedWorkspace(telegram.id)
            XCTAssertNil(store.telegramAssistantWorkspace)
            store.unarchiveWorkspace(telegram.id)
            XCTAssertEqual(store.telegramAssistantWorkspace?.id, telegram.id)
            store.setWorkspacePinned(telegram.id, false)
            store.archiveWorkspace(telegram.id)
            XCTAssertNil(store.telegramAssistantWorkspace)
        }
    }

    func testManualAssistantPinSurvivesRenameAndExplicitUnpinPersists() throws {
        var ws = Workspace.fresh(name: "秘书", accentHex: "5E5CE6", symbol: "A")
        ws.userNamed = true
        let pane = try XCTUnwrap(ws.selectedTab?.focusedPane)
        func restored(_ workspace: Workspace) throws -> Workspace {
            var loaded = try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(workspace))
            loaded.pinManualAssistantIfNeeded()
            return loaded
        }
        XCTAssertFalse(try restored(ws).isPinned, "a matching name alone is not a role")
        ws.panes[pane]?.workingDirectory = AssistantWorkspace.defaultDirectory.path
        ws = try restored(ws)
        XCTAssertTrue(ws.isPinned)
        XCTAssertFalse(ws.isAssistant)
        ws.name = "Personal"
        ws.panes[pane]?.workingDirectory = "/tmp"
        XCTAssertTrue(try restored(ws).isPinned)
        ws.panes[pane]?.workingDirectory = AssistantWorkspace.defaultDirectory.path
        ws.isPinned = false
        XCTAssertFalse(try restored(ws).isPinned)
    }

    func testExistingWorkspaceInAssistantFolderIsAdopted() throws {
        try withAssistantEnabled {
            let dir = try directory()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let store = WorkspaceStore(activity: PaneActivityStore())
            var manual = Workspace.fresh(name: "Mine", accentHex: "5E5CE6", symbol: "M")
            let pane = try XCTUnwrap(manual.selectedTab?.focusedPane)
            manual.panes[pane]?.workingDirectory = dir.standardizedFileURL.path
            store.workspaces = [manual]
            store.selectedWorkspaceID = manual.id
            XCTAssertFalse(store.ensureAssistantWorkspace(directory: dir))
            XCTAssertEqual(store.workspaces.count, 1)
            XCTAssertEqual(store.assistantWorkspace?.id, manual.id)
        }
    }

    func testAssistantFlagPersistsOnlyWhenTrue() throws {
        var ws = Workspace.fresh(name: "A", accentHex: "5E5CE6", symbol: "A")
        let plain = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ws)) as? [String: Any]
        XCTAssertNil(plain?["assistant"])
        ws.isAssistant = true
        let data = try JSONEncoder().encode(ws)
        XCTAssertEqual((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["assistant"] as? Bool, true)
        XCTAssertTrue(try JSONDecoder().decode(Workspace.self, from: data).isAssistant)
    }
}
