import Foundation

/// Keep framing at the byte level: a pipe read can split even one UTF-8 scalar.
struct PairRunStream {
    var status: PairRunStatus
    private(set) var threadID: String?
    private var pending = Data()
    private var turnFailed = false

    init(round: Int, pid: Int32, now: Date) {
        status = PairRunStatus(phase: .processing, round: round, pid: pid, startedAt: now, heartbeatAt: now)
    }

    mutating func receive(_ bytes: Data, at now: Date, log: (String) -> Void) {
        var start = bytes.startIndex
        for i in bytes.indices where bytes[i] == 10 {
            pending.append(bytes[start..<i])
            log(render(pending, at: now))
            pending.removeAll(keepingCapacity: true)
            start = i + 1
        }
        pending.append(bytes[start...])
    }

    mutating func finish(code: Int32, signalled: Bool, at now: Date, log: (String) -> Void) {
        if !pending.isEmpty { log(render(pending, at: now)) }
        status.endedAt = now
        status.exitCode = code
        status.endReason = signalled ? "signal" : (turnFailed ? "turn.failed" : "exit")
        status.phase = signalled ? .interrupted : (code != 0 || turnFailed ? .failed : .completed)
        status.commands = []
        if status.phase == .completed { status.error = nil }
    }

    private mutating func render(_ line: Data, at now: Date) -> String {
        func raw() -> String { String(decoding: line, as: UTF8.self) }
        guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = event["type"] as? String else { return raw() }
        status.lastEventAt = now
        switch type {
        case "thread.started":
            guard let id = event["thread_id"] as? String, UUID(uuidString: id) != nil else { return raw() }
            threadID = id
            return "session id: \(id)"
        case "turn.started": return "▶ turn.started"
        case "turn.completed":
            let usage = event["usage"] as? [String: Any] ?? [:]
            return "✓ turn.completed  " + Self.details(usage)
        case "turn.failed", "error":
            let error = event["error"] as? [String: Any] ?? event
            if type == "turn.failed" { turnFailed = true }
            guard let message = error["message"] as? String else { return raw() }
            status.error = PairRunStatus.summary(message)
            status.record(.warning, message, at: now)
            return "✗ \(type): \(message)"
        case "item.started", "item.updated", "item.completed": break
        default: return raw()
        }
        guard let item = event["item"] as? [String: Any], let kind = item["type"] as? String,
              let id = item["id"] as? String else { return raw() }
        let done = type == "item.completed"
        let marker = done ? "·" : "▶"
        switch kind {
        case "command_execution":
            guard let command = item["command"] as? String else { return raw() }
            let output = item["aggregated_output"] as? String ?? ""
            let code = item["exit_code"] as? Int
            let result = item["status"] as? String ?? ""
            let failed = (code ?? 0) != 0 || result == "failed" || result == "declined"
            let key = String(id.prefix(128))
            // Keep the entire shell invocation in the log, but not a multi-line
            // script (or here-document) in the panel.
            let firstLine = command.prefix { !$0.isNewline }
            let summary = firstLine.endIndex == command.endIndex ? command : String(firstLine) + " …"
            if done {
                status.commands.removeAll { $0.id == key }
                status.record(failed ? .commandFailed : .command, summary, at: now)
            } else if !status.commands.contains(where: { $0.id == key }) {
                status.commands.append(.init(id: key, text: PairRunStatus.summary(summary), startedAt: now))
            }
            status.phase = status.commands.isEmpty ? .processing : .runningCommand
            let label = done ? (failed ? "✗" : "✓") : marker
            let exit = code.map { " · exit \($0)" } ?? ""
            return "\(label) [\(id) · \(result)\(exit)] $ \(command)" + (output.isEmpty ? "" : "\n" + output)
        case "agent_message", "reasoning", "error":
            guard let text = (item["text"] ?? item["message"]) as? String else { return raw() }
            let progress: PairRunStatus.Progress.Kind = kind == "error" ? .warning : (kind == "reasoning" ? .reasoning : .message)
            status.record(progress, text, at: now)
            let name = item["phase"] as? String ?? kind
            return "\(marker) \(name): \(text)"
        case "file_change":
            guard let changes = item["changes"] as? [[String: Any]] else { return raw() }
            let paths = changes.compactMap { change -> String? in
                guard let path = change["path"] as? String else { return nil }
                return (change["kind"] as? String ?? "") + " " + path
            }
            guard paths.count == changes.count else { return raw() }
            if done { status.record(.file, paths.joined(separator: ", "), at: now) }
            return "\(marker) \(kind) · \(item["status"] as? String ?? "")\n" + paths.joined(separator: "\n")
        case "mcp_tool_call", "web_search", "collab_tool_call", "todo_list":
            if kind == "todo_list" {
                guard let steps = item["items"] as? [[String: Any]] else { return raw() }
                let next = steps.first { $0["completed"] as? Bool == false }
                if let title = next?["text"] as? String { status.record(.plan, title, at: now) }
            } else {
                let title = item["tool"] as? String ?? item["query"] as? String ?? kind
                status.record(.tool, title, at: now)
            }
            return "\(marker) \(type) · \(kind)\n" + Self.details(item.filter { $0.key != "type" })
        default: return raw()
        }
    }

    private static func details(_ values: [String: Any]) -> String {
        values.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "  ·  ")
    }
}
