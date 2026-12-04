import XCTest
@testable import Glint

final class FolderShelfTests: XCTestCase {
    private let home = "/Users/me"

    func testPinAppendsAndMovesInsteadOfDuplicating() {
        var shelf = FolderShelfData()
        shelf.pin("/a")
        shelf.pin("/b")
        shelf.pin("/c")
        XCTAssertEqual(shelf.favorites.map(\.path), ["/a", "/b", "/c"])

        shelf.pin("/c", before: "/a")
        XCTAssertEqual(shelf.favorites.map(\.path), ["/c", "/a", "/b"])

        shelf.pin("/c", before: nil)
        XCTAssertEqual(shelf.favorites.map(\.path), ["/a", "/b", "/c"])

        shelf.pin("/a", before: "/a")
        XCTAssertEqual(shelf.favorites.map(\.path), ["/a", "/b", "/c"])
    }

    func testPinKeepsCustomNameWhenReordering() {
        var shelf = FolderShelfData()
        shelf.pin("/a")
        shelf.pin("/b")
        shelf.rename("/b", to: "  Blog  ")
        shelf.pin("/b", before: "/a")
        XCTAssertEqual(shelf.favorites.first?.name, "Blog")
        shelf.rename("/b", to: " ")
        XCTAssertNil(shelf.favorites.first?.name)
        XCTAssertEqual(shelf.favorites.first?.label, "b")
    }

    func testNoteUsedCountsAndOrdersByRecency() {
        var shelf = FolderShelfData()
        let t0 = Date(timeIntervalSince1970: 1000)
        shelf.noteUsed("/p/one", at: t0, home: home)
        shelf.noteUsed("/p/two", at: t0.addingTimeInterval(10), home: home)
        shelf.noteUsed("/p/one/", at: t0.addingTimeInterval(20), home: home)
        XCTAssertEqual(shelf.recent.map(\.path), ["/p/one", "/p/two"])
        XCTAssertEqual(shelf.recent.first?.count, 2)
    }

    func testNoiseFoldersAreNotLearned() {
        var shelf = FolderShelfData()
        XCTAssertFalse(shelf.noteUsed(home, home: home))
        XCTAssertFalse(shelf.noteUsed("/", home: home))
        XCTAssertFalse(shelf.noteUsed(home + "/.glint/assistant", home: home))
        XCTAssertFalse(shelf.noteUsed("/private/tmp/x", home: home))
        XCTAssertTrue(shelf.noteUsed(home + "/.glintx", home: home))
        XCTAssertEqual(shelf.recent.count, 1)
    }

    func testRecentShownLeavesFavoritesOutAndIsCapped() {
        var shelf = FolderShelfData()
        let t0 = Date(timeIntervalSince1970: 0)
        for i in 0..<(FolderShelfData.recentKept + 5) {
            shelf.noteUsed("/r/\(i)", at: t0.addingTimeInterval(Double(i)), home: home)
        }
        XCTAssertEqual(shelf.recent.count, FolderShelfData.recentKept)
        let newest = "/r/\(FolderShelfData.recentKept + 4)"
        shelf.pin(newest)
        XCTAssertFalse(shelf.recentShown.contains { $0.path == newest })
        XCTAssertEqual(shelf.recentShown.count, FolderShelfData.recentShown)
    }

    func testDecodesMissingKeysAndRoundTrips() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let empty = try decoder.decode(FolderShelfData.self, from: Data("{}".utf8))
        XCTAssertEqual(empty, FolderShelfData())

        var shelf = FolderShelfData()
        shelf.pin("/a")
        shelf.rename("/a", to: "A")
        shelf.noteUsed("/b", at: Date(timeIntervalSince1970: 1_700_000_000), home: home)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let back = try decoder.decode(FolderShelfData.self, from: encoder.encode(shelf))
        XCTAssertEqual(back, shelf)
    }

    func testAbbreviateHome() {
        XCTAssertEqual(FolderShelfData.abbreviate("/Users/me/x/y", home: home), "~/x/y")
        XCTAssertEqual(FolderShelfData.abbreviate("/Users/meow", home: home), "/Users/meow")
        XCTAssertEqual(FolderShelfData.abbreviate(home, home: home), "~")
    }

    @MainActor
    func testStoreSavesToItsOwnDirectoryAndSeedsOnce() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("folder-shelf-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let project = dir.appendingPathComponent("project").path
        try FileManager.default.createDirectory(atPath: project, withIntermediateDirectories: true)

        // Temp paths are noise to the learner, so seed with a made-up one.
        let learned = "/opt/folder-shelf-test/project"
        let shelf = FolderShelf(directory: dir)
        shelf.seedIfNeeded([learned, NSTemporaryDirectory()])
        XCTAssertEqual(shelf.data.recent.map(\.path), [learned])
        XCTAssertTrue(shelf.pinDropped([project, dir.appendingPathComponent("nope").path], before: nil))
        shelf.saveNow()

        let again = FolderShelf(directory: dir)
        again.seedIfNeeded(["/somewhere/else"])   // file exists: no reseed
        XCTAssertEqual(again.data.favorites.map(\.path), [project])
        XCTAssertEqual(again.data.recent.map(\.path), [learned])
    }
}
