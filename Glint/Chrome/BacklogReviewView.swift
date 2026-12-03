import AppKit
import SwiftUI

/// Which to-do the review card is showing. Separate from `BacklogStore` so
/// ContentView (which hosts the modal) doesn't re-render on every reload.
@MainActor
final class BacklogReviewState: ObservableObject {
    static let shared = BacklogReviewState()

    enum Mode { case review, edit }

    struct Request: Equatable {
        let itemID: String
        let mode: Mode
    }

    @Published var request: Request?

    func open(_ item: BacklogItem, mode: Mode) {
        request = Request(itemID: item.id, mode: item.status == .review ? .review : mode)
    }

    func close() { request = nil }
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

    private var item: BacklogItem? { backlog.item(id: request.itemID) }
    private var edited: Bool { loaded && draft.trimmingCharacters(in: .whitespacesAndNewlines) != (item?.prompt ?? "") }

    var body: some View {
        let tui = TUIStyle(store: store, delta: 0)
        VStack(alignment: .leading, spacing: 0) {
            if let item {
                header(item, tui)
                TUIRule()
                content(item, tui)
                TUIRule()
                footer(item)
            } else {
                Text("This to-do is gone. It may have been moved or deleted.")
                    .foregroundStyle(TUIStyle.dim)
                    .padding(18)
                HStack { Spacer(); TUIButton("Close") { BacklogReviewState.shared.close() } }
                    .padding([.horizontal, .bottom], 18)
            }
        }
        .font(tui.font)
        .foregroundStyle(TUIStyle.fg)
        .frame(width: 860)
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
            draft = item?.prompt ?? ""
            loaded = true
        }
    }

    private func header(_ item: BacklogItem, _ tui: TUIStyle) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: item.title).font(tui.bold)
            if let project = item.project {
                (Text(BacklogStyle.weightLabel(item.weight)).foregroundColor(BacklogStyle.weightColor(item.weight))
                    + Text(verbatim: "  ").foregroundColor(TUIStyle.dim)
                    + Text("Project: \(project) · Workspace name: \(item.workspaceName)").foregroundColor(TUIStyle.dim))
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
                    (Text(verbatim: "* ") + Text("Edited")).foregroundStyle(TUIStyle.heavy)
                }
            }
            TextEditor(text: $draft)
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
        HStack(spacing: 10) {
            Text("Only the handoff prompt section is saved; the rest of the file is left as is.")
                .foregroundStyle(TUIStyle.dimmer)
                .lineLimit(2)
            Spacer()
            TUIButton(verbatim: "Esc " + String(localized: "Cancel")) { BacklogReviewState.shared.close() }
                .keyboardShortcut(.cancelAction)
            if request.mode == .review {
                TUIButton("Approve") { approve(item, start: false) }
                TUIButton(verbatim: "⌘↩ " + String(localized: "Approve and Start"), primary: true) {
                    approve(item, start: true)
                }
                .keyboardShortcut(.return, modifiers: .command)
            } else {
                TUIButton(verbatim: "⌘↩ " + String(localized: "Save"), primary: true) { save(item) }
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private func approve(_ item: BacklogItem, start: Bool) {
        guard backlog.approve(item, prompt: draft) else { failed = true; return }
        BacklogReviewState.shared.close()
        if start, let fresh = backlog.item(id: item.id) {
            // Let the card leave before a capacity alert can appear.
            DispatchQueue.main.async { BacklogActions.requestStart(fresh, store: store) }
        }
    }

    private func save(_ item: BacklogItem) {
        guard !edited || backlog.savePrompt(item, draft) else { failed = true; return }
        BacklogReviewState.shared.close()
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
