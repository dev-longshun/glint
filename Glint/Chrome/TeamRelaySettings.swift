import SwiftUI

struct TeamRelaySettingsPane: View {
    @ObservedObject private var relay = TeamRelayStore.shared
    @ObservedObject private var maps = ProjectMapStore.shared

    @State private var tokenDraft = ""
    @State private var tokenSavedNotice = false
    @State private var busy = false

    var body: some View {
        SettingsCard("Relay Server") {
            SettingsRow("Enable team sync",
                        subtitle: "Sync selected projects, to-dos, screenshots, and project maps through the relay server.") {
                Toggle("", isOn: $relay.enabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
            SettingsDivider()
            SettingsRow("Server URL",
                        subtitle: "HTTPS endpoint of your glint-relay server.") {
                TextField("https://glint.longjinapi.com", text: $relay.serverURL)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 260)
            }
            SettingsDivider()
            SettingsRow("Access token",
                        subtitle: "Stored locally in ~/.glint/relay-auth.json (0600).") {
                HStack(spacing: 8) {
                    SecureField("Paste token", text: $tokenDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 200)
                    Button("Save") {
                        if TeamRelayAuth.saveToken(tokenDraft) {
                            tokenSavedNotice = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { tokenSavedNotice = false }
                            if relay.enabled {
                                Task { await relay.testConnection() }
                            }
                        }
                    }
                    .disabled(tokenDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            SettingsDivider()
            SettingsRow("Connection", subtitle: statusSubtitle) {
                HStack(spacing: 8) {
                    statusPill
                    Button("Test") {
                        busy = true
                        Task {
                            await relay.testConnection()
                            busy = false
                        }
                    }
                    .disabled(busy)
                    Button("Sync Now") {
                        busy = true
                        Task {
                            await relay.syncNow()
                            busy = false
                        }
                    }
                    .disabled(busy || !relay.enabled)
                }
            }
        }

        SettingsCard("Shared Projects") {
            if maps.projects.isEmpty {
                SettingsRow("No project maps found",
                            subtitle: "Add project maps under ~/.glint/projects/ to choose which projects sync.") {
                    EmptyView()
                }
            } else {
                ForEach(Array(maps.projects.enumerated()), id: \.element.id) { idx, project in
                    if idx > 0 { SettingsDivider() }
                    let slug = relay.projectSlug(for: project)
                    SettingsRow(LocalizedStringKey(project.name),
                                subtitle: project.dirs.joined(separator: " · ")) {
                        Toggle("", isOn: Binding(
                            get: { relay.isProjectShared(slug) },
                            set: { relay.setProjectShared(slug, $0) }
                        ))
                        .toggleStyle(.switch)
                        .labelsHidden()
                    }
                }
            }
        }

        SettingsCard("Teammates") {
            if relay.teammates.isEmpty {
                SettingsRow("No teammates loaded",
                            subtitle: "Connect to the relay server to load team members.") {
                    EmptyView()
                }
            } else {
                ForEach(Array(relay.teammates.enumerated()), id: \.element.id) { idx, member in
                    if idx > 0 { SettingsDivider() }
                    SettingsRow(LocalizedStringKey(member.name),
                                subtitle: member.id) {
                        StatusPill(label: "Full access", tone: .ok)
                    }
                }
            }
        }
    }

    private var statusPill: some View {
        switch relay.connectionState {
        case .disabled:
            return StatusPill(label: "Off", tone: .neutral)
        case .connecting:
            return StatusPill(label: "Connecting", tone: .warn)
        case .connected:
            return StatusPill(label: "Connected", tone: .ok)
        case .error:
            return StatusPill(label: "Error", tone: .warn)
        }
    }

    private var statusSubtitle: String {
        if tokenSavedNotice { return String(localized: "Token saved locally.") }
        switch relay.connectionState {
        case .disabled:
            return String(localized: "Turn on team sync to connect.")
        case .connecting:
            return String(localized: "Connecting to relay server…")
        case let .connected(name):
            return relay.lastSyncMessage ?? String(localized: "Signed in as \(name)")
        case let .error(msg):
            return msg
        }
    }
}
