import Foundation
import SQLite3

/// Read-only recovery for tasks finished before History saved a complete resume.
/// Called on the History loader's background queue, never during agent hooks.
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
            let directory = item.url.deletingLastPathComponent().deletingLastPathComponent()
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
               result[i].resume == nil || result[i].resume?.session == saved.session {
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
