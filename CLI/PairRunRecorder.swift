import Foundation
import Darwin

final class PairRunRecorder {
    private var stream: PairRunStream
    private let log: FileHandle
    private let statusFile: URL
    private var sessionFile: URL?

    init(round: Int, pid: Int32, log: FileHandle, statusFile: URL, sessionFile: URL?) {
        self.log = log
        self.statusFile = statusFile
        self.sessionFile = sessionFile
        stream = PairRunStream(round: round, pid: pid, now: Date())
        stream.status.write(to: statusFile)
    }

    private func append(_ line: String) {
        try? log.write(contentsOf: Data((line + "\n").utf8))
    }

    private func saveSession() {
        if let file = sessionFile, let id = stream.threadID {
            try? Data(id.utf8).write(to: file, options: .atomic)
            sessionFile = nil
        }
    }

    func drain(_ pipe: FileHandle) {
        var fd = pollfd(fd: pipe.fileDescriptor, events: Int16(POLLIN), revents: 0)
        var lastWrite = Date.distantPast
        var dirty = false
        while true {
            // Wake even when Codex is completely silent. Coalesce bursts into
            // at most four writes per second without delaying the pipe reader.
            let ready = poll(&fd, 1, dirty ? 250 : 1000)
            if ready < 0 && errno == EINTR { continue }
            if ready < 0 { break }
            let now = Date()
            if ready > 0 {
                let bytes = pipe.availableData
                if bytes.isEmpty { break }
                autoreleasepool { stream.receive(bytes, at: now, log: append) }
                saveSession()
                dirty = true
            }
            if now.timeIntervalSince(lastWrite) >= (dirty ? 0.25 : 5) {
                stream.status.heartbeatAt = now
                stream.status.write(to: statusFile)
                lastWrite = now
                dirty = false
            }
        }
    }

    func finish(code: Int32, signalled: Bool) {
        stream.finish(code: code, signalled: signalled, at: Date(), log: append)
        saveSession()
        stream.status.write(to: statusFile)
    }
}
