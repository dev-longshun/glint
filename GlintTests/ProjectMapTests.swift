import XCTest
@testable import Glint

/// Fork: the project map reads a hand-edited project file and hangs to-dos
/// on it by one `node:` line. These pin the forgiving parts: what counts as
/// the same project, where a to-do lands, and that the automatic layout
/// never puts two boxes on top of each other.
@MainActor
final class ProjectMapTests: XCTestCase {
    private let file = """
    ---
    name: 我爱德语
    dirs:
      - ~/Desktop/Program/00_use/woaideyu
      - "/Users/me/code/woaideyu-marketing"
    ---

    # 说明文字不算节点

    - 会员支付
      - 注册开通：注册、付费、开通成功页
      - 收款渠道: 虎皮椒、支付宝官方
    - 学习体验：前台
      - 播放器 [已有]
      - 旧版词卡 [已砍]：换成词汇星球了
    - 运维
    """

    private var project: MapProject {
        MapDocument.parse(url: URL(fileURLWithPath: "/x/woaideyu.md"), text: file)
    }

    private func item(_ number: Int, project path: String = "~/Desktop/Program/00_use/woaideyu",
                      node: String? = nil, after: Int? = nil, status: BacklogStatus = .done) -> BacklogItem {
        var item = BacklogItem(url: URL(fileURLWithPath: "/x/\(String(format: "%03d", number))-a.md"),
                               number: number, title: "我爱德语 事情 \(number)",
                               project: (path as NSString).expandingTildeInPath, status: status)
        item.node = node
        item.after = after
        return item
    }

    func testParsesFrontMatterAreasAndFeatures() {
        let project = project
        XCTAssertEqual(project.name, "我爱德语")
        XCTAssertEqual(project.dirs, ["~/Desktop/Program/00_use/woaideyu", "/Users/me/code/woaideyu-marketing"])
        XCTAssertEqual(project.areas.map(\.name), ["会员支付", "学习体验", "运维"])
        XCTAssertEqual(project.areas[0].features, [
            MapFeature(name: "注册开通", note: "注册、付费、开通成功页"),
            MapFeature(name: "收款渠道", note: "虎皮椒、支付宝官方"),
        ])
        XCTAssertEqual(project.areas[1].features, [
            MapFeature(name: "播放器", state: .existing),
            MapFeature(name: "旧版词卡", note: "换成词汇星球了", state: .cut),
        ])
        XCTAssertTrue(project.areas[2].features.isEmpty)
    }

    func testFileWithoutFrontMatterIsNamedAfterItself() {
        let project = MapDocument.parse(url: URL(fileURLWithPath: "/x/readex.md"), text: "- 阅读\n  - 精读\n")
        XCTAssertEqual(project.name, "readex")
        XCTAssertEqual(project.areas.first?.features.first?.name, "精读")
    }

    func testOwnsSubfoldersAndFirmlinkSpellingButNotSiblings() {
        let project = project
        let home = NSHomeDirectory()
        XCTAssertTrue(project.owns("\(home)/Desktop/Program/00_use/woaideyu"))
        XCTAssertTrue(project.owns("\(home)/Desktop/Program/00_use/woaideyu/web/"))
        XCTAssertTrue(project.owns("/System/Volumes/Data\(home)/Desktop/Program/00_use/woaideyu"))
        XCTAssertTrue(project.owns("/Users/me/code/woaideyu-marketing/promo-video"))
        XCTAssertFalse(project.owns("\(home)/Desktop/Program/00_use/woaideyu-minor"))
        XCTAssertFalse(project.owns("\(home)/Desktop/Program/00_use"))
        XCTAssertFalse(project.owns(nil))
    }

    func testDisplayTitleDropsTheProjectName() {
        let project = project
        XCTAssertEqual(project.displayTitle("我爱德语后台用户列表改成分页"), "后台用户列表改成分页")
        XCTAssertEqual(project.displayTitle("woaideyu 后台操作日志"), "后台操作日志")
        XCTAssertEqual(project.displayTitle("woaideyu-marketing：慢速 Vlog"), "慢速 Vlog")
        XCTAssertEqual(project.displayTitle("我爱德语"), "我爱德语")
        XCTAssertEqual(project.displayTitle("批量下载德语 TEDx"), "批量下载德语 TEDx")
    }

    func testTodosHangOnTheirNodeAndTheRestStayVisible() {
        let items = [
            item(9, node: "会员支付/注册开通"),
            item(142, node: "会员支付 / 收款渠道"),
            item(151, node: "收款渠道", status: .doing),          // bare feature name, unique
            item(92, node: "学习体验／播放器", status: .todo),     // full-width slash
            item(7, node: "会员支付/不存在"),                       // unknown feature
            item(8),                                                 // no node
            item(500, project: "/somewhere/else", node: "会员支付/注册开通"),
        ]
        let tree = MapTree(project: project, items: items)
        XCTAssertEqual(tree.areas[0].features[0].todos.map(\.item.number), [9])
        XCTAssertEqual(tree.areas[0].features[1].todos.map(\.item.number), [142, 151])
        XCTAssertEqual(tree.areas[1].features[0].todos.map(\.item.number), [92])
        XCTAssertEqual(tree.unsorted.map(\.item.number), [7, 8])
        XCTAssertEqual(tree.counts, MapCounts(done: 4, doing: 1, open: 1, dropped: 0))
        XCTAssertEqual(tree.location(of: "142-a.md")?.feature.name, "收款渠道")
        XCTAssertNil(tree.location(of: "008-a.md"))
        XCTAssertNil(tree.todo(number: 500))
    }

    func testFollowUpsBranchOffAndLoopsAreBroken() {
        let chained = MapTree.chain([
            item(155, after: 142), item(142), item(151), item(160, after: 155),
            item(170, after: 999),             // points outside the group
            item(1, after: 2), item(2, after: 1),   // loop: the later link is the one dropped
        ])
        XCTAssertEqual(chained.map(\.item.number), [2, 142, 151, 170])
        XCTAssertEqual(chained[0].children.map(\.item.number), [1])
        XCTAssertEqual(chained[1].children.map(\.item.number), [155])
        XCTAssertEqual(chained[1].children[0].children.map(\.item.number), [160])
        XCTAssertEqual(chained[1].counts.done, 3)
    }

    func testAfterFieldIsReadFromTheFile() {
        let text = """
        ---
        id: 155
        title: 回调又断了
        project: /tmp
        status: 完成
        node: 会员支付/收款渠道
        after: 142    # 接着这条
        feedback: woaideyu:feedback/2
        ---

        ## 原话

        又断了
        """
        let item = BacklogDocument.item(url: URL(fileURLWithPath: "/x/155-a.md"), text: text)
        XCTAssertEqual(item.node, "会员支付/收款渠道")
        XCTAssertEqual(item.after, 142)
        XCTAssertEqual(item.feedback, "woaideyu:feedback/2")
    }

    func testLayoutNeverOverlapsAndKeepsEveryNode() {
        var items: [BacklogItem] = []
        for n in 1...12 { items.append(item(n, node: "会员支付/收款渠道", after: n > 3 ? n - 3 : nil)) }
        for n in 20...24 { items.append(item(n, node: "学习体验/播放器", status: n == 24 ? .dropped : .todo)) }
        for n in 30...33 { items.append(item(n)) }
        let tree = MapTree(project: project, items: items)
        let layout = MapLayout(tree: tree)

        // root + 3 areas + unsorted lane + 4 features + 21 to-dos
        XCTAssertEqual(layout.boxes.count, 1 + 3 + 1 + 4 + 21)
        XCTAssertEqual(Set(layout.boxes.map(\.id)).count, layout.boxes.count)
        for (i, a) in layout.boxes.enumerated() {
            XCTAssertGreaterThanOrEqual(a.x, 0)
            XCTAssertGreaterThanOrEqual(a.y, 0)
            for b in layout.boxes.dropFirst(i + 1) {
                XCTAssertFalse(a.overlaps(b), "\(a.id) overlaps \(b.id)")
            }
        }
        XCTAssertEqual(layout.width, layout.boxes.map(\.maxX).max())
        XCTAssertEqual(layout.height, layout.boxes.map(\.maxY).max())

        // The tree grows down: root above areas above features above to-dos.
        let root = layout.box(id: MapLayout.rootID)!
        let area = layout.box(id: MapLayout.areaID("会员支付"))!
        let feature = layout.box(id: MapLayout.featureID("会员支付", "收款渠道"))!
        let first = layout.box(id: MapLayout.todoID("001-a.md"))!
        let followUp = layout.box(id: MapLayout.todoID("004-a.md"))!
        XCTAssertLessThan(root.maxY, area.y)
        XCTAssertLessThan(area.maxY, feature.y)
        XCTAssertLessThanOrEqual(feature.maxY, first.y)
        // Each level steps in from the one above.
        XCTAssertEqual(feature.x, area.x + MapLayout.indent)
        XCTAssertEqual(first.x, feature.x + MapLayout.indent)
        // A chain's stages sit one under another, numbered in the order
        // they get done; #1 → #4 → #7 → #10 comes before #2's chain.
        XCTAssertEqual(followUp.x, first.x)
        XCTAssertEqual(followUp.y, first.maxY)
        XCTAssertEqual([1, 4, 7, 10].map { layout.box(id: MapLayout.todoID(String(format: "%03d-a.md", $0)))?.stage },
                       [1, 2, 3, 4])
        XCTAssertNil(layout.box(id: MapLayout.todoID("020-a.md"))?.stage)
        XCTAssertEqual(layout.box(id: MapLayout.todoID("020-a.md"))?.phase, .ready)
        XCTAssertEqual(layout.box(atCellX: Double(first.x) + 1, cellY: Double(first.y) + 1)?.id, first.id)
    }

    func testPlannedViewKeepsOpenWorkAndFoldsTheRest() {
        var items = [
            item(1, node: "会员支付/收款渠道"),                                // finished on its own: hidden
            item(2, node: "会员支付/注册开通"),                                // stage 1, finished
            item(3, node: "会员支付/注册开通", after: 2, status: .doing),      // stage 2
            item(4, node: "会员支付/注册开通", after: 3, status: .todo),       // stage 3, waits
            item(5, status: .todo),                                           // unsorted, open
            item(6),                                                          // unsorted, finished
        ]
        items[2].reported = "2026-12-12 10:00"
        let tree = MapTree(project: project, items: items)
        let layout = MapLayout(tree: tree, mode: .planned)
        func todo(_ n: Int) -> MapBox? { layout.box(id: MapLayout.todoID(String(format: "%03d-a.md", n))) }

        // The whole chain stays, finished stage included, so it reads 1 → 2 → 3.
        XCTAssertEqual([2, 3, 4].map { todo($0)?.stage }, [1, 2, 3])
        XCTAssertEqual([2, 3, 4].map { todo($0)?.phase }, [.done, .reported, .waiting(3)])
        XCTAssertNil(todo(1))
        XCTAssertNotNil(todo(5))
        XCTAssertNil(todo(6))
        XCTAssertNotNil(layout.box(id: MapLayout.featureID("会员支付", "注册开通")))
        XCTAssertNil(layout.box(id: MapLayout.featureID("会员支付", "收款渠道")))
        XCTAssertEqual(layout.box(id: MapLayout.foldID("会员支付"))?.content,
                       .folded(area: "会员支付", count: 1, expanded: false))
        XCTAssertEqual(layout.box(id: MapLayout.foldID("学习体验"))?.content,
                       .folded(area: "学习体验", count: 2, expanded: false))
        XCTAssertNil(layout.box(id: MapLayout.foldID("运维")), "an area with no features has nothing to fold")

        // Opening an area's fold lists its features by name, still without
        // their finished to-dos.
        let opened = MapLayout(tree: tree, mode: .planned, expanded: ["会员支付"])
        XCTAssertNotNil(opened.box(id: MapLayout.featureID("会员支付", "收款渠道")))
        XCTAssertNil(opened.box(id: MapLayout.todoID("001-a.md")))
        XCTAssertNil(opened.box(id: MapLayout.featureID("学习体验", "播放器")))
        for layout in [layout, opened] {
            for (i, a) in layout.boxes.enumerated() {
                for b in layout.boxes.dropFirst(i + 1) {
                    XCTAssertFalse(a.overlaps(b), "\(a.id) overlaps \(b.id)")
                }
            }
        }
    }

    func testLongTitlesTakeTwoRows() {
        var long = item(1, node: "会员支付/注册开通")
        long.title = "我爱德语虎皮椒回调又断了：两天没收到回调，三笔靠主动查单补上"
        let tree = MapTree(project: project, items: [long, item(2, node: "会员支付/注册开通")])
        let layout = MapLayout(tree: tree)
        XCTAssertEqual(layout.box(id: MapLayout.todoID("001-a.md"))?.h, 4)
        XCTAssertEqual(layout.box(id: MapLayout.todoID("002-a.md"))?.h, 3)
    }

    /// Developer aid, off unless asked for: draws the real map to a PNG.
    ///   TEST_RUNNER_GLINT_MAP_SNAPSHOT=/tmp/map xcodebuild … test
    func testSnapshotOfRealMapWhenRequested() throws {
        guard let prefix = ProcessInfo.processInfo.environment["GLINT_MAP_SNAPSHOT"], !prefix.isEmpty else {
            throw XCTSkip("set GLINT_MAP_SNAPSHOT to a path prefix to render the map")
        }
        let store = ProjectMapStore()
        store.reload()
        let tree = try XCTUnwrap(store.tree, "no project file in ~/.glint/projects")
        let font = NSFont(name: "JetBrainsMono-Regular", size: 12) ?? .monospacedSystemFont(ofSize: 12, weight: .regular)
        let palette = MapPalette(font: font)
        let layout = MapLayout(tree: tree, measure: palette.cells)
        let scene = MapScene(project: tree.project, layout: layout, palette: palette)
        let content = CGSize(width: CGFloat(layout.width) * palette.cellWidth,
                             height: CGFloat(layout.height) * palette.cellHeight)

        func render(_ name: String, scene: MapScene, size: CGSize, offset: CGPoint, scale: CGFloat) throws {
            let rep = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            rep.size = size
            let base = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
            let ctx = base.cgContext
            ctx.translateBy(x: 0, y: size.height)
            ctx.scaleBy(x: 1, y: -1)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            MapRenderer.draw(scene, in: ctx, size: size, offset: offset, scale: scale)
            NSGraphicsContext.restoreGraphicsState()
            let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try data.write(to: URL(fileURLWithPath: "\(prefix)-\(name).png"))
        }

        let window = CGSize(width: 1500, height: 900)
        let fit = min(1, min((window.width - 60) / content.width, (window.height - 60) / content.height))
        try render("far", scene: scene, size: window,
                   offset: CGPoint(x: (window.width - content.width * fit) / 2, y: 40), scale: fit)
        try render("near", scene: scene, size: window, offset: CGPoint(x: 30, y: 30), scale: 1)
        try render("tiny", scene: scene, size: window, offset: CGPoint(x: 200, y: 120), scale: 0.3)

        // The default view: only what is still to be done.
        let planned = MapLayout(tree: tree, mode: .planned, measure: palette.cells)
        let plannedScene = MapScene(project: tree.project, layout: planned, palette: palette)
        let plannedWidth = CGFloat(planned.width) * palette.cellWidth
        let plannedFit = min(1, min((window.width - 60) / plannedWidth,
                                    (window.height - 100) / (CGFloat(planned.height) * palette.cellHeight)))
        try render("planned", scene: plannedScene, size: window,
                   offset: CGPoint(x: (window.width - plannedWidth * plannedFit) / 2, y: 60), scale: plannedFit)
        let open = MapLayout(tree: tree, mode: .planned, expanded: Set(tree.areas.prefix(2).map(\.name)),
                             measure: palette.cells)
        try render("planned-open", scene: MapScene(project: tree.project, layout: open, palette: palette),
                   size: window, offset: CGPoint(x: 30, y: 30), scale: 1)
    }

    /// Developer aid, off unless asked for: opens the real map window, clicks
    /// a to-do, scrolls and zooms, and saves what the window shows.
    func testWindowRespondsToClickScrollAndZoomWhenRequested() throws {
        guard let prefix = ProcessInfo.processInfo.environment["GLINT_MAP_SNAPSHOT"], !prefix.isEmpty else {
            throw XCTSkip("set GLINT_MAP_SNAPSHOT to a path prefix to exercise the map window")
        }
        func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        func find(_ view: NSView?) -> MapCanvasNSView? {
            guard let view else { return nil }
            if let hit = view as? MapCanvasNSView { return hit }
            for sub in view.subviews { if let hit = find(sub) { return hit } }
            return nil
        }

        let store = WorkspaceStore(activity: PaneActivityStore())
        MapWindowController.shared.present(store: store)
        spin(1.0)
        let window = try XCTUnwrap(NSApp.windows.first { $0.frameAutosaveName == "GlintMapWindow" })
        defer { window.close() }
        window.setContentSize(NSSize(width: 1400, height: 860))
        spin(0.5)
        let canvas = try XCTUnwrap(find(window.contentView))
        let scene = try XCTUnwrap(canvas.scene)

        func capture(_ name: String) throws {
            let view = try XCTUnwrap(window.contentView)
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: "\(prefix)-\(name).png"))
        }
        func windowPoint(of box: MapBox) -> NSPoint {
            let p = scene.palette
            let local = CGPoint(
                x: canvas.offset.x + (CGFloat(box.x) + 2) * p.cellWidth * canvas.scale,
                y: canvas.offset.y + (CGFloat(box.y) + min(1.5, CGFloat(box.h) / 2)) * p.cellHeight * canvas.scale)
            return canvas.convert(local, to: nil)
        }
        func click(_ box: MapBox) throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: windowPoint(of: box), modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                if type == .leftMouseDown { canvas.mouseDown(with: event) } else { canvas.mouseUp(with: event) }
            }
            spin(0.4)
        }
        func scroll(dx: Int32, dy: Int32, command: Bool) throws {
            let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                           wheel1: dy, wheel2: dx, wheel3: 0))
            if command { cg.flags = .maskCommand }
            canvas.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: cg)))
            spin(0.2)
        }

        // Fitted: the whole map inside the window.
        canvas.fit(animated: false)
        spin(0.2)
        let fitted = canvas.scale
        XCTAssertLessThanOrEqual(CGFloat(scene.layout.width) * scene.palette.cellWidth * fitted, 1400)
        try capture("window-fit")

        // Click a to-do: the card opens. Click it again: it closes.
        let todo = try XCTUnwrap(scene.layout.boxes.first { if case .todo = $0.content { return true }; return false })
        try click(todo)
        XCTAssertEqual(canvas.controller?.selectedID, todo.id)
        try capture("window-card")
        try click(todo)
        XCTAssertNil(canvas.controller?.selectedID)

        // A feature opens its list.
        let feature = try XCTUnwrap(scene.layout.box(id: MapLayout.featureID("账号与付费", "收款通道"))
            ?? scene.layout.boxes.first { if case .feature = $0.content { return true }; return false })
        try click(feature)
        XCTAssertEqual(canvas.controller?.selectedID, feature.id)
        try capture("window-feature")
        try click(feature)

        // "N built" opens an area's finished features in place.
        if let fold = scene.layout.boxes.first(where: { if case .folded = $0.content { return true }; return false }) {
            let count = scene.layout.boxes.count
            try click(fold)
            XCTAssertGreaterThan(try XCTUnwrap(canvas.scene).layout.boxes.count, count)
            try capture("window-open")
            try click(fold)
            XCTAssertEqual(try XCTUnwrap(canvas.scene).layout.boxes.count, count)
        }

        // Scrolling pans, ⌘-scroll zooms, and both leave the other alone.
        let before = canvas.offset
        try scroll(dx: -40, dy: -60, command: false)
        XCTAssertNotEqual(canvas.offset, before)
        XCTAssertEqual(canvas.scale, fitted)
        try scroll(dx: 0, dy: 80, command: true)
        XCTAssertNotEqual(canvas.scale, fitted)

        canvas.home()
        spin(0.3)
        XCTAssertEqual(canvas.scale, 1)
        try capture("window-home")
        canvas.zoomAtCenter(by: 0.3)
        spin(0.3)
        try capture("window-far")
        canvas.fit(animated: false)
        spin(0.2)
        XCTAssertEqual(canvas.scale, fitted, accuracy: 0.001)
    }
}
