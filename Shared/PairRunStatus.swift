import Foundation

/// The CLI owns this snapshot. Only the small, displayable part of a run belongs here.
struct PairRunStatus: Codable {
    enum Phase: String, Codable { case waiting, processing, runningCommand, completed, failed, interrupted }
    enum State: Equatable {
        case waiting, processing, runningCommand, quiet, stalled, heartbeatLost, completed, failed, interrupted
    }
    struct Command: Codable {
        let id: String
        let text: String
        let startedAt: Date
    }
    struct Progress: Codable {
        enum Kind: String, Codable { case message, reasoning, command, commandFailed, warning, file, tool, plan }
        let at: Date
        let kind: Kind
        let text: String
    }

    var phase: Phase = .waiting
    var round = 0
    var pid: Int32?
    var startedAt: Date?
    var heartbeatAt: Date?
    var lastEventAt: Date?
    var commands: [Command] = []
    var progress: [Progress] = []
    var error: String?
    var endedAt: Date?
    var exitCode: Int32?
    var endReason: String?

    func state(at now: Date, isAlive: (Int32) -> Bool) -> State {
        switch phase {
        case .waiting: return .waiting
        case .completed: return .completed
        case .failed: return .failed
        case .interrupted: return .interrupted
        case .processing, .runningCommand: break
        }
        if let pid, let heartbeatAt, now.timeIntervalSince(heartbeatAt) > 15 {
            return isAlive(pid) ? .heartbeatLost : .interrupted
        }
        // Oldest unfinished command wins, even if a parallel command just finished.
        if let command = commands.first {
            let elapsed = now.timeIntervalSince(command.startedAt)
            if elapsed > 1800 { return .stalled }
            return elapsed > 900 ? .quiet : .runningCommand
        }
        let elapsed = now.timeIntervalSince(lastEventAt ?? startedAt ?? now)
        if elapsed > 300 { return .stalled }
        return elapsed > 120 ? .quiet : .processing
    }

    func write(to url: URL) {
        try? JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    static func summary(_ text: String) -> String {
        let prefix = text.utf8.prefix(512)
        let short = String(decoding: prefix, as: UTF8.self).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if prefix.endIndex == text.utf8.endIndex { return short }
        return String(short.dropLast()) + "…"
    }

    mutating func record(_ kind: Progress.Kind, _ text: String, at now: Date) {
        let short = Self.summary(text)
        guard !short.isEmpty else { return }
        progress.append(Progress(at: now, kind: kind, text: short))
        if progress.count > 16 { progress.removeFirst() }
    }
}
