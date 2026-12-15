import Quartz
import SwiftUI

struct TerminalDocumentPanel: View {
    @EnvironmentObject private var store: WorkspaceStore
    let document: TerminalDocument.Preview
    private var url: URL { document.url }
    @State private var contents: String?
    @State private var useQuickLook = false

    var body: some View {
        let tui = TUIStyle(store: store)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(verbatim: url.lastPathComponent)
                        .font(tui.bold).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    TUIButton("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    TUIButton(verbatim: "✕", help: "Close") { store.terminalDocument = nil }
                }
                Text(verbatim: url.path)
                    .foregroundStyle(TUIStyle.dim).textSelection(.enabled)
                    .lineLimit(2).truncationMode(.middle).help(url.path)
            }
            .padding(12)
            TUIRule()
            Group {
                if let contents {
                    ScrollView {
                        Text(verbatim: contents)
                            .textSelection(.enabled)
                            .lineSpacing(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                    }
                } else if useQuickLook {
                    DocumentPreview(url: url)
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .font(tui.font)
        .foregroundStyle(TUIStyle.fg)
        .background(Theme.bgPane.opacity(store.terminalOpacity))
        .background(NoDragSurface())
        .environment(\.tuiStyle, tui)
        .task {
            contents = await document.readText()
            useQuickLook = contents == nil
        }
    }
}

private struct DocumentPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let preview = QLPreviewView(frame: .zero, style: .normal)!
        preview.previewItem = url as NSURL
        return preview
    }

    func updateNSView(_ preview: QLPreviewView, context: Context) {}

    static func dismantleNSView(_ preview: QLPreviewView, coordinator: ()) {
        preview.close()
    }
}
