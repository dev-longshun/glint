import XCTest
@testable import Glint

final class BacklogResumeTests: XCTestCase {
    private let sample = """
    ---
    id: 7
    title: demo
    status: 进行中
    closed:
    ---

    ## 原话

    hi
    """

    func testResumeFieldsRoundTripThroughTheFile() throws {
        let resume = BacklogResume(agent: "claude", session: "0b1c2d3e-aaaa-bbbb-cccc-1234567890ab",
                                   cwd: "/tmp/my #proj", flags: ["--dangerously-skip-permissions"])
        var text = sample
        for (key, value) in resume.fileFields { text = try BacklogDocument.setField(text, key, value) }
        let item = BacklogDocument.item(url: URL(fileURLWithPath: "/tmp/007-demo.md"), text: text)
        XCTAssertEqual(item.resume, resume)
    }

    func testNoResumeWithoutSession() {
        let item = BacklogDocument.item(url: URL(fileURLWithPath: "/tmp/007-demo.md"), text: sample)
        XCTAssertNil(item.resume)
    }
}
