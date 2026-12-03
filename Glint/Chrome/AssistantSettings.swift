import AppKit
import SwiftUI

/// Fork: Settings → Agents card for the built-in Assistant workspace. Kept
/// out of SettingsView.swift so upstream merges only see the one-line mount.
struct AssistantCard: View {
    @EnvironmentObject var store: WorkspaceStore
    @ObservedObject private var backlog = BacklogStore.shared

    var body: some View {
        SettingsCard("Assistant",
                     footer: "A plain terminal pinned to the top of the sidebar. Run any agent in it; the rules it follows live in AGENTS.md in its folder, and Glint never overwrites them.") {
            SettingsRow("Open the Assistant on launch",
                        subtitle: "Turning this off moves the Assistant workspace into the main list.") {
                Toggle("", isOn: $store.assistantEnabled)
                    .toggleStyle(.switch).labelsHidden()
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
                        subtitle: "Starting one past these limits asks first. The Assistant reads the same numbers from ~/.glint/backlog/limits.json.") {
                limitDropdown(\.total, range: BacklogLimits.totalRange)
            }
            SettingsDivider()
            SettingsRow("Heavy at most") {
                limitDropdown(\.heavy, range: 0...backlog.limits.total)
            }
            SettingsDivider()
            SettingsRow("Light at most") {
                limitDropdown(\.light, range: 0...backlog.limits.total)
            }
        }
        .onAppear { backlog.reload() }
    }

    private func limitDropdown(_ key: WritableKeyPath<BacklogLimits, Int>, range: ClosedRange<Int>) -> some View {
        let binding = Binding<Int>(
            get: { backlog.limits[keyPath: key] },
            set: { value in
                var limits = backlog.limits
                limits[keyPath: key] = value
                backlog.setLimits(limits)
            }
        )
        return GlintDropdown(selection: binding,
                             items: range.map { (value: $0, label: String($0)) },
                             listWidth: 80)
    }
}
