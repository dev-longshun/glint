import AppKit
import Foundation

/// Fork: one-click commit preferences. Providers are stored as id + name only,
/// like `StartProviderPreferences`; an empty string means the Claude
/// subscription (Claude Code's own login).
enum QuickCommitPreferences {
    static let modelKey = "glint.quickCommit.model"
    static let providerKey = "glint.quickCommit.provider"
    static let backupProviderKey = "glint.quickCommit.backupProvider"
    static let defaultModel = "haiku"
    static let presetModels = ["haiku", "sonnet"]

    static func decodeProvider(_ text: String) -> CCSwitchProviderName? {
        guard !text.isEmpty else { return nil }
        return try? JSONDecoder().decode(CCSwitchProviderName.self, from: Data(text.utf8))
    }

    static func encodeProvider(_ provider: CCSwitchProviderName?) -> String {
        guard let provider, let data = try? JSONEncoder().encode(provider) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func modelLabel(_ model: String) -> String {
        switch model {
        case "haiku": return "Haiku"
        case "sonnet": return "Sonnet"
        case "opus": return "Opus"
        default: return model
        }
    }
}

struct QuickCommitChoice: Equatable {
    var model: String
    var provider: CCSwitchProviderName?
    var backup: CCSwitchProviderName?

    static func saved(_ defaults: UserDefaults = .standard) -> Self {
        let model = defaults.string(forKey: QuickCommitPreferences.modelKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Self(model: (model?.isEmpty == false ? model : nil) ?? QuickCommitPreferences.defaultModel,
                    provider: QuickCommitPreferences.decodeProvider(defaults.string(forKey: QuickCommitPreferences.providerKey) ?? ""),
                    backup: QuickCommitPreferences.decodeProvider(defaults.string(forKey: QuickCommitPreferences.backupProviderKey) ?? ""))
    }

    func arguments(mode: QuickCommitMode, repo: String, groupsFile: String?) -> [String] {
        var args = ["commit", "--mode", mode.rawValue, "--repo", repo, "--model", model]
        if let provider { args += ["--provider", provider.id] }
        if let backup, backup.id != provider?.id { args += ["--backup-provider", backup.id] }
        if let groupsFile { args += ["--groups", groupsFile] }
        return args
    }
}

/// Which files each workspace's agent sessions mention. Only used to split a
/// shared repository's changes into one commit per workspace.
struct QuickCommitSessionRef: Equatable {
    enum Kind: Equatable { case claude, codex(home: URL) }
    var kind: Kind
    var id: String
}

struct QuickCommitCandidate {
    var id: UUID
    var name: String
    var path: String
    var sessions: [QuickCommitSessionRef]
}

enum QuickCommitAnalysis {
    struct Outcome {
        var root: String
        var groups: [QuickCommitGroup]
        /// Workspaces other than the current one whose changes are included.
        var otherNames: [String]
        var sharedWorkspaceIDs: [UUID]
    }

    static func transcripts(_ ref: QuickCommitSessionRef, home: URL) -> [URL] {
        switch ref.kind {
        case .claude:
            return QuickCommitClues.claudeTranscripts(sessionID: ref.id, home: home)
        case .codex(let codexHome):
            return Array(QuickCommitClues.codexTranscripts(sessionID: ref.id, home: codexHome).prefix(1))
        }
    }

    /// Runs off the main thread: git and transcript reads only.
    static func analyze(currentID: UUID, candidates: [QuickCommitCandidate],
                        home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> Outcome {
        guard let current = candidates.first(where: { $0.id == currentID }) else {
            throw QuickCommitError.repository("Workspace not found")
        }
        let root = try QuickCommitShell.repoRoot(at: current.path)
        var roots: [String: String?] = [:]
        func rootOf(_ path: String) -> String? {
            if let cached = roots[path] { return cached }
            let value = try? QuickCommitShell.repoRoot(at: path)
            roots[path] = value
            return value
        }
        let shared = candidates.filter { $0.id == currentID || rootOf($0.path) == root }
        let changed = (try? QuickCommitShell.changedFiles(root: root)) ?? []
        guard shared.count > 1, !changed.isEmpty else {
            return Outcome(root: root, groups: [], otherNames: [], sharedWorkspaceIDs: shared.map(\.id))
        }
        var groups: [QuickCommitGroup] = []
        var others: [String] = []
        for candidate in shared {
            let urls = candidate.sessions.flatMap { transcripts($0, home: home) }
            let files = QuickCommitClues.filesMentioned(changedFiles: changed, transcripts: urls)
            if candidate.id != currentID {
                guard !files.isEmpty else { continue }
                others.append(candidate.name)
            }
            groups.append(QuickCommitGroup(name: candidate.name, files: files))
        }
        // Only another workspace with evidence turns this into a split commit.
        guard !others.isEmpty else {
            return Outcome(root: root, groups: [], otherNames: [], sharedWorkspaceIDs: shared.map(\.id))
        }
        return Outcome(root: root, groups: groups, otherNames: others, sharedWorkspaceIDs: shared.map(\.id))
    }
}

@MainActor
final class QuickCommitController: ObservableObject {
    static let shared = QuickCommitController()

    @Published private(set) var running: [UUID: (mode: QuickCommitMode, run: QuickCommitRun)] = [:]
    @Published private(set) var results: [UUID: QuickCommitResult] = [:]

    func dismissResult(_ id: UUID) { results[id] = nil }

    func start(_ mode: QuickCommitMode, workspaceID: UUID, store: WorkspaceStore) {
        guard running[workspaceID] == nil,
              let ws = store.workspaces.first(where: { $0.id == workspaceID }),
              store.effectiveGitPath(for: ws) != nil else { return }
        let candidates = store.workspaces.filter { !$0.archived }.compactMap { workspace -> QuickCommitCandidate? in
            guard let path = store.effectiveGitPath(for: workspace) else { return nil }
            let sessions = workspace.panes.values.flatMap { pane -> [QuickCommitSessionRef] in
                var refs: [QuickCommitSessionRef] = []
                if let id = pane.sessionIds[PaneAgentKind.claude.rawValue] {
                    refs.append(.init(kind: .claude, id: id))
                }
                if let id = pane.sessionIds[PaneAgentKind.codex.rawValue] {
                    let home = pane.codexHome.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
                        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
                    refs.append(.init(kind: .codex(home: home), id: id))
                }
                return refs
            }
            return QuickCommitCandidate(id: workspace.id, name: workspace.displayName, path: path, sessions: sessions)
        }
        let agentBusy = ws.panes.keys.contains { pane in
            store.paneAgentState[.init(workspace: workspaceID, pane: pane)]
                .map { WorkspaceStore.isBusyStatus($0.status) } ?? false
        }
        let choice = QuickCommitChoice.saved()
        let run = QuickCommitRun()
        results[workspaceID] = nil
        running[workspaceID] = (mode, run)

        Task.detached(priority: .userInitiated) {
            await QuickCommitRun.$current.withValue(run) {
                let outcome: QuickCommitAnalysis.Outcome
                do {
                    outcome = try QuickCommitAnalysis.analyze(currentID: workspaceID, candidates: candidates)
                } catch {
                    await self.finish(workspaceID, store: store, ids: [workspaceID],
                                      result: Self.failure(error.localizedDescription, choice: choice))
                    return
                }
                guard await self.confirm(workspaceID, agentBusy: agentBusy, others: outcome.otherNames) else { return }
                let result = Self.execute(mode: mode, outcome: outcome, choice: choice)
                await self.finish(workspaceID, store: store, ids: outcome.sharedWorkspaceIDs, result: result)
            }
        }
    }

    func cancel(_ id: UUID, store: WorkspaceStore) {
        guard let active = running[id] else { return }
        active.run.cancel()
        running[id] = nil
        store.refreshGitStatusNow(for: id)
    }

    private func finish(_ id: UUID, store: WorkspaceStore, ids: [UUID], result: QuickCommitResult) {
        guard running[id]?.run === QuickCommitRun.current else { return }
        running[id] = nil
        results[id] = result
        for workspace in Set(ids + [id]) { store.refreshGitStatusNow(for: workspace) }
        guard result.status == .ok else { return }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if self?.results[id] == result { self?.results[id] = nil }
        }
    }

    private func confirm(_ id: UUID, agentBusy: Bool, others: [String]) -> Bool {
        guard running[id]?.run === QuickCommitRun.current else { return false }
        guard agentBusy || !others.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = agentBusy
            ? String(localized: "The agent is still working")
            : String(localized: "Other workspaces changed this repository")
        var lines: [String] = []
        if agentBusy {
            lines.append(String(localized: "Committing now may capture its work only halfway."))
        }
        if !others.isEmpty {
            let names = ListFormatter.localizedString(byJoining: others.map { "“\($0)”" })
            lines.append(String(localized: "Changes from \(names) will be committed too, one commit per workspace."))
        }
        lines.append(String(localized: "Commit anyway?"))
        alert.informativeText = lines.joined(separator: "\n")
        alert.addButton(withTitle: String(localized: "Commit"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let proceed = alert.runModal() == .alertFirstButtonReturn
        if !proceed { running[id] = nil }
        return proceed
    }

    nonisolated private static func failure(_ message: String, choice: QuickCommitChoice) -> QuickCommitResult {
        QuickCommitResult(status: .failed, detail: message, provider: choice.provider?.name ?? "subscription",
                          model: choice.model, elapsedMs: 0)
    }

    nonisolated private static func execute(mode: QuickCommitMode, outcome: QuickCommitAnalysis.Outcome,
                                            choice: QuickCommitChoice) -> QuickCommitResult {
        var groupsFile: URL?
        if !outcome.groups.isEmpty, let data = try? JSONEncoder().encode(outcome.groups) {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("glint-quick-commit-groups-\(UUID().uuidString).json")
            if (try? data.write(to: url, options: .atomic)) != nil { groupsFile = url }
        }
        defer { if let groupsFile { try? FileManager.default.removeItem(at: groupsFile) } }
        let arguments = choice.arguments(mode: mode, repo: outcome.root, groupsFile: groupsFile?.path)
        do {
            let attempts = choice.backup == nil ? 1 : 2
            let timeout = TimeInterval((QuickCommitProcess.attemptSeconds + 20) * attempts)
            let output = try QuickCommitProcess.run(executable: ControlCLIIntegration.executableURL.path,
                                                    // Not the repo: a Debug CLI drops default.profraw in its cwd.
                                                    arguments: arguments, cwd: NSTemporaryDirectory(), timeout: timeout)
            if output.timedOut {
                return failure(String(localized: "The commit helper timed out. Check the Git status before retrying."), choice: choice)
            }
            if let result = try? JSONDecoder().decode(QuickCommitResult.self, from: output.stdout) {
                return result
            }
            let message = String(decoding: output.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return failure(message.isEmpty ? String(localized: "The commit helper returned no result.") : message,
                           choice: choice)
        } catch {
            return failure(error.localizedDescription, choice: choice)
        }
    }
}
