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

    func testMapProjectSyncDirsFiltering() {
        let withSyncDirs = """
        ---
        name: languageLearnByVideo
        dirs:
          - ~/Desktop/Program/00_use/languageLearnByVideo
          - ~/Desktop/Program/00_use/languageLearnByVideo-marketing
          - ~/Desktop/Program/00_use/woaideyu
          - ~/Desktop/Program/00_use/woaideyu-marketing
        sync_dirs:
          - ~/Desktop/Program/00_use/languageLearnByVideo
          - ~/Desktop/Program/00_use/languageLearnByVideo-marketing
        ---
        """
        let proj = MapDocument.parse(url: URL(fileURLWithPath: "/tmp/languageLearnByVideo.md"), text: withSyncDirs)
        XCTAssertTrue(proj.owns("~/Desktop/Program/00_use/woaideyu"))
        XCTAssertFalse(proj.ownsForSync("~/Desktop/Program/00_use/woaideyu"))
        XCTAssertFalse(proj.ownsForSync("~/Desktop/Program/00_use/woaideyu-marketing"))
        XCTAssertTrue(proj.ownsForSync("~/Desktop/Program/00_use/languageLearnByVideo"))
        XCTAssertTrue(proj.ownsForSync("~/Desktop/Program/00_use/languageLearnByVideo-marketing"))

        let withoutSyncDirs = """
        ---
        name: 闲云置空
        dirs:
          - ~/Desktop/Program/00_use/xianyuzhikong
          - ~/Desktop/Program/00_use/xianyuzhikong-marketing
        ---
        """
        let proj2 = MapDocument.parse(url: URL(fileURLWithPath: "/tmp/xianyunzhikong.md"), text: withoutSyncDirs)
        XCTAssertTrue(proj2.ownsForSync("~/Desktop/Program/00_use/xianyuzhikong"))
        XCTAssertTrue(proj2.ownsForSync("~/Desktop/Program/00_use/xianyuzhikong-marketing"))
        XCTAssertFalse(proj2.ownsForSync("~/Desktop/Program/00_use/other"))
    }

    func testShouldSyncTaskPolicy() {
        // Active unsynced task in backlog/ matching sync_dirs -> auto-sync
        XCTAssertTrue(TeamRelayDocument.shouldSyncTask(
            hasSyncID: false, isClosed: false, inDoneFolder: false,
            matchesProject: true, matchesSyncDirs: true
        ))
        // Active unsynced task only in legacy dir (e.g. woaideyu) -> do NOT auto-sync
        XCTAssertFalse(TeamRelayDocument.shouldSyncTask(
            hasSyncID: false, isClosed: false, inDoneFolder: false,
            matchesProject: true, matchesSyncDirs: false
        ))
        // Historical unsynced task in done/ -> do NOT auto-sync
        XCTAssertFalse(TeamRelayDocument.shouldSyncTask(
            hasSyncID: false, isClosed: true, inDoneFolder: true,
            matchesProject: true, matchesSyncDirs: true
        ))
        // Closed unsynced task even in backlog/ -> do NOT auto-sync
        XCTAssertFalse(TeamRelayDocument.shouldSyncTask(
            hasSyncID: false, isClosed: true, inDoneFolder: false,
            matchesProject: true, matchesSyncDirs: true
        ))
        // Already-synced task moved to done/ -> MUST sync completion
        XCTAssertTrue(TeamRelayDocument.shouldSyncTask(
            hasSyncID: true, isClosed: true, inDoneFolder: true,
            matchesProject: true, matchesSyncDirs: false
        ))
    }

    func testExportStripsMachineLocalWorkStateAndNormalizesStatus() throws {
        let localDoing = """
        ---
        id: 562
        title: 网站新增每集视频台词导出与打印功能
        project: /Users/longshun/Desktop/Program/00_use/languageLearnByVideo
        status: 进行中
        created: 2027-01-02
        started: 2027-01-02 20:10
        verifying: 2027-01-02 20:15
        reported: 2027-01-02 20:19
        inbox: 2027-01-02 20:05
        workspace: 12345678-1234-1234-1234-123456789012
        quadrant: 重要不紧急
        rank: 10
        map_only: true
        node: 资源库与播放/台词导出打印
        ---

        ## 交接提示词

        测试正文
        """
        let exported = TeamRelayDocument.exportForRelay(
            markdown: localDoing,
            projectDirs: ["/Users/longshun/Desktop/Program/00_use/languageLearnByVideo"],
            assetsDir: "/Users/longshun/.glint/backlog/assets"
        )
        XCTAssertEqual(exported.sharedStatus, .todo)
        let parsed = try BacklogDocument.parse(exported.markdown)
        XCTAssertEqual(parsed.fields["status"], BacklogStatus.todo.rawValue)
        for key in ["workspace", "quadrant", "rank", "inbox", "started", "verifying", "reported", "map_only"] {
            XCTAssertNil(parsed.fields[key], "machine-local field \(key) must not be exported")
        }

        // Verify sharedStatus mapping across all BacklogStatus cases
        XCTAssertEqual(TeamRelayDocument.sharedStatus(for: .doing), .todo)
        XCTAssertEqual(TeamRelayDocument.sharedStatus(for: .verifying), .todo)
        XCTAssertEqual(TeamRelayDocument.sharedStatus(for: .parked), .todo)
        XCTAssertEqual(TeamRelayDocument.sharedStatus(for: .review), .review)
        XCTAssertEqual(TeamRelayDocument.sharedStatus(for: .todo), .todo)
        XCTAssertEqual(TeamRelayDocument.sharedStatus(for: .done), .done)
        XCTAssertEqual(TeamRelayDocument.sharedStatus(for: .dropped), .dropped)
    }

    func testImportNeverLeaksTeammateInProgressOrInboxIntoLocalPanel() throws {
        // Simulates an older teammate client pushing `status: 进行中` + `inbox:` + `started:` + `reported:`
        let legacyRemote = """
        ---
        id: 26
        title: 修复刷词页词义显示过少与例句语境脱节
        project: {{PROJECT_ROOT}}
        status: 进行中
        created: 2027-01-02
        started: 2027-01-02 20:10
        reported: 2027-01-02 20:19
        inbox: 2027-01-02 20:05
        node: 词汇与词典/刷高频词
        ---

        ## 交接提示词

        修复刷词页
        """
        let imported = TeamRelayDocument.importFromRelay(
            markdown: legacyRemote,
            localProjectRoot: "/Users/longshun/Desktop/Program/00_use/languageLearnByVideo",
            localAssetsDir: "/Users/longshun/.glint/backlog/assets",
            syncID: "sync-26",
            originBy: "jennie",
            assignee: nil,
            rev: 4,
            existingLocalText: nil,
            currentMemberID: "longshun"
        )
        let item = BacklogDocument.item(url: URL(fileURLWithPath: "/tmp/563-test.md"), text: imported)
        XCTAssertEqual(item.status, .todo, "teammate doing status must normalize to todo")
        XCTAssertNil(item.started)
        XCTAssertNil(item.reported)
        XCTAssertNil(item.inbox, "unassigned teammate task must not enter local inbox")
        XCTAssertFalse(item.inPanel, "unassigned teammate task must stay on project map only")
        XCTAssertEqual(BacklogCapacity([item], limits: BacklogLimits(total: 3)).doing, 0)

        // Unassigned teammate task WITHOUT a map node still stays off the local panel via map_only
        let nodelessRemote = """
        ---
        id: 27
        title: 临时任务无节点
        project: {{PROJECT_ROOT}}
        status: 进行中
        inbox: 2027-01-02 20:05
        ---
        """
        let nodelessImported = TeamRelayDocument.importFromRelay(
            markdown: nodelessRemote,
            localProjectRoot: "/Users/longshun/Desktop/Program/00_use/languageLearnByVideo",
            localAssetsDir: "/Users/longshun/.glint/backlog/assets",
            syncID: "sync-27",
            originBy: "jennie",
            assignee: nil,
            rev: 1,
            existingLocalText: nil,
            currentMemberID: "longshun"
        )
        let nodelessItem = BacklogDocument.item(url: URL(fileURLWithPath: "/tmp/564-test.md"), text: nodelessImported)
        XCTAssertEqual(nodelessItem.status, .todo)
        XCTAssertTrue(nodelessItem.mapOnly)
        XCTAssertFalse(nodelessItem.inPanel)

        // Explicitly assigned to me -> enters local inbox, still not marked doing
        let assignedImported = TeamRelayDocument.importFromRelay(
            markdown: legacyRemote,
            localProjectRoot: "/Users/longshun/Desktop/Program/00_use/languageLearnByVideo",
            localAssetsDir: "/Users/longshun/.glint/backlog/assets",
            syncID: "sync-28",
            originBy: "jennie",
            assignee: "longshun",
            rev: 1,
            existingLocalText: nil,
            currentMemberID: "longshun"
        )
        let assignedItem = BacklogDocument.item(url: URL(fileURLWithPath: "/tmp/565-test.md"), text: assignedImported)
        XCTAssertEqual(assignedItem.status, .todo)
        XCTAssertNotNil(assignedItem.inbox)
        XCTAssertTrue(assignedItem.inPanel)
        XCTAssertEqual(BacklogCapacity([assignedItem], limits: BacklogLimits(total: 3)).doing, 0)
    }

    func testImportPreservesLocalWorkStateAndSyncsCompletion() throws {
        let localDoing = """
        ---
        id: 548
        title: 旧标题
        project: /Users/longshun/Desktop/Program/00_use/languageLearnByVideo
        status: 进行中
        started: 2027-01-02 18:00
        workspace: AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE
        quadrant: 重要不紧急
        rank: 10
        inbox: 2027-01-02 15:13
        sync_id: sync-548
        origin_by: longshun
        sync_rev: 2
        ---
        """
        // A: Teammate edits prompt & pushes shared status `待办` -> local doing state & workspace stay intact
        let remoteEdit = """
        ---
        id: 548
        title: 新标题
        project: {{PROJECT_ROOT}}
        status: 待办
        ---

        ## 交接提示词

        更新后的提示词
        """
        let mergedEdit = TeamRelayDocument.importFromRelay(
            markdown: remoteEdit,
            localProjectRoot: "/Users/longshun/Desktop/Program/00_use/languageLearnByVideo",
            localAssetsDir: "/Users/longshun/.glint/backlog/assets",
            syncID: "sync-548",
            originBy: "longshun",
            assignee: nil,
            rev: 3,
            existingLocalText: localDoing,
            currentMemberID: "longshun"
        )
        let editedItem = BacklogDocument.item(url: URL(fileURLWithPath: "/tmp/548.md"), text: mergedEdit)
        XCTAssertEqual(editedItem.title, "新标题")
        XCTAssertEqual(editedItem.status, .doing, "must preserve local doing status")
        XCTAssertEqual(editedItem.started, "2027-01-02 18:00")
        XCTAssertEqual(editedItem.workspace?.uuidString, "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")
        XCTAssertEqual(editedItem.quadrant, .important)
        XCTAssertEqual(editedItem.inbox, "2027-01-02 15:13")

        // B: Local task is todo, teammate (legacy build) pushes `进行中` -> local stays todo
        let localTodo = """
        ---
        id: 562
        title: 台词导出
        project: /Users/longshun/Desktop/Program/00_use/languageLearnByVideo
        status: 待办
        inbox: 2027-01-02 20:05
        sync_id: sync-562
        origin_by: longshun
        sync_rev: 2
        ---
        """
        let remoteDoing = """
        ---
        id: 562
        title: 台词导出
        project: {{PROJECT_ROOT}}
        status: 进行中
        started: 2027-01-02 20:10
        reported: 2027-01-02 20:19
        ---
        """
        let mergedRemoteDoing = TeamRelayDocument.importFromRelay(
            markdown: remoteDoing,
            localProjectRoot: "/Users/longshun/Desktop/Program/00_use/languageLearnByVideo",
            localAssetsDir: "/Users/longshun/.glint/backlog/assets",
            syncID: "sync-562",
            originBy: "longshun",
            assignee: "jennie",
            rev: 3,
            existingLocalText: localTodo,
            currentMemberID: "longshun"
        )
        let stillTodo = BacklogDocument.item(url: URL(fileURLWithPath: "/tmp/562.md"), text: mergedRemoteDoing)
        XCTAssertEqual(stillTodo.status, .todo)
        XCTAssertNil(stillTodo.started)
        XCTAssertNil(stillTodo.reported)
        XCTAssertEqual(BacklogCapacity([stillTodo], limits: BacklogLimits(total: 3)).doing, 0)

        // C: Teammate marks task 完成 -> terminal status propagates and frees capacity
        let remoteDone = """
        ---
        id: 548
        title: 遮挡背词再来一组
        project: {{PROJECT_ROOT}}
        status: 完成
        closed: 2027-01-02 21:00
        ---

        ## 阶段小结

        已完成并验证通过。
        """
        let mergedDone = TeamRelayDocument.importFromRelay(
            markdown: remoteDone,
            localProjectRoot: "/Users/longshun/Desktop/Program/00_use/languageLearnByVideo",
            localAssetsDir: "/Users/longshun/.glint/backlog/assets",
            syncID: "sync-548",
            originBy: "longshun",
            assignee: "jennie",
            rev: 5,
            existingLocalText: localDoing,
            currentMemberID: "longshun"
        )
        let doneItem = BacklogDocument.item(url: URL(fileURLWithPath: "/tmp/548.md"), text: mergedDone)
        XCTAssertEqual(doneItem.status, .done)
        XCTAssertEqual(doneItem.closed, "2027-01-02 21:00")
        XCTAssertEqual(doneItem.summary, "已完成并验证通过。")
        XCTAssertEqual(doneItem.workspace?.uuidString, "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")
    }

    func testImportNewlyAssignedToMeEntersInboxOnce() {
        let localMapOnly = """
        ---
        id: 570
        title: 地图任务
        project: /Users/longshun/Desktop/Program/00_use/languageLearnByVideo
        status: 待办
        node: 词汇与词典/刷高频词
        sync_id: sync-570
        origin_by: jennie
        sync_rev: 1
        ---
        """
        let remoteAssigned = """
        ---
        id: 570
        title: 地图任务
        project: {{PROJECT_ROOT}}
        status: 待办
        node: 词汇与词典/刷高频词
        ---
        """
        let newlyAssigned = TeamRelayDocument.importFromRelay(
            markdown: remoteAssigned,
            localProjectRoot: "/Users/longshun/Desktop/Program/00_use/languageLearnByVideo",
            localAssetsDir: "/Users/longshun/.glint/backlog/assets",
            syncID: "sync-570",
            originBy: "jennie",
            assignee: "longshun",
            rev: 2,
            existingLocalText: localMapOnly,
            currentMemberID: "longshun"
        )
        let item1 = BacklogDocument.item(url: URL(fileURLWithPath: "/tmp/570.md"), text: newlyAssigned)
        XCTAssertTrue(item1.inPanel, "newly assigned task should enter local inbox")

        // User removes it from inbox; subsequent edit by teammate must not re-add inbox
        let removedFromInbox = (try? BacklogDocument.removeFields(newlyAssigned, ["inbox"])) ?? newlyAssigned
        let subsequentEdit = TeamRelayDocument.importFromRelay(
            markdown: remoteAssigned.replacingOccurrences(of: "地图任务", with: "地图任务（补充）"),
            localProjectRoot: "/Users/longshun/Desktop/Program/00_use/languageLearnByVideo",
            localAssetsDir: "/Users/longshun/.glint/backlog/assets",
            syncID: "sync-570",
            originBy: "jennie",
            assignee: "longshun",
            rev: 3,
            existingLocalText: removedFromInbox,
            currentMemberID: "longshun"
        )
        let item2 = BacklogDocument.item(url: URL(fileURLWithPath: "/tmp/570.md"), text: subsequentEdit)
        XCTAssertNil(item2.inbox)
        XCTAssertFalse(item2.inPanel)
    }

    func testSanitizeLegacyRemoteStateCleansPollutedFilesSafely() {
        // 1. Polluted by teammate doing (#548 / #562)
        let pollutedDoing = """
        ---
        id: 562
        title: 台词导出打印
        project: /Users/longshun/Desktop/Program/00_use/languageLearnByVideo
        status: 进行中
        started: 2027-01-02 20:10
        reported: 2027-01-02 20:19
        inbox: 2027-01-02 20:05
        node: 资源库与播放/台词导出打印
        sync_id: sync-562
        origin_by: longshun
        sync_rev: 4
        ---
        """
        let remoteDoingTask = RelayTaskRecord(
            syncId: "sync-562", project: "languageLearnByVideo", repo: "main",
            title: "台词导出打印", status: "进行中", node: "资源库与播放/台词导出打印",
            originBy: "longshun", assignee: nil, filename: "562.md",
            markdown: pollutedDoing, assets: [], rev: 4, updatedBy: "jennie", updatedAt: nil
        )
        let cleanedDoing = TeamRelayDocument.sanitizeLegacyRemoteState(
            localText: pollutedDoing, remoteTask: remoteDoingTask, currentMemberID: "longshun"
        )
        XCTAssertNotNil(cleanedDoing)
        let cleanedDoingItem = BacklogDocument.item(url: URL(fileURLWithPath: "/tmp/562.md"), text: cleanedDoing!)
        XCTAssertEqual(cleanedDoingItem.status, .todo)
        XCTAssertNil(cleanedDoingItem.started)
        XCTAssertNil(cleanedDoingItem.reported)
        // Origin is longshun, so longshun's own inbox is preserved
        XCTAssertEqual(cleanedDoingItem.inbox, "2027-01-02 20:05")

        // 2. Polluted by teammate inbox (#26)
        let pollutedInbox = """
        ---
        id: 26
        title: 修复刷词页
        project: /Users/longshun/Desktop/Program/00_use/languageLearnByVideo
        status: 待审核
        inbox: 2027-01-02 20:05
        node: 词汇与词典/刷高频词
        sync_id: sync-26
        origin_by: jennie
        sync_rev: 4
        ---
        """
        let remoteInboxTask = RelayTaskRecord(
            syncId: "sync-26", project: "languageLearnByVideo", repo: "main",
            title: "修复刷词页", status: "待审核", node: "词汇与词典/刷高频词",
            originBy: "jennie", assignee: nil, filename: "26.md",
            markdown: pollutedInbox, assets: [], rev: 4, updatedBy: "jennie", updatedAt: nil
        )
        let cleanedInbox = TeamRelayDocument.sanitizeLegacyRemoteState(
            localText: pollutedInbox, remoteTask: remoteInboxTask, currentMemberID: "longshun"
        )
        XCTAssertNotNil(cleanedInbox)
        let cleanedInboxItem = BacklogDocument.item(url: URL(fileURLWithPath: "/tmp/563.md"), text: cleanedInbox!)
        XCTAssertNil(cleanedInboxItem.inbox)
        XCTAssertFalse(cleanedInboxItem.inPanel)

        // 3. Protection: local task with workspace MUST NOT be touched
        let localWithWorkspace = pollutedDoing.replacingOccurrences(
            of: "status: 进行中",
            with: "status: 进行中\nworkspace: AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        )
        XCTAssertNil(TeamRelayDocument.sanitizeLegacyRemoteState(
            localText: localWithWorkspace, remoteTask: remoteDoingTask, currentMemberID: "longshun"
        ))

        // 4. Protection: task last updated by myself (e.g. AY Desktop start without workspace) MUST NOT be touched
        var ownUpdateTask = remoteDoingTask
        ownUpdateTask.updatedBy = "longshun"
        XCTAssertNil(TeamRelayDocument.sanitizeLegacyRemoteState(
            localText: pollutedDoing, remoteTask: ownUpdateTask, currentMemberID: "longshun"
        ))
    }

    @MainActor
    func testMapOnlyBacklogStoreInboxToggle() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("glint-relay-maponly-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.trashItem(at: dir, resultingItemURL: nil) }

        let doc = """
        ---
        id: 10
        title: 无节点同步任务
        project: /tmp
        status: 待办
        sync_id: sync-10
        origin_by: jennie
        map_only: true
        ---
        """
        let file = dir.appendingPathComponent("010-sync.md")
        try Data(doc.utf8).write(to: file)

        let store = BacklogStore(directory: dir)
        store.reload()
        let initial = try XCTUnwrap(store.item(id: "010-sync.md"))
        XCTAssertFalse(initial.inPanel)

        XCTAssertTrue(store.moveToInbox(initial))
        let inInbox = try XCTUnwrap(store.item(id: "010-sync.md"))
        XCTAssertTrue(inInbox.inPanel)
        XCTAssertFalse(inInbox.mapOnly)
        XCTAssertTrue(inInbox.canRemoveFromInbox)

        XCTAssertTrue(store.removeFromInbox(inInbox))
        let backOnMap = try XCTUnwrap(store.item(id: "010-sync.md"))
        XCTAssertFalse(backOnMap.inPanel)
        XCTAssertTrue(backOnMap.mapOnly)
    }
}
