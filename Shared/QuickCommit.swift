import Foundation
import Darwin

/// One-click commit shared by the app and the bundled CLI. Everything here is
/// pure or process-level so it can be exercised from GlintTests without the UI.
enum QuickCommitMode: String, Codable, CaseIterable {
    case commit, push
}

struct QuickCommitGroup: Codable, Equatable, Identifiable {
    var name: String
    var files: [String]
    var id: String { name }
}

enum QuickCommitStatus: String, Codable {
    case ok, skip, failed
}

struct QuickCommitResult: Codable, Equatable {
    var status: QuickCommitStatus
    var hash: String?
    var title: String?
    var detail: String
    var provider: String
    var model: String
    var elapsedMs: Int
    var pushed: Bool = false
}

enum QuickCommitError: LocalizedError {
    case repository(String)
    case process(String)

    var errorDescription: String? {
        switch self {
        case .repository(let message): return message
        case .process(let message): return message
        }
    }
}

/// A process runner that never deadlocks on large stdout: output goes to
/// temporary files, stdin comes from a temporary file, and an optional timeout
/// kills the whole process group.
struct QuickCommitProcessResult {
    var terminationStatus: Int32
    var stdout: Data
    var stderr: Data
    var timedOut: Bool
}

final class QuickCommitRun: @unchecked Sendable {
    @TaskLocal static var current: QuickCommitRun?
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    func launch(_ child: Process) throws {
        try lock.withLock {
            guard !cancelled else { throw CancellationError() }
            try child.run()
            process = child
        }
    }

    func finish() {
        lock.withLock { process = nil }
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            if let process, process.isRunning { Self.stopTree(process.processIdentifier) }
        }
    }

    private static func stopTree(_ pid: pid_t) {
        guard pid > 1, kill(pid, SIGSTOP) == 0 else { return }
        var children = [pid_t](repeating: 0, count: 256)
        let count = children.withUnsafeMutableBytes {
            proc_listchildpids(pid, $0.baseAddress, Int32($0.count))
        }
        if count > 0 {
            for child in children.prefix(Int(count)) { stopTree(child) }
        }
        kill(pid, SIGKILL)
    }
}

enum QuickCommitProcess {
    static let attemptSeconds = 45

    static func run(executable: String, arguments: [String], cwd: String?,
                    environment: [String: String]? = nil, stdin: String? = nil,
                    timeout: TimeInterval? = nil, redacting secret: String? = nil) throws -> QuickCommitProcessResult {
        var streams: [UnsafeMutablePointer<FILE>] = []
        defer { for stream in streams { fclose(stream) } }
        func temporaryHandle() throws -> FileHandle {
            guard let stream = tmpfile() else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            streams.append(stream)
            return FileHandle(fileDescriptor: fileno(stream), closeOnDealloc: false)
        }
        let stdoutHandle = try temporaryHandle()
        let stderrHandle = try temporaryHandle()
        let stdinHandle = try temporaryHandle()
        if let stdin {
            try stdinHandle.write(contentsOf: Data(stdin.utf8))
            try stdinHandle.seek(toOffset: 0)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        if let environment { process.environment = environment }
        process.standardOutput = stdoutHandle
        process.standardError = stderrHandle
        process.standardInput = stdinHandle

        let run = QuickCommitRun.current ?? QuickCommitRun()
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try run.launch(process)
        defer { run.finish() }
        let timedOut = done.wait(timeout: timeout.map { .now() + $0 } ?? .distantFuture) == .timedOut
        if timedOut {
            run.cancel()
            process.waitUntilExit()
        }

        func read(_ handle: FileHandle) throws -> Data {
            try handle.seek(toOffset: 0)
            let data = try handle.readToEnd() ?? Data()
            guard let secret, !secret.isEmpty else { return data }
            return Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: secret, with: "***").utf8)
        }
        return try QuickCommitProcessResult(terminationStatus: process.terminationStatus,
                                            stdout: read(stdoutHandle), stderr: read(stderrHandle), timedOut: timedOut)
    }
}

enum QuickCommitShell {
    static let gitPath = "/usr/bin/git"
    static let emptyTree = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"

    struct Output {
        var code: Int32
        var stdout: String
        var stderr: String
    }

    /// Never prompt for credentials or open an editor from a background helper.
    static var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_OPTIONAL_LOCKS"] = "0"
        return env
    }

    static func git(_ arguments: [String], cwd: String) throws -> Output {
        // quotepath=false keeps non-ASCII paths readable in the prompt and the -z parser.
        let result = try QuickCommitProcess.run(executable: gitPath, arguments: ["-c", "core.quotepath=false"] + arguments,
                                                cwd: cwd, environment: environment)
        return Output(code: result.terminationStatus,
                      stdout: String(decoding: result.stdout, as: UTF8.self),
                      stderr: String(decoding: result.stderr, as: UTF8.self))
    }

    static func repoRoot(at path: String) throws -> String {
        let expanded = (path as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw QuickCommitError.repository("Cannot open \(expanded)")
        }
        let output = try git(["rev-parse", "--show-toplevel"], cwd: expanded)
        let root = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard output.code == 0, !root.isEmpty else {
            throw QuickCommitError.repository("Not a git repository: \(expanded)")
        }
        return URL(fileURLWithPath: root).resolvingSymlinksInPath().path
    }

    /// Changed paths relative to the repository root, including untracked
    /// files. Read-only: this never stages anything.
    static func changedFiles(root: String) throws -> [String] {
        let output = try git(["status", "--porcelain=v1", "-z", "--untracked-files=all"], cwd: root)
        guard output.code == 0 else {
            throw QuickCommitError.repository(output.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        var tokens = output.stdout.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        if tokens.last == "" { tokens.removeLast() }
        var files: [String] = []
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            index += 1
            guard token.count >= 4 else { continue }
            let status = token.prefix(2)
            let path = String(token.dropFirst(3))
            files.append(path)
            if status.contains("R") || status.contains("C"), index < tokens.count {
                // -z puts the original path in the next field. The new path is
                // the one that matters for commit grouping.
                index += 1
            }
        }
        return files
    }

    static func untrackedFiles(root: String) throws -> [String] {
        let output = try git(["status", "--porcelain=v1", "-z", "--untracked-files=all"], cwd: root)
        guard output.code == 0 else { return [] }
        var tokens = output.stdout.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        if tokens.last == "" { tokens.removeLast() }
        var files: [String] = []
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            index += 1
            guard token.count >= 4 else { continue }
            let status = token.prefix(2)
            if status == "??" { files.append(String(token.dropFirst(3))) }
            if status.contains("R") || status.contains("C"), index < tokens.count { index += 1 }
        }
        return files
    }

    static func headTree(root: String) -> String {
        guard let output = try? git(["rev-parse", "--verify", "HEAD"], cwd: root),
              output.code == 0 else { return emptyTree }
        return output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum QuickCommitGather {
    static let diffLimit = 60_000

    /// Mirrors /tmp/gce/bin/gather.sh, except it never touches the index:
    /// tracked changes come from `git diff HEAD`, untracked files from
    /// `git diff --no-index -- /dev/null <file>`.
    static func status(repoRoot: String) throws -> String {
        let branch = (try? QuickCommitShell.git(["branch", "--show-current"], cwd: repoRoot).stdout
            .trimmingCharacters(in: .whitespacesAndNewlines)) ?? ""
        let upstreamOutput = try? QuickCommitShell.git(["rev-parse", "--abbrev-ref", "@{u}"], cwd: repoRoot)
        let upstream = (upstreamOutput?.code == 0 ? upstreamOutput?.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : "无") ?? "无"
        let countsOutput = try? QuickCommitShell.git(["rev-list", "--left-right", "--count", "@{u}...HEAD"], cwd: repoRoot)
        let counts: String
        if let countsOutput, countsOutput.code == 0 {
            let parts = countsOutput.stdout.split(whereSeparator: \.isWhitespace)
            if parts.count == 2 { counts = "落后\(parts[0]) 领先\(parts[1])" }
            else { counts = "" }
        } else { counts = "" }
        let log = (try? QuickCommitShell.git(["log", "-5", "--format=%s"], cwd: repoRoot).stdout) ?? ""
        let shortStatus = (try? QuickCommitShell.git(["status", "--short"], cwd: repoRoot).stdout
            .trimmingCharacters(in: .newlines)) ?? ""

        var text = "分支：\(branch)  上游：\(upstream)  领先/落后：\(counts)\n"
        text += "最近提交（参考风格）：\n\(log)\n"
        text += "## git status\n"
        if shortStatus.isEmpty {
            text += "（工作区干净，没有任何未提交改动）\n"
            return text
        }
        text += shortStatus + "\n"

        let tree = QuickCommitShell.headTree(root: repoRoot)
        let stat = (try? QuickCommitShell.git(["diff", "--stat", tree], cwd: repoRoot).stdout) ?? ""
        let untracked = (try? QuickCommitShell.untrackedFiles(root: repoRoot)) ?? []
        var statText = stat.trimmingCharacters(in: .newlines)
        for path in untracked {
            let url = URL(fileURLWithPath: repoRoot).appendingPathComponent(path)
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
            if statText.isEmpty { statText += " \(path) | \(size) bytes" }
            else { statText += "\n \(path) | \(size) bytes" }
        }
        if !statText.isEmpty {
            text += "\n## diff stat\n\(statText)\n"
        }

        text += "\n## diff\n"
        var diff = ""
        var truncated = false
        let tracked = (try? QuickCommitShell.git(["diff", tree], cwd: repoRoot).stdout) ?? ""
        appendCapped(&diff, tracked, truncated: &truncated)

        var remaining = diffLimit - diff.utf8.count
        for path in untracked where remaining > 0 {
            let url = URL(fileURLWithPath: repoRoot).appendingPathComponent(path)
            let fileData = (try? Data(contentsOf: url, options: [.mappedIfSafe])) ?? Data()
            if fileData.isEmpty {
                appendCapped(&diff, "\n--- 未跟踪文件 \(path)（空文件）---\n", truncated: &truncated)
                remaining = diffLimit - diff.utf8.count
                continue
            }
            let probe = fileData.prefix(8192)
            let binary = probe.contains(0) || fileData.count > 2_000_000
            if binary {
                appendCapped(&diff, "\n--- 未跟踪文件 \(path)（二进制，\(fileData.count) 字节）---\n", truncated: &truncated)
            } else {
                let output = try? QuickCommitShell.git(["diff", "--no-index", "--", "/dev/null", path], cwd: repoRoot)
                let body = output?.stdout ?? ""
                appendCapped(&diff, "\n--- 未跟踪文件 \(path) ---\n" + body, truncated: &truncated)
            }
            remaining = diffLimit - diff.utf8.count
        }
        text += diff
        if truncated || diff.utf8.count >= diffLimit {
            text += "\n（diff 已截断，只显示前 \(diffLimit) 字节）\n"
        }
        return text
    }

    private static func appendCapped(_ buffer: inout String, _ text: String, truncated: inout Bool) {
        guard !text.isEmpty else { return }
        let remaining = diffLimit - buffer.utf8.count
        guard remaining > 0 else { truncated = true; return }
        let data = Data(text.utf8)
        if data.count <= remaining {
            buffer += text
        } else {
            let prefix = data.prefix(remaining)
            buffer += String(decoding: prefix, as: UTF8.self)
            truncated = true
        }
    }
}

enum QuickCommitPrompt {
    /// Project copy of .claude/skills/protocol-dev/references/commit-guide.md.
    /// Used when the repository being committed does not carry the guide.
    static let embeddedCommitGuide = """
# 提交范围与格式

## 看实际改动

- 用 `git status --short`、`git diff` 和 `git diff --cached` 核对工作区与暂存区，另读相关未跟踪文件。只要提交信息时，不改暂存区。
- 只暂存本任务的文件或差异块。保留他人的工作区和暂存状态；已有无关暂存且无法安全隔离、归属不明或发现疑似凭据、意外大文件时，停下说明。
- 提交前核对最终暂存 diff，按实际交付内容写信息，不写中间尝试或未经验证的效果。

## 格式

`<type>(<scope>): <emoji> <主题>`，英文 type 和可选 scope，简体中文主题。改动较多时空一行，按功能分组写正文。

`feat` ✨ · `fix` 🐛 · `docs` 📝 · `style` 💄 · `refactor` ♻️ · `perf` ⚡️ · `test` ✅ · `chore` 🔧 · `revert` ⏪

合并用 `chore: 🔀 合并 <源分支> 到 <目标分支>，<概括合并内容>`。
"""

    static func commitGuide(repoRoot: String) -> String {
        let url = URL(fileURLWithPath: repoRoot)
            .appendingPathComponent(".claude/skills/protocol-dev/references/commit-guide.md")
        if let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty {
            return text
        }
        return embeddedCommitGuide
    }

    static func make(mode: QuickCommitMode, repoRoot: String, status: String,
                     groups: [QuickCommitGroup], guide: String) -> String {
        let task = mode == .push ? "提交当前改动，然后推送到远程" : "提交当前改动（不推送）"
        var text = """
        你是一个只负责 git 提交的助手。工作目录：\(repoRoot)
        任务：\(task)

        规则：
        - 当前目录就是仓库，命令里不用 cd。直接执行，不要解释，不要反复确认。下面已给出现状，除非必须，不要再跑查看类命令。
        - 提交信息严格按下面的提交规范；主题一句话说清用户能感知的变化，改动多时空一行按功能写正文（每行「- 」开头）。
        """
        if groups.isEmpty {
            text += "\n- 用 git add -A 暂存全部改动后提交。用 git commit -F - 配合 heredoc 写多行信息。"
            text += "\n- 发现疑似密钥/凭据文件或超大二进制被新加入时，不要提交，直接说明原因。所有改动合成一个提交，不要拆分。"
        } else {
            text += "\n- 这个仓库同时被下面几个工作区在改。按工作区分开提交，每个工作区一个提交（各自 git add 对应文件后 commit），归属不明的文件按内容判断放进最相关的一组；同一工作区的改动不要再拆。"
            text += "\n- 每组提交前只暂存该组文件，不要用 git add -A 一次性暂存全部改动；用 git commit -F - 配合 heredoc 写多行信息。"
            text += "\n- 发现疑似密钥/凭据文件或超大二进制被新加入时，不要提交，直接说明原因。"
        }
        text += """

        - 没有可提交的改动时不要造提交；若是「提交并推送」且本地有未推送提交，只做推送。
        - 推送用 git push（没有上游时用 git push -u origin 当前分支）。推送被拒（如远程有新提交）时停下说明，不要强推、不要 rebase。
        - 最后一行输出结果：成功写「OK <短哈希> <标题>」及是否已推送；未执行写「SKIP <原因>」。

        ## 提交规范
        \(guide)

        ## 现状
        \(status)
        """
        if !groups.isEmpty {
            text += "\n## 工作区分组\n"
            for group in groups {
                let files = group.files.isEmpty ? "（会话记录里没有线索，按内容判断）" : group.files.joined(separator: ", ")
                text += "- 工作区「\(group.name)」：可能改了 \(files)\n"
            }
        }
        return text
    }
}

enum QuickCommitResultParser {
    static func parse(output: QuickCommitProcessResult, provider: String, model: String,
                      elapsedMs: Int) -> QuickCommitResult {
        let stdout = String(decoding: output.stdout, as: UTF8.self)
        let stderr = String(decoding: output.stderr, as: UTF8.self)
        var resultText = ""
        var isError = false
        if let data = stdout.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            resultText = object["result"] as? String ?? ""
            isError = object["is_error"] as? Bool ?? false
        }
        let detail = resultText.isEmpty ? stderr.trimmingCharacters(in: .whitespacesAndNewlines) : resultText
        if output.timedOut {
            let seconds = QuickCommitProcess.attemptSeconds
            return QuickCommitResult(status: .failed, detail: "Timeout after \(seconds) seconds. / 超过 \(seconds) 秒未完成。",
                                     provider: provider, model: model, elapsedMs: elapsedMs)
        }
        if output.terminationStatus != 0 || isError {
            return QuickCommitResult(status: .failed, detail: detail, provider: provider,
                                     model: model, elapsedMs: elapsedMs)
        }
        let lines = resultText.split(whereSeparator: \.isNewline).map(String.init)
        // Models sometimes add a remark after the verdict; the last OK/SKIP line wins.
        let verdict = lines.last { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return t.hasPrefix("OK ") || t.hasPrefix("SKIP ")
        }
        guard let last = verdict else {
            return QuickCommitResult(status: .failed, detail: detail, provider: provider,
                                     model: model, elapsedMs: elapsedMs)
        }
        let trimmed = last.trimmingCharacters(in: .whitespaces)
        if let rest = trimmed.dropPrefix("OK ") {
            let parts = rest.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard let hash = parts.first, !hash.isEmpty else {
                return QuickCommitResult(status: .failed, detail: detail, provider: provider,
                                         model: model, elapsedMs: elapsedMs)
            }
            var title = parts.count > 1 ? String(parts[1]) : ""
            let lower = title.lowercased()
            let pushed = lower.contains("已推送") || (lower.contains("pushed") && !lower.contains("not pushed"))
            // Drop the trailing push note the prompt asks for: 「（已推送）」「，未推送」「— 已推送到 origin/x」…
            if let range = title.range(of: #"\s*[，,;；—–-]*\s*[（(]?\s*(已推送|未推送|没有推送|尚未推送|not pushed|pushed)[^（）()]{0,40}[）)]?\s*$"#,
                                       options: [.regularExpression, .caseInsensitive]) {
                title.removeSubrange(range)
            }
            return QuickCommitResult(status: .ok, hash: String(hash), title: title, detail: detail,
                                     provider: provider, model: model, elapsedMs: elapsedMs, pushed: pushed)
        }
        if let rest = trimmed.dropPrefix("SKIP ") {
            return QuickCommitResult(status: .skip, detail: String(rest).isEmpty ? detail : String(rest),
                                     provider: provider, model: model, elapsedMs: elapsedMs)
        }
        return QuickCommitResult(status: .failed, detail: detail, provider: provider,
                                 model: model, elapsedMs: elapsedMs)
    }
}

private extension String {
    func dropPrefix(_ prefix: String) -> String? {
        guard hasPrefix(prefix) else { return nil }
        return String(dropFirst(prefix.count))
    }
}

enum QuickCommitSettingsJSON {
    static let deny = [
        "Bash(git reset:*)", "Bash(git push --force:*)", "Bash(git push -f:*)",
        "Bash(git push --force-with-lease:*)", "Bash(git clean:*)", "Bash(git checkout:*)",
        "Bash(git restore:*)", "Bash(git rebase:*)", "Bash(git stash:*)",
        "Bash(git branch -D:*)", "Bash(git filter-branch:*)", "Bash(rm:*)", "Bash(trash:*)",
        "Bash(git commit --amend:*)",
    ]

    /// `extra` carries the provider env/apiKeyHelper. Credentials never enter
    /// this JSON: apiKeyHelper points at the CLI, which keeps them on a pipe.
    static func make(extra: [String: Any]? = nil) throws -> String {
        var object: [String: Any] = ["permissions": ["deny": deny]]
        if let extra {
            for (key, value) in extra { object[key] = value }
        }
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }
}

enum QuickCommitClues {
    static let tailLimit = 8 * 1024 * 1024

    static func claudeTranscripts(sessionID: String, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                  projectsDirectory: URL? = nil) -> [URL] {
        let projects = projectsDirectory ?? home.appendingPathComponent(".claude/projects")
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: projects, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return []
        }
        return entries.compactMap { directory -> URL? in
            guard (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
            let file = directory.appendingPathComponent("\(sessionID).jsonl")
            return FileManager.default.fileExists(atPath: file.path) ? file : nil
        }
    }

    static func codexTranscripts(sessionID: String, home: URL, now: Date = Date()) -> [URL] {
        let sessions = home.appendingPathComponent("sessions")
        guard let enumerator = FileManager.default.enumerator(
            at: sessions, includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]) else { return [] }
        let cutoff = now.addingTimeInterval(-30 * 24 * 60 * 60)
        var found: [(Date, URL)] = []
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            guard name.hasPrefix("rollout-"), name.hasSuffix(".jsonl"), name.contains(sessionID) else { continue }
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            guard date >= cutoff else { continue }
            found.append((date, url))
        }
        return found.sorted { $0.0 > $1.0 }.map(\.1)
    }

    static func readTail(_ url: URL, limit: Int = tailLimit) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > UInt64(limit) ? size - UInt64(limit) : 0
        try? handle.seek(toOffset: start)
        let data = (try? handle.readToEnd()) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    static func filesMentioned(changedFiles: [String], transcripts: [URL]) -> [String] {
        guard !changedFiles.isEmpty, !transcripts.isEmpty else { return [] }
        var hit = Set<String>()
        for transcript in transcripts {
            let tail = readTail(transcript)
            for file in changedFiles where !hit.contains(file) {
                if tail.contains(file) { hit.insert(file) }
            }
            if hit.count == changedFiles.count { break }
        }
        return changedFiles.filter { hit.contains($0) }
    }
}
