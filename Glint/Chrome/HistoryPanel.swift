import AppKit
import SwiftUI

struct HistoryPanel: View {
    @EnvironmentObject var store: WorkspaceStore
    @ObservedObject private var backlog = BacklogStore.shared
    @State private var items: [BacklogHistory.Entry] = []
    @State private var request = UUID()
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
                Text(notice ?? String(localized: "Recently closed · click to reopen"))
                    .foregroundStyle(notice == nil ? TUIStyle.dim : TUIStyle.ansi(11))
                    .lineLimit(2)
            }
            .padding(.horizontal, 12)
            .padding(.top, 16)
            .padding(.bottom, 9)
            TUIRule()
            if items.isEmpty {
                Text("No history yet.")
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
        .onAppear {
            backlog.startWatching()
            reload()
        }
        .onDisappear { backlog.stopWatching() }
        .onChange(of: backlog.items) { reload() }
        .onChange(of: store.workspaces.map(\.id)) { reload() }
        .onChange(of: store.workspaces.filter(\.archived).map(\.id)) { reload() }
    }

    private func reload() {
        let directory = backlog.directory
        let active = backlog.items
        let workspaces = store.workspaces
        let token = UUID()
        request = token
        BacklogHistory.queue.async {
            let loaded = BacklogHistory().load(in: directory, active: active, workspaces: workspaces)
            DispatchQueue.main.async { if request == token { items = loaded } }
        }
    }

    private func label(_ reason: BacklogHistory.Entry.Reason) -> LocalizedStringKey {
        switch reason {
        case .done: return "Done"
        case .archived: return "Archive"
        case .closed: return "Closed directly"
        }
    }

    private func row(_ item: BacklogHistory.Entry) -> some View {
        let workspace = store.historyWorkspace(for: item)
        let folderOnly = item.reason != .done && item.project != nil && item.resumeProblem == nil
        let canOpen = workspace != nil || item.resume != nil || folderOnly
        return Button { open(item) } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(label(item.reason))
                        .foregroundStyle(item.reason == .done ? TUIStyle.ansi(10) : TUIStyle.link)
                        .fixedSize()
                    if let number = item.number {
                        Text(verbatim: "#\(number)").foregroundStyle(TUIStyle.dim)
                    }
                    Text(verbatim: item.title).lineLimit(2)
                }
                HStack(spacing: 6) {
                    Text(verbatim: [item.closedAt.map(BacklogStore.minuteString), item.project.map { ($0 as NSString).lastPathComponent }]
                        .compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(TUIStyle.dim)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if workspace?.archived == false {
                        Text("Workspace open").foregroundStyle(TUIStyle.ansi(10))
                    } else if let resume = item.resume {
                        Text(verbatim: "↺ \(resume.agent)").foregroundStyle(TUIStyle.link)
                    } else if item.resumeProblem != nil {
                        Text("Provider unavailable").foregroundStyle(TUIStyle.ansi(11))
                    } else if workspace != nil {
                        Text("Unarchive").foregroundStyle(TUIStyle.link)
                    } else if folderOnly {
                        Text("Reopen folder").foregroundStyle(TUIStyle.link)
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
            if canOpen { Button("Reopen") { open(item) } }
            if let file = item.file { Button("Show in Finder") { RecapStore.reveal(file) } }
        }
    }

    private func open(_ item: BacklogHistory.Entry) {
        guard !store.openHistory(item) else { return }
        if let problem = item.resumeProblem {
            flash(problem)
        } else if item.resume == nil && (item.reason == .done || item.project == nil) {
            flash(String(localized: "No saved session"))
        } else {
            flash(String(localized: "Couldn't reopen the conversation. Is the project folder still there?"))
        }
    }

    private func flash(_ text: String) {
        notice = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { if notice == text { notice = nil } }
    }
}
