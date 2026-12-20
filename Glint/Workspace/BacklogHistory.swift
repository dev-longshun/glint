import Foundation
import SQLite3

/// Close events outlive the workspace and any later edits to its to-do.
struct BacklogHistory {
    var codexHome = CodexHome.default.resolvedURL
    var claudeProjects = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
    var providerBinding: (String) throws -> TaskProviderBinding = { name in
        let catalog = TaskProviderCatalog.load(app: .codex)
        guard catalog.availability == .available else { throw TaskProviderError.database }
        let matches = catalog.providers.filter { TaskProviderBinding.codexProviderName(id: $0.id) == name }
        guard matches.count == 1 else { throw TaskProviderError.missing }
        return try TaskProviders.binding(app: .codex, id: matches[0].id)
    }

    struct Entry: Codable, Identifiable, Equatable {
        enum Reason: String, Codable { case done, archived, closed }

        let id: UUID
        let reason: Reason
        let closedAt: Date?
        let workspace: UUID?
        let name: String
        var file: URL?
        var number: Int?
        var title: String
        var project: String?
        var resume: BacklogResume?
        var resumeProblem: String?

        init(done item: BacklogItem, at date: Date?) {
            id = UUID()
            reason = .done
            closedAt = date
            workspace = item.workspace
            name = item.workspaceName
            file = item.url
            number = item.number
            title = item.title
            project = item.project
            resume = item.resume
            resumeProblem = item.resumeProblem
        }

        init(_ ws: Workspace, reason: Reason, at date: Date?, item: BacklogItem?, resume: BacklogResume?) {
            id = UUID()
            self.reason = reason
            closedAt = date
            workspace = ws.id
            name = ws.displayName
            file = item?.url
            number = item?.number
            title = item?.title ?? name
            project = item?.project ?? resume?.cwd ?? ws.selectedTab.flatMap { ws.panes[$0.focusedPane]?.workingDirectory }
            self.resume = resume ?? item?.resume
            if self.resume == nil { resumeProblem = item?.resumeProblem }
        }

        private static func folder(in directory: URL) -> URL {
            #if DEBUG
            directory.appendingPathComponent(".history-dev", isDirectory: true)
            #else
            directory.appendingPathComponent(".history", isDirectory: true)
            #endif
        }

        // The control socket and UI can finish tasks concurrently. An atomic file
        // per close avoids read/modify/write races and isolates damaged entries.
        func save(in directory: URL) {
            let folder = Self.folder(in: directory)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let url = folder.appendingPathComponent(id.uuidString + ".json")
                try JSONEncoder().encode(self).write(to: url, options: .atomic)
            } catch {
                NSLog("[glint] could not save workspace history: %@", error.localizedDescription)
            }
        }

        static func read(in directory: URL) -> [Entry] {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder(in: directory),
                includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            let decoder = JSONDecoder()
            return files.compactMap { file in
                guard file.pathExtension == "json", let data = try? Data(contentsOf: file) else { return nil }
                return try? decoder.decode(Entry.self, from: data)
            }
        }
    }

    /// Serialize imports so two refreshes cannot both import the same pre-history task.
    static let queue = DispatchQueue(label: "glint.history", qos: .userInitiated)

    func load(in directory: URL, active: [BacklogItem], workspaces: [Workspace]) -> [Entry] {
        let done = BacklogStore.recentlyDone(in: directory, limit: .max)
        var entries = Entry.read(in: directory)
        let archives = workspaces.filter { $0.archived && !$0.isParkedBacklog }
        var archived: [UUID: BacklogResume] = [:]
        for ws in archives { archived[ws.id] = ws.backlogResume }

        // A card can move back out of done/ while retaining its original closed stamp.
        let reopened = active.filter { item in
            guard let closed = item.closed else { return false }
            return (item.started ?? "") <= closed
        }
        var recorded = Set(entries.filter { $0.reason == .done }.compactMap { $0.file?.lastPathComponent })
        let recordedArchives = Set(entries.filter { $0.reason == .archived }.compactMap(\.workspace))
        let previousCount = entries.count
        for item in done + reopened where recorded.insert(item.id).inserted {
            entries.append(Entry(done: item, at: BacklogStore.parseStamp(item.closed)?.date))
        }
        // Old archives have no timestamp. Keep them below dated events.
        let tasks = active + done
        for ws in archives where !recordedArchives.contains(ws.id) {
            entries.append(Entry(ws, reason: .archived, at: nil, item: tasks.first { $0.workspace == ws.id },
                                 resume: archived[ws.id]))
        }

        let snapshots = entries
        resolve(&entries, tasks: tasks, archived: archived, directory: directory)
        // A provider lookup failure is transient; preserve the original thread
        // on disk so the next load can retry without using the default provider.
        for i in entries.indices {
            if i >= previousCount {
                (entries[i].resumeProblem == nil ? entries[i] : snapshots[i]).save(in: directory)
            } else if entries[i].resume != nil && entries[i].resume != snapshots[i].resume {
                entries[i].save(in: directory)
            }
        }
        return entries.sorted {
            ($0.closedAt ?? .distantPast, $0.number ?? 0) > ($1.closedAt ?? .distantPast, $1.number ?? 0)
        }
    }

    private func resolve(_ entries: inout [Entry], tasks: [BacklogItem], archived: [UUID: BacklogResume], directory: URL) {
        // Match by workspace across file moves, not just by task number: starting
        // a card again can assign it to an entirely different conversation.
        var byWorkspace: [UUID: BacklogItem] = [:]
        var byFile: [String: BacklogItem] = [:]
        for item in tasks {
            if let id = item.workspace { byWorkspace[id] = item }
            byFile[item.id] = item
        }
        var requests: [BacklogItem] = []
        var targets: [[Int]] = []
        var missing: [URL: Int] = [:]
        for i in entries.indices {
            let entry = entries[i]
            let task: BacklogItem?
            if let id = entry.workspace {
                task = byWorkspace[id]
            } else {
                task = entry.file.flatMap { byFile[$0.lastPathComponent] }.flatMap { $0.workspace == nil ? $0 : nil }
            }
            if let task {
                entries[i].file = task.url
                if entry.number == nil {
                    entries[i].number = task.number
                    entries[i].title = task.title
                }
            }
            guard entry.resumeProblem == nil else { continue }
            if let saved = entry.resume {
                // Provider lookup must still use the saved thread when the card has moved on.
                guard saved.agent == "codex", saved.provider == nil else { continue }
                requests.append(BacklogItem(url: entry.file ?? directory, title: entry.title, status: .done,
                                            workspace: entry.workspace, resume: saved))
            } else if let task {
                // Multiple closes of one task are one claim for legacy prompt matching.
                if let index = missing[task.url] {
                    targets[index].append(i)
                    continue
                }
                missing[task.url] = requests.count
                requests.append(task)
            } else { continue }
            targets.append([i])
        }
        for (indices, task) in zip(targets, recover(requests, archived: archived)) {
            for i in indices {
                entries[i].resume = task.resume
                entries[i].resumeProblem = task.resumeProblem
            }
        }
    }

    private struct Session {
        let resume: BacklogResume
        let started: Date
        let prompt: String
        var provider: String?
        var model: String?
    }

    private struct Launch {
        let start: Date
        let end: Date
        let prompt: String
        var reviewerPrompt: String?

        init?(_ item: BacklogItem) {
            let parent = item.url.deletingLastPathComponent()
            let directory = parent.lastPathComponent == "done" ? parent.deletingLastPathComponent() : parent
            let file = directory.appendingPathComponent("prompts")
                .appendingPathComponent(BacklogStart.promptFileName(for: item.url))
            let snapshot = try? String(contentsOf: file, encoding: .utf8)
            if let stamp = BacklogStore.parseStamp(item.started), stamp.hasTime {
                // `started` has minute precision. Allow the agent to cross a minute boundary.
                start = stamp.date
                end = start.addingTimeInterval(90)
            } else {
                // Returning a card to To Do clears started/workspace. The launch
                // prompt is written atomically just before the workspace opens.
                guard snapshot != nil, let written = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      let closed = BacklogStore.parseStamp(item.closed), closed.hasTime,
                      written < closed.date.addingTimeInterval(60) else { return nil }
                start = written.addingTimeInterval(-1)
                end = written.addingTimeInterval(30)
            }
            // A former pair task can be started again with a single agent.
            prompt = (snapshot ?? item.prompt).trimmingCharacters(in: .whitespacesAndNewlines)
            if item.isPair {
                let reviewer = PairStart.reviewerPromptFile(for: item, in: directory)
                reviewerPrompt = try? String(contentsOf: reviewer, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if prompt.isEmpty && reviewerPrompt == nil { return nil }
        }
    }

    func recover(_ items: [BacklogItem], archived: [UUID: BacklogResume] = [:]) -> [BacklogItem] {
        var result = items
        var launches: [Int: Launch] = [:]
        for i in result.indices {
            if result[i].resumeProblem != nil { continue }
            if let id = result[i].workspace, let saved = archived[id],
               result[i].resume == nil || (result[i].resume?.session == saved.session && result[i].resume?.agent == saved.agent) {
                result[i].resume = saved
            }
            if result[i].resume == nil, result[i].project != nil {
                launches[i] = Launch(result[i])
            }
        }
        guard !launches.isEmpty || result.contains(where: { $0.resume?.agent == "codex" && $0.resume?.provider == nil }) else {
            return result
        }
        let codex = codexSessions()
        if let earliest = launches.values.map(\.start).min() {
            let sessions = codex + claudeSessions(since: earliest)
            var candidates: [Int: BacklogResume] = [:]
            for (i, launch) in launches {
                let nearby = sessions.filter {
                    $0.resume.cwd == items[i].project && (launch.start..<launch.end).contains($0.started) && !$0.prompt.isEmpty
                }
                let reviewers = nearby.filter { $0.resume.agent == "claude" && $0.prompt == launch.reviewerPrompt }
                let matches = reviewers.isEmpty ? nearby.filter { $0.prompt == launch.prompt } : reviewers
                if matches.count == 1 { candidates[i] = matches[0].resume }
            }
            let claims = Dictionary(grouping: result.compactMap(\.resume) + candidates.values, by: \.session)
            for (i, resume) in candidates where claims[resume.session]?.count == 1 { result[i].resume = resume }
        }
        // The rollout records glint_task_<digest>, not the provider's display name.
        // Never substitute the user's current default or fetch credentials here.
        var bindings: [String: Result<TaskProviderBinding, Error>] = [:]
        for i in result.indices {
            guard let resume = result[i].resume, resume.agent == "codex", resume.provider == nil,
                  resume.codexHome == nil || resume.codexHome == codexHome.path,
                  let thread = codex.first(where: { $0.resume.session == resume.session }),
                  let name = thread.provider, name.hasPrefix("glint_task_") else { continue }
            let resolved = bindings[name] ?? Result { try providerBinding(name) }
            bindings[name] = resolved
            do {
                var binding = try resolved.get()
                binding.model = thread.model
                result[i].resume?.provider = binding
            } catch {
                result[i].resume = nil
                result[i].resumeProblem = error.localizedDescription
            }
        }
        return result
    }

    private func codexSessions() -> [Session] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: codexHome.path)) ?? []
        let versions = files.filter { $0.hasPrefix("state_") && $0.hasSuffix(".sqlite") }
            .compactMap { Int($0.dropFirst(6).dropLast(7)) }
        guard let version = versions.max() else { return [] }
        let file = codexHome.appendingPathComponent("state_\(version).sqlite")
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [] }
        let sql = """
        SELECT id, cwd, created_at, first_user_message, model_provider, model, rollout_path
        FROM threads WHERE source = 'cli' AND archived = 0
        """
        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK else { return [] }
        func text(_ column: Int32) -> String? { sqlite3_column_text(query, column).map { String(cString: $0) } }
        var sessions: [Session] = []
        while sqlite3_step(query) == SQLITE_ROW {
            guard let id = text(0), UUID(uuidString: id) != nil, let cwd = text(1),
                  let path = text(6), path.hasSuffix("-\(id).jsonl"), FileManager.default.fileExists(atPath: path) else { continue }
            let resume = BacklogResume(agent: "codex", session: id, cwd: cwd, flags: [BacklogStart.noDaemonFlag])
            sessions.append(Session(resume: resume, started: Date(timeIntervalSince1970: sqlite3_column_double(query, 2)),
                                    prompt: text(3)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                                    provider: text(4), model: text(5)))
        }
        return sessions
    }

    private func claudeSessions(since date: Date) -> [Session] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        func children(_ directory: URL) -> [URL] {
            (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys),
                                                         options: [.skipsHiddenFiles])) ?? []
        }
        let format = ISO8601DateFormatter()
        format.formatOptions.insert(.withFractionalSeconds)
        var sessions: [Session] = []
        for directory in children(claudeProjects) where directory.hasDirectoryPath {
            for file in children(directory) where file.pathExtension == "jsonl" {
                let id = file.deletingPathExtension().lastPathComponent
                guard UUID(uuidString: id) != nil, let info = try? file.resourceValues(forKeys: keys),
                      info.isRegularFile == true, info.isSymbolicLink == false,
                      (info.contentModificationDate ?? .distantPast) >= date,
                      let handle = try? FileHandle(forReadingFrom: file) else { continue }
                defer { try? handle.close() }
                // Only the first user message can be the launch prompt. Never search
                // tool output or load a whole multi-megabyte conversation.
                guard let data = try? handle.read(upToCount: 128 * 1024) else { continue }
                for line in data.split(separator: 10, maxSplits: 20) {
                    guard let row = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                          row["type"] as? String == "user", row["isMeta"] as? Bool != true else { continue }
                    guard row["isSidechain"] as? Bool != true, row["sessionId"] as? String == id,
                          let cwd = row["cwd"] as? String, let timestamp = row["timestamp"] as? String,
                          let started = format.date(from: timestamp), let message = row["message"] as? [String: Any] else { break }
                    let blocks = message["content"] as? [[String: Any]]
                    let prompt = message["content"] as? String ?? blocks?.compactMap { $0["text"] as? String }.joined(separator: "\n")
                    if let prompt {
                        sessions.append(Session(resume: BacklogResume(agent: "claude", session: id, cwd: cwd),
                                                started: started, prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines)))
                    }
                    break
                }
            }
        }
        return sessions
    }
}

extension Workspace {
    func historyPane(for resume: BacklogResume) -> PaneID? {
        panes.values.first {
            $0.lastAgent == resume.agent && $0.sessionIds[resume.agent] == resume.session
        }?.id
    }
}
