import AppKit
import SwiftUI

/// Fork: right-hand to-do panel over ~/.glint/backlog, laid out as an
/// Eisenhower board: an inbox for what isn't sorted yet, four quadrants the
/// user drags cards into (and orders by dragging). Status shows on each
/// card instead of grouping them, and changes from the card's right-click
/// menu: park / drop in the inbox, back to to-do / done in a quadrant.
/// Wide panels get the 2×2 grid (the rules between inbox and grid, and
/// between the two rows, drag to resize), narrow ones the same lanes stacked. Drawn in the terminal's own font and ANSI
/// colors so it reads like a TUI next to the panes. Mounted from
/// ContentView only.
struct BacklogPanel: View {
    @EnvironmentObject var store: WorkspaceStore
    @ObservedObject private var backlog = BacklogStore.shared
    @AppStorage(BacklogStore.panelOpenKey) private var panelOpen = false
    @StateObject private var drag = BacklogDragState()
    @State private var expanded: Set<String> = []
    @State private var collapsedLanes: Set<BacklogLane> = []
    /// Fork: which page the inbox area shows (计划中 │ 待验收 │ 搁置).
    @AppStorage(BacklogInboxView.storageKey) private var inboxViewRaw = BacklogInboxView.planned.rawValue
    @AppStorage(SidePanel.inboxShareKey) private var inboxShare = SidePanel.defaultInboxShare
    @AppStorage(SidePanel.topRowShareKey) private var topRowShare = SidePanel.defaultTopRowShare
    /// Heights when a divider drag began; the drag offsets from these.
    @State private var dragStart: SidePanel.BoardHeights?

    var body: some View {
        let tui = TUIStyle(store: store)
        VStack(alignment: .leading, spacing: 0) {
            header(tui)
            TUIRule()
            unreadableGroup(tui)
            GeometryReader { geo in
                if geo.size.width >= SidePanel.matrixMinWidth {
                    wideBoard(height: geo.size.height)
                        .frame(width: geo.size.width, height: geo.size.height)
                } else {
                    narrowBoard
                        .frame(width: geo.size.width, height: geo.size.height)
                }
            }
        }
        .font(tui.font)
        .foregroundStyle(TUIStyle.fg)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.bgPane.opacity(store.terminalOpacity))
        // The main window is movable by its background; without this every
        // row drag (and every gap between rows) moves the window instead of
        // the to-do. Same fix as the sidebar.
        .background(NoDragSurface())
        .environment(\.tuiStyle, tui)
        .onAppear { backlog.startWatching() }
        .onDisappear { backlog.stopWatching() }
    }

    // MARK: Header

    private func header(_ tui: TUIStyle) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                SidePanelTabs()   // fork: To-dos │ Folders │ Recap
                Spacer()
                TUIButton(verbatim: "+ " + String(localized: "New"), help: "Add a to-do yourself", primary: true) {
                    BacklogReviewState.shared.compose()
                }
                TUIButton(verbatim: "✕", help: "Hide To-dos") { panelOpen = false }
            }
            // The notice floats over the capacity line instead of adding a
            // line, so nothing below shifts when it comes and goes.
            capacityLine
                .opacity(backlog.notice == nil ? 1 : 0)
                .overlay(alignment: .leading) {
                    if let notice = backlog.notice {
                        Text(verbatim: "✓ \(notice)")
                            .foregroundStyle(TUIStyle.ansi(10))
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                            .transition(.opacity)
                    }
                }
        }
        .padding(.horizontal, 12)
        .padding(.top, 16)
        .padding(.bottom, 9)
        .animation(.easeOut(duration: 0.15), value: backlog.notice)
    }

    /// `In progress 2/3 [■■□] Room for 1`, or just `In progress 2` with no limit.
    @ViewBuilder
    private var capacityLine: some View {
        let cap = backlog.capacity
        if cap.limits.isUnlimited {
            Text("In progress \(cap.doing)").lineLimit(1)
        } else {
            let slots = HStack(spacing: 0) {
                Text(verbatim: "[").foregroundStyle(TUIStyle.dim)
                ForEach(0..<max(cap.limits.total, cap.doing), id: \.self) { i in
                    Text(verbatim: i < cap.doing ? "■" : "□")
                        .foregroundStyle(slotColor(i, cap))
                }
                Text(verbatim: "]").foregroundStyle(TUIStyle.dim)
            }
            HStack(spacing: 8) {
                Text("In progress \(cap.doing)/\(cap.limits.total)")
                slots
                Text(cap.isFull ? "Full" : "Room for \(cap.left ?? 0)")
                    .foregroundStyle(cap.isFull ? TUIStyle.warn : TUIStyle.dim)
            }
            .lineLimit(1)
        }
    }

    private func slotColor(_ i: Int, _ cap: BacklogCapacity) -> Color {
        guard i < cap.doing else { return TUIStyle.dim }
        return i >= cap.limits.total ? TUIStyle.warn : BacklogStyle.color(.doing)
    }

    // MARK: Board

    /// Inbox on top, then the 2×2 grid. Every area gets an exact height
    /// from the panel's and the two stored shares, never from its cards, and
    /// scrolls inside: a full quadrant can't push the others around. The
    /// two rules drag to move space between areas.
    private func wideBoard(height: CGFloat) -> some View {
        let heights = SidePanel.boardHeights(total: height, inboxShare: inboxShare, topRowShare: topRowShare)
        let room = heights.inbox + heights.top + heights.bottom
        return VStack(spacing: 0) {
            lane(.inbox, height: .fill)
                .frame(height: heights.inbox)
            BoardSplitter(
                onBegin: { dragStart = heights },
                onDrag: { dy in
                    guard let start = dragStart, room > 0 else { return }
                    inboxShare = Double((start.inbox + dy) / room)
                    inboxShare = Double(SidePanel.boardHeights(total: height, inboxShare: inboxShare,
                                                               topRowShare: topRowShare).inbox / room)
                },
                onEnd: { dragStart = nil },
                onReset: { inboxShare = SidePanel.defaultInboxShare }
            )
            HStack(spacing: 0) {
                lane(.quadrant(.urgentImportant), height: .fill)
                TUIVRule()
                lane(.quadrant(.important), height: .fill)
            }
            .frame(height: heights.top)
            BoardSplitter(
                onBegin: { dragStart = heights },
                onDrag: { dy in
                    guard let start = dragStart else { return }
                    let grid = start.top + start.bottom
                    guard grid > 0 else { return }
                    let wanted = min(max(start.top + dy, 0), grid)
                    topRowShare = Double(wanted / grid)
                    topRowShare = Double(SidePanel.boardHeights(total: height, inboxShare: inboxShare,
                                                                topRowShare: topRowShare).top / grid)
                },
                onEnd: { dragStart = nil },
                onReset: { topRowShare = SidePanel.defaultTopRowShare }
            )
            HStack(spacing: 0) {
                lane(.quadrant(.urgent), height: .fill)
                TUIVRule()
                lane(.quadrant(.neither), height: .fill)
            }
            .frame(height: heights.bottom)
        }
    }

    /// Same lanes stacked, each collapsible; the whole panel scrolls.
    private var narrowBoard: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(BacklogLane.all, id: \.self) { lane in
                    self.lane(lane, height: .natural)
                }
            }
            .padding(.bottom, 8)
        }
    }

    private var inboxView: BacklogInboxView { BacklogInboxView(rawValue: inboxViewRaw) ?? .planned }

    private func lane(_ lane: BacklogLane, height: BacklogLaneView.Height) -> some View {
        let page = inboxView
        return BacklogLaneView(
            lane: lane,
            items: lane == .inbox ? BacklogBoard.shelf(page, in: backlog.items)
                                  : BacklogBoard.lane(lane.quadrant, in: backlog.items),
            height: height,
            collapsed: height == .natural && collapsedLanes.contains(lane),
            toggleCollapsed: height == .natural ? { toggleCollapsed(lane) } : nil,
            emptyHint: lane == .inbox ? inboxEmptyHint(page) : nil,
            inboxView: page,
            inboxCounts: lane == .inbox
                ? Dictionary(uniqueKeysWithValues: BacklogInboxView.allCases.map { ($0, BacklogBoard.shelf($0, in: backlog.items).count) })
                : [:],
            selectInboxView: { inboxViewRaw = $0.rawValue },
            onMap: lane == .inbox ? backlog.onlyOnMap.count : 0,
            openMap: { MapWindowController.shared.present(store: store) },
            expanded: expanded,
            toggleExpanded: toggle,
            drag: drag,
            onDrop: { id, before in
                // Out of the drop callback first: the write reloads the list.
                DispatchQueue.main.async { BacklogActions.place(id, in: lane.quadrant, before: before, store: store) }
            }
        )
    }

    private func inboxEmptyHint(_ page: BacklogInboxView) -> LocalizedStringKey {
        switch page {
        case .planned:
            return backlog.items.isEmpty
                ? "Tell the Assistant what you want done; it writes the to-do here for you to review."
                : "New to-dos land here. Drag one into a quadrant; drop it back here to take it out. Right-click to park or drop."
        case .verifying:
            return "Work that's done but still has to be deployed and checked. Its workspace stays open and it doesn't count as in progress. Click [To Accept] on a to-do in progress to move it here."
        case .parked:
            return "Parked to-dos. Right-click one to unpark or drop it, or drag it into a quadrant."
        }
    }

    private func toggleCollapsed(_ lane: BacklogLane) {
        if collapsedLanes.contains(lane) { collapsedLanes.remove(lane) } else { collapsedLanes.insert(lane) }
    }

    @ViewBuilder
    private func unreadableGroup(_ tui: TUIStyle) -> some View {
        let broken = backlog.items.filter { $0.problem != nil }
        if !broken.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("Unreadable").font(tui.bold).foregroundStyle(TUIStyle.warn)
                    Text(verbatim: "\(broken.count)").foregroundStyle(TUIStyle.dim)
                }
                ForEach(broken) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: "✗").foregroundStyle(TUIStyle.warn)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: item.url.lastPathComponent).lineLimit(1)
                            Text(item.problem ?? "").foregroundStyle(TUIStyle.dim)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 4)
                        TUIButton("Show in Finder") { backlog.reveal(item) }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            TUIRule()
        }
    }

    private func toggle(_ id: String) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    }
}

// MARK: - Row

/// One card: number + title (two lines at most until expanded), then
/// project · age. Buttons slide over the meta line on hover so nothing
/// moves under the pointer; clicking expands it with the prompt and every
/// action. In progress gets a green edge.
struct BacklogRow: View {
    @AppStorage(StartButtonLayout.key) private var startLayout = StartButtonLayout()
    @EnvironmentObject var store: WorkspaceStore
    @Environment(\.tuiStyle) private var tui
    @ObservedObject private var backlog = BacklogStore.shared
    @ObservedObject private var relay = TeamRelayStore.shared
    let item: BacklogItem
    let expanded: Bool
    let toggleExpanded: () -> Void
    @State private var hovering = false
    /// One of this row's start buttons has its model menu up. The row keeps
    /// showing its buttons meanwhile: the pointer leaves the row on its way
    /// to the menu, and hiding the button would take the menu with it.
    @State private var startMenuOpen = false

    private var workspace: Workspace? {
        BacklogActions.workspace(for: item, in: store)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(verbatim: BacklogStyle.glyph(item.status))
                .foregroundStyle(BacklogStyle.color(item.status))
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if let number = item.number {
                        Text(verbatim: "#\(number)").foregroundStyle(TUIStyle.dim)
                    }
                    if relay.isTaskUnread(item) {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 6, height: 6)
                            .accessibilityLabel(Text("Unread update"))
                    }
                    Text(verbatim: item.title)
                        .foregroundStyle(item.status == .parked ? TUIStyle.dim : TUIStyle.fg)
                        .lineLimit(expanded ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !expanded && (hovering || startMenuOpen) && canStart && !startLayout.visible.isEmpty {
                    VStack(alignment: .trailing, spacing: 4) {
                        actions
                        startButtons
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                } else {
                    metaLine
                }
                if item.status.holdsWorkspace { workspaceLine }
                if expanded {
                    if item.status != .review { promptPreview }
                    VStack(alignment: .trailing, spacing: 6) {
                        HStack(spacing: 6) {
                            Spacer(minLength: 0)
                            if item.status != .review { TUICopyButton { item.prompt } }
                            if relay.enabled, !relay.teammates.isEmpty, relay.projectSlug(for: item) != nil {
                                Menu {
                                    ForEach(relay.teammates) { member in
                                        Button(member.name) {
                                            Task { await relay.dispatch(item, to: member) }
                                        }
                                    }
                                } label: {
                                    Text("Forward").foregroundStyle(TUIStyle.link)
                                }
                                .menuStyle(.borderlessButton)
                                .menuIndicator(.hidden)
                                .fixedSize()
                            }
                            actions
                        }
                        if canStart { startButtons }
                    }
                }
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint)
        .overlay(alignment: .leading) {
            if item.status == .doing {
                Rectangle().fill(BacklogStyle.color(.doing)).frame(width: 2)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .environment(\.startMenuOpenChanged) { startMenuOpen = $0 }
        .onTapGesture {
            if let sid = item.syncID { relay.markTaskRead(sid) }
            if item.status == .review { BacklogReviewState.shared.open(item, mode: .review) }
            else { toggleExpanded() }
        }
        .modifier(BacklogCardDrag(item: item, font: tui.font))
        .contextMenu { menu }
    }

    private var tint: Color {
        if hovering { return Theme.current.selectionBg.opacity(0.16) }
        if item.status == .doing { return BacklogStyle.color(.doing).opacity(0.07) }
        return .clear
    }

    /// Meta text, with the row's buttons laid over its right end on hover.
    private var metaLine: some View {
        HStack(spacing: 0) {
            (meta ?? Text(verbatim: " ")).lineLimit(1)
            Spacer(minLength: 0)
        }
        .overlay(alignment: .trailing) {
            if (hovering || startMenuOpen) && !expanded {
                HStack(spacing: 6) { actions }
                    .padding(.leading, 8)
                    .background(ZStack { Theme.bgPane; tint })
            }
        }
    }

    /// `project · age · n images`; nil when there's nothing to show.
    private var meta: Text? {
        var parts: [Text] = []
        if let project = item.projectName { parts.append(Text(verbatim: project)) }
        if item.reported != nil { parts.append(Text("Agent Says Done")) }
        else if let after = backlog.waitingFor(item) { parts.append(Text("After #\(after)")) }
        if item.status == .verifying, let waiting = waitingText { parts.append(waiting) }
        else if let age = ageText { parts.append(Text(age)) }
        if !item.images.isEmpty { parts.append(Text("\(item.images.count) images")) }
        if let assignee = item.assignee, !assignee.isEmpty {
            parts.append(Text(verbatim: "→ \(assignee)"))
        } else if let originBy = item.originBy, !originBy.isEmpty, originBy != relay.myMemberID {
            parts.append(Text(verbatim: "← \(originBy)"))
        }
        guard let first = parts.first else { return nil }
        let dot = Text(verbatim: " · ").foregroundColor(TUIStyle.dimmer)
        return parts.dropFirst().reduce(first.foregroundColor(TUIStyle.dim)) {
            $0 + dot + $1.foregroundColor(TUIStyle.dim)
        }
    }

    /// 待验收 for how long. Turns yellow after a day so it isn't forgotten
    /// (the color is set here, so `meta`'s dim doesn't override it).
    private var waitingText: Text? {
        guard let since = BacklogStore.parseStamp(item.verifying)?.date else { return nil }
        let minutes = max(0, Int(Date().timeIntervalSince(since) / 60))
        let text: Text
        if minutes < 60 { text = Text("Waiting \(minutes)m") }
        else if minutes < 24 * 60 { text = Text("Waiting \(minutes / 60)h") }
        else { text = Text("Waiting \(minutes / (24 * 60))d") }
        return minutes >= 24 * 60 ? text.foregroundColor(TUIStyle.warn) : text
    }

    private var ageText: LocalizedStringKey? {
        if item.status == .doing, let days = Self.daysSince(item.started) {
            return days == 0 ? "started today" : "started \(days)d ago"
        }
        guard let days = Self.daysSince(item.created) else { return nil }
        return days == 0 ? "today" : "\(days)d ago"
    }

    static func daysSince(_ day: String?) -> Int? {
        // `started` may carry a time (`2026-12-08 14:30`); only the day counts.
        guard let date = BacklogStore.parseStamp(day)?.date else { return nil }
        return daysSince(date)
    }

    static func daysSince(_ date: Date) -> Int {
        let cal = Calendar.current
        return max(0, cal.dateComponents([.day], from: cal.startOfDay(for: date), to: cal.startOfDay(for: Date())).day ?? 0)
    }

    @ViewBuilder
    private var workspaceLine: some View {
        Group {
            if let ws = workspace {
                HStack(spacing: 6) {
                    Text(verbatim: "↳ \(ws.displayName)").lineLimit(1)
                    if store.selectedWorkspaceID == ws.id { Text("(current)").foregroundStyle(TUIStyle.dim) }
                }
                .foregroundStyle(TUIStyle.link)
            } else if item.workspace != nil {
                (Text(verbatim: "↳ ") + Text("Its workspace was closed")).foregroundStyle(TUIStyle.warn)
            } else {
                (Text(verbatim: "↳ ") + Text("No workspace yet")).foregroundStyle(TUIStyle.dim)
            }
        }
        .lineLimit(1)
    }

    private var promptPreview: some View {
        HStack(alignment: .top, spacing: 7) {
            Rectangle().fill(TUIStyle.dimmer).frame(width: 1)
            Text(verbatim: item.prompt.isEmpty ? "—" : item.prompt)
                .foregroundStyle(TUIStyle.dim)
                .lineLimit(10)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var actions: some View {
        if item.status == .review {
            TUIButton("Review Prompt", primary: true) {
                BacklogReviewState.shared.open(item, mode: .review)
            }
        } else if item.status == .parked {
            TUIButton("Unpark", primary: true) { BacklogActions.requestUnpark(item, store: store) }
        } else if item.status.holdsWorkspace || item.reported != nil {
            BacklogProgressButtons(item: item) { action in action(backlog, item) }
        }
    }

    private var canStart: Bool {
        item.reported == nil && (item.status == .todo || (item.status == .doing && workspace == nil))
    }

    private var startButtons: some View {
        StartKindButtons(primary: StartKind.primary(for: item)) { kind, models in
            BacklogActions.requestStart(item, store: store, kind: kind, models: models)
        }
    }

    /// In a quadrant (parked and 待验收 cards show in the inbox area whatever
    /// their file says).
    private var inQuadrant: Bool { item.quadrant != nil && item.status.isOnBoard }

    @ViewBuilder
    private var menu: some View {
        if item.status == .review {
            Button("Review Prompt…") { BacklogReviewState.shared.open(item, mode: .review) }
        } else {
            Button("Edit Prompt…") { BacklogReviewState.shared.open(item, mode: .edit) }
        }
        Button("Copy Prompt") { backlog.copyPrompt(item) }
        if relay.enabled, !relay.teammates.isEmpty, relay.projectSlug(for: item) != nil {
            Menu("Forward to Teammate") {
                ForEach(relay.teammates) { member in
                    Button(member.name) {
                        Task { await relay.dispatch(item, to: member) }
                    }
                }
            }
        }
        Button("Open File") { RecapStore.openFile(item.url) }
        Divider()
        BacklogStatusMenu(item: item) { action in action(backlog, item) }
        if canStart {
            ForEach(startLayout.visible, id: \.self) { kind in
                Button(TUIStartButton.title(kind)) { BacklogActions.requestStart(item, store: store, kind: kind) }
            }
            if !startLayout.hidden.contains(.desktop), let folder = item.project {
                Button("Draft in Antigravity Desktop") { AntigravityDesktop.open(folder: folder, prompt: item.prompt) }
            }
        }
        Divider()
        if item.status != .verifying {
            Menu("Move to Quadrant") {
                ForEach(BacklogQuadrant.allCases.filter { !inQuadrant || $0 != item.quadrant }, id: \.self) { quadrant in
                    Button(BacklogStyle.title(quadrant)) { BacklogActions.place(item.id, in: quadrant, before: nil, store: store) }
                }
            }
        }
        if item.canRemoveFromInbox {
            Button("Remove from Inbox") { backlog.removeFromInbox(item) }
        }
        if inQuadrant {
            Button("Back to Inbox") { backlog.place(item.id, in: nil, before: nil) }
        }
        Divider()
        Button("Show in Finder") { backlog.reveal(item) }
    }
}

struct BacklogProgressButtons: View {
    @EnvironmentObject private var store: WorkspaceStore
    let item: BacklogItem
    let perform: ((BacklogStore, BacklogItem) -> Void) -> Void

    var body: some View {
        HStack(spacing: 6) {
            let workspace = BacklogActions.workspace(for: item, in: store)
            if item.status == .verifying {
                TUIButton("Found a Problem") { perform { BacklogActions.requestSendBack($1, backlog: $0) } }
                    .help(Text("Back to In Progress, in the quadrant it came from."))
            }
            if let workspace {
                TUIButton("Go to Workspace", primary: true) { store.revealWorkspaceInMainWindow(workspace.id) }
            }
            // Park moved to the right-click menu to make room for this one.
            if item.status == .doing {
                TUIButton("To Accept") { perform { BacklogActions.requestVerify($1, backlog: $0) } }
                    .help(Text("The work is done; check it once it's deployed. Frees an in-progress slot, and the workspace stays open."))
            }
            TUIButton("Done") { perform { $0.markDone($1) } }
            if let workspace, !workspace.isPinned {
                TUIButton("Done and Close") { perform { $0.markDoneAndCloseWorkspace($1, in: store) } }
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }
}

struct BacklogStatusMenu: View {
    @EnvironmentObject private var store: WorkspaceStore
    let item: BacklogItem
    let perform: ((BacklogStore, BacklogItem) -> Void) -> Void

    var body: some View {
        if item.reported != nil, item.status != .parked {
            Button("Send Back") { perform { $0.setStatus($1, $1.status) } }
        }
        if item.status == .doing {
            Button("To Accept") { perform { BacklogActions.requestVerify($1, backlog: $0) } }
            Button("Back to To Do") { perform { $0.setStatus($1, .todo) } }
        }
        if item.status == .verifying {
            Button("Found a Problem") { perform { BacklogActions.requestSendBack($1, backlog: $0) } }
        }
        if item.status.holdsWorkspace, let workspace = BacklogActions.workspace(for: item, in: store) {
            Button("Go to Workspace") { store.revealWorkspaceInMainWindow(workspace.id) }
            if !workspace.isPinned {
                Button("Done and Close") { perform { $0.markDoneAndCloseWorkspace($1, in: store) } }
            }
        }
        if item.status == .todo || item.status.holdsWorkspace {
            Button("Done") { perform { $0.markDone($1) } }
        }
        if item.status == .parked {
            Button("Unpark") { perform { BacklogActions.requestUnpark($1, store: store) } }
        } else if !item.status.isClosed, !store.workspaces.contains(where: { $0.id == item.workspace && $0.isPinned }) {
            Button("Park") { perform { BacklogActions.requestPark($1, backlog: $0, store: store) } }
        }
        if !item.status.isClosed, !item.status.holdsWorkspace {
            Button("Drop") { perform { $0.drop($1, in: store) } }
            Button(item.isPair ? "Unmark Deterministic" : "Mark Deterministic") {
                perform { $0.setPair($1, !$1.isPair) }
            }
        }
    }
}

// MARK: - TUI look

/// The terminal's font (family + CJK fallback, one point smaller than the
/// panes) and its ANSI palette, so the panel sits next to a TUI like one.
struct TUIStyle {
    let font: Font
    let bold: Font
    let nsFont: NSFont

    @MainActor
    init(store: WorkspaceStore, delta: CGFloat = -1) {
        let size = min(max(CGFloat(store.terminalFontSize) + delta, 10), 18)
        let regular = TUIFontCache.font(family: store.terminalFontFamily, cjk: store.terminalCJKFontFamily,
                                        size: size, bold: false)
        let heavy = TUIFontCache.font(family: store.terminalFontFamily, cjk: store.terminalCJKFontFamily,
                                      size: size, bold: true)
        nsFont = regular
        font = Font(regular)
        bold = Font(heavy)
    }

    fileprivate init(fallbackSize size: CGFloat) {
        nsFont = .monospacedSystemFont(ofSize: size, weight: .regular)
        font = .system(size: size, design: .monospaced)
        bold = .system(size: size, weight: .bold, design: .monospaced)
    }

    static func ansi(_ index: Int) -> Color {
        Theme.current.palette[safe: index] ?? Theme.current.foreground
    }

    static var fg: Color { Theme.current.foreground }
    static var dim: Color { Theme.text3 }
    static var dimmer: Color { Theme.text4.opacity(0.8) }
    static var link: Color { ansi(12) }
    static var warn: Color { ansi(9) }
    /// Yellow, for "* Edited".
    static var highlight: Color { ansi(11) }
}

private struct TUIStyleKey: EnvironmentKey {
    static let defaultValue = TUIStyle(fallbackSize: 12)
}

extension EnvironmentValues {
    var tuiStyle: TUIStyle {
        get { self[TUIStyleKey.self] }
        set { self[TUIStyleKey.self] = newValue }
    }
}

@MainActor
private enum TUIFontCache {
    private static var cache: [String: NSFont] = [:]

    static func font(family: String, cjk: String, size: CGFloat, bold: Bool) -> NSFont {
        let key = "\(family)|\(cjk)|\(size)|\(bold)"
        if let hit = cache[key] { return hit }
        let base = NSFontManager.shared.font(withFamily: family,
                                             traits: bold ? .boldFontMask : [],
                                             weight: bold ? 9 : 5,
                                             size: size)
            ?? .monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular)
        var result = base
        if !cjk.isEmpty, NSFontManager.shared.availableFontFamilies.contains(cjk) {
            var attributes: [NSFontDescriptor.AttributeName: Any] = [.family: cjk]
            if bold { attributes[.traits] = [NSFontDescriptor.TraitKey.symbolic: NSFontDescriptor.SymbolicTraits.bold.rawValue] }
            let fallback = NSFontDescriptor(fontAttributes: attributes)
            let descriptor = base.fontDescriptor.addingAttributes([.cascadeList: [fallback]])
            result = NSFont(descriptor: descriptor, size: size) ?? base
        }
        cache[key] = result
        return result
    }
}

/// `[label]` text button; hover inverts it like a selected TUI cell.
struct TUIButton: View {
    private let label: Text
    private let help: LocalizedStringKey?
    var primary = false
    let action: () -> Void
    @State private var hovering = false

    init(_ title: LocalizedStringKey, primary: Bool = false, action: @escaping () -> Void) {
        label = Text(title)
        help = nil
        self.primary = primary
        self.action = action
    }

    init(verbatim title: String, help: LocalizedStringKey? = nil, primary: Bool = false, action: @escaping () -> Void) {
        label = Text(verbatim: title)
        self.help = help
        self.primary = primary
        self.action = action
    }

    var body: some View {
        let tint = primary ? TUIStyle.link : TUIStyle.fg
        let content = (Text(verbatim: "[") + label + Text(verbatim: "]"))
            .foregroundStyle(hovering ? Theme.bgPane : tint)
            .padding(.horizontal, 1)
            .background(hovering ? tint : Color.clear)
        let button = Button(action: action) { content.contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
        if let help { button.help(help) } else { button }
    }
}

/// `[Copy Prompt]` that turns into `[✓ Copied]` for two seconds instead of
/// posting a notice. Keeps the wider label's width so neighbours stay put.
struct TUICopyButton: View {
    let text: () -> String
    @State private var copied = false
    @State private var token = 0
    @State private var hovering = false

    var body: some View {
        let tint = copied ? TUIStyle.ansi(10) : TUIStyle.fg
        let idle = Text(verbatim: "[") + Text("Copy Prompt") + Text(verbatim: "]")
        let done = Text(verbatim: "[✓ ") + Text("Copied") + Text(verbatim: "]")
        Button {
            BacklogStore.copyToPasteboard(text())
            token += 1
            let mine = token
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                if token == mine { copied = false }
            }
        } label: {
            ZStack(alignment: .leading) {
                idle.opacity(copied ? 0 : 1)
                if copied { done }
            }
            .foregroundStyle(hovering ? Theme.bgPane : tint)
            .padding(.horizontal, 1)
            .background(hovering ? tint : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Cards drag between lanes, except 待验收 ones: they only go back to the
/// board through 「有问题，退回」.
private struct BacklogCardDrag: ViewModifier {
    let item: BacklogItem
    let font: Font

    func body(content: Content) -> some View {
        if item.status == .verifying {
            content
        } else {
            content.draggable(item.id) {
                Text(verbatim: "\(BacklogStyle.glyph(item.status)) \(item.title)")
                    .font(font)
                    .foregroundStyle(TUIStyle.fg)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Theme.bgPane)
            }
        }
    }
}

struct TUIRule: View {
    var body: some View {
        Rectangle().fill(TUIStyle.dimmer).frame(height: 1).opacity(0.6)
    }
}

struct TUIVRule: View {
    var body: some View {
        Rectangle().fill(TUIStyle.dimmer).frame(width: 1).opacity(0.6)
    }
}

enum BacklogStyle {
    static func title(_ status: BacklogStatus) -> LocalizedStringKey {
        switch status {
        case .review: return "Needs Review"
        case .doing: return "In Progress"
        case .verifying: return "To Accept"
        case .todo: return "To Do"
        case .parked: return "Parked"
        case .done: return "Done"
        case .dropped: return "Dropped"
        }
    }

    static func title(_ quadrant: BacklogQuadrant) -> LocalizedStringKey {
        switch quadrant {
        case .urgentImportant: return "Important & Urgent"
        case .important: return "Important, Not Urgent"
        case .urgent: return "Urgent, Not Important"
        case .neither: return "Neither"
        }
    }

    /// What to do with that quadrant, shown dim next to its title.
    static func hint(_ quadrant: BacklogQuadrant) -> LocalizedStringKey {
        switch quadrant {
        case .urgentImportant: return "Do now"
        case .important: return "Schedule it"
        case .urgent: return "Make it quick"
        case .neither: return "Maybe never"
        }
    }

    static func color(_ quadrant: BacklogQuadrant) -> Color {
        switch quadrant {
        case .urgentImportant: return TUIStyle.ansi(9)
        case .important: return TUIStyle.ansi(14)
        case .urgent: return TUIStyle.ansi(11)
        case .neither: return TUIStyle.dim
        }
    }

    static func glyph(_ status: BacklogStatus) -> String {
        switch status {
        case .review: return "◆"
        case .doing: return "●"
        case .verifying: return "◎"
        case .todo: return "○"
        case .parked: return "◌"
        case .done: return "✓"
        case .dropped: return "✗"
        }
    }

    static func color(_ status: BacklogStatus) -> Color {
        switch status {
        case .review: return TUIStyle.ansi(13)
        case .doing: return TUIStyle.ansi(10)
        case .verifying: return TUIStyle.ansi(12)
        case .todo: return TUIStyle.fg
        case .parked, .done, .dropped: return TUIStyle.dim
        }
    }
}

// MARK: - Actions shared by the panel and the review card

@MainActor
enum BacklogActions {
    static func workspace(for item: BacklogItem, in store: WorkspaceStore) -> Workspace? {
        guard item.status.holdsWorkspace, let id = item.workspace else { return nil }
        return store.workspaces.first { $0.id == id && !$0.archived }
    }

    /// 进行中 → 待验收: the workspace stays, the in-progress slot frees up.
    static func requestVerify(_ item: BacklogItem, backlog: BacklogStore) {
        backlog.reloadIfChanged()
        guard let fresh = backlog.item(id: item.id), fresh.status == .doing,
              backlog.setStatus(fresh, .verifying) else {
            showNotice(String(localized: "Couldn't move this to-do to To Accept."))
            return
        }
        ProjectMapStore.shared.reloadIfChanged()
    }

    /// 待验收 → 进行中, back in the quadrant it came from. Warns first when
    /// that goes past the in-progress limit.
    static func requestSendBack(_ item: BacklogItem, backlog: BacklogStore) {
        backlog.reloadIfChanged()
        guard let fresh = backlog.item(id: item.id), fresh.status == .verifying else { return }
        guard confirmCapacity(proceedTitle: String(localized: "Send Back Anyway")) else { return }
        guard backlog.setStatus(fresh, .doing) else {
            showNotice(String(localized: "Couldn't send this to-do back to In Progress."))
            return
        }
        ProjectMapStore.shared.reloadIfChanged()
    }

    static func requestPark(_ item: BacklogItem, backlog: BacklogStore, store: WorkspaceStore) {
        switch backlog.park(item, in: store) {
        case .parked: break
        case .missingSession:
            showNotice(String(localized: "An Agent pane has no confirmed session ID. The workspace was left open to keep the session running."))
        case .failed:
            showNotice(String(localized: "Couldn't park this to-do."))
        }
    }

    static func place(_ id: String, in quadrant: BacklogQuadrant?, before: String?, store: WorkspaceStore) {
        let backlog = BacklogStore.shared
        backlog.reloadIfChanged()
        if quadrant != nil, let item = backlog.item(id: id), item.status == .parked,
           !requestUnpark(item, store: store) { return }
        backlog.place(id, in: quadrant, before: before)
    }

    @discardableResult
    static func requestUnpark(_ item: BacklogItem, store: WorkspaceStore) -> Bool {
        let backlog = BacklogStore.shared
        var result = backlog.unpark(item, in: store)
        if result == .atCapacity {
            guard confirmCapacity(proceedTitle: String(localized: "Resume Anyway")) else { return false }
            result = backlog.unpark(item, in: store, allowOverCapacity: true)
        }
        switch result {
        case let .restored(id, missingSession):
            if missingSession {
                showNotice(String(localized: "No saved session ID for one or more Agent panes. Those panes will open as shells."))
            }
            store.revealWorkspaceInMainWindow(id)
        case let .returnedToTodo(missingWorkspace):
            if missingWorkspace {
                showNotice(String(localized: "The saved workspace is unavailable. This to-do is back in To Do."))
            }
        case .atCapacity, .failed:
            showNotice(String(localized: "Couldn't unpark this to-do."))
            return false
        }
        ProjectMapStore.shared.reloadIfChanged()
        return true
    }

    private static func showNotice(_ text: String) {
        let alert = NSAlert()
        alert.messageText = text
        alert.runModal()
    }

    /// Returns the new workspace, nil when it didn't start.
    @discardableResult
    static func requestStart(_ item: BacklogItem, store: WorkspaceStore, kind: StartKind = .claude,
                             models: StartModels = StartModels()) -> UUID? {
        let backlog = BacklogStore.shared
        backlog.reloadIfChanged()
        guard let fresh = backlog.item(id: item.id) else { return nil }
        if fresh.status == .review {
            BacklogReviewState.shared.open(fresh, mode: .review)
            return nil
        }
        guard workspace(for: fresh, in: store) == nil else { return nil }
        if let number = backlog.waitingFor(fresh) {
            let alert = NSAlert()
            alert.messageText = String(localized: "#\(number) isn't finished yet")
            alert.informativeText = String(localized: "This to-do follows it. Start anyway?")
            alert.addButton(withTitle: String(localized: "Start Anyway"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        }
        // Already counted when it's the one in progress being given a workspace.
        if fresh.status != .doing, !confirmCapacity() { return nil }
        let result: Result<UUID, BacklogStore.StartError>
        switch kind {
        case .desktop:
            guard fresh.reported == nil, fresh.status == .todo || fresh.status == .doing else { return nil }
            guard let folder = fresh.project else {
                showNotice(BacklogStore.StartError.noProject.message)
                return nil
            }
            let model = models.desktop ?? UserDefaults.standard.string(forKey: BacklogStart.desktopDefaultModelKey) ?? ""
            AntigravityDesktop.start(folder: folder, prompt: fresh.prompt, model: model) {
                if !backlog.markDesktopStarted(fresh) {
                    showNotice(String(localized: "Sent to Antigravity, but the to-do could not be updated. Check it before starting again."))
                }
                ProjectMapStore.shared.reloadIfChanged()
            }
            return nil
        case .claude: result = backlog.start(fresh, in: store, agent: .claude, models: models)
        case .codex: result = backlog.start(fresh, in: store, agent: .codex, models: models)
        case .agy: result = backlog.start(fresh, in: store, agent: .agy, models: models)
        case .pair: result = backlog.startPair(fresh, in: store, models: models)
        }
        switch result {
        case let .success(id):
            ProjectMapStore.shared.reloadIfChanged()
            store.revealWorkspaceInMainWindow(id)
            return id
        case let .failure(error):
            let alert = NSAlert()
            alert.messageText = String(localized: "Couldn't start this to-do")
            alert.informativeText = error.message
            alert.runModal()
            return nil
        }
    }

    /// Warn once when starting would break the limits in Settings.
    /// Returns true to go ahead.
    private static func confirmCapacity(proceedTitle: String = String(localized: "Start Anyway")) -> Bool {
        let backlog = BacklogStore.shared
        let cap = backlog.capacity
        guard cap.isFull else { return true }
        let doing = backlog.items.filter { $0.status == .doing && $0.problem == nil }
        let lines = doing.map { other -> String in
            (other.number.map { "#\($0) " } ?? "") + other.title
        }
        let alert = NSAlert()
        alert.messageText = String(localized: "\(doing.count) to-dos are already in progress")
        alert.informativeText = lines.joined(separator: "\n") + "\n\n"
            + String(localized: "Limit: \(cap.limits.total) at a time. Change it in Settings → Assistant.")
        alert.addButton(withTitle: proceedTitle)
        alert.addButton(withTitle: String(localized: "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }
}

// MARK: - Start buttons with a model menu

/// Fork: `[CC 开工]` and friends. A click starts with the default model
/// (Settings → Assistant); resting the pointer on it opens a menu of the
/// models listed there. CC / CX: click a model to start with it. Pair:
/// two columns: pick the lead (Claude) on the left, click the worker
/// (Codex) on the right to start.
struct TUIStartButton: View {
    let kind: StartKind
    var primary = false
    /// `⌘↩` in front of the label, and the shortcut itself.
    var shortcut = false
    let start: (StartModels) -> Void

    @Environment(\.tuiStyle) private var tui
    @AppStorage(BacklogStart.claudeModelListKey) private var claudeModels = BacklogStart.seedModelList(.claude)
    @AppStorage(BacklogStart.codexModelListKey) private var codexModels = BacklogStart.seedModelList(.codex)
    @AppStorage(BacklogStart.agyModelListKey) private var agyModels = BacklogStart.seedModelList(.agy)
    @StateObject private var menu = StartMenuPanel()
    @Environment(\.startMenuOpenChanged) private var menuOpenChanged

    static func title(_ kind: StartKind) -> String {
        switch kind {
        case .desktop: String(localized: "AY Start")
        case .agy: String(localized: "MN Start")
        case .codex: String(localized: "CX Start")
        case .claude: String(localized: "CC Start")
        case .pair: String(localized: "Pair Start")
        }
    }

    var body: some View {
        let label = (shortcut ? "⌘↩ " : "") + Self.title(kind)
        let button = TUIButton(verbatim: label, primary: primary) {
            menu.close()
            start(StartModels())
        }
        .background(StartMenuAnchor(panel: menu))
        .onHover { inside in
            if inside {
                menu.pointerEntered { menuContent }
            } else if !inside {
                menu.pointerLeft()
            }
        }
        .onDisappear { menu.close() }
        .onChange(of: menu.isOpen) { _, open in menuOpenChanged?(open) }
        if shortcut {
            button.keyboardShortcut(.return, modifiers: .command)
        } else {
            button
        }
    }

    private var menuContent: AnyView {
        let start = self.start
        let menu = self.menu
        return AnyView(
            StartModelMenu(kind: kind) { models in
                menu.close()
                // After the menu goes: starting may put up an alert.
                DispatchQueue.main.async { start(models) }
            }
            .font(tui.font)
            .environment(\.tuiStyle, tui)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(TUIStyle.dimmer.opacity(0.6)))
        )
    }
}

/// Fork: the model menu under a start button, in its own borderless child
/// window. Not a SwiftUI `.popover`: an NSPopover is transient, so the first
/// click on the start button while it was up only dismissed it (a plain
/// click never started), and its hover tracking lost the pointer in the gap
/// between button and menu. Here the pointer position is polled instead:
/// the button, the menu and the strip between them all count as inside,
/// and the menu closes a moment after the pointer has left all three.
@MainActor
final class StartMenuPanel: ObservableObject {
    static let openDelay: TimeInterval = 0.3
    static let closeDelay: TimeInterval = 0.45
    /// Gap between the button and the menu.
    static let gap: CGFloat = 4
    /// Only one menu at a time across all start buttons.
    private static weak var current: StartMenuPanel?

    weak var anchor: NSView?
    private var panel: NSPanel?
    private var openWork: DispatchWorkItem?
    private var poll: Timer?
    private var outsideSince: Date?

    @Published private(set) var isOpen = false

    func pointerEntered(_ content: @escaping () -> AnyView) {
        outsideSince = nil
        guard !isOpen else { return }
        openWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pointerOnButton else { return }
            self.open(content())
        }
        openWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.openDelay, execute: work)
    }

    /// The poll decides when an open menu goes; this only stops a pending open.
    func pointerLeft() {
        openWork?.cancel()
        openWork = nil
    }

    func close() {
        openWork?.cancel()
        openWork = nil
        poll?.invalidate()
        poll = nil
        outsideSince = nil
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
        panel = nil
        if isOpen { isOpen = false }
        if Self.current === self { Self.current = nil }
    }

    private var buttonRect: NSRect? {
        guard let anchor, let window = anchor.window else { return nil }
        return window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
    }

    private var pointerOnButton: Bool {
        guard let rect = buttonRect else { return false }
        return rect.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation)
    }

    private func open(_ content: AnyView) {
        guard let anchor, let window = anchor.window, let button = buttonRect else { return }
        if let other = Self.current, other !== self { other.close() }
        let host = StartMenuHostingView(rootView: content)
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.contentView = host
        panel.setFrameOrigin(Self.origin(for: size, under: button, screen: window.screen ?? NSScreen.main))
        window.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)
        self.panel = panel
        isOpen = true
        Self.current = self
        outsideSince = nil
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        poll = timer
    }

    /// Below the button, left edges lined up; above it when there's no room
    /// below; kept on screen sideways.
    static func origin(for size: NSSize, under button: NSRect, screen: NSScreen?) -> NSPoint {
        let visible = screen?.visibleFrame ?? .infinite
        var y = button.minY - gap - size.height
        if y < visible.minY { y = button.maxY + gap }
        var x = button.minX
        if x + size.width > visible.maxX { x = visible.maxX - size.width }
        x = max(x, visible.minX)
        return NSPoint(x: x, y: y)
    }

    /// True when the pointer is over the button, the menu, or the strip
    /// between them (as wide as the narrower of the two, padded).
    static func keepsOpen(pointer: NSPoint, button: NSRect, menu: NSRect) -> Bool {
        if button.insetBy(dx: -6, dy: -6).contains(pointer) { return true }
        if menu.insetBy(dx: -8, dy: -8).contains(pointer) { return true }
        let left = max(button.minX, menu.minX) - 12
        let right = min(button.maxX, menu.maxX) + 12
        let bottom = min(button.maxY, menu.maxY)
        let top = max(button.minY, menu.minY)
        let strip = NSRect(x: left, y: min(bottom, top), width: max(0, right - left), height: abs(top - bottom))
        return strip.contains(pointer)
    }

    private func tick() {
        guard let panel, let button = buttonRect, anchor?.window?.isVisible == true, NSApp.isActive else {
            close()
            return
        }
        if Self.keepsOpen(pointer: NSEvent.mouseLocation, button: button, menu: panel.frame) {
            outsideSince = nil
        } else if let since = outsideSince {
            if Date().timeIntervalSince(since) >= Self.closeDelay { close() }
        } else {
            outsideSince = Date()
        }
    }
}

/// Tells the view around a start button (a backlog row) when its model menu
/// opens or closes.
private struct StartMenuOpenChangedKey: EnvironmentKey {
    static let defaultValue: ((Bool) -> Void)? = nil
}

extension EnvironmentValues {
    var startMenuOpenChanged: ((Bool) -> Void)? {
        get { self[StartMenuOpenChangedKey.self] }
        set { self[StartMenuOpenChangedKey.self] = newValue }
    }
}

/// Clicks land on the first try although the menu's window never becomes key.
private final class StartMenuHostingView: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Hands the start button's NSView to its menu, to place the menu on screen.
private struct StartMenuAnchor: NSViewRepresentable {
    let panel: StartMenuPanel

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        panel.anchor = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        panel.anchor = view
    }
}

/// The menu under a start button.
private struct StartModelMenu: View {
    let kind: StartKind
    let start: (StartModels) -> Void

    @Environment(\.tuiStyle) private var tui
    @State private var lead: String?
    @State private var claudeProvider: StartProviderSelection = .configuredDefault
    @State private var codexProvider: StartProviderSelection = .configuredDefault
    @State private var claudeCatalog: TaskProviderCatalog?
    @State private var codexCatalog: TaskProviderCatalog?
    @AppStorage(StartProviderPreferences.claudeKey) private var claudeSaved = StartProviderPreferences().encoded
    @AppStorage(StartProviderPreferences.codexKey) private var codexSaved = StartProviderPreferences().encoded
    @AppStorage(BacklogStart.desktopModelListKey) private var desktopModels = BacklogStart.desktopModelList
    @AppStorage(BacklogStart.desktopDefaultModelKey) private var desktopDefault = ""

    private func providerID(_ agent: StartAgent) -> String? {
        guard agent != .agy else { return nil }
        let catalog = agent == .claude ? claudeCatalog : codexCatalog
        let preferences = StartProviderPreferences.decode(agent == .claude ? claudeSaved : codexSaved)
        return (agent == .claude ? claudeProvider : codexProvider).selectedID(defaultID: catalog?.defaultID(preferences))
    }

    private var claudeModels: [StartModelOption] { BacklogStart.models(.claude) }
    private var codexModels: [StartModelOption] { BacklogStart.models(.codex) }

    private func selection(claude: String? = nil, codex: String? = nil, agy: String? = nil) -> StartModels {
        StartModels(claude: claude, codex: codex, agy: agy, claudeProvider: claudeProvider, codexProvider: codexProvider)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch kind {
            case .desktop: desktopMenu
            case .claude: single(.claude)
            case .codex: single(.codex)
            case .agy: single(.agy)
            case .pair: pair
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .foregroundStyle(TUIStyle.fg)
        .background(Theme.bgPane)
        .disabled(kind != .agy && kind != .desktop && (claudeCatalog == nil || codexCatalog == nil))
        .task {
            guard kind != .agy, kind != .desktop else { return }
            let catalogs = await Task.detached {
                (TaskProviderCatalog.load(app: .claude), TaskProviderCatalog.load(app: .codex))
            }.value
            claudeCatalog = catalogs.0
            codexCatalog = catalogs.1
            claudeProvider = catalogs.0.initialSelection(.decode(claudeSaved))
            codexProvider = catalogs.1.initialSelection(.decode(codexSaved))
        }
    }

    private var desktopMenu: some View {
        let options = BacklogStart.decodeModels(desktopModels)
        let width = Self.idWidth(options)
        return VStack(alignment: .leading, spacing: 4) {
            Text("Antigravity Desktop · pick a model to send").foregroundStyle(TUIStyle.dim)
            Button("Use current desktop model") { start(StartModels(desktop: "")) }
                .buttonStyle(.plain).foregroundStyle(TUIStyle.link)
            ForEach(options, id: \.model) { option in
                StartModelRow(option: option, idWidth: width, isDefault: option.model == desktopDefault, marker: nil) {
                    start(StartModels(desktop: option.model))
                }
            }
        }
    }

    private func providerPicker(_ agent: StartAgent) -> some View {
        let catalog = agent == .claude ? claudeCatalog : codexCatalog
        let preferences = StartProviderPreferences.decode(agent == .claude ? claudeSaved : codexSaved)
        let selection = agent == .claude ? $claudeProvider : $codexProvider
        return VStack(alignment: .leading, spacing: 4) {
            Picker("Provider", selection: Binding(get: { providerID(agent) }, set: { id in
                selection.wrappedValue = id.map { .provider($0) } ?? .current
            })) {
                Text("Use current configuration").tag(String?.none)
                ForEach(catalog?.menuProviders(preferences) ?? []) { provider in
                    Text(verbatim: catalog?.label(provider) ?? provider.name).tag(Optional(provider.id))
                }
            }
            .pickerStyle(.menu)
            .fixedSize()
            if let warning = catalog?.warning(preferences) {
                Text(warning).foregroundStyle(.orange)
                    .frame(maxWidth: 300, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func single(_ agent: StartAgent) -> some View {
        (Text(verbatim: TUIStartButton.title(kind) + " · ") + Text("pick a model"))
            .foregroundStyle(TUIStyle.dim)
        if agent != .agy {
            providerPicker(agent)
        }
        let fallback = BacklogStart.defaultModel(agent)
        let options = BacklogStart.models(agent)
        let width = Self.idWidth(options)
        VStack(alignment: .leading, spacing: 2) {
            if providerID(agent) != nil {
                Button("Start with provider model") { start(selection()) }
                    .buttonStyle(.plain).foregroundStyle(TUIStyle.link)
            } else if options.isEmpty {
                StartModelRow(option: nil, idWidth: width, isDefault: true, marker: nil) { start(selection()) }
            }
            ForEach(options, id: \.self) { option in
                StartModelRow(option: option, idWidth: width, isDefault: option.model == fallback, marker: nil) {
                    switch agent {
                    case .claude: start(selection(claude: option.model))
                    case .codex: start(selection(codex: option.model))
                    case .agy: start(selection(agy: option.model))
                    }
                }
            }
        }
    }

    private var pair: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Lead · Claude").foregroundStyle(TUIStyle.dim)
                    providerPicker(.claude)
                    let fallback = BacklogStart.defaultModel(.claude)
                    let width = Self.idWidth(claudeModels)
                    if providerID(.claude) != nil {
                        Button { lead = nil } label: {
                            HStack {
                                Text(lead == nil ? "●" : "○")
                                Text("Use provider model")
                            }
                        }.buttonStyle(.plain)
                    } else if fallback == nil || claudeModels.isEmpty {
                        StartModelRow(option: nil, idWidth: width, isDefault: true, marker: lead == nil) { lead = nil }
                    }
                    ForEach(claudeModels, id: \.self) { option in
                        StartModelRow(option: option, idWidth: width, isDefault: option.model == fallback,
                                      marker: lead == option.model || (lead == nil && providerID(.claude) == nil && option.model == fallback)) {
                            lead = option.model
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Worker · Codex").foregroundStyle(TUIStyle.dim)
                    providerPicker(.codex)
                    let fallback = BacklogStart.defaultModel(.codex)
                    let width = Self.idWidth(codexModels)
                    if providerID(.codex) != nil {
                        Button("Start with provider model") { start(selection(claude: lead)) }
                            .buttonStyle(.plain).foregroundStyle(TUIStyle.link)
                    } else if codexModels.isEmpty {
                        StartModelRow(option: nil, idWidth: width, isDefault: true, marker: nil, startsWork: true) {
                            start(selection(claude: lead))
                        }
                    }
                    ForEach(codexModels, id: \.self) { option in
                        StartModelRow(option: option, idWidth: width, isDefault: option.model == fallback,
                                      marker: nil, startsWork: true) {
                            start(selection(claude: lead, codex: option.model))
                        }
                    }
                }
            }
            Text("Pick the lead, then click a Codex model to start.")
                .foregroundStyle(TUIStyle.dimmer)
        }
    }

    static func idWidth(_ options: [StartModelOption]) -> Int {
        max(options.map(\.model.count).max() ?? 0, String(localized: "Not set").count)
    }
}

/// One model in the menu: `● claude-opus-5-5  most tasks · default`.
/// `option` nil = "not set" (no --model). `marker` nil = no radio dot
/// (clicking starts); true / false = the pair menu's lead choice.
private struct StartModelRow: View {
    let option: StartModelOption?
    let idWidth: Int
    let isDefault: Bool
    let marker: Bool?
    var startsWork = false
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        let tint = startsWork || marker == nil ? TUIStyle.link : TUIStyle.fg
        Button(action: action) {
            HStack(spacing: 6) {
                if let marker {
                    Text(verbatim: marker ? "●" : "○")
                }
                if let option {
                    Text(verbatim: option.model.padding(toLength: idWidth, withPad: " ", startingAt: 0))
                    let dim = hovering ? Theme.bgPane : TUIStyle.dim
                    if !option.note.isEmpty {
                        Text(verbatim: option.note).foregroundStyle(dim)
                    }
                    if isDefault {
                        (option.note.isEmpty ? Text("default") : Text(verbatim: "· ") + Text("default"))
                            .foregroundStyle(dim)
                    }
                } else {
                    Text("Not set")
                }
                Spacer(minLength: 0)
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .foregroundStyle(hovering ? Theme.bgPane : tint)
            .background(hovering ? tint : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(minWidth: 120, alignment: .leading)
        .onHover { hovering = $0 }
    }
}
