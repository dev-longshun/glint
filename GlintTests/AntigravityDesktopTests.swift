import XCTest
@testable import Glint

final class AntigravityDesktopTests: XCTestCase {
    func testAutoRegistrationAndProjectScopedReviewRules() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: root) }
        let folder = root.appendingPathComponent("测试 + #1", isDirectory: true)
        let directory = root.appendingPathComponent("config/projects", isDirectory: true)
        let cli = root.appendingPathComponent("settings.json")
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let settings = Data(#"{"permissions":{"allow":["command(*)"],"ask":["command(sudo)","command(sudo)"],"deny":["mcp(test/delete)"]}}"#.utf8)
        try settings.write(to: cli)
        let created = try AntigravityDesktop.prepareProject(nil, folder: folder, in: directory, cliSettings: cli)
        XCTAssertTrue(created.changed)
        let matches = try AntigravityDesktop.projects(for: folder, in: directory)
        XCTAssertEqual(matches.map(\.id), [created.id])
        let project = try XCTUnwrap(matches.first)
        XCTAssertEqual(project.name, "测试 + #1")
        let file = directory.appendingPathComponent(created.id + ".json")
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let container = try XCTUnwrap(record["permissionGrants"] as? [String: Any])
        let rules = try XCTUnwrap(container["permissionGrants"] as? [String: [String]])
        XCTAssertEqual(rules, ["ask": ["command(sudo)"], "deny": ["mcp(test/delete)"]])
        XCTAssertTrue((record["settings"] as? [String: Any])?.isEmpty == true)
        let reopened = try AntigravityDesktop.prepareProject(project, folder: folder, in: directory, cliSettings: cli)
        XCTAssertFalse(reopened.changed)
        XCTAssertEqual(reopened.id, created.id)
        XCTAssertEqual(try Data(contentsOf: cli), settings)
    }

    func testMergePreservesExistingPermissionsAndSettings() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: root) }
        let cli = root.appendingPathComponent("cli.json")
        let folder = root.appendingPathComponent("work", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let created = try AntigravityDesktop.prepareProject(nil, folder: folder, in: root, cliSettings: cli)
        let file = root.appendingPathComponent(created.id + ".json")
        var record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        record["settings"] = ["permissionPreset": "CUSTOM", "model": "custom"]
        record["permissionGrants"] = ["v2Migrated": true, "permissionGrants": ["ask": ["command(old)"],
                                       "deny": ["command(blocked)"], "allow": ["command(build)"]]] as [String: Any]
        let original = try JSONSerialization.data(withJSONObject: record)
        try original.write(to: file)
        let selected = try XCTUnwrap(AntigravityDesktop.projects(for: folder, in: root).first)
        try Data(#"{"permissions":{"ask":"broken"}}"#.utf8).write(to: cli)
        XCTAssertThrowsError(try AntigravityDesktop.prepareProject(selected, folder: folder, in: root, cliSettings: cli))
        XCTAssertEqual(try Data(contentsOf: file), original)
        try Data(#"{"permissions":{"ask":["command(old)","command(new)"],"allow":["command(*)"]}}"#.utf8).write(to: cli)
        let result = try AntigravityDesktop.prepareProject(selected, folder: folder, in: root, cliSettings: cli)
        XCTAssertTrue(result.changed)
        record["permissionGrants"] = ["v2Migrated": true, "permissionGrants": ["ask": ["command(old)", "command(new)"],
                                       "deny": ["command(blocked)"], "allow": ["command(build)"]]] as [String: Any]
        let updated = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? NSDictionary)
        XCTAssertEqual(updated, record as NSDictionary)
    }

    func testFirstLaunchWithoutAProjectDirectoryHasNoMatches() throws {
        let folder = FileManager.default.temporaryDirectory
        let directory = folder.appendingPathComponent(UUID().uuidString)
        XCTAssertTrue(try AntigravityDesktop.projects(for: folder, in: directory).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testMatchesOnlyRegisteredLocalFoldersByFullPath() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: root) }
        let folder = root.appendingPathComponent("项目 + #1", isDirectory: true)
        let other = root.appendingPathComponent("other/项目 + #1", isDirectory: true)
        let alias = root.appendingPathComponent("alias")
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        try manager.createDirectory(at: other, withIntermediateDirectories: true)
        try manager.createSymbolicLink(at: alias, withDestinationURL: folder)

        func write(_ id: String, uris: [String]) throws {
            let record: [String: Any] = ["id": id, "name": id,
                                         "projectResources": ["resources": uris.map { ["folderUri": $0] }]]
            try JSONSerialization.data(withJSONObject: record).write(to: root.appendingPathComponent(id + ".json"))
        }
        try write("first", uris: [folder.absoluteString])
        try write("second", uris: [other.absoluteString, alias.absoluteString])
        try write("unrelated", uris: [other.absoluteString])
        try write("remote", uris: ["file://remote" + folder.path(percentEncoded: true)])
        try write("default-cli-project", uris: [folder.absoluteString])
        try Data("{broken".utf8).write(to: root.appendingPathComponent("broken.json"))
        XCTAssertEqual(try AntigravityDesktop.projects(for: folder, in: root).map(\.id), ["first", "second"])
        XCTAssertTrue(try AntigravityDesktop.projects(for: root, in: root).isEmpty)
    }

    func testDraftLinkPreservesPromptWithoutAddingParameters() throws {
        XCTAssertEqual(AntigravityDesktop.conversationURL(projectID: "abc", prompt: nil)?.absoluteString,
                       "antigravity://open?project=abc")
        let prompt = "用 C++ 检查 a&project=other\n#1 + 50%?"
        let url = try XCTUnwrap(AntigravityDesktop.conversationURL(projectID: "abc", prompt: prompt))
        XCTAssertFalse(url.absoluteString.contains("+"))
        let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.queryItems, [URLQueryItem(name: "project", value: "abc"),
                                          URLQueryItem(name: "prompt", value: prompt)])
    }

    @MainActor
    func testWorkspacePrefersBoundCheckoutAndRejectsRemotePanes() throws {
        let store = WorkspaceStore(activity: PaneActivityStore())
        var workspace = Workspace.fresh(name: "Test", accentHex: "5E5CE6", symbol: "T")
        let pane = try XCTUnwrap(workspace.selectedTab?.focusedPane)
        workspace.panes[pane]?.workingDirectory = "/repo/sub"
        XCTAssertEqual(store.antigravityFolder(for: workspace), "/repo/sub")
        workspace.source = WorkspaceSource(kind: .localRepo, repoRoot: "/repo")
        XCTAssertEqual(store.antigravityFolder(for: workspace), "/repo")
        workspace.source = WorkspaceSource(kind: .localWorktree, repoRoot: "/repo", worktreePath: "/checkout")
        XCTAssertEqual(store.antigravityFolder(for: workspace), "/checkout")
        workspace.source.worktreePath = nil
        XCTAssertNil(store.antigravityFolder(for: workspace))
        workspace.source = WorkspaceSource(kind: .sshProject, repoRoot: "/repo")
        XCTAssertNil(store.antigravityFolder(for: workspace))
        workspace.source = .plain
        workspace.panes[pane]?.remoteTarget = "server"
        XCTAssertNil(store.antigravityFolder(for: workspace))
    }
}
