import XCTest
import CoreServices
@testable import Glint

final class GitRepositoryWatcherTests: XCTestCase {
    func testWorktreePathsIncludeGitDirAndCommonDir() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        let worktree = root.appendingPathComponent("worktree")
        let gitDir = root.appendingPathComponent("main/.git/worktrees/feature")
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
        try "gitdir: ../main/.git/worktrees/feature\n".write(
            to: worktree.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
        try "../..\n".write(
            to: gitDir.appendingPathComponent("commondir"), atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: root) }

        let paths = Set(GitRepositoryWatcher.watchPaths(for: worktree.path))

        XCTAssertTrue(paths.contains(worktree.standardizedFileURL.path))
        XCTAssertTrue(paths.contains(gitDir.standardizedFileURL.path))
        XCTAssertTrue(paths.contains(root.appendingPathComponent("main/.git").standardizedFileURL.path))
    }

    /// Regression: WatchRoot held an fd on every ancestor of every watched
    /// path, and a launchd-started Glint (256-fd soft limit) ran out of fds
    /// for the agent bridge once enough repo workspaces were restored.
    func testWatcherDoesNotHoldAncestorDirectoryDescriptors() throws {
        XCTAssertEqual(GitRepositoryWatcher.streamFlags & FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot), 0)

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        let repo = root.appendingPathComponent("a/b/c/d/e/repo")
        try FileManager.default.createDirectory(
            at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let before = Self.openDescriptorCount()
        let watchers = (0..<4).map { _ in
            GitRepositoryWatcher(paths: GitRepositoryWatcher.watchPaths(for: repo.path)) {}
        }
        Thread.sleep(forTimeInterval: 0.3)
        let grown = Self.openDescriptorCount() - before
        withExtendedLifetime(watchers) {
            XCTAssertLessThan(grown, 8, "4 watchers on a deep path opened \(grown) fds")
        }
    }

    private static func openDescriptorCount() -> Int {
        (0..<Int32(getdtablesize())).reduce(0) { $0 + (fcntl($1, F_GETFD) != -1 ? 1 : 0) }
    }
}
