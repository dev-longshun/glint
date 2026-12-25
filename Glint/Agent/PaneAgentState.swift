import Foundation
import Darwin

/// OSC 7501 belongs to the interactive CLI, even if hooks run in a shared server.
enum AgentProgramStatus: String {
    case idle, working, permission, question, auth, done, error, clear

    var hook: String {
        switch self {
        case .idle, .clear: return "SessionStart"
        case .working: return "UserPromptSubmit"
        case .permission: return "PermissionRequest"
        case .question, .auth: return "NeedsReply"
        case .done: return "Stop"
        case .error: return "StopFailure"
        }
    }

    func acceptsHook(_ hook: String) -> Bool {
        self == .working && ["PreToolUse", "PostToolUse", "PreCompact", "PreInvocation"].contains(hook)
    }
}

/// Both CLIs use OSC 7501. A PTY read can split the frame at any byte.
final class AgentProgramStatusStream {
    private static let header = Array("\u{1B}]7501;state=".utf8)
    private var pending: [UInt8] = []

    func consume(_ bytes: UnsafeBufferPointer<UInt8>, emit: (PaneAgentKind?, AgentProgramStatus) -> Void) {
        guard let base = bytes.baseAddress else { return }
        let header = Self.header
        var offset = 0
        while offset < bytes.count {
            if pending.isEmpty {
                let start = base.advanced(by: offset)
                guard let escape = memchr(start, 0x1B, bytes.count - offset) else { return }
                offset += UnsafeRawPointer(start).distance(to: UnsafeRawPointer(escape))
            }
            let byte = bytes[offset]
            offset += 1
            if pending.count < header.count {
                if byte == header[pending.count] {
                    pending.append(byte)
                } else {
                    restart(at: byte)
                }
                continue
            }
            if (byte == 0x07 && pending.last != 0x1B) || (byte == 0x5C && pending.last == 0x1B) {
                if byte == 0x5C { pending.removeLast() }
                decode(pending.dropFirst(header.count), emit: emit)
                pending.removeAll(keepingCapacity: true)
            } else if pending.last == 0x1B || pending.count >= 4096 {
                let startsNewOSC = pending.last == 0x1B && byte == 0x5D
                restart(at: byte)
                if startsNewOSC { pending = [0x1B, 0x5D] }
            } else {
                pending.append(byte)
            }
        }
    }

    // agy puts kind before app and may append base64 msg/title fields.
    // Never decode those fields into pane details or notifications.
    private func decode(_ payload: ArraySlice<UInt8>, emit: (PaneAgentKind?, AgentProgramStatus) -> Void) {
        let fields = payload.split(separator: 0x3A, omittingEmptySubsequences: false)
        guard let first = fields.first else { return }
        let state = String(decoding: first, as: UTF8.self)
        if state == "clear", fields.count == 1 {
            emit(nil, .clear)
            return
        }
        var agent: PaneAgentKind?
        var reason: String?
        for field in fields.dropFirst() {
            if field.starts(with: "app=".utf8) {
                guard agent == nil else { return }
                switch String(decoding: field.dropFirst(4), as: UTF8.self) {
                case "codex": agent = .codex
                case "antigravity": agent = .agy
                default: return
                }
            } else if field.starts(with: "kind=".utf8) {
                guard reason == nil else { return }
                reason = String(decoding: field.dropFirst(5), as: UTF8.self)
            }
        }
        guard let agent else { return }
        switch state {
        case "blocked":
            switch reason {
            case "permission": emit(agent, .permission)
            case "auth": emit(agent, .auth)
            case "question": emit(agent, .question)
            default: if agent == .agy { emit(agent, .question) }
            }
        case "idle", "working", "done", "error", "clear":
            if let status = AgentProgramStatus(rawValue: state) { emit(agent, status) }
        default: break
        }
    }

    private func restart(at byte: UInt8) {
        pending.removeAll(keepingCapacity: true)
        if byte == 0x1B { pending.append(byte) }
    }
}

/// Codex's TUI can put the current thread ID in the terminal title, including
/// when the TUI sends its work to a shared app server. The server's hooks
/// carry the full UUID. Some CLI versions truncate its display to 32 chars.
struct CodexTerminalThread: Equatable {
    static let titleOption = #"-c 'tui.terminal_title=["thread-id"]'"#

    private let prefix: String

    init?(title: String) {
        let normalized = title.lowercased()
        if UUID(uuidString: normalized) != nil {
            prefix = normalized
        } else if normalized.hasSuffix("..."), normalized.utf8.count == 32 {
            let abbreviated = String(normalized.dropLast(3))
            guard UUID(uuidString: abbreviated + "0000000") != nil else { return nil }
            prefix = abbreviated
        } else {
            return nil
        }
    }

    var fullID: String? { prefix.count == 36 ? prefix : nil }

    func matches(_ sessionID: String) -> Bool {
        UUID(uuidString: sessionID) != nil && sessionID.lowercased().hasPrefix(prefix)
    }

    static func snapshotSessionID(pane: String, home: URL) -> String? {
        let directory = home.appendingPathComponent("shell_snapshots")
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)),
              files.count <= 512 else { return nil }
        let marker = Data("export GLINT_PANE_ID=\(pane)\n".utf8)
        var match: UUID?
        var remainingBytes = 32 * 1024 * 1024
        for file in files where file.pathExtension == "sh" {
            let parts = file.lastPathComponent.split(separator: ".")
            guard parts.count == 3, let uuid = UUID(uuidString: String(parts[0])), UInt64(parts[1]) != nil else { continue }
            guard let info = try? file.resourceValues(forKeys: keys), info.isRegularFile == true,
                  info.isSymbolicLink == false, let size = info.fileSize, size <= remainingBytes,
                  let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
            remainingBytes -= size
            guard let start = data.range(of: marker)?.lowerBound, start == 0 || data[start - 1] == 10 else { continue }
            if let match, match != uuid { return nil }
            match = uuid
        }
        return match?.uuidString.lowercased()
    }
}

/// Which CLI agent the pane is running.
enum PaneAgentKind: String, Codable {
    case claude
    case codex
    case opencode
    case devin
    case omp
    case grok
    case pi
    case agy

    /// Human-facing label for the per-pane summary popover.
    var displayName: String {
        switch self {
        case .claude:   return "Claude"
        case .codex:    return "Codex"
        case .opencode: return "OpenCode"
        case .devin:    return "Devin"
        case .omp:      return "OMP"
        case .grok:     return "Grok"
        case .pi:       return "Pi"
        case .agy:      return "Antigravity"
        }
    }

    /// Single source of truth for what a CLI-agent session id may look like.
    /// Used by Swift's `isValid(sessionId:)` validator AND interpolated into
    /// the OpenCode JS plugin's regex, so the same alphabet+length applies on
    /// both ingress sides. Bare character-class body (no anchors) — JS adds
    /// `^…$`; Swift's validator walks unicode scalars.
    static let sessionIdCharsetClass = "[A-Za-z0-9_-]"
    static let sessionIdMaxLength = 128

    /// Cheap whitelist for a CLI-agent session id before we paste it into a
    /// resume command (`claude --resume <id>`, `codex resume <id>`). The
    /// string ends up on the pane's stdin, so a stray quote/newline/space
    /// would break the command (or worse, smuggle extra input). Both Claude
    /// and Codex session ids are UUIDs in practice; we keep the alphabet a
    /// touch wider (alnum + `-`/`_`) to absorb minor format changes, then
    /// bound the length so a corrupt payload can't wedge an unbounded string.
    static func isValid(sessionId s: String) -> Bool {
        guard !s.isEmpty, s.count <= sessionIdMaxLength else { return false }
        return s.unicodeScalars.allSatisfy { sc in
            (sc.value >= 0x30 && sc.value <= 0x39) ||  // 0-9
            (sc.value >= 0x41 && sc.value <= 0x5A) ||  // A-Z
            (sc.value >= 0x61 && sc.value <= 0x7A) ||  // a-z
            sc == "-" || sc == "_"
        }
    }

    /// Shell command (with trailing newline) that boots the agent at session
    /// restore time. With a captured `sessionId`, jumps straight back to THAT
    /// pane's session (#45 fix — without it, multiple panes collapse onto the
    /// most-recent session). nil id ⇒ "resume the most-recent" fallback for
    /// pre-fix data or panes where no hook fired before shutdown.
    ///
    /// Defends in depth: any non-nil id that fails the charset whitelist is
    /// downgraded to the fallback form rather than being interpolated into
    /// the TTY string. This keeps the function safe even if a future caller
    /// forgets the outer validation step (the value lands on a real shell).
    ///
    /// `codexHome` carries the resolved `CODEX_HOME` path a non-default-home
    /// Codex pane was launched under, so the restart re-prefixes the resume
    /// command with it. Without this a pane started under e.g. `~/codex-test`
    /// resumes against the default `~/.codex`, where its session doesn't
    /// exist (#45 regression for the multi-home feature). nil/default ⇒ no
    /// prefix. Ignored by every kind other than `.codex`.
    ///
    /// `launchFlags` are the permission flags captured from the pane's live
    /// argv (see `permissionFlags(fromArguments:)`), so a pane started via an
    /// alias like `cc` → `claude --dangerously-skip-permissions` comes back in
    /// the same mode instead of the CLI default. Re-filtered through the
    /// whitelist here, same defense-in-depth as the session id.
    func restoreCommand(sessionId: String?, codexHome: String? = nil,
                        launchFlags: [String] = [], provider: TaskProviderBinding? = nil,
                        helper: String = "glint") -> String {
        if let provider, provider.app.rawValue == rawValue {
            let original = restoreCommand(sessionId: sessionId, launchFlags: launchFlags)
            return provider.command(original, helper: helper, codexHome: codexHome) + "\n"
        }
        let validated: String? = sessionId.flatMap {
            PaneAgentKind.isValid(sessionId: $0) ? $0 : nil
        }
        let flags = self.permissionFlags(fromArguments: launchFlags)
        let f = flags.isEmpty ? "" : flags.joined(separator: " ") + " "
        switch self {
        case .claude:
            return validated.map { "claude \(f)--resume \($0)\n" } ?? "claude \(f)--continue\n"
        case .codex:
            let prefix = codexHome.map { "CODEX_HOME=\(posixShellQuoted($0)) " } ?? ""
            return "\(prefix)codex resume \(CodexTerminalThread.titleOption) \(f)\(validated ?? "--last")\n"
        case .opencode:
            return validated.map { "opencode --session \($0)\n" } ?? "opencode --continue\n"
        case .devin:
            return validated.map { "devin --resume \($0)\n" } ?? "devin --continue\n"
        case .omp:
            return validated.map { "omp -r \($0)\n" } ?? "omp -c\n"
        case .grok:
            return validated.map { "grok \(f)--resume \($0)\n" } ?? "grok \(f)--continue\n"
        case .pi:
            // `pi --session-id <id>` uses an exact project session id,
            // creating it if missing — so a restored pane lands back in its
            // own session instead of being prompted to pick one (as the
            // interactive `--resume` would). Falls back to `pi --continue`
            // (resume the most-recent) when no id was captured.
            return validated.map { "pi --session-id \($0)\n" } ?? "pi --continue\n"
        case .agy:
            // Antigravity's hooks carry `conversationId` in every payload;
            // `--conversation <id>` resumes exactly that conversation, so
            // multiple agy panes in one workspace land back in their own
            // sessions instead of the most-recent one. Falls back to
            // `--continue` (resume the most-recent) when no id was captured.
            return validated.map { "agy \(f)--conversation \($0)\n" } ?? "agy \(f)--continue\n"
        }
    }

    // MARK: Launch permission flags

    /// A CLI flag worth replaying on restore. `aliases` are extra spellings
    /// accepted on ingress (e.g. `-a`); output always uses `name`.
    /// `takesValue` flags consume `--flag value` or `--flag=value`.
    /// `isPermission` is false for the few non-permission switches the
    /// "always skip permission prompts" toggle must not swap out.
    private struct LaunchFlagSpec {
        let name: String
        var aliases: [String] = []
        var takesValue = false
        var isPermission = true
    }

    /// Per-agent whitelist of flags remembered across a restart. Deliberately
    /// narrow — permission / approval / sandbox switches, plus Codex's
    /// `--no-daemon`. Prompts, models, dirs and `-c` overrides are ignored,
    /// since the result is typed onto a live shell. Kinds returning `[]`
    /// never carry flags.
    private var launchFlagSpecs: [LaunchFlagSpec] {
        switch self {
        case .claude:
            return [
                LaunchFlagSpec(name: "--dangerously-skip-permissions"),
                LaunchFlagSpec(name: "--permission-mode", takesValue: true),
            ]
        case .codex:
            // No `--full-auto`: Codex 0.158 renamed it `--approve-for-me` and
            // rejects the old spelling, so replaying it would break the resume.
            return [
                LaunchFlagSpec(name: "--dangerously-bypass-approvals-and-sandbox"),
                LaunchFlagSpec(name: "--approve-for-me"),
                LaunchFlagSpec(name: "--ask-for-approval", aliases: ["-a"], takesValue: true),
                LaunchFlagSpec(name: "--sandbox", aliases: ["-s"], takesValue: true),
                // Codex 0.157+ runs the TUI against a shared app-server daemon
                // that executes hooks with the env of whichever pane started
                // it, so this pane's status never reaches Glint. Replayed only
                // when the pane was launched with it — older Codex rejects it.
                LaunchFlagSpec(name: "--no-daemon", isPermission: false),
            ]
        case .grok:
            return [
                LaunchFlagSpec(name: "--always-approve"),
                LaunchFlagSpec(name: "--permission-mode", takesValue: true),
                LaunchFlagSpec(name: "--sandbox", takesValue: true),
            ]
        case .agy:
            return [
                LaunchFlagSpec(name: "--dangerously-skip-permissions"),
                LaunchFlagSpec(name: "--mode", takesValue: true),
                LaunchFlagSpec(name: "--sandbox"),
            ]
        case .opencode, .devin, .omp, .pi:
            return []
        }
    }

    /// The flag each CLI uses to skip every permission prompt — replayed on
    /// restore when the user opts into "always skip permission prompts".
    /// Each one is in `launchFlagSpecs`, so `restoreCommand` keeps it.
    /// nil ⇒ Glint knows no such switch for this agent.
    var skipPermissionFlags: [String]? {
        switch self {
        case .claude: return ["--dangerously-skip-permissions"]
        case .codex:  return ["--dangerously-bypass-approvals-and-sandbox"]
        case .grok:   return ["--always-approve"]
        case .agy:    return ["--dangerously-skip-permissions"]
        case .opencode, .devin, .omp, .pi: return nil
        }
    }

    static let launchFlagValueMaxLength = 64

    /// Flag values (`bypassPermissions`, `danger-full-access`, `never`, …) use
    /// the session-id alphabet with a shorter cap, and may not look like a flag.
    static func isValid(launchFlagValue v: String) -> Bool {
        !v.hasPrefix("-") && v.count <= launchFlagValueMaxLength && isValid(sessionId: v)
    }

    /// Pick the whitelisted launch flags (`launchFlagSpecs`) out of an agent's
    /// argv (without argv[0]). Output is canonical — long spelling, `--flag value` as two
    /// tokens, argv order, first occurrence wins — so it is idempotent: the
    /// output fed back in returns itself, which is how `restoreCommand`
    /// re-validates persisted flags. A flag with a missing or invalid value is
    /// dropped whole; scanning stops at `--` (the rest is positional).
    func permissionFlags(fromArguments args: [String]) -> [String] {
        let specs = launchFlagSpecs
        guard !specs.isEmpty else { return [] }
        var out: [String] = []
        var seen: Set<String> = []
        var i = 0
        while i < args.count {
            let arg = args[i]
            i += 1
            if arg == "--" { break }
            guard arg.hasPrefix("-") else { continue }
            var flag = arg
            var inlineValue: String?
            if arg.hasPrefix("--"), let eq = arg.firstIndex(of: "=") {
                flag = String(arg[..<eq])
                inlineValue = String(arg[arg.index(after: eq)...])
            }
            guard let spec = specs.first(where: { $0.name == flag || $0.aliases.contains(flag) }),
                  !seen.contains(spec.name) else { continue }
            if spec.takesValue {
                var value = inlineValue
                if value == nil, i < args.count, !args[i].hasPrefix("-") {
                    value = args[i]
                    i += 1
                }
                guard let value, Self.isValid(launchFlagValue: value) else { continue }
                out += [spec.name, value]
            } else {
                guard inlineValue == nil else { continue }
                out.append(spec.name)
            }
            seen.insert(spec.name)
        }
        return out
    }

    /// The non-permission flags (Codex's `--no-daemon`) out of `args`, in the
    /// same canonical form as `permissionFlags(fromArguments:)`. The "always
    /// skip permission prompts" toggle swaps only the permission flags, so
    /// these ride along with the forced ones.
    func nonPermissionFlags(fromArguments args: [String]) -> [String] {
        let specs = launchFlagSpecs
        let canonical = permissionFlags(fromArguments: args)
        var out: [String] = []
        var i = 0
        while i < canonical.count {
            guard let spec = specs.first(where: { $0.name == canonical[i] }) else { i += 1; continue }
            let end = min(i + (spec.takesValue ? 2 : 1), canonical.count)
            if !spec.isPermission { out += canonical[i..<end] }
            i = end
        }
        return out
    }
}

enum PaneAgentStatus: String, Codable {
    case idle              // session live, no active turn
    case thinking          // user prompted, agent working
    case tool              // a tool just fired
    case needsPermission   // agent is asking for user approval
    case compacting        // auto-compacting context window
    case justCompleted     // turn just finished — transient, fades to idle
    case failed            // turn ended in an API/transport error (StopFailure)
    case needsReply        // turn ended, agent idle waiting for user input (OMP NeedsReply)

    /// "Float to top" / "jump to next" priority — the single source of truth
    /// shared by the sidebar sort (`SidebarView`) and ⌘⇧A
    /// (`WorkspaceStore.jumpToAttention`) so the two always land on the same
    /// "most worth seeing next" pane. A blocking `.needsPermission` outranks
    /// unread results (a turn that `.failed`, `.justCompleted`, or
    /// `.needsReply`), which all float above everything else. Exhaustive, so
    /// adding a new case is a compile error here — decide its rank in one
    /// place, not at every call site. This is a coarser axis than
    /// `WorkspaceStore.statusRank` (the status-dot ranking, which ranks
    /// `.failed` above `.justCompleted`); here they're peers, so a local
    /// just-completed pane can win a tie against a remote one.
    var attentionRank: Int {
        switch self {
        case .needsPermission:                          return 0   // blocking → top
        case .failed, .justCompleted, .needsReply:      return 1   // unread results
        case .idle, .thinking, .tool, .compacting:      return Self.sinkAttentionRank
        }
    }

    /// The rank at which a status stops floating / no longer counts as "needs
    /// you". `jumpToAttention` ignores panes at this rank or higher.
    static let sinkAttentionRank = 2

    /// Lowest (most urgent) attention rank in a collection. Keeping this on the
    /// attention axis prevents callers from first collapsing multiple panes
    /// through the unrelated status-dot ordering.
    static func bestAttentionRank<S: Sequence>(in statuses: S) -> Int
    where S.Element == PaneAgentStatus {
        statuses.reduce(sinkAttentionRank) { min($0, $1.attentionRank) }
    }
}

struct PaneAgentState: Codable, Equatable {
    var kind: PaneAgentKind
    var status: PaneAgentStatus
    var detail: String?       // tool name, notification text, …
    var updatedAt: Date       // last status change — bumped on every hook event
    /// When the CURRENT turn began (user sent the request). Unlike `updatedAt`,
    /// this is NOT reset on intermediate tool/thinking transitions, so the
    /// sidebar can show total turn elapsed time rather than per-step time.
    var turnStartedAt: Date

    init(kind: PaneAgentKind, status: PaneAgentStatus, detail: String? = nil,
         updatedAt: Date, turnStartedAt: Date? = nil) {
        self.kind = kind
        self.status = status
        self.detail = detail
        self.updatedAt = updatedAt
        self.turnStartedAt = turnStartedAt ?? updatedAt
    }
}
