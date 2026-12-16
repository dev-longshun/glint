import AppKit
import SwiftUI

struct QuickCommitCard: View {
    @AppStorage(QuickCommitPreferences.modelKey) private var model = QuickCommitPreferences.defaultModel
    @AppStorage(QuickCommitPreferences.providerKey) private var providerSaved = ""
    @AppStorage(QuickCommitPreferences.backupProviderKey) private var backupSaved = ""
    @State private var catalog: TaskProviderCatalog?

    private static let customTag = "\u{0}custom"

    var body: some View {
        SettingsCard("Quick Commit",
                     footer: "Open Git status in the toolbar to commit or commit and push. Claude Code runs in the background using the cc-line proxy from ~/.claude/settings.json. If the proxy is unavailable, the task stops without a direct connection.") {
            SettingsRow("Model", subtitle: "Haiku is the fastest and cheapest; Sonnet writes slightly tighter messages.") {
                HStack(spacing: 6) {
                    GlintDropdown(selection: Binding(
                                    get: { QuickCommitPreferences.presetModels.contains(model) ? model : Self.customTag },
                                    // An empty custom field falls back to Haiku at run time.
                                    set: { model = $0 == Self.customTag ? "" : $0 }),
                                  items: QuickCommitPreferences.presetModels.map { (value: $0, label: QuickCommitPreferences.modelLabel($0)) }
                                    + [(value: Self.customTag, label: String(localized: "Other…"))],
                                  listWidth: 140)
                    if !QuickCommitPreferences.presetModels.contains(model) {
                        TextField("", text: $model, prompt: Text(verbatim: "claude-haiku-5-5"))
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.body, design: .monospaced))
                            .frame(width: 170)
                    }
                }
            }
            SettingsDivider()
            SettingsRow("Provider", subtitle: "Claude subscription uses Claude Code's own login. CC Switch providers are read the same way as for CC Start.") {
                providerDropdown(selection: $providerSaved, emptyLabel: String(localized: "Claude subscription"))
            }
            SettingsDivider()
            SettingsRow("Backup provider", subtitle: "Tried once when the first attempt fails, except after a timeout.") {
                providerDropdown(selection: $backupSaved, emptyLabel: String(localized: "None"))
            }
            if let warning = catalogWarning {
                Text(warning).font(.system(size: 11)).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 11)
            }
            Color.clear.frame(height: 0)
                .task { refresh() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        }
    }

    private var catalogWarning: String? {
        guard let catalog, catalog.availability == .unreadable else { return nil }
        return String(localized: "Cannot read CC Switch. Selected providers will stop with an error at start.")
    }

    private func providerDropdown(selection: Binding<String>, emptyLabel: String) -> some View {
        let saved = QuickCommitPreferences.decodeProvider(selection.wrappedValue)
        var options = catalog?.providers ?? []
        if let saved, !options.contains(where: { $0.id == saved.id }) { options.append(saved) }
        return GlintDropdown(selection: Binding(
                                get: { saved?.id ?? "" },
                                set: { id in
                                    selection.wrappedValue = QuickCommitPreferences.encodeProvider(options.first { $0.id == id })
                                }),
                             items: [(value: "", label: emptyLabel)]
                                + options.map { (value: $0.id, label: catalog?.label($0) ?? $0.name) },
                             listWidth: 240)
    }

    private func refresh() { catalog = TaskProviderCatalog.load(app: .claude) }
}
