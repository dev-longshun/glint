import XCTest
@testable import Glint

final class UpdaterVersionTests: XCTestCase {
    func testParseDevVersion() {
        let p = UpdaterController.parseVersion("0.1.27-dev.4")
        XCTAssertEqual(p.numbers, [0, 1, 27])
        XCTAssertEqual(p.devBuild, 4)
    }

    func testParseTagForm() {
        let p = UpdaterController.parseVersion("dmg-0.1.27.4")
        XCTAssertEqual(p.numbers, [0, 1, 27])
        XCTAssertEqual(p.devBuild, 4)
    }

    func testRemoteNewerDev() {
        XCTAssertTrue(UpdaterController.isRemoteVersion("0.1.27-dev.5", newerThan: "0.1.27-dev.4"))
        XCTAssertFalse(UpdaterController.isRemoteVersion("0.1.27-dev.4", newerThan: "0.1.27-dev.4"))
        XCTAssertFalse(UpdaterController.isRemoteVersion("0.1.27-dev.3", newerThan: "0.1.27-dev.4"))
    }

    func testPlaceholderLocalAlwaysOffers() {
        XCTAssertTrue(UpdaterController.isRemoteVersion("0.1.27-dev.1", newerThan: "dev"))
        XCTAssertTrue(UpdaterController.isRemoteVersion("0.1.27-dev.1", newerThan: "0"))
    }

    func testVersionFromAssetName() {
        let v = UpdaterController.versionFrom(
            assetName: "Glint-0.1.27-dev.4.dmg",
            tag: "dmg-0.1.27.4",
            releaseName: "Glint 0.1.27-dev.4"
        )
        XCTAssertEqual(v, "0.1.27-dev.4")
    }

    /// Fork: the newest build wins regardless of the order GitHub lists
    /// releases in; drafts and (when opted out) prereleases are skipped.
    func testPickAssetChoosesHighestVersion() throws {
        func release(_ n: Int, draft: Bool = false, prerelease: Bool = true) -> String {
            """
            {"tag_name":"dmg-0.1.27.\(n)","name":"Glint 0.1.27-dev.\(n)","draft":\(draft),"prerelease":\(prerelease),
             "assets":[{"name":"Glint-0.1.27-dev.\(n).dmg",
                        "browser_download_url":"https://example.com/Glint-0.1.27-dev.\(n).dmg","digest":null}]}
            """
        }
        let json = "[" + [release(35), release(37, draft: true), release(36), release(34)].joined(separator: ",") + "]"
        let releases = try JSONDecoder().decode([GitHubRelease].self, from: Data(json.utf8))

        XCTAssertEqual(UpdaterController.pickAsset(from: releases, includePrerelease: true)?.version,
                       "0.1.27-dev.36")
        XCTAssertNil(UpdaterController.pickAsset(from: releases, includePrerelease: false))

        let stable = try JSONDecoder().decode([GitHubRelease].self,
                                              from: Data("[\(release(30, prerelease: false)),\(release(36))]".utf8))
        XCTAssertEqual(UpdaterController.pickAsset(from: stable, includePrerelease: false)?.version,
                       "0.1.27-dev.30")
    }
}
