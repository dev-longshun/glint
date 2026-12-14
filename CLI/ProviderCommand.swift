import Foundation
import Darwin
import MachO

enum ProviderCommand {
    static var executablePath: String {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { return CommandLine.arguments[0] }
        return URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath().path
    }

    static func run(_ arguments: [String]) throws {
        guard arguments.count >= 2, let app = TaskProviderApp(rawValue: arguments[1]) else {
            throw TaskProviderError.command
        }
        let action = arguments[0]
        if action == "_resolve-shell" {
            guard arguments.count == 4, arguments[2] == "--command" else { throw TaskProviderError.command }
            // posix_spawn inherits the parent's group without POSIX_SPAWN_SETPGROUP.
            // Only this disposable helper detaches; the eventual Agent keeps the pane's tty.
            guard setsid() != -1 else { throw TaskProviderError.resolverFailed }
            let command = arguments[3]
            let first = command.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
            let canonical = first.hasSuffix("/" + app.rawValue)
            try execute(TaskProviderLaunch(executable: "/bin/zsh",
                arguments: [canonical ? "-fc" : "-lic", resolverScript, "glint-provider", command, app.rawValue],
                environment: ProcessInfo.processInfo.environment, injectedEnvironmentNames: []))
        }
        var rest = Array(arguments.dropFirst(2))
        let id = rest.first.flatMap { $0.hasPrefix("--") ? nil : $0 }
        if id != nil { rest.removeFirst() }
        let providers = CCSwitchProviders()
        let inherited = ProcessInfo.processInfo.environment
        if action == "describe", let id, rest.isEmpty {
            FileHandle.standardOutput.write(try JSONEncoder().encode(providers.binding(app: app, id: id)))
            return
        }
        if action == "key", let id, rest.isEmpty {
            let binding = try bound(app: app, id: id, environment: inherited)
            let credentials = try providers.credentials(for: binding, environment: inherited)
            FileHandle.standardOutput.write(Data((credentials.key + "\n").utf8))
            return
        }
        guard ["launch", "dry-run"].contains(action), rest.count >= 2, rest[0] == "--command" else {
            throw TaskProviderError.command
        }
        let command = rest[1]
        rest = Array(rest.dropFirst(2))
        guard rest.first == "--" else { throw TaskProviderError.command }
        let tail = Array(rest.dropFirst())
        if action == "dry-run", id == nil {
            try report(["command": command + tail.map { " " + TaskProviderLaunch.quote($0) }.joined(),
                        "environment": [String: String]()])
            return
        }
        guard let id else { throw TaskProviderError.invalidBinding }
        let binding = action == "dry-run" && inherited[TaskProviderBinding.environmentKey] == nil
            ? try providers.binding(app: app, id: id)
            : try bound(app: app, id: id, environment: inherited)
        let resolved = try resolve(command: command, app: app)
        var plan = try TaskProviderLaunch.prepare(binding: binding, executable: resolved[0],
                                                  arguments: Array(resolved.dropFirst()) + tail, inherited: inherited,
                                                  helper: executablePath, providers: providers)
        if app == .codex, !plan.arguments.contains("exec"), !plan.arguments.contains("--no-daemon") {
            plan.arguments.insert("--no-daemon", at: 0)
        }
        if action == "dry-run" {
            try report(["provider": binding.id, "executable": plan.executable, "arguments": plan.arguments,
                        "environment": Dictionary(uniqueKeysWithValues: plan.injectedEnvironmentNames.map { ($0, "***") })])
            return
        }
        try execute(plan)
    }

    private static func bound(app: TaskProviderApp, id: String, environment: [String: String]) throws -> TaskProviderBinding {
        guard let text = environment[TaskProviderBinding.environmentKey] else { throw TaskProviderError.invalidBinding }
        let binding = try TaskProviderBinding.decode(text)
        guard binding.app == app, binding.id == id else { throw TaskProviderError.invalidBinding }
        return binding
    }

    private static func report(_ value: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])
        FileHandle.standardOutput.write(data + Data([10]))
    }

    /// Shell startup files are trusted, but their output is neither logged nor evaluated.
    /// A separate session prevents interactive zsh from stealing/stopping on the pane tty.
    private static func resolve(command: String, app: TaskProviderApp) throws -> [String] {
        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else { throw TaskProviderError.resolverFailed }
        defer { close(fds[0]); if fds[1] >= 0 { close(fds[1]) } }
        guard fcntl(fds[0], F_SETFL, O_NONBLOCK) == 0 else { throw TaskProviderError.resolverFailed }
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw TaskProviderError.resolverFailed }
        defer { posix_spawn_file_actions_destroy(&actions) }
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { throw TaskProviderError.resolverFailed }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0,
              posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0,
              posix_spawn_file_actions_adddup2(&actions, fds[1], STDOUT_FILENO) == 0,
              posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0 else {
            throw TaskProviderError.resolverFailed
        }
        for fd in fds where fd > STDERR_FILENO {
            guard posix_spawn_file_actions_addclose(&actions, fd) == 0 else { throw TaskProviderError.resolverFailed }
        }
        let arguments: [String] = [executablePath, "provider", "_resolve-shell", app.rawValue, "--command", command]
        let argv = arguments.map { strdup($0) } + [nil]
        let envp = ProcessInfo.processInfo.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
        var pid: pid_t = 0
        let result = argv.withUnsafeBufferPointer { args in
            envp.withUnsafeBufferPointer { env in
                posix_spawn(&pid, executablePath, &actions, &attributes, args.baseAddress!, env.baseAddress!)
            }
        }
        guard result == 0 else { throw TaskProviderError.resolverFailed }
        close(fds[1]); fds[1] = -1
        var reaped = false
        defer {
            // Also reap startup jobs which kept the output pipe open after zsh exited.
            kill(-pid, SIGKILL)
            if !reaped {
                kill(pid, SIGKILL)
                while waitpid(pid, nil, 0) == -1 && errno == EINTR {}
            }
        }
        let deadline = DispatchTime.now().uptimeNanoseconds + 10_000_000_000
        var data = Data(), buffer = [UInt8](repeating: 0, count: 8192)
        var eof = false, status: Int32 = 0
        while !eof || !reaped {
            guard DispatchTime.now().uptimeNanoseconds < deadline else { throw TaskProviderError.resolverTimeout }
            if !eof {
                let count = read(fds[0], &buffer, buffer.count)
                if count > 0 {
                    data.append(contentsOf: buffer.prefix(count))
                    guard data.count <= 1_048_576 else { throw TaskProviderError.resolverFailed }
                } else if count == 0 { eof = true }
                else if errno != EAGAIN && errno != EINTR { throw TaskProviderError.resolverFailed }
            }
            if !reaped {
                let waited = waitpid(pid, &status, WNOHANG)
                if waited == pid { reaped = true }
                else if waited == -1 && errno != EINTR { throw TaskProviderError.resolverFailed }
            }
            if reaped && status != 0 {
                throw status == (64 << 8) ? TaskProviderError.command : TaskProviderError.resolverFailed
            }
            if !eof || !reaped {
                var fd = pollfd(fd: eof ? -1 : fds[0], events: Int16(POLLIN), revents: 0)
                _ = poll(&fd, 1, 20)
            }
        }
        guard let range = data.range(of: Data("\0GLINT_PROVIDER_ARGV\0".utf8), options: .backwards) else {
            throw TaskProviderError.resolverFailed
        }
        let words = data[range.upperBound...].split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        guard !words.isEmpty else { throw TaskProviderError.command }
        return words
    }

    private static let resolverScript = #"""
    builtin emulate -L zsh -o no_aliases -o no_monitor
    words=("${(@z)1}")
    expected=$2
    typeset -A expanded_aliases expanded_functions
    allow_function=1
    for i in {1..32}; do
      (( ${#words} )) || exit 64
      first=${(Q)words[1]}
      if [[ $first == command || $first == builtin || $first == noglob || $first == nocorrect ]]; then
        [[ $first == command || $first == builtin ]] && allow_function=0
        words=("${(@)words[2,-1]}")
        continue
      fi
      if [[ -n ${aliases[$first]-} && -z ${expanded_aliases[$first]-} ]]; then
        expanded_aliases[$first]=1
        replacement=("${(@z)aliases[$first]}")
        words=("${replacement[@]}" "${(@)words[2,-1]}")
        continue
      fi
      if (( allow_function )) && [[ -n ${functions[$first]-} ]]; then
        [[ -z ${expanded_functions[$first]-} ]] || exit 64
        expanded_functions[$first]=1
        replacement=("${(@z)functions[$first]}")
        # Only one literal command ending in "$@"; never execute the function.
        [[ ${replacement[-1]} == '"$@"' && ${#replacement} -ge 2 ]] || exit 64
        words=("${(@)replacement[1,-2]}" "${(@)words[2,-1]}")
        continue
      fi
      break
    done
    (( i < 32 )) || exit 64
    for word in "${words[@]}"; do
      [[ $word != *'$'* && $word != *'`'* ]] || exit 64
      case $word in
        ';'|'|'|'&&'|'||'|'&'|'&!'|'&|'|'('|')'|'{'|'}'|$'\n'|*'<'*|*'>'*) exit 64 ;;
      esac
    done
    words=("${(@Q)words}")
    [[ ${words[1]:t} == $expected ]] || exit 64
    executable=$(builtin whence -p -- "$words[1]") || exit 1
    [[ -x $executable ]] || exit 1
    # Nested/self aliases may repeat an idempotent permission switch. Codex
    # rejects duplicate boolean flags, so emit these two switches only once.
    typeset -A permission_flags
    arguments=()
    for word in "${(@)words[2,-1]}"; do
      if [[ $word == --dangerously-bypass-approvals-and-sandbox || $word == --dangerously-skip-permissions ]]; then
        [[ -n ${permission_flags[$word]-} ]] && continue
        permission_flags[$word]=1
      fi
      arguments+=("$word")
    done
    builtin print -rn -- $'\0GLINT_PROVIDER_ARGV\0'
    builtin print -rn -- "$executable"$'\0'
    for word in "${arguments[@]}"; do builtin print -rn -- "$word"$'\0'; done
    """#

    private static func execute(_ plan: TaskProviderLaunch) throws -> Never {
        // execve receives credentials only in envp; neither shell history nor argv sees them.
        let argv = ([plan.executable] + plan.arguments).map { strdup($0) } + [nil]
        let envp = plan.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
        argv.withUnsafeBufferPointer { args in
            envp.withUnsafeBufferPointer { env in
                _ = execve(plan.executable, args.baseAddress!, env.baseAddress!)
            }
        }
        throw TaskProviderError.command
    }
}
