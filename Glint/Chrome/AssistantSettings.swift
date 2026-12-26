import AppKit
import SwiftUI

/// Fork: Settings → Agents card for the built-in Assistant workspace. Kept
/// out of SettingsView.swift so upstream merges only see the one-line mount.
struct AssistantCard: View {
    @EnvironmentObject var store: WorkspaceStore
    @ObservedObject private var backlog = BacklogStore.shared
    @AppStorage(BacklogStart.commandKey) private var startCommand = BacklogStart.defaultCommand
    @AppStorage(BacklogStart.codexCommandKey) private var codexCommand = BacklogStart.defaultCodexCommand
    @AppStorage(BacklogStart.agyCommandKey) private var agyCommand = BacklogStart.defaultAgyCommand
    @AppStorage(BacklogStart.claudeModelListKey) private var claudeModels = BacklogStart.seedModelList(.claude)
    @AppStorage(BacklogStart.codexModelListKey) private var codexModels = BacklogStart.seedModelList(.codex)
    @AppStorage(BacklogStart.agyModelListKey) private var agyModels = BacklogStart.seedModelList(.agy)
    @AppStorage(BacklogStart.claudeDefaultModelKey) private var claudeDefault = BacklogStart.seedDefaultModel(.claude)
    @AppStorage(BacklogStart.codexDefaultModelKey) private var codexDefault = BacklogStart.seedDefaultModel(.codex)
    @AppStorage(BacklogStart.agyDefaultModelKey) private var agyDefault = BacklogStart.seedDefaultModel(.agy)
    @AppStorage(StartButtonLayout.key) private var startLayout = StartButtonLayout()
    @AppStorage(BacklogStart.desktopModelListKey) private var desktopModels = BacklogStart.desktopModelList
    @AppStorage(BacklogStart.desktopDefaultModelKey) private var desktopDefault = ""

    var body: some View {
        SettingsCard("Start buttons") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Check buttons to show them. Use the arrows to set their order in to-dos and the project map.")
                    .font(.system(size: 12)).foregroundStyle(Theme.text3)
                HStack(spacing: 8) {
                    ForEach(startLayout.order, id: \.self) { kind in
                        VStack(spacing: 8) {
                            Toggle(TUIStartButton.title(kind), isOn: Binding(
                                get: { !startLayout.hidden.contains(kind) },
                                set: { visible in
                                    if visible { startLayout.hidden.remove(kind) }
                                    else { startLayout.hidden.insert(kind) }
                                }))
                                .toggleStyle(.checkbox)
                            HStack(spacing: 6) {
                                Button { startLayout.move(kind, by: -1) } label: {
                                    Label("Move left", systemImage: "chevron.left")
                                }
                                .disabled(kind == startLayout.order.first)
                                .help("Move left")
                                Button { startLayout.move(kind, by: 1) } label: {
                                    Label("Move right", systemImage: "chevron.right")
                                }
                                .disabled(kind == startLayout.order.last)
                                .help("Move right")
                            }
                            .labelStyle(.iconOnly)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .controlSize(.small)
            }
            .padding(14)
            SettingsDivider()
            SettingsRow("Models for AY Start",
                        subtitle: "Use model names from Antigravity Desktop. Hover over AY Start to pick one, or click to send with the default. Not set keeps the current desktop model. Requires Accessibility access for Glint.") {
                defaultPicker(list: desktopModels, selection: $desktopDefault)
            }
            StartModelListEditor(text: $desktopModels, placeholder: "Gemini Neon")
                .onChange(of: desktopModels) { _, list in
                    if !BacklogStart.decodeModels(list).contains(where: { $0.model == desktopDefault }) { desktopDefault = "" }
                }
        }
        SettingsCard("Assistant",
                     footer: "A plain terminal kept in the sidebar. Run any agent in it; the rules it follows live in AGENTS.md in its folder, and Glint never overwrites them.") {
            SettingsRow("Open the Assistant on launch",
                        subtitle: "Turning this off moves the Assistant workspace into the main list.") {
                Toggle("", isOn: $store.assistantEnabled)
                    .toggleStyle(.switch).labelsHidden()
            }
            SettingsDivider()
            SettingsRow("Position in the sidebar") {
                GlintDropdown(selection: $store.assistantPlacement,
                              items: AssistantPlacement.allCases.map { (value: $0, label: Self.label($0)) },
                              listWidth: 200)
            }
            SettingsDivider()
            SettingsRow("Rules folder", subtitle: "~/.glint/assistant") {
                Button("Reveal in Finder") {
                    let directory = AssistantWorkspace.defaultDirectory
                    let rules = directory.appendingPathComponent("AGENTS.md")
                    if FileManager.default.fileExists(atPath: rules.path) {
                        NSWorkspace.shared.activateFileViewerSelecting([rules])
                    } else {
                        NSWorkspace.shared.open(directory.deletingLastPathComponent())
                    }
                }
            }
            SettingsDivider()
            SettingsRow("To-dos in progress at once",
                        subtitle: "Starting one past this asks first. The Assistant reads the same number from ~/.glint/backlog/limits.json.") {
                GlintDropdown(selection: Binding(
                                get: { backlog.limits.total },
                                set: { backlog.setLimits(BacklogLimits(total: $0)) }),
                              items: [(value: BacklogLimits.unlimited, label: String(localized: "No limit"))]
                                + BacklogLimits.totalRange.map { (value: $0, label: String($0)) },
                              listWidth: 110)
            }
            SettingsDivider()
            SettingsRow("Command for CC Start",
                        subtitle: "CC Start opens a workspace and runs this with the prompt as the first message, e.g. claude, cc. Leave empty to copy the prompt instead. Pair Start runs it too, with Edit and Write turned off, to direct Codex and check its work.") {
                TextField("", text: $startCommand, prompt: Text("Copy only"))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 160)
            }
            SettingsDivider()
            SettingsRow("Models for CC Start",
                        subtitle: "Exact model IDs (as cc-switch lists them), each with a note on when to use it. Rest the pointer on CC Start or Pair Start to pick one; a plain click uses the default. Glint adds --model to the command.") {
                defaultPicker(list: claudeModels, selection: $claudeDefault)
            }
            StartModelListEditor(text: $claudeModels, placeholder: "claude-opus-5-5")
            StartProviderSettings(app: .claude)
            SettingsDivider()
            SettingsRow("Command for CX Start",
                        subtitle: "CX Start runs this with the prompt instead, e.g. codex, cx. Glint adds --no-daemon, or it can't see Codex's status. Leave empty to copy the prompt instead.") {
                TextField("", text: $codexCommand, prompt: Text("Copy only"))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 160)
            }
            SettingsDivider()
            SettingsRow("Models for CX Start",
                        subtitle: "Rest the pointer on CX Start or Pair Start to pick one; a plain click uses the default. Pair Start passes it to Codex through glint pair run.") {
                defaultPicker(list: codexModels, selection: $codexDefault)
            }
            StartModelListEditor(text: $codexModels, placeholder: "gpt-6.3-astra")
            StartProviderSettings(app: .codex)
            SettingsDivider()
            SettingsRow("Command for MN Start",
                        subtitle: "MN Start runs Antigravity CLI with the prompt via -i, e.g. agy --dangerously-skip-permissions. Leave empty to copy the prompt instead.") {
                TextField("", text: $agyCommand, prompt: Text("Copy only"))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 240)
            }
            SettingsDivider()
            SettingsRow("Models for MN Start",
                        subtitle: "Exact model IDs (from agy models), each with a note on when to use it. Rest the pointer on MN Start to pick one; a plain click uses the default. Glint adds --model to the command.") {
                defaultPicker(list: agyModels, selection: $agyDefault)
            }
            StartModelListEditor(text: $agyModels, placeholder: "gemini-4-neon-high")
        }
        .onAppear { backlog.reload() }
    }

    /// Which model a plain click uses. "Not set" = no --model, the
    /// agent's own setting (how 开工 worked before).
    private func defaultPicker(list: String, selection: Binding<String>) -> some View {
        var options = BacklogStart.decodeModels(list)
        let current = selection.wrappedValue
        if !current.isEmpty, !options.contains(where: { $0.model == current }) {
            options.append(StartModelOption(model: current, note: ""))
        }
        return HStack(spacing: 6) {
            Text("Default").font(.system(size: 11)).foregroundStyle(Theme.text3)
            GlintDropdown(selection: selection,
                          items: [(value: "", label: String(localized: "Not set"))]
                            + options.map { (value: $0.model, label: $0.model) },
                          listWidth: 220)
        }
    }

    private static func label(_ placement: AssistantPlacement) -> String {
        switch placement {
        case .top: String(localized: "At the top")
        case .aboveBots: String(localized: "Below workspaces, above bots")
        case .bottom: String(localized: "At the bottom, below bots")
        }
    }
}

/// Fork: the model list under a start command: one row per model, the
/// exact ID and a note, in the order the hover menu shows them.
private struct StartModelListEditor: View {
    @Binding var text: String
    let placeholder: String

    private struct Row: Identifiable {
        let id = UUID()
        var model: String
        var note: String
    }

    @State private var rows: [Row] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach($rows) { $row in
                HStack(spacing: 8) {
                    TextField("", text: $row.model, prompt: Text(verbatim: placeholder))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                    TextField("", text: $row.note, prompt: Text("Note, e.g. light tasks"))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 170)
                    Button {
                        rows.removeAll { $0.id == row.id }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.text3)
                    .help("Remove")
                }
            }
            Button {
                rows.append(Row(model: "", note: ""))
            } label: {
                Label("Add Model", systemImage: "plus")
                    .font(.system(size: 12))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.text2)
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 11)
        .onAppear { load() }
        .onChange(of: rows.map { [$0.model, $0.note] }) { _, _ in save() }
    }

    private func load() {
        let options = (try? JSONDecoder().decode([StartModelOption].self, from: Data(text.utf8))) ?? []
        rows = options.map { Row(model: $0.model, note: $0.note) }
    }

    /// Rows still without an ID stay on screen but aren't saved.
    private func save() {
        let options = rows.compactMap { row -> StartModelOption? in
            let model = row.model.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !model.isEmpty else { return nil }
            return StartModelOption(model: model, note: row.note.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let encoded = BacklogStart.encodeModels(options)
        if encoded != text { text = encoded }
    }
}

private struct StartProviderSettings: View {
    let app: TaskProviderApp
    @AppStorage private var saved: String
    @State private var catalog: TaskProviderCatalog?

    init(app: TaskProviderApp) {
        self.app = app
        _saved = AppStorage(wrappedValue: StartProviderPreferences().encoded, StartProviderPreferences.key(app))
    }

    private var preferences: StartProviderPreferences { .decode(saved) }

    var body: some View {
        SettingsDivider()
        SettingsRow(app == .claude ? "Providers for CC Start" : "Providers for CX Start",
                    subtitle: "Select which CC Switch providers appear in start menus.") {
            Button("Refresh Providers") { refresh() }
        }
        if let catalog {
            let selected = catalog.selected(preferences)
            let rows = catalog.providers + selected.filter { saved in !catalog.providers.contains { $0.id == saved.id } }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(rows) { provider in
                    Toggle(isOn: Binding(get: { selected.contains { $0.id == provider.id } }, set: { enabled in
                        var updated = preferences
                        updated.setEnabled(provider, enabled)
                        saved = updated.encoded
                    })) {
                        Text(verbatim: catalog.label(provider))
                    }
                    .toggleStyle(.checkbox)
                }
                if let warning = catalog.warning(preferences) {
                    Text(warning).font(.system(size: 11)).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 11)
            SettingsRow("Default provider") {
                GlintDropdown(selection: Binding(get: { preferences.defaultID ?? "" }, set: { id in
                    var updated = preferences
                    updated.defaultID = id.isEmpty ? nil : id
                    saved = updated.encoded
                }), items: [(value: "", label: String(localized: "Use current configuration"))]
                    + selected.map { (value: $0.id, label: catalog.label($0)) }, listWidth: 240)
            }
        } else {
            ProgressView().controlSize(.small).padding(.horizontal, 14)
        }
        // Refresh on return from CC Switch; never rewrite or silently clear saved IDs.
        Color.clear.frame(height: 0)
            .task { refresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func refresh() { catalog = TaskProviderCatalog.load(app: app) }
}
