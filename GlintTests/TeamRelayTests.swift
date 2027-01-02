import XCTest
@testable import Glint

final class TeamRelayTests: XCTestCase {
    func testExportAndImportMainRepoWithAssets() {
        let source = """
        ---
        id: 548
        title: 遮挡背词再来一组
        project: /Users/longshun/Desktop/Program/00_use/languageLearnByVideo
        status: 待办
        workspace: 12345678-1234-1234-1234-123456789012
        quadrant: 重要且紧急
        rank: 1
        images:
          - /Users/longshun/.glint/backlog/assets/548-1.jpg
        node: 词汇与词典/刷高频词
        ---

        ## 交接提示词

        看截图：/Users/longshun/.glint/backlog/assets/548-1.jpg
        仓库在 /Users/longshun/Desktop/Program/00_use/languageLearnByVideo
        """

        let exported = TeamRelayDocument.exportForRelay(
            markdown: source,
            projectDirs: [
                "/Users/longshun/Desktop/Program/00_use/languageLearnByVideo",
                "/Users/longshun/Desktop/Program/00_use/languageLearnByVideo-marketing",
            ],
            assetsDir: "/Users/longshun/.glint/backlog/assets"
        )

        XCTAssertEqual(exported.repo, "main")
        XCTAssertEqual(exported.localAssetPaths, ["/Users/longshun/.glint/backlog/assets/548-1.jpg"])
        XCTAssertTrue(exported.markdown.contains("project: {{PROJECT_ROOT}}"))
        XCTAssertTrue(exported.markdown.contains("{{ASSETS_DIR}}/548-1.jpg"))
        XCTAssertFalse(exported.markdown.contains("quadrant:"))
        XCTAssertFalse(exported.markdown.contains("workspace:"))
        XCTAssertFalse(exported.markdown.contains("rank:"))

        let localExisting = """
        ---
        id: 12
        title: 旧标题
        project: /Users/work/个人项目汇总/languageLearnByVideo
        status: 进行中
        workspace: AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE
        quadrant: 重要不紧急
        rank: 3
        ---
        """

        let imported = TeamRelayDocument.importFromRelay(
            markdown: exported.markdown,
            localProjectRoot: "/Users/work/个人项目汇总/languageLearnByVideo",
            localAssetsDir: "/Users/work/.glint/backlog/assets",
            syncID: "sync-123",
            originBy: "longshun",
            assignee: "jennie",
            rev: 2,
            existingLocalText: localExisting
        )

        XCTAssertTrue(imported.contains("project: /Users/work/个人项目汇总/languageLearnByVideo"))
        XCTAssertTrue(imported.contains("/Users/work/.glint/backlog/assets/548-1.jpg"))
        XCTAssertTrue(imported.contains("sync_id: sync-123"))
        XCTAssertTrue(imported.contains("origin_by: longshun"))
        XCTAssertTrue(imported.contains("assignee: jennie"))
        XCTAssertTrue(imported.contains("sync_rev: 2"))
        XCTAssertTrue(imported.contains("quadrant: 重要不紧急"))
        XCTAssertTrue(imported.contains("rank: 3"))
        XCTAssertTrue(imported.contains("workspace: AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"))
    }

    func testExportMarketingRepo() {
        let source = """
        ---
        id: 550
        title: 宣传片测试
        project: /Users/longshun/Desktop/Program/00_use/languageLearnByVideo-marketing
        status: 待办
        ---
        """
        let exported = TeamRelayDocument.exportForRelay(
            markdown: source,
            projectDirs: [
                "/Users/longshun/Desktop/Program/00_use/languageLearnByVideo",
                "/Users/longshun/Desktop/Program/00_use/languageLearnByVideo-marketing",
            ],
            assetsDir: "/Users/longshun/.glint/backlog/assets"
        )
        XCTAssertEqual(exported.repo, "marketing")
        XCTAssertTrue(exported.markdown.contains("project: {{PROJECT_ROOT}}"))
    }

    func testMapExtractNodesAndPreserveLocalFrontmatter() {
        let localDoc = """
        ---
        name: languageLearnByVideo
        dirs:
          - ~/个人项目汇总/languageLearnByVideo
          - ~/个人项目汇总/languageLearnByVideo-marketing
        ---

        - 播放
          - 意群字幕：初版
            现状：已上线
        """

        let incomingBody = """

        - 播放
          - 意群字幕：初版
            现状：已上线
          - 难度画像：五维雷达
            现状：新增
        """

        let merged = TeamRelayMap.mergeIncomingBody(
            incomingBody,
            into: localDoc,
            projectName: "languageLearnByVideo",
            fallbackDirs: []
        )
        XCTAssertTrue(merged.contains("~/个人项目汇总/languageLearnByVideo-marketing"))
        XCTAssertTrue(merged.contains("难度画像：五维雷达"))

        let oldNodes = TeamRelayMap.extractNodes(TeamRelayMap.splitFrontmatter(localDoc).body)
        let newNodes = TeamRelayMap.extractNodes(incomingBody)
        XCTAssertEqual(oldNodes["播放/意群字幕"], newNodes["播放/意群字幕"])
        XCTAssertNil(oldNodes["播放/难度画像"])
        XCTAssertNotNil(newNodes["播放/难度画像"])
    }
}
