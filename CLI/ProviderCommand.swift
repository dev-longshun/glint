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

    /// Parse without eval or executing a user wrapper. Simple zsh aliases are expanded in
    /// the user's login environment; functions, pipelines and shell substitutions fail closed.
    private static func resolve(command: String, app: TaskProviderApp) throws -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        let first = command.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        let canonical = first == app.rawValue || first.hasSuffix("/" + app.rawValue)
        process.arguments = [canonical ? "-fc" : "-lic", #"""
        words=("${(@Q)${(z)1}}")
        expected=$2
        for i in {1..10}; do
          (( ${#words} )) || exit 1
          first=$words[1]
          [[ -n ${aliases[$first]-} ]] || break
          replacement=("${(@Q)${(z)aliases[$first]}}")
          words=("${replacement[@]}" "${words[@]:1}")
        done
        [[ ${words[1]:t} == $expected ]] || exit 1
        for word in "${words[@]}"; do
          [[ $word != *'$'* && $word != *'`'* && $word != ';' && $word != '|' && $word != '&&' && $word != '||' && $word != '>' && $word != '<' && $word != '&' ]] || exit 1
        done
        executable=$(whence -p -- "$words[1]") || exit 1
        [[ -x $executable ]] || exit 1
        print -rn -- $'\0GLINT_PROVIDER_ARGV\0'
        print -rn -- "$executable"$'\0'
        for word in "${words[@]:1}"; do print -rn -- "$word"$'\0'; done
        """#, "glint-provider", command, app.rawValue]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { throw TaskProviderError.command }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let range = data.range(of: Data("\0GLINT_PROVIDER_ARGV\0".utf8), options: .backwards) else {
            throw TaskProviderError.command
        }
        let words = data[range.upperBound...].split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        guard !words.isEmpty else { throw TaskProviderError.command }
        return words
    }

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
