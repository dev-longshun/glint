import AppKit
import SwiftUI

/// Fork: the right panel's History page. The most recently finished to-dos
/// (newest first), so a task closed too early can be found again: one click
/// goes back to its workspace when that is still open, or reopens its agent
/// conversation (`claude --resume …`) in a new workspace. Same TUI look as the
/// other pages. Mounted from ContentView only.
struct HistoryPanel: View {
    @EnvironmentObject var store: WorkspaceStore
    @ObservedObject private var backlog = BacklogStore.shared
    @State private var items: [BacklogItem] = []
    @State private var notice: String?

    var body: some View {
        let tui = TUIStyle(store: store)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    SidePanelTabs()
                    Spacer()
                    TUIButton(verbatim: "✕", help: "Hide Panel") { SidePanel.close() }
                }
                Text(notice.map { "✓ \($0)" } ?? String(localized: "Recently finished · click to get back into the conversation"))
                    .foregroundStyle(notice == nil ? TUIStyle.dim : TUIStyle.ansi(10))
                    .lineLimit(2)
            }
            .padding(.horizontal, 12)
            .padding(.top, 16)
            .padding(.bottom, 9)
            TUIRule()
            if items.isEmpty {
                Text("Nothing finished yet.")
                    .foregroundStyle(TUIStyle.dim)
                    .padding(12)
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(items) { item in row(item) }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .font(tui.font)
        .foregroundStyle(TUIStyle.fg)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.bgPane.opacity(store.terminalOpacity))
        .background(NoDragSurface())
        .environment(\.tuiStyle, tui)
        .onAppear(perform: reload)
        // Closing a to-do reloads the live list; the done/ folder changed with it.
        .onChange(of: backlog.items) { reload() }
        .onChange(of: store.workspaces.filter(\.archived).map(\.id)) { reload() }
    }

    private func reload() {
        let directory = backlog.directory
        var archived: [UUID: BacklogResume] = [:]
        for workspace in store.workspaces where workspace.archived && !workspace.isParkedBacklog {
            archived[workspace.id] = workspace.backlogResume
        }
        DispatchQueue.global(qos: .userInitiated).async { [archived] in
            let loaded = BacklogHistory().recover(BacklogStore.recentlyDone(in: directory), archived: archived)
            DispatchQueue.main.async { if loaded != items { items = loaded } }
        }
    }

    private func liveWorkspace(_ item: BacklogItem) -> Workspace? {
        guard let id = item.workspace else { return nil }
        return store.workspaces.first { $0.id == id && !$0.archived }
    }

    private func row(_ item: BacklogItem) -> some View {
        let live = liveWorkspace(item)
        let canOpen = live != nil || item.resume != nil
        return Button { open(item, live: live) } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: item.number.map { "#\($0)" } ?? "")
                        .foregroundStyle(TUIStyle.dim)
                    Text(verbatim: item.title).lineLimit(2)
                }
                HStack(spacing: 6) {
                    Text(verbatim: [item.project.map { ($0 as NSString).lastPathComponent }, item.closed]
                        .compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(TUIStyle.dim)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if live != nil {
                        Text("Workspace open").foregroundStyle(TUIStyle.ansi(10))
                    } else if let resume = item.resume {
                        Text(verbatim: "↺ \(resume.agent)").foregroundStyle(TUIStyle.link)
                    } else if item.resumeProblem != nil {
                        Text("Provider unavailable").foregroundStyle(TUIStyle.ansi(11))
                    } else {
                        Text("No saved session").foregroundStyle(TUIStyle.dimmer)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(canOpen ? 1 : 0.6)
        .contextMenu {
            if canOpen { Button("Resume Conversation") { open(item, live: live) } }
            Button("Show in Finder") { RecapStore.reveal(item.url) }
        }
    }

    private func open(_ item: BacklogItem, live: Workspace?) {
        if let live {
            store.revealWorkspaceInMainWindow(live.id)
        } else if let resume = item.resume {
            let name = item.workspaceName
            if !store.reopenClosedBacklog(resume, name: name) {
                flash(String(localized: "Couldn't reopen the conversation. Is the project folder still there?"))
            }
        } else {
            flash(item.resumeProblem ?? String(localized: "This to-do was closed without a saved session."))
        }
    }

    private func flash(_ text: String) {
        notice = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { if notice == text { notice = nil } }
    }
}
