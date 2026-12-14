import AppKit
import Combine
import SwiftUI

/// Fork: the project map window. A second, self-managed NSWindow (same route
/// as the Review window: the main scene is a single-instance `Window`), so
/// the map can sit on another display next to the terminals. The canvas is
/// `MapCanvasView.swift`; this file is the chrome around it: header, legend,
/// the card that opens when a box is clicked, and the window itself.

struct MapView: View {
    @EnvironmentObject private var store: WorkspaceStore
    @ObservedObject private var maps = ProjectMapStore.shared
    @StateObject private var canvas = MapCanvasController()
    @State private var cache = MapLayoutCache()
    @AppStorage("glint.map.view") private var modeRaw = MapViewMode.planned.rawValue
    /// Areas whose "N built" line is opened up.
    @State private var expanded: Set<String> = []

    private var mode: MapViewMode { MapViewMode(rawValue: modeRaw) ?? .planned }

    var body: some View {
        let tui = TUIStyle(store: store, delta: 0)
        let palette = MapPalette(tui: tui)
        ZStack(alignment: .top) {
            if let tree = maps.tree {
                let layout = cache.layout(for: tree, mode: mode, expanded: expanded, palette: palette)
                MapCanvas(scene: MapScene(project: tree.project, layout: layout, palette: palette,
                                          selectedID: canvas.selectedID),
                          controller: canvas)
                legend
                card(tree)
            } else {
                emptyState
            }
            header(tui)
        }
        .font(tui.font)
        .foregroundStyle(TUIStyle.fg)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bgPane)
        .environment(\.tuiStyle, tui)
        .onChange(of: maps.selectedID) { _, _ in
            canvas.select(nil)
            expanded = []
        }
        .onAppear {
            canvas.toggleFold = { area in expanded.formSymmetricDifference([area]) }
        }
    }

    // MARK: Header

    private func header(_ tui: TUIStyle) -> some View {
        HStack(spacing: 10) {
            Text("Map").font(tui.bold)
            Text(verbatim: "·").foregroundStyle(TUIStyle.dimmer)
            projectPicker
            if let tree = maps.tree {
                HStack(spacing: 2) {
                    modeButton("Planned", .planned)
                    modeButton("Everything", .everything)
                }
                .padding(.leading, 6)
                tally(tree).padding(.leading, 6)
            }
            Spacer(minLength: 12)
            if maps.tree != nil {
                TUIButton("Whole Map") { canvas.fit() }
                TUIButton("Back to Root") { canvas.home() }
                TUIButton(verbatim: "−", help: "Zoom Out") { canvas.zoom(by: 0.8) }
                Text(verbatim: "\(Int((canvas.scale * 100).rounded()))%")
                    .foregroundStyle(TUIStyle.dim)
                    .frame(minWidth: 40)
                TUIButton(verbatim: "+", help: "Zoom In") { canvas.zoom(by: 1.25) }
            }
        }
        .lineLimit(1)
        // Clear of the traffic lights.
        .padding(.leading, 84)
        .padding(.trailing, 14)
        .frame(height: MapCanvasNSView.topInset - 4)
        .background(Theme.bgPane.opacity(0.94))
        .overlay(alignment: .bottom) { TUIRule() }
    }

    private func modeButton(_ title: LocalizedStringKey, _ value: MapViewMode) -> some View {
        TUIButton(title, primary: mode == value) {
            modeRaw = value.rawValue
            canvas.fit()
        }
        .opacity(mode == value ? 1 : 0.6)
    }

    /// What the user can act on, in the order they would: start, look in
    /// on, accept, review. Finished work is only a number at the end.
    private func tally(_ tree: MapTree) -> some View {
        let all = (tree.areas.flatMap { $0.features.flatMap(\.todos) } + tree.unsorted).flatMap(\.flattened)
        var ready = 0, waiting = 0, doing = 0, reported = 0, review = 0, done = 0
        for todo in all {
            switch tree.phase(of: todo.item) {
            case .ready: ready += 1
            case .waiting: waiting += 1
            case .doing: doing += 1
            case .reported: reported += 1
            case .review: review += 1
            case .done: done += 1
            case .parked, .dropped: break
            }
        }
        return HStack(spacing: 10) {
            if ready > 0 { (Text("Ready") + Text(verbatim: " \(ready)")).foregroundStyle(TUIStyle.link) }
            if waiting > 0 { (Text("Waiting on a Step") + Text(verbatim: " \(waiting)")).foregroundStyle(TUIStyle.dim) }
            if doing > 0 { (Text("In Progress") + Text(verbatim: " \(doing)")).foregroundStyle(TUIStyle.ansi(11)) }
            if reported > 0 { (Text("To Accept") + Text(verbatim: " \(reported)")).foregroundStyle(TUIStyle.ansi(11)) }
            if review > 0 { (Text("Needs Review") + Text(verbatim: " \(review)")).foregroundStyle(TUIStyle.ansi(13)) }
            (Text("Done") + Text(verbatim: " \(done)")).foregroundStyle(TUIStyle.dimmer)
        }
    }

    @ViewBuilder
    private var projectPicker: some View {
        let current = maps.projects.first { $0.id == maps.selectedID }
        if maps.projects.count > 1 {
            Menu {
                ForEach(maps.projects) { project in
                    Button(project.name) { maps.selectedID = project.id }
                }
            } label: {
                Text(verbatim: (current?.name ?? "—") + " ▾")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        } else {
            Text(verbatim: current?.name ?? "—")
        }
    }

    private var legend: some View {
        VStack {
            Spacer()
            HStack(spacing: 12) {
                legendItem(.open, "Ready", TUIStyle.link)
                legendItem(.open, "Waiting on a Step", TUIStyle.dimmer)
                legendItem(.doing, "In Progress", TUIStyle.ansi(11))
                legendItem(.done, "Done", TUIStyle.ansi(10))
                legendItem(.dropped, "Dropped", TUIStyle.dimmer)
                Text(verbatim: "·").foregroundStyle(TUIStyle.dimmer)
                Text("Drag to move · pinch or ⌘-scroll to zoom").foregroundStyle(TUIStyle.dimmer)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Theme.bgPane.opacity(0.88))
        }
        .allowsHitTesting(false)
    }

    private func legendItem(_ status: MapStatus, _ title: LocalizedStringKey, _ color: Color) -> some View {
        (Text(verbatim: MapRenderer.glyph(status) + " ").foregroundColor(color)
            + Text(title).foregroundColor(TUIStyle.dim))
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Spacer()
            Text("No project maps yet").font(.system(size: 15, weight: .semibold))
            Text("A map is a file in ~/.glint/projects/ listing the project's areas and features.")
                .foregroundStyle(TUIStyle.dim)
            Spacer()
        }
        .padding(40)
    }

    // MARK: Card

    @ViewBuilder
    private func card(_ tree: MapTree) -> some View {
        if let id = canvas.selectedID {
            GeometryReader { geo in
                HStack {
                    Spacer()
                    Group {
                        if id.hasPrefix("t:"), let todo = tree.todo(id: String(id.dropFirst(2))) {
                            MapTodoCard(tree: tree, todo: todo, canvas: canvas)
                                .id(todo.id)
                        } else if let box = cache.last?.box(id: id), case let .feature(area, feature, counts) = box.content,
                                  let node = tree.areas.first(where: { $0.name == area })?
                                      .features.first(where: { $0.feature.name == feature.name }) {
                            MapFeatureCard(tree: tree, area: area, feature: node, counts: counts, canvas: canvas)
                                .id(id)
                        }
                    }
                    .frame(width: min(420, max(280, geo.size.width - 40)))
                    .frame(maxHeight: max(160, geo.size.height - MapCanvasNSView.topInset - 60), alignment: .top)
                }
                .padding(.top, MapCanvasNSView.topInset + 10)
                .padding(.trailing, 14)
            }
        }
    }
}

/// Recomputes the layout only when the tree or the font changes; the view
/// body runs far more often than that.
private final class MapLayoutCache {
    private var tree: MapTree?
    private var fontKey = ""
    private(set) var last: MapLayout?

    func layout(for tree: MapTree, mode: MapViewMode, expanded: Set<String>, palette: MapPalette) -> MapLayout {
        let key = "\(palette.font.fontName)|\(palette.font.pointSize)|\(mode.rawValue)|\(expanded.sorted())"
        if let last, self.tree == tree, fontKey == key { return last }
        let layout = MapLayout(tree: tree, mode: mode, expanded: expanded, measure: palette.cells)
        self.tree = tree
        fontKey = key
        last = layout
        return layout
    }
}

private struct MapCardFrame<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) { content }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.bgPane)
            .overlay(Rectangle().stroke(TUIStyle.dim, lineWidth: 1))
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct MapTodoCard: View {
    @Environment(\.tuiStyle) private var tui
    @EnvironmentObject private var store: WorkspaceStore
    let tree: MapTree
    let todo: MapTodo
    let canvas: MapCanvasController
    /// The handoff prompt being edited, without the 【地图】 footer (that
    /// line is for the agent; it's put back on save).
    @State private var draft = ""
    @State private var loadedPrompt: String?
    @State private var saveToken = 0

    private var phase: MapPhase { tree.phase(of: todo.item) }

    /// Place in its chain, when it is one of several stages.
    private var stage: Int? {
        let roots = tree.areas.flatMap { $0.features.flatMap(\.todos) } + tree.unsorted
        return roots.flatMap(MapLayout.stages).first { $0.todo.id == todo.id }?.stage
    }

    private var editable: Bool { !todo.item.status.isClosed && todo.item.problem == nil }

    private var workspace: Workspace? {
        todo.item.workspace.flatMap { id in store.workspaces.first { $0.id == id && !$0.archived } }
    }

    /// The panel's own actions, so anything done here behaves exactly like
    /// the to-do panel (limits, review, workspace). Saves the prompt first.
    private func act(_ work: (BacklogStore, BacklogItem) -> Void) {
        let backlog = BacklogStore.shared
        backlog.reload()
        if let fresh = backlog.item(id: todo.item.id) {
            let current = savePrompt(fresh, in: backlog)
            work(backlog, current)
        }
        ProjectMapStore.shared.reload()
    }

    private var trimmedDraft: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func fullPrompt(footer: String?) -> String {
        let body = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let footer else { return body }
        return body.isEmpty ? footer : body + "\n\n" + footer
    }

    /// Writes the draft when it differs from the file. Returns the item as
    /// it stands afterwards.
    @discardableResult
    private func savePrompt(_ item: BacklogItem, in backlog: BacklogStore) -> BacklogItem {
        guard editable, let loaded = loadedPrompt, trimmedDraft != loaded else { return item }
        let footer = MapControl.splitFooter(item.prompt).footer
        let prompt = fullPrompt(footer: footer)
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, prompt != item.prompt else { return item }
        backlog.savePrompt(item, prompt)
        loadedPrompt = MapControl.splitFooter(prompt).body
        return backlog.item(id: item.id) ?? item
    }

    private func flush() {
        let backlog = BacklogStore.shared
        backlog.reload()
        guard let fresh = backlog.item(id: todo.item.id) else { return }
        let before = fresh.prompt
        if savePrompt(fresh, in: backlog).prompt != before { ProjectMapStore.shared.reload() }
    }

    private func scheduleSave() {
        saveToken += 1
        let token = saveToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            guard token == saveToken else { return }
            flush()
        }
    }

    /// Picks up the file's prompt unless the user has unsaved edits.
    private func syncDraft() {
        let body = MapControl.splitFooter(todo.item.prompt).body
        if loadedPrompt == nil || trimmedDraft == loadedPrompt { draft = body }
        loadedPrompt = body
    }

    private func start(_ item: BacklogItem, confirmWaiting: Int? = nil, kind: StartKind = .claude,
                       models: StartModels = StartModels()) {
        if let number = confirmWaiting {
            let alert = NSAlert()
            alert.messageText = String(localized: "#\(number) isn't finished yet")
            alert.informativeText = String(localized: "This to-do follows it. Start anyway?")
            alert.addButton(withTitle: String(localized: "Start Anyway"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        if let id = BacklogActions.requestStart(item, store: store, kind: kind, models: models) {
            store.revealWorkspaceInMainWindow(id)
        }
    }

    /// Rarely used, on the left.
    @ViewBuilder
    private var leftActions: some View {
        switch phase {
        case .review, .ready, .waiting, .parked:
            TUIButton("Drop") { act { $0.close($1, as: .dropped) } }
        case .doing, .reported, .done, .dropped:
            EmptyView()
        }
        if !todo.item.prompt.isEmpty {
            TUICopyButton { fullPrompt(footer: MapControl.splitFooter(todo.item.prompt).footer) }
        }
    }

    /// Used most, on the right; the rightmost is the main one.
    @ViewBuilder
    private var rightActions: some View {
        let item = todo.item
        switch phase {
        case .review:
            TUIButton("Approve") { act { $0.approve($1, prompt: $1.prompt) } }
            TUIButton("Approve and Start", primary: true) {
                act { backlog, fresh in
                    guard backlog.approve(fresh, prompt: fresh.prompt),
                          let approved = backlog.item(id: fresh.id) else { return }
                    start(approved, kind: StartKind.primary(for: approved))
                }
            }
        case .ready, .waiting:
            // Left to right: 加入收件箱 · CX 开工 · CC 开工 · 双终端开工. The
            // main one is the pair start on a deterministic to-do, else CC
            // 开工; none while the stage before isn't finished.
            inboxButton
            let waiting: Int? = { if case let .waiting(number) = phase { return number } else { return nil } }()
            let primary: StartKind? = waiting == nil ? StartKind.primary(for: item) : nil
            // Hover one to pick the model; a plain click uses the default.
            ForEach([StartKind.codex, .claude, .pair], id: \.self) { kind in
                TUIStartButton(kind: kind, primary: primary == kind) { models in
                    act { start($1, confirmWaiting: waiting, kind: kind, models: models) }
                }
            }
        case .doing:
            if let ws = workspace {
                TUIButton("Go to Workspace", primary: true) { store.revealWorkspaceInMainWindow(ws.id) }
                TUIButton("Done") { act { $0.markDone($1) } }
                TUIButton("Done and Close") { act { $0.markDoneAndCloseWorkspace($1, in: store) } }
            } else {
                TUIButton("Done") { act { $0.markDone($1) } }
                TUIButton(item.workspace == nil ? "Start" : "Reopen Workspace", primary: true) {
                    act { start($1, kind: StartKind.primary(for: $1)) }
                }
            }
        case .reported:
            TUIButton("Send Back") { act { $0.setStatus($1, $1.status) } }
            TUIButton("Done", primary: true) { act { $0.markDone($1) } }
            if item.status == .doing, workspace != nil {
                TUIButton("Done and Close") { act { $0.markDoneAndCloseWorkspace($1, in: store) } }
            }
        case .parked:
            TUIButton("Unpark", primary: true) { act { $0.setStatus($1, .todo) } }
        case .done, .dropped:
            EmptyView()
        }
    }

    @ViewBuilder
    private var inboxButton: some View {
        let item = todo.item
        if item.node != nil {
            if item.inbox == nil {
                TUIButton("Add to Inbox") { act { $0.moveToInbox($1) } }
            } else {
                TUIButton("Back to Map") { act { _ = $0.moveToMap($1) } }
            }
        }
    }

    private var statusColor: Color {
        switch todo.status {
        case .done: return TUIStyle.ansi(10)
        case .doing: return TUIStyle.ansi(11)
        case .open: return TUIStyle.fg
        case .dropped: return TUIStyle.dim
        }
    }

    private var moreMenu: some View {
        Menu {
            Button("Open File") { RecapStore.openFile(todo.item.url) }
            Button("Show in Finder") { RecapStore.reveal(todo.item.url) }
        } label: {
            Text(verbatim: "[···]")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    var body: some View {
        let item = todo.item
        MapCardFrame {
            HStack(spacing: 6) {
                if let number = item.number {
                    Text(verbatim: "#\(number)").foregroundStyle(TUIStyle.dim)
                }
                if let stage {
                    Text("Stage \(stage)").foregroundStyle(TUIStyle.dim)
                }
                (Text(verbatim: MapRenderer.glyph(todo.status) + " ")
                    + Text(verbatim: MapRenderer.label(phase) ?? String(localized: String.LocalizationValue(item.status == .done ? "Done" : item.status == .dropped ? "Dropped" : "In Progress"))))
                    .foregroundStyle(phase == .ready ? TUIStyle.link : statusColor)
                if item.feedback != nil {
                    Text("From user feedback").foregroundStyle(TUIStyle.ansi(14))
                }
                if item.node != nil, item.inbox != nil, item.status != .doing, !item.status.isClosed {
                    Text("In Inbox").foregroundStyle(TUIStyle.dim)
                }
                Spacer(minLength: 6)
                moreMenu
                TUIButton(verbatim: "✕", help: "Close") { canvas.select(nil) }
            }
            Text(verbatim: item.title)
                .font(tui.bold)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            placement
            dates
            pairSwitch
            TUIRule()
            if !item.summary.isEmpty || !item.criteria.isEmpty || !item.original.isEmpty || !editable {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if !item.summary.isEmpty {
                            section("Stage Summary", item.summary)
                        }
                        if !item.criteria.isEmpty {
                            section("Acceptance Criteria", item.criteria)
                        }
                        if !item.original.isEmpty, item.original != MapControl.splitFooter(item.prompt).body || !editable {
                            section("What I Said", item.original)
                        }
                        if !editable, !item.prompt.isEmpty, item.prompt != item.original {
                            section("Handoff Prompt", item.prompt)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: editable ? 150 : 320)
            }
            if editable {
                VStack(alignment: .leading, spacing: 3) {
                    (Text("Handoff Prompt") + Text(verbatim: "  ") + Text("Edits save on their own."))
                        .foregroundStyle(TUIStyle.dimmer)
                    TextEditor(text: $draft)
                        .font(tui.font)
                        .foregroundStyle(TUIStyle.fg)
                        .scrollContentBackground(.hidden)
                        .padding(4)
                        .frame(height: 200)
                        .overlay(Rectangle().strokeBorder(TUIStyle.dim, lineWidth: 1))
                        .onChange(of: draft) { _, _ in scheduleSave() }
                }
            }
            TUIRule()
            HStack(spacing: 6) {
                leftActions
                Spacer(minLength: 6)
                rightActions
            }
        }
        .onAppear(perform: syncDraft)
        .onChange(of: todo.item.prompt) { _, _ in syncDraft() }
        .onDisappear(perform: flush)
    }

    @ViewBuilder
    private var placement: some View {
        HStack(spacing: 6) {
            if let location = tree.location(of: todo.id) {
                Text(verbatim: "\(location.area) › \(location.feature.name)").foregroundStyle(TUIStyle.dim)
            } else {
                Text("Unsorted").foregroundStyle(TUIStyle.dim)
            }
            if let after = todo.item.after, let parent = tree.todo(number: after) {
                (Text(verbatim: "· ") + Text("follows")).foregroundStyle(TUIStyle.dim)
                TUIButton(verbatim: "#\(after)") { canvas.select(MapLayout.todoID(parent.id), reveal: true) }
            }
            if !todo.children.isEmpty {
                (Text(verbatim: "· ") + Text("then")).foregroundStyle(TUIStyle.dim)
                ForEach(todo.children) { child in
                    TUIButton(verbatim: child.item.number.map { "#\($0)" } ?? "→") {
                        canvas.select(MapLayout.todoID(child.id), reveal: true)
                    }
                }
            }
        }
        .lineLimit(1)
    }

    /// `mode: pair` on or off. Fixed once the work has started: the
    /// reviewer's right to close it hangs on it.
    @ViewBuilder
    private var pairSwitch: some View {
        let item = todo.item
        let canChange = editable && item.status != .doing
        if canChange || item.isPair {
            Button {
                act { backlog, fresh in backlog.setPair(fresh, !fresh.isPair) }
            } label: {
                (Text(verbatim: item.isPair ? "[x] " : "[ ] ") + Text("Deterministic: Codex does it, Claude checks it"))
                    .foregroundStyle(item.isPair ? TUIStyle.fg : TUIStyle.dim)
            }
            .buttonStyle(.plain)
            .disabled(!canChange)
            .help(Text("Clear finish line, nothing for you to decide. Pair Start lets Claude check the work and mark it done."))
        }
    }

    private var dates: some View {
        let item = todo.item
        var parts: [Text] = []
        if let created = item.created { parts.append(Text("created \(created)")) }
        if let started = item.started { parts.append(Text("started \(started)")) }
        if let closed = item.closed { parts.append(Text("closed \(closed)")) }
        let line = parts.enumerated().reduce(Text(verbatim: "")) { partial, part in
            partial + (part.offset == 0 ? Text(verbatim: "") : Text(verbatim: " · ")) + part.element
        }
        return line.foregroundStyle(TUIStyle.dim).fixedSize(horizontal: false, vertical: true)
    }

    private func section(_ title: LocalizedStringKey, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).foregroundStyle(TUIStyle.dimmer)
            Text(verbatim: body)
                .foregroundStyle(TUIStyle.fg.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }
}

private struct MapFeatureCard: View {
    @Environment(\.tuiStyle) private var tui
    @EnvironmentObject private var store: WorkspaceStore
    let tree: MapTree
    let area: String
    let feature: MapTree.Feature
    let counts: MapCounts
    let canvas: MapCanvasController
    @State private var composing = false
    @State private var title = ""
    @State private var text = ""
    @State private var failure: String?

    /// The last stage of the work still going on here: a new stage goes
    /// after it.
    private var tail: Int? {
        feature.todos.last { $0.flattened.contains { $0.status == .open || $0.status == .doing } }
            .flatMap { MapLayout.stages($0).last?.todo.item.number }
    }

    private func add() { add(start: false) }

    private func add(start: Bool) {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if start, let tail {
            let alert = NSAlert()
            alert.messageText = String(localized: "#\(tail) isn't finished yet")
            alert.informativeText = String(localized: "This to-do follows it. Start anyway?")
            alert.addButton(withTitle: String(localized: "Start Anyway"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        // Work goes where this feature's to-dos already go; else the
        // project's first folder.
        let folder = feature.todos.last?.item.project ?? tree.project.dirs.first ?? ""
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let made = try MapControl().create(.init(title: name, cwd: folder, node: "\(area)/\(feature.feature.name)",
                                                     after: tail, said: body.isEmpty ? name : body,
                                                     note: BacklogDocument.manualNote, prompt: body.isEmpty ? name : body,
                                                     status: .todo))
            composing = false
            title = ""
            text = ""
            failure = nil
            if start {
                let backlog = BacklogStore.shared
                backlog.reload()
                if let item = backlog.item(id: made.url.lastPathComponent),
                   let id = BacklogActions.requestStart(item, store: store) {
                    store.revealWorkspaceInMainWindow(id)
                }
            }
            ProjectMapStore.shared.reload()
        } catch let error as MapControl.Failure {
            failure = error.message
        } catch {
            failure = error.localizedDescription
        }
    }

    @ViewBuilder
    private var composer: some View {
        if composing {
            VStack(alignment: .leading, spacing: 6) {
                TextField("Title", text: $title)
                    .textFieldStyle(.plain)
                    .font(tui.font)
                    .onSubmit(add)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 5)
                    .overlay(Rectangle().strokeBorder(TUIStyle.link.opacity(0.8), lineWidth: 1))
                Text("What to do. Copied as is when you start; leave empty to use the title.")
                    .foregroundStyle(TUIStyle.dimmer)
                    .fixedSize(horizontal: false, vertical: true)
                TextEditor(text: $text)
                    .font(tui.font)
                    .foregroundStyle(TUIStyle.fg)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(height: 96)
                    .overlay(Rectangle().strokeBorder(TUIStyle.dim, lineWidth: 1))
                if let failure {
                    Text(verbatim: failure).foregroundStyle(TUIStyle.warn)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 6) {
                    TUIButton("Cancel") { composing = false }
                    if let tail {
                        Text("Follows #\(tail)").foregroundStyle(TUIStyle.dim)
                    }
                    Spacer(minLength: 6)
                    TUIButton("Add", action: add)
                    TUIButton("Add and Start", primary: true) { add(start: true) }
                }
            }
        } else if feature.feature.state != .cut {
            TUIButton("+ Add a Stage") { composing = true }
        }
    }

    private func fact(_ title: LocalizedStringKey, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).foregroundStyle(TUIStyle.dimmer)
            Text(verbatim: body)
                .foregroundStyle(TUIStyle.fg.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    var body: some View {
        let todos = feature.todos.flatMap(\.flattened)
        MapCardFrame {
            HStack(spacing: 6) {
                Text(verbatim: area).foregroundStyle(TUIStyle.dim)
                Text(verbatim: "›").foregroundStyle(TUIStyle.dimmer)
                Text(verbatim: feature.feature.name).font(tui.bold)
                switch feature.feature.state {
                case .existing: Text("Built earlier").foregroundStyle(TUIStyle.ansi(10))
                case .cut: Text("Removed").foregroundStyle(TUIStyle.dim)
                case .normal: EmptyView()
                }
                Spacer(minLength: 6)
                TUIButton(verbatim: "✕", help: "Close") { canvas.select(nil) }
            }
            if !feature.feature.note.isEmpty {
                Text(verbatim: feature.feature.note)
                    .foregroundStyle(TUIStyle.fg.opacity(0.88))
                    .fixedSize(horizontal: false, vertical: true)
            }
            let facts = feature.feature
            if !facts.detail.isEmpty || !facts.code.isEmpty || !facts.needs.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 7) {
                        if !facts.detail.isEmpty { fact("Where it stands", facts.detail) }
                        if !facts.code.isEmpty { fact("Code", facts.code) }
                        if !facts.needs.isEmpty { fact("Builds on", facts.needs.joined(separator: "、")) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 300)
            }
            TUIRule()
            composer
            if todos.isEmpty {
                Text(feature.feature.state == .existing
                     ? "Built before to-dos were recorded here."
                     : "No to-dos hang here yet.")
                    .foregroundStyle(TUIStyle.dim)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(todos) { todo in MapFeatureRow(tree: tree, todo: todo, canvas: canvas) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
            }
        }
    }
}

private struct MapFeatureRow: View {
    let tree: MapTree
    let todo: MapTodo
    let canvas: MapCanvasController
    @State private var hovering = false

    var body: some View {
        let color: Color = {
            switch todo.status {
            case .done: return TUIStyle.ansi(10)
            case .doing: return TUIStyle.ansi(11)
            case .open: return TUIStyle.fg.opacity(0.75)
            case .dropped: return TUIStyle.dimmer
            }
        }()
        Button {
            canvas.select(MapLayout.todoID(todo.id), reveal: true)
        } label: {
            (Text(verbatim: MapRenderer.glyph(todo.status) + " ").foregroundColor(color)
                + Text(verbatim: MapLayout.numberPrefix(todo.item)).foregroundColor(TUIStyle.dim)
                + Text(verbatim: tree.project.displayTitle(todo.item.title))
                    .foregroundColor(todo.status == .dropped ? TUIStyle.dim : TUIStyle.fg))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(hovering ? Theme.overlay(0.07) : Color.clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - Window

private final class MapHostingView<Content: View>: NSHostingView<Content> {
    override var safeAreaInsets: NSEdgeInsets { NSEdgeInsets() }
    required init(rootView: Content) { super.init(rootView: rootView) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// ⌘W is "Close Pane" app-wide; from the map it should just close the map
/// (same fix as the Review window).
private final class MapWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
final class MapWindowController: NSObject, NSWindowDelegate {
    static let shared = MapWindowController()
    private static let frameAutosaveName = "GlintMapWindow"

    private var window: NSWindow?
    private var watching = false
    private var themeCancellable: AnyCancellable?

    /// Open the map, or bring it forward; a second call while it is the key
    /// window closes it, so the toolbar button and shortcut toggle.
    func toggle(store: WorkspaceStore) {
        if let window, window.isVisible, window.isKeyWindow {
            window.performClose(nil)
        } else {
            present(store: store)
        }
    }

    func present(store: WorkspaceStore) {
        let w = window ?? makeWindow()
        if w.contentView == nil || !w.isVisible {
            let root = MapView()
                .frame(minWidth: 720, minHeight: 460)
                .environmentObject(store)
                .preferredColorScheme(Theme.colorScheme)
                .environment(\.locale, store.preferredLocale)
            w.contentView = MapHostingView(rootView: root)
        }
        themeCancellable = store.$themeRevision.sink { [weak w] _ in
            w?.appearance = NSAppearance(named: Theme.current.isDark ? .darkAqua : .aqua)
        }
        if !watching {
            watching = true
            ProjectMapStore.shared.startWatching()
        }
        window = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func makeWindow() -> NSWindow {
        let w = MapWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        w.title = String(localized: "Project Map")
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.titlebarSeparatorStyle = .none
        // The canvas pans on a background drag; the window must not move with it.
        w.isMovableByWindowBackground = false
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 720, height: 460)
        if !w.setFrameUsingName(Self.frameAutosaveName) { w.center() }
        w.setFrameAutosaveName(Self.frameAutosaveName)
        w.delegate = self
        return w
    }

    func windowWillClose(_ notification: Notification) {
        if watching {
            watching = false
            ProjectMapStore.shared.stopWatching()
        }
        themeCancellable = nil
        // Drop the SwiftUI tree; the window shell is reused on the next open.
        window?.contentView = nil
    }
}
