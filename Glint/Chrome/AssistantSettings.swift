import AppKit
import SwiftUI

/// Fork: Settings → Agents card for the built-in Assistant workspace. Kept
/// out of SettingsView.swift so upstream merges only see the one-line mount.
struct AssistantCard: View {
    @EnvironmentObject var store: WorkspaceStore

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
        }
    }
}
