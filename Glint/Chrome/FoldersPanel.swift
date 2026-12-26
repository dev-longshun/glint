import AppKit
import SwiftUI

/// Fork: the right panel's "Folders" page over `FolderShelf` — favorites the
/// user adds and drags into order, then folders learned from recent use.
/// Each row says whether a sidebar workspace is already working there and
/// offers both "go to it" and "open a new one". Same TUI look as the to-do
/// page; mounted from ContentView only.
struct FoldersPanel: View {
    @EnvironmentObject var store: WorkspaceStore
    @ObservedObject private var shelf = FolderShelf.shared
    @State private var query = ""
    @FocusState private var filterFocused: Bool
    @State private var selection: String?
    @State private var dropTarget: String?
    @State private var keyMonitor = FolderKeyMonitor()
    @State private var recentCollapsed = false

    /// Drop target id for "after the last favorite".
    private static let endTarget = "\u{0}end"

    private var favorites: [FavoriteFolder] {
        shelf.data.favorites.filter { matches($0.label, $0.path) }
    }

    private var recent: [RecentFolder] {
        shelf.data.recentShown.filter { matches($0.label, $0.path) }
    }

    /// Rows in screen order, for ↑↓.
    private var order: [String] {
        favorites.map(\.path) + (recentCollapsed ? [] : recent.map(\.path))
    }

    private func matches(_ label: String, _ path: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return true }
        return label.localizedCaseInsensitiveContains(q) || path.localizedCaseInsensitiveContains(q)
    }

    var body: some View {
        let tui = TUIStyle(store: store)
        VStack(alignment: .leading, spacing: 0) {
            header(tui)
            TUIRule()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        favoritesGroup(tui)
                        recentGroup(tui)
                    }
                    .padding(.vertical, 10)
                }
                .onChange(of: selection) { _, path in
                    if let path { withAnimation(.easeOut(duration: 0.1)) { proxy.scrollTo(path) } }
                }
            }
            TUIRule()
            Text("↩ Go / New · ⌘↩ New · Drag to reorder")
                .foregroundStyle(TUIStyle.dim)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
        }
        .font(tui.font)
        .foregroundStyle(TUIStyle.fg)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.bgPane.opacity(store.terminalOpacity))
        .background(NoDragSurface())
        // Folders dragged in from Finder become favorites.
        .dropDestination(for: URL.self) { urls, _ in
            shelf.pinDropped(urls.filter(\.isFileURL).map(\.path), before: nil)
        }
        .environment(\.tuiStyle, tui)
        .onAppear {
            shelf.seedIfNeeded(store.shelfSeedFolders)
            shelf.startWatching()
            claimFocusIfWanted()
        }
        .onDisappear {
            shelf.stopWatching()
            keyMonitor.remove()
            if filterFocused || shelf.filterFocused {
                shelf.filterFocused = false
                store.focusCurrentTerminal()
            }
        }
        .onChange(of: shelf.wantsFocus) { _, _ in claimFocusIfWanted() }
        .onChange(of: filterFocused) { _, focused in
            shelf.filterFocused = focused
            if focused {
                if !order.contains(selection ?? "") { selection = order.first }
                keyMonitor.install { handleKey($0) }
            } else {
                keyMonitor.remove()
            }
        }
        .onChange(of: query) { _, _ in selection = order.first }
    }

    // MARK: Header

    private func header(_ tui: TUIStyle) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                SidePanelTabs()
                Spacer()
                TUIButton(verbatim: "+ " + String(localized: "Add"), help: "Add a folder to Favorites", primary: true) {
                    shelf.promptAdd()
                }
                TUIButton(verbatim: "✕", help: "Hide Panel") { SidePanel.close() }
            }
            HStack(spacing: 6) {
                Text(verbatim: "›").foregroundStyle(filterFocused ? TUIStyle.link : TUIStyle.dim)
                TextField("Filter folders", text: $query)
                    .textFieldStyle(.plain)
                    .font(tui.font)
                    .focused($filterFocused)
                if !query.isEmpty {
                    TUIButton(verbatim: "✕", help: "Clear Filter") { query = "" }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 16)
        .padding(.bottom, 9)
    }

    private func claimFocusIfWanted() {
        guard shelf.wantsFocus else { return }
        shelf.wantsFocus = false
        // After this pass: the panel may have only just been inserted.
        DispatchQueue.main.async { filterFocused = true }
    }

    // MARK: Groups

    private func groupHeader(_ title: LocalizedStringKey, count: Int, color: Color,
                             collapsed: Bool? = nil, _ tui: TUIStyle) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: collapsed == true ? "▸" : "▾").foregroundStyle(TUIStyle.dim)
            Text(title).font(tui.bold).foregroundStyle(color)
            Text(verbatim: "\(count)").foregroundStyle(TUIStyle.dim)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    private func favoritesGroup(_ tui: TUIStyle) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            groupHeader("Favorites", count: favorites.count, color: TUIStyle.ansi(11), tui)
            ForEach(favorites) { folder in
                FolderRow(path: folder.path, label: folder.label, favorite: folder,
                          selected: selection == folder.path,
                          dropBefore: dropTarget == folder.path)
                    .id(folder.path)
                    .dropDestination(for: String.self) { paths, _ in
                        drop(paths, before: folder.path)
                    } isTargeted: { on in target(folder.path, on) }
            }
            // Tail target: drop after the last favorite (or onto an empty list).
            Group {
                if shelf.data.favorites.isEmpty {
                    (query.isEmpty ? Text("Click [+ Add] or drag folders here") : Text("No match"))
                        .foregroundStyle(TUIStyle.dimmer)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                } else {
                    Color.clear.frame(height: 10)
                }
            }
            .overlay(alignment: .top) {
                if dropTarget == Self.endTarget { dropLine }
            }
            .contentShape(Rectangle())
            .dropDestination(for: String.self) { paths, _ in
                drop(paths, before: nil)
            } isTargeted: { on in target(Self.endTarget, on) }
        }
    }

    @ViewBuilder
    private func recentGroup(_ tui: TUIStyle) -> some View {
        let list = recent
        if !list.isEmpty || query.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                groupHeader("Recent", count: list.count, color: TUIStyle.dim,
                            collapsed: recentCollapsed, tui)
                    .onTapGesture { recentCollapsed.toggle() }
                if !recentCollapsed {
                    ForEach(list) { folder in
                        FolderRow(path: folder.path, label: folder.label, favorite: nil,
                                  selected: selection == folder.path, dropBefore: false)
                            .id(folder.path)
                    }
                    if list.isEmpty {
                        Text("Folders you open show up here")
                            .foregroundStyle(TUIStyle.dimmer)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                }
            }
        }
    }

    private var dropLine: some View {
        Rectangle().fill(TUIStyle.link).frame(height: 2).padding(.horizontal, 12)
    }

    private func target(_ id: String, _ on: Bool) {
        if on { dropTarget = id } else if dropTarget == id { dropTarget = nil }
    }

    private func drop(_ paths: [String], before target: String?) -> Bool {
        dropTarget = nil
        return shelf.pinDropped(paths, before: target)
    }

    // MARK: Keyboard

    /// ↑↓ move, ↩ goes to the open workspace (or opens one), ⌘↩ always opens
    /// a new one, ⎋ clears the filter, then hands focus back to the terminal.
    private func handleKey(_ event: NSEvent) -> Bool {
        guard filterFocused else { return false }
        switch event.keyCode {
        case 126: move(-1); return true
        case 125: move(1); return true
        case 36, 76:
            guard let path = selection else { NSSound.beep(); return true }
            let forceNew = event.modifierFlags.contains(.command)
            if !forceNew, let ws = store.shelfWorkspaces(at: path).first {
                store.selectWorkspace(ws.id)
            } else {
                store.openShelfFolderInNewWorkspace(path, name: shelf.data.favorites.first { $0.path == path }?.name)
            }
            filterFocused = false
            store.focusCurrentTerminal()
            return true
        case 53:
            if !query.isEmpty { query = "" } else {
                filterFocused = false
                store.focusCurrentTerminal()
            }
            return true
        default:
            return false
        }
    }

    private func move(_ step: Int) {
        let rows = order
        guard !rows.isEmpty else { return }
        guard let current = selection, let i = rows.firstIndex(of: current) else {
            selection = step > 0 ? rows.first : rows.last
            return
        }
        selection = rows[max(0, min(rows.count - 1, i + step))]
    }
}

// MARK: - Row

private struct FolderRow: View {
    @EnvironmentObject var store: WorkspaceStore
    @Environment(\.tuiStyle) private var tui
    @ObservedObject private var shelf = FolderShelf.shared
    let path: String
    let label: String
    /// Non-nil for favorites.
    let favorite: FavoriteFolder?
    let selected: Bool
    let dropBefore: Bool
    @State private var hovering = false

    private var missing: Bool { shelf.missing.contains(path) }

    var body: some View {
        let open = store.shelfWorkspaces(at: path)
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: missing ? "✗" : (open.isEmpty ? "○" : "●"))
                .foregroundStyle(missing ? TUIStyle.warn : (open.isEmpty ? TUIStyle.dim : TUIStyle.ansi(10)))
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: label).lineLimit(1)
                if missing {
                    Text("Folder not found").foregroundStyle(TUIStyle.warn).lineLimit(1)
                } else {
                    Text(verbatim: FolderShelfData.abbreviate(path))
                        .foregroundStyle(TUIStyle.dim)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                ForEach(open, id: \.id) { ws in
                    HStack(spacing: 6) {
                        Text(verbatim: "↳ \(ws.displayName)").lineLimit(1)
                        if store.selectedWorkspaceID == ws.id {
                            Text("(current)").foregroundStyle(TUIStyle.dim)
                        }
                    }
                    .foregroundStyle(TUIStyle.link)
                }
                if !missing { actions(open) }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background)
        .overlay(alignment: .top) {
            if dropBefore {
                Rectangle().fill(TUIStyle.link).frame(height: 2).padding(.horizontal, 12)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(path)
        // The plain path: reorders favorites, and pastes the path when dropped
        // on a terminal.
        .draggable(path) {
            Text(verbatim: "▸ \(label)")
                .font(tui.font)
                .foregroundStyle(TUIStyle.fg)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Theme.bgPane)
        }
        .contextMenu { menu(open) }
    }

    private var background: Color {
        if selected { return Theme.current.selectionBg.opacity(0.26) }
        return hovering ? Theme.current.selectionBg.opacity(0.16) : Color.clear
    }

    private func actions(_ open: [Workspace]) -> some View {
        HStack(spacing: 6) {
            Spacer()
            if let ws = jumpTarget(open) {
                TUIButton("Go to Workspace") { store.selectWorkspace(ws.id) }
            }
            TUIButton(verbatim: "+ " + String(localized: "Open New"),
                      help: "Open a new workspace in this folder",
                      primary: open.isEmpty) {
                store.openShelfFolderInNewWorkspace(path, name: favorite?.name)
            }
        }
    }

    /// With several open there, skip the one already on screen.
    private func jumpTarget(_ open: [Workspace]) -> Workspace? {
        open.first { $0.id != store.selectedWorkspaceID } ?? open.first
    }

    @ViewBuilder
    private func menu(_ open: [Workspace]) -> some View {
        if !missing {
            ForEach(open, id: \.id) { ws in
                Button(String(format: String(localized: "Go to “%@”"), ws.displayName)) {
                    store.selectWorkspace(ws.id)
                }
            }
            Button("Open in New Workspace") {
                store.openShelfFolderInNewWorkspace(path, name: favorite?.name)
            }
            Button("Open in New Tab") { store.openShelfFolderInNewTab(path) }
                .disabled(store.selectedWorkspace == nil)
            Button("New Conversation in Antigravity Desktop") { AntigravityDesktop.open(folder: path) }
            Divider()
        }
        if let favorite {
            Button("Rename…") { shelf.promptRename(favorite) }
            Button("Remove from Favorites") { shelf.unpin(path) }
        } else {
            Button("Add to Favorites") { shelf.pin(path) }
            Button("Remove from Recent") { shelf.forgetRecent(path) }
        }
        Divider()
        Button("Show in Finder") { shelf.reveal(path) }.disabled(missing)
        Button("Copy Path") { shelf.copyPath(path) }
    }
}

// MARK: - Tabs

/// `To-dos │ Folders │ Recap` in the right panel's header; the active page is bold.
struct SidePanelTabs: View {
    @Environment(\.tuiStyle) private var tui
    @AppStorage(SidePanel.tabKey) private var tab = SidePanelTab.backlog.rawValue

    var body: some View {
        HStack(spacing: 6) {
            item(.backlog, "To-dos")
            Text(verbatim: "│").foregroundStyle(TUIStyle.dimmer)
            item(.folders, "Folders")
            Text(verbatim: "│").foregroundStyle(TUIStyle.dimmer)
            item(.recap, "Recap")
            Text(verbatim: "│").foregroundStyle(TUIStyle.dimmer)
            item(.history, "History")
        }
    }

    private func item(_ page: SidePanelTab, _ title: LocalizedStringKey) -> some View {
        let active = tab == page.rawValue
        return Button { tab = page.rawValue } label: {
            Text(title)
                .font(active ? tui.bold : tui.font)
                .foregroundStyle(active ? TUIStyle.fg : TUIStyle.dim)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Key monitor

/// ↑↓/↩/⎋ while the filter has focus. A local monitor, not `.onKeyPress`:
/// the text field's editor eats arrows and Return first (same as the
/// command palette). Steps aside while an IME is composing.
private final class FolderKeyMonitor {
    private var token: Any?

    func install(_ handler: @escaping (NSEvent) -> Bool) {
        remove()
        token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if (NSApp.keyWindow?.firstResponder as? NSTextInputClient)?.hasMarkedText() ?? false {
                return event
            }
            return handler(event) ? nil : event
        }
    }

    func remove() {
        if let token { NSEvent.removeMonitor(token) }
        token = nil
    }

    deinit { remove() }
}
