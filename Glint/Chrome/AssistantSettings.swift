import AppKit
import SwiftUI

/// Fork: Settings → Agents card for the built-in Assistant workspace. Kept
/// out of SettingsView.swift so upstream merges only see the one-line mount.
struct AssistantCard: View {
    @EnvironmentObject var store: WorkspaceStore
    @ObservedObject private var backlog = BacklogStore.shared
    @AppStorage(BacklogStart.commandKey) private var startCommand = BacklogStart.defaultCommand
    @AppStorage(PairStart.executorCommandKey) private var executorCommand = PairStart.defaultExecutorCommand

    var body: some View {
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
            SettingsRow("Command for Start",
                        subtitle: "Starting a to-do opens a workspace and runs this with the prompt as the first message, e.g. claude, cc, codex. Leave empty to copy the prompt instead. Pair Start runs it in the right pane as the reviewer, with Edit and Write turned off.") {
                TextField("", text: $startCommand, prompt: Text("Copy only"))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 160)
            }
            SettingsDivider()
            SettingsRow("Executor for Pair Start",
                        subtitle: "Pair Start runs this in the left pane to do the work, e.g. codex, cx. Glint adds --no-daemon for Codex, or it can't see Codex stop.") {
                TextField("", text: $executorCommand, prompt: Text(verbatim: PairStart.defaultExecutorCommand))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 160)
            }
        }
        .onAppear { backlog.reload() }
    }

    private static func label(_ placement: AssistantPlacement) -> String {
        switch placement {
        case .top: String(localized: "At the top")
        case .aboveBots: String(localized: "Below workspaces, above bots")
        case .bottom: String(localized: "At the bottom, below bots")
        }
    }
}
