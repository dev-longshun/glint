import Foundation
import CryptoKit

enum TaskProviderApp: String, Codable, CaseIterable {
    case claude, codex
}

/// Only public connection metadata may cross the CLI/App or persistence boundary.
struct TaskProviderBinding: Codable, Equatable {
    var app: TaskProviderApp
    var id: String
    var name: String
    var baseURL: String
    var model: String?
    var modelAliases: [String: String] = [:]
    var headerNames: [String] = []

    static let environmentKey = "GLINT_TASK_PROVIDER_BINDING"

    static func codexProviderName(id: String) -> String {
        let digest = SHA256.hash(data: Data(id.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return "glint_task_" + digest
    }

    var encoded: String {
        // Every stored field has an infallible JSON representation.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try! encoder.encode(self)).base64EncodedString()
    }

    static func decode(_ text: String) throws -> Self {
        guard let data = Data(base64Encoded: text),
              let value = try? JSONDecoder().decode(Self.self, from: data) else {
            throw TaskProviderError.invalidBinding
        }
        return value
    }

    func selecting(model explicit: String?, fallback: String?) -> Self {
        var copy = self
        copy.model = [explicit, model, fallback].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        return copy
    }

    func command(_ original: String, helper: String, codexHome: String? = nil) -> String {
        let home = app == .codex ? codexHome.map { "CODEX_HOME=\(TaskProviderLaunch.quote($0)) " } ?? "" : ""
        return home + "\(Self.environmentKey)=\(TaskProviderLaunch.quote(encoded)) \(TaskProviderLaunch.quote(helper)) provider launch \(app.rawValue) \(TaskProviderLaunch.quote(id)) --command \(TaskProviderLaunch.quote(original.trimmingCharacters(in: .whitespacesAndNewlines))) --"
    }
}

enum TaskProviderError: LocalizedError {
    case database, missing, invalidConfiguration, changed, invalidBinding, credentials, command, resolverTimeout, resolverFailed

    var errorDescription: String? {
        switch self {
        case .database: return String(localized: "Cannot read the CC Switch provider database.")
        case .missing: return String(localized: "The selected CC Switch provider no longer exists.")
        case .invalidConfiguration: return String(localized: "The provider configuration is invalid or unsupported.")
        case .changed: return String(localized: "The provider endpoint or header configuration changed. Start a new task to use it.")
        case .invalidBinding: return String(localized: "The task provider binding is missing or invalid.")
        case .credentials: return String(localized: "The selected provider has no usable credentials.")
        case .resolverTimeout: return String(localized: "Provider command resolution timed out after 10 seconds. Check your zsh startup files.")
        case .resolverFailed: return String(localized: "Cannot resolve the provider launch command. Check your zsh startup files and PATH.")
        case .command: return String(localized: "This launch command cannot be isolated. Use claude/codex, a simple alias, or a single-command function forwarding \"$@\".")
        }
    }

    /// The standalone CLI may not have the app's localization bundle.
    var cliDescription: String {
        switch self {
        case .database: return "Cannot read the CC Switch provider database. / 无法读取 CC Switch 中转站数据库。"
        case .missing: return "The selected CC Switch provider no longer exists. / 所选 CC Switch 中转站已被删除。"
        case .invalidConfiguration: return "The provider configuration is invalid or unsupported. / 中转站配置无效或不受支持。"
        case .changed: return "The provider endpoint or headers changed; start a new task. / 中转站地址或请求头配置已变更，请重新开工。"
        case .invalidBinding: return "The task provider binding is missing or invalid. / 任务中转站绑定缺失或无效。"
        case .credentials: return "The selected provider has no usable credentials. / 所选中转站没有可用凭据。"
        case .command: return "Cannot isolate this command. Use claude/codex, a simple alias, or a single-command function forwarding \"$@\". / 无法隔离此命令；请使用 claude/codex、简单别名，或以 \"$@\" 转发参数的单命令函数。"
        case .resolverTimeout: return "Provider command resolution timed out after 10 seconds; resolver terminated. Check zsh startup files. / 中转站命令解析超过 10 秒，解析进程已终止；请检查 zsh 启动文件。"
        case .resolverFailed: return "Cannot resolve the provider launch command. Check zsh startup files and PATH. / 无法解析中转站启动命令，请检查 zsh 启动文件和 PATH。"
        }
    }
}

struct TaskProviderLaunch {
    var executable: String
    var arguments: [String]
    var environment: [String: String]
    var injectedEnvironmentNames: [String]

    static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func jsonString(_ value: String) -> String {
        let encoder = JSONEncoder()
        // Codex parses -c values as TOML: JSON's optional \/ escape is invalid there.
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return String(decoding: try! encoder.encode(value), as: UTF8.self)
    }

    static func pairEnvironment(_ inherited: [String: String]) -> [String: String] {
        var env = inherited
        for key in ["GLINT_PANE_ID", "GLINT_AGENT_SOCK", "GLINT_PANE_FILE", TaskProviderBinding.environmentKey] {
            env[key] = nil
        }
        return env
    }

    /// Shared by task launch and quick commit. Keeps credentials out of the
    /// settings JSON and the inherited environment: `apiKeyHelper` asks the
    /// CLI for the key over Claude's private pipe.
    static func claudeConfiguration(binding: TaskProviderBinding, inherited: [String: String],
                                    helper: String) -> (settings: [String: Any], environment: [String: String],
                                                        injectedEnvironmentNames: [String]) {
        var overrides = [
            "ANTHROPIC_BASE_URL": binding.baseURL,
            "ANTHROPIC_AUTH_TOKEN": "", "ANTHROPIC_API_KEY": "", "CLAUDE_CODE_OAUTH_TOKEN": "",
            "CLAUDE_CODE_API_KEY_FILE_DESCRIPTOR": "", "CLAUDE_CODE_OAUTH_TOKEN_FILE_DESCRIPTOR": "",
            "ANTHROPIC_CUSTOM_HEADERS": "", "ANTHROPIC_MODEL": "",
            "CLAUDE_CODE_USE_BEDROCK": "0", "CLAUDE_CODE_USE_VERTEX": "0", "CLAUDE_CODE_USE_FOUNDRY": "0",
            "CLAUDE_CODE_USE_GATEWAY": "0", "CLAUDE_CODE_USE_ANTHROPIC_AWS": "0", "CLAUDE_CODE_USE_MANTLE": "0",
            "ANTHROPIC_DEFAULT_OPUS_MODEL": "", "ANTHROPIC_DEFAULT_SONNET_MODEL": "", "ANTHROPIC_DEFAULT_HAIKU_MODEL": "",
        ]
        overrides.merge(binding.modelAliases) { _, selected in selected }
        let settings: [String: Any] = [
            "env": overrides,
            "apiKeyHelper": "\(quote(helper)) provider key claude \(quote(binding.id))",
        ]
        var env = inherited
        for key in overrides.keys { env[key] = nil }
        env[TaskProviderBinding.environmentKey] = binding.encoded
        return (settings, env, [TaskProviderBinding.environmentKey])
    }

    static func prepare(binding: TaskProviderBinding?, executable: String, arguments: [String],
                        inherited: [String: String], helper: String,
                        providers: CCSwitchProviders = CCSwitchProviders()) throws -> Self {
        guard let binding else {
            return Self(executable: executable, arguments: arguments, environment: inherited, injectedEnvironmentNames: [])
        }
        let credentials = try providers.credentials(for: binding, environment: inherited)
        var env = inherited
        var args = arguments
        var names: [String] = []
        // Do not let a saved wrapper select another settings/provider/remote server,
        // or hide the isolation options behind an end-of-options delimiter.
        var checked: [String] = []
        var index = 0
        while index < args.count {
            if args[index] == "-c", index + 1 < args.count, args[index + 1] == #"tui.terminal_title=["thread-id"]"# {
                index += 2
                continue
            }
            checked.append(args[index])
            index += 1
        }
        for arg in checked {
            if ["--", "--settings", "--setting-sources", "--bare", "--safe-mode", "--remote", "--cloud", "--oss", "--local-provider", "--profile", "-p", "-c", "--config"].contains(arg)
                || ["--settings=", "--setting-sources=", "--remote=", "--config=", "--profile="].contains(where: arg.hasPrefix)
                || arg.hasPrefix("-c") && !arg.hasPrefix("--")
                || arg.hasPrefix("-p") && !arg.hasPrefix("--") {
                throw TaskProviderError.command
            }
        }
        // A task model is fixed across first launch and resume, regardless of CLI defaults.
        if let model = binding.model {
            var filtered: [String] = [], skip = false
            for arg in args {
                if skip { skip = false; continue }
                if arg == "--model" || arg == "-m" { skip = true; continue }
                if arg.hasPrefix("--model=") || (arg.hasPrefix("-m") && !arg.hasPrefix("--") && arg.count > 2) { continue }
                filtered.append(arg)
            }
            args = filtered + ["--model", model]
        }
        switch binding.app {
        case .claude:
            let configuration = claudeConfiguration(binding: binding, inherited: env, helper: helper)
            let data = try JSONSerialization.data(withJSONObject: configuration.settings, options: [.sortedKeys])
            args += ["--settings", String(decoding: data, as: UTF8.self)]
            env = configuration.environment
            names = configuration.injectedEnvironmentNames
        case .codex:
            env[TaskProviderBinding.environmentKey] = nil
            let provider = TaskProviderBinding.codexProviderName(id: binding.id)
            let prefix = "model_providers.\(provider)"
            args += ["-c", "model_provider=\(jsonString(provider))",
                     "-c", "\(prefix).name=\(jsonString(binding.name))",
                     "-c", "\(prefix).base_url=\(jsonString(binding.baseURL))",
                     "-c", "\(prefix).wire_api=\"responses\"",
                     "-c", "\(prefix).requires_openai_auth=false",
                     "-c", "\(prefix).env_key=\"GLINT_TASK_CODEX_KEY\""]
            env["GLINT_TASK_CODEX_KEY"] = credentials.key
            names.append("GLINT_TASK_CODEX_KEY")
            var headerVariables: [String] = []
            for (index, header) in binding.headerNames.enumerated() {
                let variable = "GLINT_TASK_CODEX_HEADER_\(index)"
                env[variable] = credentials.headers[header]
                names.append(variable)
                headerVariables.append("\(jsonString(header))=\(jsonString(variable))")
            }
            // -c splits its key path on dots without TOML unquoting. Put header
            // names in an inline table value, where quotes/dots are parsed correctly.
            args += ["-c", "\(prefix).env_http_headers={\(headerVariables.joined(separator: ","))}"]
        }
        return Self(executable: executable, arguments: args, environment: env, injectedEnvironmentNames: names.sorted())
    }
}
