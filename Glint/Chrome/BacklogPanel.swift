import AppKit
import SwiftUI

/// Fork: right-hand to-do panel over ~/.glint/backlog. The Assistant agent
/// writes the files; this panel is where the user reviews prompts, drags
/// entries between states and starts work. Drawn in the terminal's own
/// font and ANSI colors so it reads like a TUI next to the panes, not like
/// a macOS sidebar. Mounted from ContentView only.
struct BacklogPanel: View {
    @EnvironmentObject var store: WorkspaceStore
    @ObservedObject private var backlog = BacklogStore.shared
    @AppStorage(BacklogStore.panelOpenKey) private var panelOpen = false
    @State private var expanded: Set<String> = []
    @State private var collapsed: Set<BacklogStatus> = [.parked]
    /// Drop board: while a drag is over the list, the list is swapped for
    /// five equal-height targets so nothing resizes under the pointer.
    @State private var listTargeted = false
    @State private var zoneTargeted: BacklogStatus?
    @State private var boardShown = false
    @State private var boardHide: DispatchWorkItem?

    private var groups: [BacklogStatus] { [.review, .doing, .todo, .parked] }

    var body: some View {
        let tui = TUIStyle(store: store)
        VStack(alignment: .leading, spacing: 0) {
            header(tui)
            TUIRule()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if backlog.items.isEmpty {
                        emptyState(tui)
                    } else {
                        ForEach(groups, id: \.self) { status in group(status, tui) }
                        unreadableGroup(tui)
                    }
                }
                .padding(.vertical, 10)
            }
            .opacity(boardShown ? 0 : 1)
            // Catch-all target: only its hover matters, it switches the list
            // to the drop board. Drops land on the board's zones.
            .dropDestination(for: String.self) { _, _ in false } isTargeted: { on in
                listTargeted = on
                updateBoard()
            }
            .overlay {
                if boardShown { dropBoard(tui).transition(.opacity) }
            }
            .animation(.easeOut(duration: 0.12), value: boardShown)
            TUIRule()
            Text("Drag cards between groups · Right-click for more")
                .foregroundStyle(TUIStyle.dim)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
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
                Text("To-dos").font(tui.bold)
                Spacer()
                TUIButton(verbatim: "+ " + String(localized: "New"), help: "Add a to-do yourself", primary: true) {
                    BacklogReviewState.shared.compose()
                }
                TUIButton(verbatim: "Finder", help: "Show in Finder") { backlog.reveal(nil) }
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

    private var capacityLine: some View {
        let cap = backlog.capacity
        let slots = HStack(spacing: 0) {
            Text(verbatim: "[").foregroundStyle(TUIStyle.dim)
            ForEach(0..<max(cap.limits.total, cap.doing), id: \.self) { i in
                Text(verbatim: i < cap.doing ? "■" : "□")
                    .foregroundStyle(slotColor(i, cap))
            }
            Text(verbatim: "]").foregroundStyle(TUIStyle.dim)
        }
        let counts = HStack(spacing: 8) {
            Text("In progress \(cap.doing)/\(cap.limits.total)")
            slots
            Text("Heavy \(cap.heavy)").foregroundStyle(TUIStyle.heavy)
            Text("Light \(cap.light)").foregroundStyle(TUIStyle.light)
        }
        let hint = Text(capacityHint(cap))
            .foregroundStyle(cap.heavyLeft + cap.lightLeft == 0 ? TUIStyle.warn : TUIStyle.dim)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { counts; hint }.lineLimit(1)
            VStack(alignment: .leading, spacing: 3) { counts.lineLimit(1); hint.lineLimit(1) }
        }
    }

    private func slotColor(_ i: Int, _ cap: BacklogCapacity) -> Color {
        guard i < cap.doing else { return TUIStyle.dim }
        if i >= cap.limits.total { return TUIStyle.warn }
        return i < cap.heavy ? TUIStyle.heavy : TUIStyle.light
    }

    private func capacityHint(_ cap: BacklogCapacity) -> LocalizedStringKey {
        let heavy = cap.heavyLeft, light = cap.lightLeft
        switch (heavy > 0, light > 0) {
        case (false, false): return "Full"
        case (true, true): return "Room for \(cap.limits.total - cap.doing)"
        case (true, false): return "Room for \(heavy) heavy"
        case (false, true): return "Room for \(light) light"
        }
    }

    private func emptyState(_ tui: TUIStyle) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("No to-dos yet").font(tui.bold)
            Text("Tell the Assistant what you want done; it writes the to-do here for you to review.")
                .foregroundStyle(TUIStyle.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
    }

    // MARK: Drop board

    private var boardZones: [BacklogStatus] { [.review, .doing, .todo, .parked, .done] }

    private func dropBoard(_ tui: TUIStyle) -> some View {
        VStack(spacing: 0) {
            ForEach(boardZones, id: \.self) { status in
                DropZone(status: status,
                         count: status == .done ? nil : items(status).count,
                         targeted: zoneTargeted == status)
                    .dropDestination(for: String.self) { ids, _ in
                        drop(ids, on: status)
                    } isTargeted: { on in
                        if on { zoneTargeted = status } else if zoneTargeted == status { zoneTargeted = nil }
                        updateBoard()
                    }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bgPane.opacity(store.terminalOpacity))
    }

    /// Show the board while the pointer is over the list or any zone. Moving
    /// from the list onto the board briefly reports neither, so hiding waits
    /// a beat instead of flickering.
    private func updateBoard() {
        boardHide?.cancel()
        if listTargeted || zoneTargeted != nil {
            if !boardShown { boardShown = true }
            return
        }
        let work = DispatchWorkItem { boardShown = false }
        boardHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    private func drop(_ ids: [String], on status: BacklogStatus) -> Bool {
        boardHide?.cancel()
        boardShown = false
        zoneTargeted = nil
        guard let id = ids.first, let item = backlog.item(id: id) else { return false }
        // Out of the drop callback first: moving may raise an alert or the
        // review card.
        DispatchQueue.main.async {
            if status == .done { backlog.markDone(item) }
            else { BacklogActions.move(item, to: status, store: store) }
        }
        return true
    }

    // MARK: Groups

    private func items(_ status: BacklogStatus) -> [BacklogItem] {
        backlog.items.filter { $0.problem == nil && $0.status == status }
    }

    @ViewBuilder
    private func group(_ status: BacklogStatus, _ tui: TUIStyle) -> some View {
        let list = items(status)
        // Review only shows when something waits; drops go through the
        // drop board, which always has a review zone.
        if status != .review || !list.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                groupHeader(status, count: list.count, tui)
                if !collapsed.contains(status) {
                    ForEach(list) { item in
                        BacklogRow(item: item,
                                   expanded: expanded.contains(item.id),
                                   toggleExpanded: { toggle(item.id) })
                    }
                }
                if list.isEmpty && !collapsed.contains(status) {
                    (Text(verbatim: "┄┄ ") + Text("Empty") + Text(verbatim: " ┄┄"))
                        .foregroundStyle(TUIStyle.dimmer)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
            }
        }
    }

    private func groupHeader(_ status: BacklogStatus, count: Int, _ tui: TUIStyle) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: collapsed.contains(status) ? "▸" : "▾").foregroundStyle(TUIStyle.dim)
            Text(BacklogStyle.title(status))
                .font(tui.bold)
                .foregroundStyle(BacklogStyle.color(status))
            Text(verbatim: "\(count)").foregroundStyle(TUIStyle.dim)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture {
            if collapsed.contains(status) { collapsed.remove(status) } else { collapsed.insert(status) }
        }
    }

    @ViewBuilder
    private func unreadableGroup(_ tui: TUIStyle) -> some View {
        let broken = backlog.items.filter { $0.problem != nil }
        if !broken.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(verbatim: "▾").foregroundStyle(TUIStyle.dim)
                    Text("Unreadable").font(tui.bold).foregroundStyle(TUIStyle.warn)
                    Text(verbatim: "\(broken.count)").foregroundStyle(TUIStyle.dim)
                }
                ForEach(broken) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: "✗").foregroundStyle(TUIStyle.warn)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: item.url.lastPathComponent)
                            Text(item.problem ?? "").foregroundStyle(TUIStyle.dim)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack { Spacer(); TUIButton("Show in Finder") { backlog.reveal(item) } }
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
        }
    }

    private func toggle(_ id: String) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    }
}

// MARK: - Row

private struct BacklogRow: View {
    @EnvironmentObject var store: WorkspaceStore
    @Environment(\.tuiStyle) private var tui
    @ObservedObject private var backlog = BacklogStore.shared
    let item: BacklogItem
    let expanded: Bool
    let toggleExpanded: () -> Void
    @State private var hovering = false

    private var workspace: Workspace? {
        item.workspace.flatMap { id in store.workspaces.first { $0.id == id && !$0.archived } }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: BacklogStyle.glyph(item.status))
                .foregroundStyle(BacklogStyle.color(item.status))
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let number = item.number {
                        Text(verbatim: "#\(number)").foregroundStyle(TUIStyle.dim)
                    }
                    Text(verbatim: item.title)
                        .fixedSize(horizontal: false, vertical: true)
                }
                meta
                if item.status == .doing { workspaceLine }
                if expanded, item.status != .review { promptPreview }
                actions
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(hovering ? Theme.current.selectionBg.opacity(0.16) : Color.clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture {
            if item.status == .review { BacklogReviewState.shared.open(item, mode: .review) }
            else { toggleExpanded() }
        }
        .draggable(item.id) {
            Text(verbatim: "\(BacklogStyle.glyph(item.status)) \(item.title)")
                .font(tui.font)
                .foregroundStyle(TUIStyle.fg)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Theme.bgPane)
        }
        .contextMenu { menu }
    }

    private var meta: some View {
        var text = Text(BacklogStyle.weightLabel(item.weight)).foregroundColor(BacklogStyle.weightColor(item.weight))
        let dot = Text(verbatim: " · ").foregroundColor(TUIStyle.dimmer)
        if let project = item.projectName {
            text = text + dot + Text(verbatim: project).foregroundColor(TUIStyle.dim)
        }
        if let age = ageText {
            text = text + dot + Text(age).foregroundColor(TUIStyle.dim)
        }
        if !item.images.isEmpty {
            text = text + dot + Text("\(item.images.count) images").foregroundColor(TUIStyle.dim)
        }
        return text.lineLimit(2)
    }

    private var ageText: LocalizedStringKey? {
        if item.status == .doing, let days = Self.daysSince(item.started) {
            return days == 0 ? "started today" : "started \(days)d ago"
        }
        guard let days = Self.daysSince(item.created) else { return nil }
        return days == 0 ? "today" : "\(days)d ago"
    }

    static func daysSince(_ day: String?) -> Int? {
        guard let day, !day.isEmpty else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        guard let date = f.date(from: day) else { return nil }
        let cal = Calendar.current
        return max(0, cal.dateComponents([.day], from: cal.startOfDay(for: date), to: cal.startOfDay(for: Date())).day ?? 0)
    }

    @ViewBuilder
    private var workspaceLine: some View {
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
        HStack(spacing: 6) {
            Spacer()
            // Expanded: copy without opening a workspace, for when the work
            // happens in a terminal that's already open.
            if expanded, item.status != .review {
                TUICopyButton { item.prompt }
            }
            switch item.status {
            case .review:
                TUIButton("Review Prompt", primary: true) {
                    BacklogReviewState.shared.open(item, mode: .review)
                }
            case .doing:
                if let ws = workspace {
                    TUIButton("Go to Workspace") { store.selectWorkspace(ws.id) }
                } else if item.workspace != nil {
                    TUIButton("Back to To Do") { backlog.setStatus(item, .todo) }
                } else {
                    TUIButton("Start") { BacklogActions.requestStart(item, store: store) }
                }
                TUIButton("Done", primary: item.workspace != nil && workspace == nil) {
                    backlog.markDone(item)
                }
            case .todo, .parked, .done:
                TUIButton("Start", primary: true) { BacklogActions.requestStart(item, store: store) }
            }
        }
    }

    @ViewBuilder
    private var menu: some View {
        if item.status == .review {
            Button("Review Prompt…") { BacklogReviewState.shared.open(item, mode: .review) }
        } else {
            Button("Edit Prompt…") { BacklogReviewState.shared.open(item, mode: .edit) }
        }
        Button("Copy Prompt") { backlog.copyPrompt(item) }
        Divider()
        if item.weight == .light {
            Button("Mark as Heavy") { backlog.setWeight(item, .heavy) }
        } else {
            Button("Mark as Light") { backlog.setWeight(item, .light) }
        }
        Menu("Move To") {
            ForEach([BacklogStatus.review, .todo, .doing, .parked].filter { $0 != item.status }, id: \.self) { status in
                Button(BacklogStyle.title(status)) { BacklogActions.move(item, to: status, store: store) }
            }
            Divider()
            Button("Done") { backlog.markDone(item) }
        }
        Divider()
        Button("Show in Finder") { backlog.reveal(item) }
    }
}

// MARK: - Drop zone

/// One equal-height target on the drop board.
private struct DropZone: View {
    @Environment(\.tuiStyle) private var tui
    let status: BacklogStatus
    let count: Int?
    let targeted: Bool

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 7) {
                Text(verbatim: BacklogStyle.glyph(status))
                    .foregroundStyle(targeted ? TUIStyle.link : BacklogStyle.color(status))
                Text(BacklogStyle.title(status))
                    .font(tui.bold)
                    .foregroundStyle(targeted ? TUIStyle.link : TUIStyle.fg)
                if let count {
                    Text(verbatim: "\(count)").foregroundStyle(TUIStyle.dim)
                }
            }
            if status == .done {
                Text("Moves the file to done/").foregroundStyle(TUIStyle.dim)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(targeted ? Theme.current.selectionBg.opacity(0.18) : Color.clear)
        .overlay(Rectangle().strokeBorder(targeted ? TUIStyle.link : TUIStyle.dimmer,
                                          lineWidth: targeted ? 1.5 : 1))
        // Padding sits inside the hit area so the zones tile the board with
        // no dead gaps between them.
        .padding(.vertical, 3)
        .contentShape(Rectangle())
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
    static var heavy: Color { ansi(11) }
    static var light: Color { ansi(14) }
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

struct TUIRule: View {
    var body: some View {
        Rectangle().fill(TUIStyle.dimmer).frame(height: 1).opacity(0.6)
    }
}

enum BacklogStyle {
    static func title(_ status: BacklogStatus) -> LocalizedStringKey {
        switch status {
        case .review: return "Needs Review"
        case .doing: return "In Progress"
        case .todo: return "To Do"
        case .parked: return "Parked"
        case .done: return "Done"
        }
    }

    static func glyph(_ status: BacklogStatus) -> String {
        switch status {
        case .review: return "◆"
        case .doing: return "●"
        case .todo: return "○"
        case .parked: return "◌"
        case .done: return "✓"
        }
    }

    static func color(_ status: BacklogStatus) -> Color {
        switch status {
        case .review: return TUIStyle.ansi(13)
        case .doing: return TUIStyle.ansi(10)
        case .todo: return TUIStyle.fg
        case .parked, .done: return TUIStyle.dim
        }
    }

    static func weightLabel(_ weight: BacklogWeight?) -> LocalizedStringKey {
        switch weight {
        case .heavy: return "Heavy"
        case .light: return "Light"
        case nil: return "Unsized"
        }
    }

    static func weightColor(_ weight: BacklogWeight?) -> Color {
        switch weight {
        case .heavy: return TUIStyle.heavy
        case .light: return TUIStyle.light
        case nil: return TUIStyle.dim
        }
    }
}

// MARK: - Actions shared by the panel and the review card

@MainActor
enum BacklogActions {
    /// Drag / "Move To". A to-do still waiting for review can't skip it:
    /// moving it forward opens the review card instead.
    static func move(_ item: BacklogItem, to status: BacklogStatus, store: WorkspaceStore) {
        guard item.status != status else { return }
        if item.status == .review, status == .todo || status == .doing {
            BacklogReviewState.shared.open(item, mode: .review)
            return
        }
        if status == .doing, !confirmCapacity(for: item) { return }
        BacklogStore.shared.setStatus(item, status)
    }

    static func requestStart(_ item: BacklogItem, store: WorkspaceStore) {
        let backlog = BacklogStore.shared
        guard let fresh = backlog.item(id: item.id) else { return }
        if fresh.status == .review {
            BacklogReviewState.shared.open(fresh, mode: .review)
            return
        }
        // Already counted when it's the one in progress being given a workspace.
        if fresh.status != .doing, !confirmCapacity(for: fresh) { return }
        if case let .failure(error) = backlog.start(fresh, in: store) {
            let alert = NSAlert()
            alert.messageText = String(localized: "Couldn't start this to-do")
            alert.informativeText = error.message
            alert.runModal()
        }
    }

    /// Warn once when starting would break the limits in Settings.
    /// Returns true to go ahead.
    static func confirmCapacity(for item: BacklogItem) -> Bool {
        let backlog = BacklogStore.shared
        guard backlog.capacity.wouldExceed(adding: item) else { return true }
        let doing = backlog.items.filter { $0.status == .doing && $0.problem == nil }
        let lines = doing.map { other -> String in
            let weight = other.countsAsHeavy ? String(localized: "Heavy") : String(localized: "Light")
            let number = other.number.map { "#\($0) " } ?? ""
            return "\(number)\(other.title) · \(weight)"
        }
        let cap = backlog.capacity
        let limits = cap.limits
        let alert = NSAlert()
        if cap.isFull {
            alert.messageText = String(localized: "\(doing.count) to-dos are already in progress")
        } else if item.countsAsHeavy {
            alert.messageText = String(localized: "Heavy to-dos are at their limit (\(limits.heavy))")
        } else {
            alert.messageText = String(localized: "Light to-dos are at their limit (\(limits.light))")
        }
        alert.informativeText = lines.joined(separator: "\n") + "\n\n"
            + String(localized: "Limits: \(limits.total) at a time, up to \(limits.heavy) heavy and \(limits.light) light. Change them in Settings → Assistant.")
        alert.addButton(withTitle: String(localized: "Start Anyway"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }
}
