import AppKit
import SwiftUI

/// Fork: header "Commit ▾" next to the git button. A plain click commits;
/// the chevron adds Commit and Push plus a one-run model/provider override.
/// Runs a lightweight Claude in the background via `glint commit` — nothing is
/// typed into the agent session.
struct HeaderQuickCommitButton: View {
    @EnvironmentObject var store: WorkspaceStore
    @ObservedObject private var controller = QuickCommitController.shared
    let ws: Workspace

    @State private var hovering = false
    @State private var overrideModel: String?
    /// nil = saved setting; "" = Claude subscription; otherwise a provider ID.
    @State private var overrideProvider: String?
    @State private var catalog: TaskProviderCatalog?

    static func shouldShow(_ ws: Workspace, store: WorkspaceStore, controller: QuickCommitController) -> Bool {
        if controller.isRunning(ws.id) || controller.results[ws.id] != nil { return true }
        guard ws.source.kind != .sshProject, ws.source.kind != .sshWorktree, ws.source.kind != .remoteTask,
              let status = store.gitStatus(for: ws.id) else { return false }
        return status.dirtyCount > 0 || status.ahead > 0
    }

    private var running: Bool { controller.isRunning(ws.id) }

    private var choice: QuickCommitChoice {
        var choice = QuickCommitChoice.saved()
        if let overrideModel { choice.model = overrideModel }
        if let overrideProvider {
            choice.provider = overrideProvider.isEmpty ? nil
                : (catalog?.providers.first { $0.id == overrideProvider } ?? CCSwitchProviderName(id: overrideProvider, name: overrideProvider))
            choice.backup = nil
        }
        return choice
    }

    private func run(_ mode: QuickCommitMode) {
        let selected = choice
        overrideModel = nil
        overrideProvider = nil
        controller.start(mode, workspaceID: ws.id, store: store, choice: selected)
    }

    var body: some View {
        HStack(spacing: 0) {
            Button { run(.commit) } label: {
                HStack(spacing: 5) {
                    if running {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(store.accent)
                    }
                    Text(running ? (controller.running[ws.id] == .push ? "Pushing…" : "Committing…") : "Commit")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.text2)
                        .fixedSize()
                }
                .padding(.leading, 9)
                .padding(.trailing, 4)
                .frame(height: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(running)
            .help("Commit all changes with a lightweight model")

            Menu {
                Button("Commit") { run(.commit) }
                Button("Commit and Push") { run(.push) }
                Divider()
                Picker("Model for this run", selection: Binding(
                    get: { overrideModel ?? QuickCommitChoice.saved().model },
                    set: { overrideModel = $0 })) {
                    ForEach(modelOptions, id: \.self) { model in
                        Text(verbatim: QuickCommitPreferences.modelLabel(model)).tag(model)
                    }
                }
                Picker("Provider for this run", selection: Binding(
                    get: { overrideProvider ?? (QuickCommitChoice.saved().provider?.id ?? "") },
                    set: { overrideProvider = $0 })) {
                    Text("Claude subscription").tag("")
                    ForEach(providerOptions) { provider in
                        Text(verbatim: provider.name).tag(provider.id)
                    }
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Theme.text3)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .padding(.trailing, 8)
            .frame(height: 38)
            .disabled(running)
            .onHover { if $0 { catalog = TaskProviderCatalog.load(app: .claude) } }
        }
        .background(
            Capsule(style: .continuous)
                .fill(Theme.overlay(hovering ? 0.08 : 0))
                .padding(2)
        )
        .onHover { hovering = $0 }
        .popover(isPresented: Binding(
            get: { controller.results[ws.id] != nil },
            set: { if !$0 { controller.dismissResult(ws.id) } }), arrowEdge: .bottom) {
            if let result = controller.results[ws.id] {
                QuickCommitResultView(result: result) { controller.dismissResult(ws.id) }
            }
        }
    }

    private var modelOptions: [String] {
        var options = QuickCommitPreferences.presetModels
        for model in [QuickCommitChoice.saved().model, overrideModel].compactMap({ $0 }) where !options.contains(model) {
            options.append(model)
        }
        return options
    }

    private var providerOptions: [CCSwitchProviderName] {
        var options = catalog?.providers ?? []
        for saved in [QuickCommitChoice.saved().provider, QuickCommitChoice.saved().backup].compactMap({ $0 })
            where !options.contains(where: { $0.id == saved.id }) {
            options.append(saved)
        }
        return options
    }
}

private struct QuickCommitResultView: View {
    let result: QuickCommitResult
    let close: () -> Void

    private var tint: Color {
        switch result.status {
        case .ok: return Theme.green
        case .skip: return Theme.orange
        case .failed: return .red
        }
    }

    private var headline: LocalizedStringKey {
        switch result.status {
        case .ok: return result.pushed ? "Committed and pushed" : "Committed"
        case .skip: return "Nothing committed"
        case .failed: return "Commit failed"
        }
    }

    private var meta: String {
        let provider = result.provider == "subscription" ? String(localized: "Claude subscription") : result.provider
        let seconds = String(format: "%.1fs", Double(result.elapsedMs) / 1000)
        return "\(QuickCommitPreferences.modelLabel(result.model)) · \(provider) · \(seconds)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Image(systemName: result.status == .ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(tint)
                Text(headline).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.text1)
                Spacer(minLength: 8)
                Text(verbatim: meta).font(.system(size: 10.5)).foregroundStyle(Theme.text4)
            }
            if result.status == .ok, let hash = result.hash {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: hash)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.text3)
                    Text(verbatim: result.title ?? "")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.text1)
                        .lineLimit(3)
                        .textSelection(.enabled)
                }
            } else {
                ScrollView {
                    Text(verbatim: result.detail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.text2)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
                HStack {
                    Spacer()
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(result.detail, forType: .string)
                    }
                    Button("Close", action: close).keyboardShortcut(.cancelAction)
                }
                .controlSize(.small)
            }
        }
        .padding(12)
        .frame(width: 360)
        .background(Theme.bgPane)
    }
}
