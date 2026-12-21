import XCTest
@testable import Glint

/// Fork: persisted shape of the bot group flag and the per-pane startup
/// command. Both are additive keys — saves written before the feature must
/// keep loading, and workspaces that don't use it must stay byte-clean.
final class BotWorkspaceTests: XCTestCase {

    private func object<T: Encodable>(_ value: T) throws -> [String: Any] {
        let data = try JSONEncoder().encode(value)
        return try (JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    func testPaneWithoutStartupCommandOmitsKey() throws {
        let pane = Pane(id: PaneID(value: 0), title: "zsh")
        XCTAssertNil(try object(pane)["startupCommand"])
    }

    func testPaneStartupCommandRoundTrips() throws {
        var pane = Pane(id: PaneID(value: 0), title: "zsh")
        pane.startupCommand = "tmux new-session -A -s bot"
        let decoded = try JSONDecoder().decode(Pane.self, from: JSONEncoder().encode(pane))
        XCTAssertEqual(decoded.startupCommand, "tmux new-session -A -s bot")
    }

    func testPaneFromOlderSaveHasNoStartupCommand() throws {
        let json = #"{"id": {"value": 3}, "title": "zsh", "workingDirectory": "/tmp"}"#
        let pane = try JSONDecoder().decode(Pane.self, from: Data(json.utf8))
        XCTAssertNil(pane.startupCommand)
    }

    func testWorkspaceBotFlagRoundTripsAndIsOmittedWhenFalse() throws {
        var ws = Workspace.fresh(name: "life", accentHex: "5E5CE6", symbol: "•")
        XCTAssertFalse(ws.isBot)
        XCTAssertNil(try object(ws)["bot"])
        XCTAssertNil(try object(ws)["pinned"])

        ws.isBot = true
        XCTAssertEqual(try object(ws)["bot"] as? Bool, true)
        let decoded = try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(ws))
        XCTAssertTrue(decoded.isBot)
        XCTAssertTrue(decoded.isPinned)
        ws.isPinned = false
        XCTAssertFalse(try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(ws)).isPinned)
    }

    @MainActor
    func testPinBlocksImplicitCloseAndExplicitClosePreservesLiveTerminal() throws {
        let store = WorkspaceStore(activity: PaneActivityStore())
        var ws = Workspace.fresh(name: "Bot", accentHex: "5E5CE6", symbol: "B")
        ws.isBot = true
        store.workspaces = [ws]
        store.selectedWorkspaceID = ws.id
        let pane = try XCTUnwrap(ws.selectedTab?.focusedPane)
        let view = store.surfaceView(workspaceID: ws.id, paneID: pane, cwd: "/tmp")
        XCTAssertTrue(view.ensureLiveForWebRemoteControl())
        let original = try XCTUnwrap(view.surface)
        store.deleteWorkspace(ws.id) { XCTFail("must not commit a linked closure"); return true }
        store.archiveWorkspace(ws.id)
        store.parkBacklogWorkspace(ws.id)
        XCTAssertEqual(store.activeWorkspaces.map(\.id), [ws.id])
        store.closePinnedWorkspace(ws.id)
        XCTAssertEqual(store.activeWorkspaces.count, 1, "closing the last card leaves a usable workspace")
        XCTAssertNotEqual(store.selectedWorkspaceID, ws.id)
        store.deleteWorkspace(ws.id, confirm: false)
        let saved = try JSONEncoder().encode(store.workspaces)
        let closed = try XCTUnwrap(JSONDecoder().decode([Workspace].self, from: saved).first(where: \.isClosedPin))
        XCTAssertEqual(closed.id, ws.id)
        store.unarchiveWorkspace(ws.id)
        XCTAssertEqual(store.selectedWorkspaceID, ws.id)
        XCTAssertEqual(store.surfaceView(workspaceID: ws.id, paneID: pane, cwd: nil).surface, original)
    }

    @MainActor
    func testDeletingOrdinaryWorkspaceSkipsHiddenPinAndReopeningKeepsSession() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let store = WorkspaceStore(activity: PaneActivityStore(), backlog: BacklogStore(directory: dir))
        let ordinary = Workspace.fresh(name: "Project", accentHex: "5E5CE6", symbol: "P")
        var pin = Workspace.fresh(name: "Helper", accentHex: "5E5CE6", symbol: "A")
        let pane = try XCTUnwrap(pin.selectedTab?.focusedPane)
        let session = UUID().uuidString
        pin.panes[pane]?.lastAgent = "codex"
        pin.panes[pane]?.sessionIds["codex"] = session
        store.workspaces = [ordinary, pin]
        store.selectedWorkspaceID = ordinary.id
        store.setWorkspacePinned(pin.id, true)
        store.closePinnedWorkspace(pin.id)
        store.deleteWorkspace(ordinary.id, confirm: false)
        XCTAssertFalse(store.workspaces.contains { $0.id == ordinary.id })
        XCTAssertEqual(store.selectedWorkspace?.archived, false)
        store.workspaces = try JSONDecoder().decode([Workspace].self, from: JSONEncoder().encode(store.workspaces))
        store.unarchiveWorkspace(pin.id)
        XCTAssertEqual(store.selectedWorkspace?.id, pin.id)
        XCTAssertEqual(store.selectedWorkspace?.panes[pane]?.sessionIds["codex"], session)
    }

    func testStartupInputIsTrimmedAndNewlineTerminated() {
        XCTAssertEqual(WorkspaceStore.startupInput(from: "  tmux attach -t tg \n"), "tmux attach -t tg\n")
        XCTAssertNil(WorkspaceStore.startupInput(from: "   \n"))
        XCTAssertNil(WorkspaceStore.startupInput(from: nil))
    }
}
