import Foundation
import SQLite3
import TOMLDecoder

struct CCSwitchProviderName: Identifiable, Equatable, Codable {
    var id: String
    var name: String
}

/// Credentials are intentionally neither Codable nor printable diagnostics.
struct TaskProviderCredentials {
    var key: String
    var headers: [String: String]
}

struct CCSwitchProviders {
    var database: URL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path)
        .appendingPathComponent(".cc-switch/cc-switch.db")

    private func query(_ sql: String, parameters: [String]) throws -> [[String]] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            if let db { sqlite3_close(db) }
            throw TaskProviderError.database
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 1000)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw TaskProviderError.database }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in parameters.enumerated() {
            guard sqlite3_bind_text(statement, Int32(index + 1), value, -1, transient) == SQLITE_OK else {
                throw TaskProviderError.database
            }
        }
        var rows: [[String]] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                rows.append((0..<sqlite3_column_count(statement)).map { column in
                    sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
                })
            case SQLITE_DONE: return rows
            default: throw TaskProviderError.database
            }
        }
    }

    func names(app: TaskProviderApp) throws -> [CCSwitchProviderName] {
        try query("SELECT id,name FROM providers WHERE app_type=? ORDER BY sort_index,name,id", parameters: [app.rawValue])
            .map { CCSwitchProviderName(id: $0[0], name: $0[1]) }
    }

    private func record(app: TaskProviderApp, id: String) throws -> (String, [String: Any]) {
        let rows = try query("SELECT name,settings_config FROM providers WHERE app_type=? AND id=?", parameters: [app.rawValue, id])
        guard let row = rows.first else { throw TaskProviderError.missing }
        guard let object = try? JSONSerialization.jsonObject(with: Data(row[1].utf8)) as? [String: Any] else {
            throw TaskProviderError.invalidConfiguration
        }
        return (row[0], object)
    }

    private struct CodexConfig: Decodable {
        var model: String?
        var model_provider: String?
        var model_providers: [String: Provider]?
        struct Provider: Decodable {
            var base_url: String?
            var wire_api: String?
            var env_key: String?
            var experimental_bearer_token: String?
            var http_headers: [String: String]?
            var env_http_headers: [String: String]?
        }
    }

    private func codex(_ object: [String: Any]) throws -> (CodexConfig, CodexConfig.Provider) {
        guard var text = object["config"] as? String else { throw TaskProviderError.invalidConfiguration }
        // JSONSerialization can bridge an NSString without contiguous UTF-8 storage;
        // TOMLDecoder's token reader requires native contiguous storage.
        text.makeContiguousUTF8()
        guard let config = try? TOMLDecoder().decode(CodexConfig.self, from: text),
              let name = config.model_provider, let provider = config.model_providers?[name],
              provider.wire_api == nil || provider.wire_api == "responses" else {
            throw TaskProviderError.invalidConfiguration
        }
        return (config, provider)
    }

    private func baseURL(_ value: String?) throws -> String {
        guard let value, let url = URLComponents(string: value),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host?.isEmpty == false,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            throw TaskProviderError.invalidConfiguration
        }
        return value
    }

    private func binding(app: TaskProviderApp, id: String, name: String, object: [String: Any]) throws -> TaskProviderBinding {
        switch app {
        case .claude:
            guard let env = object["env"] as? [String: String] else { throw TaskProviderError.invalidConfiguration }
            let aliases = env.filter { ["ANTHROPIC_DEFAULT_OPUS_MODEL", "ANTHROPIC_DEFAULT_SONNET_MODEL", "ANTHROPIC_DEFAULT_HAIKU_MODEL"].contains($0.key) }
            return TaskProviderBinding(app: app, id: id, name: name, baseURL: try baseURL(env["ANTHROPIC_BASE_URL"]),
                                       model: env["ANTHROPIC_MODEL"] ?? object["model"] as? String, modelAliases: aliases)
        case .codex:
            let (config, provider) = try codex(object)
            let headers = Set((provider.http_headers ?? [:]).keys).union((provider.env_http_headers ?? [:]).keys).sorted()
            let allowed = CharacterSet(charactersIn: "!#$%&'*+-.^_`|~0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
            guard headers.allSatisfy({ !$0.isEmpty && $0.unicodeScalars.allSatisfy(allowed.contains) }) else {
                throw TaskProviderError.invalidConfiguration
            }
            return TaskProviderBinding(app: app, id: id, name: name, baseURL: try baseURL(provider.base_url),
                                       model: config.model, headerNames: headers)
        }
    }

    func binding(app: TaskProviderApp, id: String) throws -> TaskProviderBinding {
        let (name, object) = try record(app: app, id: id)
        return try binding(app: app, id: id, name: name, object: object)
    }

    func credentials(for bound: TaskProviderBinding, environment: [String: String]) throws -> TaskProviderCredentials {
        let (name, object) = try record(app: bound.app, id: bound.id)
        let current = try binding(app: bound.app, id: bound.id, name: name, object: object)
        guard current.baseURL == bound.baseURL, current.headerNames == bound.headerNames else {
            throw TaskProviderError.changed
        }
        var key: String?, headers: [String: String] = [:]
        switch bound.app {
        case .claude:
            let env = object["env"] as? [String: String] ?? [:]
            key = [env["ANTHROPIC_AUTH_TOKEN"], env["ANTHROPIC_API_KEY"]].compactMap { $0 }.first { !$0.isEmpty }
            // Additional opaque auth headers need their own transport; never silently drop them.
            if let custom = env["ANTHROPIC_CUSTOM_HEADERS"], !custom.isEmpty { throw TaskProviderError.invalidConfiguration }
        case .codex:
            let (_, provider) = try codex(object)
            let auth = object["auth"] as? [String: Any] ?? [:]
            key = [provider.env_key.flatMap { environment[$0] }, provider.experimental_bearer_token, auth["OPENAI_API_KEY"] as? String]
                .compactMap { $0 }.first { !$0.isEmpty }
            headers = provider.http_headers ?? [:]
            for (header, variable) in provider.env_http_headers ?? [:] {
                guard let value = environment[variable], !value.isEmpty else { throw TaskProviderError.credentials }
                headers[header] = value
            }
        }
        guard let key, !key.isEmpty, !key.contains(where: \.isNewline),
              headers.values.allSatisfy({ !$0.contains(where: \.isNewline) }) else { throw TaskProviderError.credentials }
        return TaskProviderCredentials(key: key, headers: headers)
    }
}
