import AppKit
import SwiftUI

/// Which to-do the review card is showing. Separate from `BacklogStore` so
/// ContentView (which hosts the modal) doesn't re-render on every reload.
@MainActor
final class BacklogReviewState: ObservableObject {
    static let shared = BacklogReviewState()

    enum Mode { case review, edit }
    enum Host { case panel, map }

    struct Request: Equatable {
        let itemID: String
        let mode: Mode
        let host: Host
    }

    @Published var request: Request?
    /// The "new to-do" card is open.
    @Published var composing = false

    func open(_ item: BacklogItem, mode: Mode, host: Host = .panel) {
        composing = false
        request = Request(itemID: item.id, mode: item.status == .review ? .review : mode, host: host)
    }

    func compose() {
        request = nil
        composing = true
    }

    /// Unsaved work survives a click outside the card: reopening the same
    /// to-do (or the new-to-do card) picks it up again. Kept in memory only,
    /// and not `@Published`, so typing doesn't re-render ContentView.
    struct ComposeDraft {
        var title = ""
        var text = ""
        var project: String?
    }
    var promptDrafts: [String: String] = [:]
    var composeDraft: ComposeDraft?

    /// Click outside the card: close, keep any draft.
    func close() {
        request = nil
        composing = false
    }

    /// Cancel / Esc, or saved: close and drop the draft.
    func discard() {
        if let id = request?.itemID { promptDrafts[id] = nil }
        if composing { composeDraft = nil }
        close()
    }
}

/// Fork: centered card for reading the user's original words next to the
/// prompt the Assistant wrote, editing the prompt, and approving it. Saving
/// rewrites only the handoff-prompt section of the file. Drawn as a TUI
/// dialog (terminal font, single-line frame, `[button]`s) to match the panel.
struct BacklogReviewView: View {
    @EnvironmentObject var store: WorkspaceStore
    @ObservedObject private var backlog = BacklogStore.shared
    let request: BacklogReviewState.Request

    @State private var draft = ""
    @State private var loaded = false
    @State private var failed = false
    @FocusState private var editorFocused: Bool

    private var item: BacklogItem? { backlog.item(id: request.itemID) }
    private var edited: Bool { loaded && draft.trimmingCharacters(in: .whitespacesAndNewlines) != (item?.prompt ?? "") }

    var body: some View {
        let tui = TUIStyle(store: store, delta: 0)
        VStack(alignment: .leading, spacing: 0) {
            if let item {
                header(item, tui)
                TUIRule()
                ScrollView { content(item, tui) }
                    .frame(maxHeight: 450)
                TUIRule()
                footer(item)
            } else {
                Text("This to-do is gone. It may have been moved or deleted.")
                    .foregroundStyle(TUIStyle.dim)
                    .padding(18)
                HStack { Spacer(); TUIButton("Close") { BacklogReviewState.shared.discard() } }
                    .padding([.horizontal, .bottom], 18)
            }
        }
        .font(tui.font)
        .foregroundStyle(TUIStyle.fg)
        .frame(maxWidth: 860)
        .background(Theme.bgPane)
        .background(NoDragSurface())
        .overlay(Rectangle().strokeBorder(TUIStyle.dim, lineWidth: 1))
        .overlay(alignment: .topLeading) {
            // Title set into the frame, like a TUI dialog box.
            (Text(verbatim: " ") + Text(request.mode == .review ? "Review Prompt" : "Edit Prompt")
                + Text(verbatim: item?.number.map { " #\($0) " } ?? " "))
                .font(tui.bold)
                .foregroundStyle(BacklogStyle.color(.review))
                .background(Theme.bgPane)
                .offset(x: 14, y: -9)
        }
        .shadow(color: Color.black.opacity(0.45), radius: 24, y: 10)
        .environment(\.tuiStyle, tui)
        .onAppear {
            draft = BacklogReviewState.shared.promptDrafts[request.itemID] ?? item?.prompt ?? ""
            loaded = true
            if let sid = item?.syncID { TeamRelayStore.shared.markTaskRead(sid) }
        }
        .onChange(of: draft) { _, _ in
            BacklogReviewState.shared.promptDrafts[request.itemID] = edited ? draft : nil
        }
    }

    private func header(_ item: BacklogItem, _ tui: TUIStyle) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: item.title).font(tui.bold)
            if let project = item.project {
                Text("Project: \(project) · Workspace name: \(item.workspaceName)").foregroundColor(TUIStyle.dim)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text("No project folder set. Ask the Assistant to fill in project before starting.")
                    .foregroundStyle(TUIStyle.warn)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 18)
        .padding(.bottom, 12)
    }

    private func content(_ item: BacklogItem, _ tui: TUIStyle) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            label("What you said · read-only")
            ScrollView {
                HStack(alignment: .top, spacing: 8) {
                    Rectangle().fill(TUIStyle.dimmer).frame(width: 1)
                    Text(verbatim: item.original.isEmpty ? "—" : item.original)
                        .foregroundStyle(TUIStyle.dim)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxHeight: 110)
            .padding(.bottom, 8)

            HStack(spacing: 8) {
                label("Handoff prompt · editable")
                if edited {
                    (Text(verbatim: "* ") + Text("Edited")).foregroundStyle(TUIStyle.highlight)
                }
                Spacer()
                TUICopyButton { promptToCopy }
            }
            TextEditor(text: $draft)
                .focused($editorFocused)
                .font(tui.font)
                .foregroundStyle(TUIStyle.fg)
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(height: 270)
                .overlay(Rectangle().strokeBorder(TUIStyle.link.opacity(0.8), lineWidth: 1))

            if !item.images.isEmpty {
                label("Screenshots · \(item.images.count)").padding(.top, 6)
                FlowRow(item.images.enumerated().map { ($0.offset, $0.element) }) { index, path in
                    let exists = FileManager.default.fileExists(atPath: path)
                    TUIButton(verbatim: "\(index + 1) \((path as NSString).lastPathComponent)",
                              help: exists ? nil : "Image not found",
                              primary: exists) {
                        NSWorkspace.shared.open(URL(fileURLWithPath: path))
                    }
                }
            }
            if failed {
                (Text(verbatim: "✗ ") + Text("Couldn't save the file. Check it in Finder."))
                    .foregroundStyle(TUIStyle.warn)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private func label(_ text: LocalizedStringKey) -> some View {
        Text(text).foregroundStyle(TUIStyle.ansi(12))
    }

    private func footer(_ item: BacklogItem) -> some View {
        VStack(alignment: .trailing, spacing: 8) {
            Text("Only the handoff prompt section is saved. Click outside to close; your edits stay until you cancel.")
                .foregroundStyle(TUIStyle.dimmer)
                .lineLimit(2)
            HStack(spacing: 10) {
                Spacer(minLength: 0)
                TUIButton(verbatim: "Esc " + String(localized: "Cancel")) { BacklogReviewState.shared.discard() }
                    .keyboardShortcut(.cancelAction)
                if request.mode == .review {
                    TUIButton(verbatim: "↩ " + String(localized: "Approve")) { approve(item, start: nil) }
                        .keyboardShortcut(editorFocused ? nil : .defaultAction)
                    StartKindButtons(lead: "Approve, then", primary: StartKind.primary(for: item), shortcut: true) { kind, models in
                        approve(item, start: kind, models: models)
                    }
                } else {
                    TUIButton(verbatim: "⌘↩ " + String(localized: "Save"), primary: true) { save(item) }
                        .keyboardShortcut(.return, modifiers: .command)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    /// What's in the editor now, saved or not.
    private var promptToCopy: String {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? (item?.prompt ?? "") : text
    }

    /// `start` nil = approve only; otherwise approve and start that way.
    private func approve(_ item: BacklogItem, start kind: StartKind?, models: StartModels = StartModels()) {
        guard backlog.approve(item, prompt: draft) else { failed = true; return }
        ProjectMapStore.shared.reloadIfChanged()
        BacklogReviewState.shared.discard()
        if let kind, let fresh = backlog.item(id: item.id) {
            // Let the card leave before a capacity alert can appear.
            DispatchQueue.main.async {
                BacklogActions.requestStart(fresh, store: store, kind: kind, models: models)
            }
        }
    }

    private func save(_ item: BacklogItem) {
        guard !edited || backlog.savePrompt(item, draft) else { failed = true; return }
        ProjectMapStore.shared.reloadIfChanged()
        BacklogReviewState.shared.discard()
    }
}

/// Fork: a to-do the user writes themselves — usually something small. What
/// they type is the prompt, word for word; it skips review and lands in 待办.
struct BacklogNewView: View {
    @EnvironmentObject var store: WorkspaceStore
    @ObservedObject private var backlog = BacklogStore.shared

    @State private var title = ""
    @State private var text = ""
    @State private var project: String?
    @State private var failed = false
    @FocusState private var titleFocused: Bool

    private func keepDraft() {
        let blank = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        BacklogReviewState.shared.composeDraft = blank ? nil
            : .init(title: title, text: text, project: project)
    }

    private var canAdd: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && project != nil
    }

    var body: some View {
        let tui = TUIStyle(store: store, delta: 0)
        VStack(alignment: .leading, spacing: 0) {
            form(tui)
            TUIRule()
            footer
        }
        .font(tui.font)
        .foregroundStyle(TUIStyle.fg)
        .frame(width: 640)
        .background(Theme.bgPane)
        .background(NoDragSurface())
        .overlay(Rectangle().strokeBorder(TUIStyle.dim, lineWidth: 1))
        .overlay(alignment: .topLeading) {
            (Text(verbatim: " ") + Text("New To-do") + Text(verbatim: " "))
                .font(tui.bold)
                .foregroundStyle(BacklogStyle.color(.doing))
                .background(Theme.bgPane)
                .offset(x: 14, y: -9)
        }
        .shadow(color: Color.black.opacity(0.45), radius: 24, y: 10)
        .environment(\.tuiStyle, tui)
        .onAppear {
            if let saved = BacklogReviewState.shared.composeDraft {
                title = saved.title
                text = saved.text
                project = saved.project
            } else {
                project = Self.currentProject(store) ?? knownProjects.first
            }
            // Not inline: the card is still being inserted (the field can't
            // take focus yet), and ModalOverlay's onChange resigns the first
            // responder right after this runs. Ask again a beat later in case
            // the entrance animation was still in the way.
            DispatchQueue.main.async { titleFocused = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                if !titleFocused { titleFocused = true }
            }
        }
        .onChange(of: title) { _, _ in keepDraft() }
        .onChange(of: text) { _, _ in keepDraft() }
        .onChange(of: project) { _, _ in keepDraft() }
    }

    private func form(_ tui: TUIStyle) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                label("Title")
                Text("↩ in the title adds it. Your words go in as they are.")
                    .foregroundStyle(TUIStyle.dimmer)
                    .lineLimit(1)
            }
            TextField("", text: $title)
                .textFieldStyle(.plain)
                .font(tui.font)
                .focused($titleFocused)
                .onSubmit { add(start: nil) }
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .overlay(Rectangle().strokeBorder(TUIStyle.link.opacity(0.8), lineWidth: 1))

            HStack(spacing: 8) {
                label("What to do")
                Text("Copied as is when you start. Leave empty to use the title.")
                    .foregroundStyle(TUIStyle.dimmer)
            }
            .padding(.top, 6)
            TextEditor(text: $text)
                .font(tui.font)
                .foregroundStyle(TUIStyle.fg)
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(height: 150)
                .overlay(Rectangle().strokeBorder(TUIStyle.dim, lineWidth: 1))

            HStack(spacing: 8) {
                label("Project")
                projectMenu
            }
            .padding(.top, 6)
            if project == nil {
                Text("Pick the folder the new workspace opens in.")
                    .foregroundStyle(TUIStyle.warn)
            }


            if failed {
                (Text(verbatim: "✗ ") + Text("Couldn't save the file. Check it in Finder."))
                    .foregroundStyle(TUIStyle.warn)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 20)
        .padding(.bottom, 14)
    }

    private var projectMenu: some View {
        Menu {
            ForEach(knownProjects, id: \.self) { path in
                Button { project = path } label: { Text(verbatim: Self.menuLabel(path)) }
            }
            if !knownProjects.isEmpty { Divider() }
            Button("Choose Folder…") { chooseFolder() }
        } label: {
            (Text(verbatim: "[") + projectLabel + Text(verbatim: " ▾]"))
                .foregroundStyle(TUIStyle.fg)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(project ?? "")
    }

    private var projectLabel: Text {
        if let project { return Text(verbatim: Self.menuLabel(project)) }
        return Text("Choose…")
    }

    private func label(_ text: LocalizedStringKey) -> some View {
        Text(text).foregroundStyle(TUIStyle.ansi(12))
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Spacer()
            TUIButton(verbatim: "Esc " + String(localized: "Cancel")) { BacklogReviewState.shared.discard() }
                .keyboardShortcut(.cancelAction)
            TUIButton("Add") { add(start: nil) }
                .opacity(canAdd ? 1 : 0.4)
            // A new to-do is never a pair one yet, so CC 开工 leads.
            StartKindButtons(lead: "Add, then", primary: .claude, shortcut: true) { add(start: $0, models: $1) }
                .opacity(canAdd ? 1 : 0.4)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    // MARK: Projects

    /// Current workspace first, then the projects other to-dos use.
    private var knownProjects: [String] {
        var seen = Set<String>()
        let candidates = [Self.currentProject(store), project].compactMap { $0 }
            + backlog.items.compactMap(\.project)
        return candidates.filter { seen.insert($0).inserted }
    }

    /// The selected workspace's repo (or worktree) folder, else its focused
    /// pane's folder. The Assistant's own folder is never a project.
    static func currentProject(_ store: WorkspaceStore) -> String? {
        guard let ws = store.selectedWorkspace, !ws.isAssistant else { return nil }
        let cwd = (ws.selectedTab?.focusedPane).flatMap { ws.panes[$0]?.workingDirectory }
            ?? ws.panes.values.compactMap(\.workingDirectory).first
        guard let path = ws.source.gitPath ?? cwd, !path.isEmpty else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path == home || path == "/" ? nil : path
    }

    private static func menuLabel(_ path: String) -> String {
        let name = (path as NSString).lastPathComponent
        let parent = ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
        return "\(name)  \(parent)"
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Choose")
        if let project { panel.directoryURL = URL(fileURLWithPath: project) }
        if panel.runModal() == .OK, let url = panel.url { project = url.path }
    }

    // MARK: Saving

    /// `start` nil = add only; otherwise add and start that way.
    private func add(start kind: StartKind?, models: StartModels = StartModels()) {
        guard canAdd, let project else { return }
        switch backlog.add(title: title, project: project, text: text) {
        case let .success(item):
            BacklogReviewState.shared.discard()
            if let kind {
                DispatchQueue.main.async { BacklogActions.requestStart(item, store: store, kind: kind, models: models) }
            } else {
                backlog.flash(item.number.map { String(localized: "Added #\($0).") } ?? String(localized: "Added."))
            }
        case .failure:
            failed = true
        }
    }
}

struct StartKindButtons: View {
    @AppStorage(StartButtonLayout.key) private var layout = StartButtonLayout()
    var lead: LocalizedStringKey?
    let primary: StartKind
    var shortcut = false
    let start: (StartKind, StartModels) -> Void

    var body: some View {
        let visible = layout.visible
        let highlighted = layout.primary(primary)
        if !visible.isEmpty {
            FlowLayout(spacing: 6) {
                if let lead { Text(lead).foregroundStyle(TUIStyle.dim) }
                ForEach(visible, id: \.self) { kind in
                    TUIStartButton(kind: kind, primary: kind == highlighted, shortcut: shortcut && kind == highlighted) {
                        start(kind, $0)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Wrapping row of small views (screenshot buttons).
private struct FlowRow<Element, Content: View>: View {
    let elements: [Element]
    let content: (Element) -> Content

    init(_ elements: [Element], @ViewBuilder content: @escaping (Element) -> Content) {
        self.elements = elements
        self.content = content
    }

    var body: some View {
        FlowLayout(spacing: 10) {
            ForEach(elements.indices, id: \.self) { i in content(elements[i]) }
        }
    }
}

private struct FlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += rowHeight + 4; rowHeight = 0 }
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(maxX, width), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += rowHeight + 4; rowHeight = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
