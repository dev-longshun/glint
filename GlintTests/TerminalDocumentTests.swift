import AppKit
import GhosttyKit
import XCTest
@testable import Glint

@MainActor
final class TerminalDocumentTests: XCTestCase {
    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("docs"), withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.trashItem(at: root, resultingItemURL: nil) }
        return root
    }

    func testOnlyTheClickedDocumentIsResolved() throws {
        let root = try folder()
        let resolver = TerminalDocument(directories: [root.path])
        let first = "docs/会员用量与成本分析.md"
        let second = "docs/香港官网机选型.md"
        for path in [first, second] { try Data().write(to: root.appendingPathComponent(path)) }
        let line = "Updated \(first) +1 -1，见 `\(second):12:5`。"
        for path in [first, second] {
            let span = try XCTUnwrap(line.range(of: path))
            for index in line.indices where span.contains(index) {
                XCTAssertEqual(resolver.document(in: line, at: index), root.appendingPathComponent(path))
            }
        }
        XCTAssertNil(resolver.document(in: line, at: line.startIndex))
        XCTAssertNil(resolver.document(in: line, at: try XCTUnwrap(line.firstIndex(of: "见"))))
        XCTAssertEqual(resolver.resolve("香港官网机选型.md#L12"), root.appendingPathComponent(second))
    }

    func testFileLinksSpacesAndDirectoryPriority() throws {
        let root = try folder()
        let cwd = root.appendingPathComponent("docs", isDirectory: true)
        let resolver = TerminalDocument(directories: [cwd.path, root.path])
        let file = cwd.appendingPathComponent("香港 成本.pdf")
        try Data().write(to: file)
        try Data().write(to: root.appendingPathComponent(file.lastPathComponent))
        for reference in ["香港 成本.pdf", "docs/香港 成本.pdf", "./香港 成本.pdf", "香港\\ 成本.pdf",
                          file.path, file.absoluteString + "#page=1", "../docs/香港 成本.pdf:25"] {
            XCTAssertEqual(resolver.resolve(reference), file, reference)
        }
        for line in ["已生成：`docs/香港 成本.pdf`。", "[文件](docs/香港 成本.pdf)", "Updated docs/香港 成本.pdf +1"] {
            let hit = try XCTUnwrap(line.firstIndex(of: "件") ?? line.firstIndex(of: "本"))
            XCTAssertEqual(resolver.document(in: line, at: hit), file, line)
        }
    }

    func testUntrustedOrMissingTargetsAreIgnored() throws {
        let root = try folder()
        let resolver = TerminalDocument(directories: [root.path])
        let executable = root.appendingPathComponent("script.md")
        try Data().write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("folder.pdf"), withIntermediateDirectories: false)
        try Data().write(to: root.appendingPathComponent("local.md"))
        try Data().write(to: root.appendingPathComponent("run.command"))
        for path in ["missing.md", "folder.pdf", "script.md", "run.command", "https://example.org/local.md",
                     "file://example.org\(root.path)/local.md"] {
            XCTAssertNil(resolver.resolve(path), path)
        }
        let web = "[local.md](https://example.org/local.md)"
        XCTAssertNil(resolver.document(in: web, at: web.index(after: web.startIndex)))
    }

    func testGhosttyWideCellsSoftWrapAndSingleClick() async throws {
        let root = try folder()
        let path = "docs/香港官网机选型.md"
        let file = root.appendingPathComponent(path)
        try Data("# 文件".utf8).write(to: file)
        let store = WorkspaceStore(activity: PaneActivityStore())
        let workspace = Workspace.fresh(name: "Preview", accentHex: "5E5CE6", symbol: "P")
        store.workspaces = [workspace]
        store.selectedWorkspaceID = workspace.id
        let pane = try XCTUnwrap(workspace.selectedTab?.focusedPane)
        let view = store.surfaceView(workspaceID: workspace.id, paneID: pane, cwd: root.path)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 420),
                              styleMask: .borderless, backing: .buffered, defer: false)
        // Reproduce a host thread with SIGHUP blocked. Ghostty must still be
        // able to stop the PTY at teardown without changing the host's mask.
        do {
            var hup: sigset_t = 0
            sigaddset(&hup, SIGHUP)
            var previous: sigset_t = 0
            XCTAssertEqual(pthread_sigmask(SIG_BLOCK, &hup, &previous), 0)
            defer { pthread_sigmask(SIG_SETMASK, &previous, nil) }
            window.contentView = view
            var current: sigset_t = 0
            XCTAssertEqual(pthread_sigmask(SIG_SETMASK, nil, &current), 0)
            XCTAssertEqual(sigismember(&current, SIGHUP), 1)
        }
        defer { window.contentView = nil }
        let surface = try XCTUnwrap(view.surface)
        let grid = ghostty_surface_size(surface)
        func viewportReady() -> Bool {
            var text = ghostty_text_s()
            guard ghostty_surface_read_text(surface, GhosttySurfaceView.viewportSelection(), &text) else { return false }
            defer { ghostty_surface_free_text(surface, &text) }
            return Int(text.offset_len) + 1 == Int(grid.columns) * Int(grid.rows)
        }
        for _ in 0..<100 {
            if viewportReady() { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(viewportReady())
        let resolver = TerminalDocument(directories: [root.path])
        let padding = String(repeating: " ", count: Int(grid.columns) - 7)
        let output = "\u{1b}[2J\u{1b}[H\(padding)\(path)\r\n\u{1b}]8;;\(file.absoluteString)\u{7}打开报告\u{1b}]8;;\u{7}"
        output.withCString { ghostty_surface_process_output(surface, $0, UInt(output.utf8.count)) }
        for column: UInt32 in [0, 1, 4, 5, 13, 14] {
            let cell = ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_EXACT, x: column, y: 1)
            XCTAssertEqual(resolver.document(on: surface, grid: grid, at: cell), file, "column \(column)")
        }
        view.cachedCwd = root.path
        let scale = window.backingScaleFactor
        let height = CGFloat(grid.cell_height_px) / scale
        let top = CGFloat(GhosttyManager.terminalPadding) + floor(CGFloat(GhosttyManager.floatingHeaderInsetPt() ?? 0) / height) * height
        func event(_ type: NSEvent.EventType, row: Int = 1, count: Int = 1) -> NSEvent {
            let location = CGPoint(x: CGFloat(GhosttyManager.terminalPadding) + 2 * CGFloat(grid.cell_width_px) / scale,
                                   y: view.bounds.height - top - (CGFloat(row) + 0.75) * height)
            return NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: count, pressure: 1)!
        }
        let key = WorkspaceStore.WorkspacePaneKey(workspace: workspace.id, pane: pane)
        XCTAssertNil(store.documentResolver(for: view, mouseCaptured: true))
        for (row, kind) in [(1, PaneAgentKind.claude), (2, .codex)] {
            let previous = store.terminalDocument?.id
            let content = "# \(kind.rawValue)"
            try Data(content.utf8).write(to: file, options: .atomic)
            store.paneAgentState[key] = PaneAgentState(kind: kind, status: .idle, updatedAt: Date())
            let capture = "\u{1b}[?1000h" + output
            capture.withCString { ghostty_surface_process_output(surface, $0, UInt(capture.utf8.count)) }
            XCTAssertTrue(ghostty_surface_mouse_captured(surface))
            view.mouseDown(with: event(.leftMouseDown, row: row))
            view.mouseUp(with: event(.leftMouseUp, row: row))
            try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval + 0.1))
            XCTAssertEqual(store.terminalDocument?.url, file, "row \(row)")
            XCTAssertNotEqual(store.terminalDocument?.id, previous)
            let text = await store.terminalDocument?.readText()
            XCTAssertEqual(text, content)
        }
        store.terminalDocument = nil
        let release = "\u{1b}[?1000l" + output
        release.withCString { ghostty_surface_process_output(surface, $0, UInt(release.utf8.count)) }
        view.mouseDown(with: event(.leftMouseDown))
        view.mouseDragged(with: event(.leftMouseDragged, row: 2))
        view.mouseUp(with: event(.leftMouseUp, row: 2))
        XCTAssertTrue(ghostty_surface_has_selection(surface))
        try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval + 0.1))
        XCTAssertNil(store.terminalDocument)
        for count in 1...2 {
            view.mouseDown(with: event(.leftMouseDown, count: count))
            view.mouseUp(with: event(.leftMouseUp, count: count))
        }
        try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval + 0.1))
        XCTAssertNil(store.terminalDocument)
        view.mouseDown(with: event(.leftMouseDown))
        view.mouseUp(with: event(.leftMouseUp))
        store.selectedWorkspaceID = nil
        try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval + 0.1))
        XCTAssertNil(store.terminalDocument)
    }
}
