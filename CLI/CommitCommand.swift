import Foundation
import Darwin

struct CommitCommandError: Error {
    let message: String
    let code: Int32

    init(_ message: String, code: Int32 = 2) {
        self.message = message
        self.code = code
    }
}

enum CommitCommand {
    static let usage = "Usage / 用法: glint commit [--mode commit|push] [--repo DIR] [--model M] [--provider ID] [--backup-provider ID] [--groups FILE] [--dry-run]"

    private struct Options {
        var mode: QuickCommitMode = .commit
        var repo: String = FileManager.default.currentDirectoryPath
        var model: String = "haiku"
        var providerID: String?
        var backupProviderID: String?
        var groupsFile: String?
        var dryRun = false
    }

    private struct Plan {
        var executable: String
        var arguments: [String]
        var environment: [String: String]
        var injectedEnvironmentNames: [String]
        var prompt: String
        var providerName: String
    }

    static func run(_ arguments: [String]) throws -> Int32 {
        let options = try parse(arguments)
        if options.dryRun {
            let root = try QuickCommitShell.repoRoot(at: options.repo)
            let groups = try loadGroups(options.groupsFile)
            let plan = try makePlan(options: options, repoRoot: root, groups: groups)
            let report: [String: Any] = [
                "executable": plan.executable,
                "arguments": plan.arguments,
                "prompt": plan.prompt,
                "environment": Dictionary(uniqueKeysWithValues: plan.injectedEnvironmentNames.map { ($0, "***") }),
            ]
            try writeJSON(report)
            return 0
        }

        let started = Date()
        let root = try QuickCommitShell.repoRoot(at: options.repo)
        let groups = try loadGroups(options.groupsFile)
        var result: QuickCommitResult
        var providerName = options.providerID == nil ? "subscription" : (options.providerID ?? "subscription")
        do {
            (result, providerName) = try runOnce(options: options, repoRoot: root, groups: groups,
                                                 providerID: options.providerID)
        } catch {
            result = failure(error, model: options.model, provider: providerName,
                             elapsedMs: elapsed(started))
        }
        if result.status == .failed, let backup = options.backupProviderID, backup != options.providerID {
            do {
                (result, providerName) = try runOnce(options: options, repoRoot: root, groups: groups,
                                                     providerID: backup)
            } catch {
                result = failure(error, model: options.model, provider: backup,
                                 elapsedMs: elapsed(started))
                providerName = backup
            }
        }
        result.elapsedMs = elapsed(started)
        result.provider = providerName
        result.model = options.model
        try writeJSON(result)
        return result.status == .failed ? 1 : 0
    }

    private static func parse(_ arguments: [String]) throws -> Options {
        var options = Options()
        var index = 0
        func value(_ flag: String) throws -> String {
            guard index + 1 < arguments.count else {
                throw CommitCommandError("Missing value for \(flag).\n\(usage)")
            }
            index += 1
            return arguments[index]
        }
        while index < arguments.count {
            switch arguments[index] {
            case "--mode":
                let raw = try value("--mode")
                guard let mode = QuickCommitMode(rawValue: raw) else {
                    throw CommitCommandError("Unknown mode: \(raw)\n\(usage)")
                }
                options.mode = mode
            case "--repo": options.repo = try value("--repo")
            case "--model":
                let model = try value("--model").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !model.isEmpty else { throw CommitCommandError("Model cannot be empty.\n\(usage)") }
                options.model = model
            case "--provider": options.providerID = try value("--provider")
            case "--backup-provider": options.backupProviderID = try value("--backup-provider")
            case "--groups": options.groupsFile = try value("--groups")
            case "--dry-run": options.dryRun = true
            case "--help", "-h":
                print(usage)
                exit(0)
            default:
                throw CommitCommandError("Unknown argument: \(arguments[index])\n\(usage)")
            }
            index += 1
        }
        return options
    }

    private static func loadGroups(_ path: String?) throws -> [QuickCommitGroup] {
        guard let path else { return [] }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        do {
            return try JSONDecoder().decode([QuickCommitGroup].self, from: Data(contentsOf: url))
        } catch {
            throw CommitCommandError("Cannot read groups file: \(error.localizedDescription)", code: 1)
        }
    }

    private static func makePlan(options: Options, repoRoot: String,
                                 groups: [QuickCommitGroup]) throws -> Plan {
        let status = try QuickCommitGather.status(repoRoot: repoRoot)
        let guide = QuickCommitPrompt.commitGuide(repoRoot: repoRoot)
        let prompt = QuickCommitPrompt.make(mode: options.mode, repoRoot: repoRoot,
                                            status: status, groups: groups, guide: guide)

        var environment = TaskProviderLaunch.pairEnvironment(ProcessInfo.processInfo.environment)
        var extraSettings: [String: Any]?
        var providerName = "subscription"
        var injected: [String] = []
        if let providerID = options.providerID {
            let providers = CCSwitchProviders()
            let binding = try providers.binding(app: .claude, id: providerID)
            // Fail before spawning Claude when the provider has no usable key.
            _ = try providers.credentials(for: binding, environment: ProcessInfo.processInfo.environment)
            let configuration = TaskProviderLaunch.claudeConfiguration(
                binding: binding, inherited: environment, helper: ProviderCommand.executablePath)
            extraSettings = configuration.settings
            environment = configuration.environment
            injected = configuration.injectedEnvironmentNames
            providerName = binding.name
        }
        let settings = try QuickCommitSettingsJSON.make(extra: extraSettings)
        let resolved = try ProviderCommand.resolve(command: "claude", app: .claude)
        guard let executable = resolved.first, !executable.isEmpty else {
            throw CommitCommandError("Cannot find claude in PATH.", code: 1)
        }
        // Glint itself starts from launchd with a bare PATH; the model's Bash
        // tool needs the usual places for git hooks, gpg and credential helpers.
        let extraPath = [URL(fileURLWithPath: executable).deletingLastPathComponent().path,
                         "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let currentPath = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        environment["PATH"] = (currentPath + extraPath.filter { !currentPath.contains($0) }).joined(separator: ":")
        let arguments = Array(resolved.dropFirst()) + [
            "-p", "--model", options.model, "--effort", "low",
            "--setting-sources", "", "--settings", settings,
            "--strict-mcp-config", "--tools", "Bash",
            "--permission-mode", "bypassPermissions",
            "--no-session-persistence", "--output-format", "json",
        ]
        return Plan(executable: executable, arguments: arguments, environment: environment,
                    injectedEnvironmentNames: injected, prompt: prompt, providerName: providerName)
    }

    private static func runOnce(options: Options, repoRoot: String, groups: [QuickCommitGroup],
                                providerID: String?) throws -> (QuickCommitResult, String) {
        var attemptOptions = options
        attemptOptions.providerID = providerID
        let plan = try makePlan(options: attemptOptions, repoRoot: repoRoot, groups: groups)
        let started = Date()
        let output = try QuickCommitProcess.run(executable: plan.executable, arguments: plan.arguments,
                                                cwd: repoRoot, environment: plan.environment,
                                                stdin: plan.prompt, timeout: 180)
        let result = QuickCommitResultParser.parse(output: output, provider: plan.providerName,
                                                   model: options.model, elapsedMs: elapsed(started))
        return (result, plan.providerName)
    }

    private static func failure(_ error: Error, model: String, provider: String,
                                elapsedMs: Int) -> QuickCommitResult {
        let message = (error as? TaskProviderError)?.cliDescription
            ?? (error as? CommitCommandError)?.message ?? error.localizedDescription
        return QuickCommitResult(status: .failed, hash: nil, title: nil,
                          detail: message, provider: provider,
                          model: model, elapsedMs: elapsedMs)
    }

    private static func elapsed(_ started: Date) -> Int {
        Int(Date().timeIntervalSince(started) * 1000)
    }

    private static func writeJSON<T: Encodable>(_ value: T) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        FileHandle.standardOutput.write(try encoder.encode(value) + Data([10]))
    }

    private static func writeJSON(_ value: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: value,
                                              options: [.sortedKeys, .withoutEscapingSlashes])
        FileHandle.standardOutput.write(data + Data([10]))
    }
}
