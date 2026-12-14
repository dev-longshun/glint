import XCTest
import SQLite3
@testable import Glint

final class TaskProviderTests: XCTestCase {
    private var directory: URL!
    private var providers: CCSwitchProviders!
    private let claudeKey = "fixture-claude-secret-not-a-real-key"
    private let codexKey = "fixture-codex-secret-not-a-real-key"
    private let headerSecret = "fixture-header-secret-not-a-real-token"

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("glint-provider-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let databaseDirectory = directory.appendingPathComponent(".cc-switch")
        try FileManager.default.createDirectory(at: databaseDirectory, withIntermediateDirectories: true)
        providers = CCSwitchProviders(database: databaseDirectory.appendingPathComponent("cc-switch.db"))
        try sql("CREATE TABLE providers(id TEXT,app_type TEXT,name TEXT,settings_config TEXT,sort_index INTEGER,PRIMARY KEY(id,app_type))")
        try insert(.claude, object: ["env": ["ANTHROPIC_AUTH_TOKEN": claudeKey,
                                            "ANTHROPIC_BASE_URL": "https://claude.example.test",
                                            "ANTHROPIC_DEFAULT_OPUS_MODEL": "relay-opus"], "model": "opus"])
        try insert(.codex, object: ["auth": ["OPENAI_API_KEY": codexKey], "config": """
        model_provider = "custom.with.dot"
        model = "relay-codex"
        [model_providers."custom.with.dot"]
        name = "A quoted provider"
        base_url = "https://codex.example.test/v1"
        requires_openai_auth = true
        wire_api = "responses"
        [model_providers."custom.with.dot".http_headers]
        x-openai-actor-authorization = "\(headerSecret)"
        x-custom-header = "value with spaces and # not a comment"
        """])
    }

    override func tearDownWithError() throws {
        if let directory { try FileManager.default.removeItem(at: directory) }
    }

    private func sql(_ statement: String, values: [String] = []) throws {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(providers.database.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        var query: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, statement, -1, &query, nil), SQLITE_OK)
        defer { sqlite3_finalize(query) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in values.enumerated() {
            XCTAssertEqual(sqlite3_bind_text(query, Int32(index + 1), value, -1, transient), SQLITE_OK)
        }
        XCTAssertEqual(sqlite3_step(query), SQLITE_DONE)
    }

    private func insert(_ app: TaskProviderApp, object: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        try sql("INSERT OR REPLACE INTO providers VALUES(?,?,?,?,0)",
                values: ["fixture", app.rawValue, "Provider \(app.rawValue)", String(decoding: data, as: UTF8.self)])
    }

    private func assertNoCredentials(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        for secret in [claudeKey, codexKey, headerSecret] {
            XCTAssertFalse(text.contains(secret), "Credential escaped its environment/pipe", file: file, line: line)
        }
    }

    func testReadOnlyCatalogAndClaudeParsing() throws {
        let before = try Data(contentsOf: providers.database)
        XCTAssertEqual(try providers.names(app: .claude).map(\.name), ["Provider claude"])
        let binding = try providers.binding(app: .claude, id: "fixture")
        XCTAssertEqual(binding.baseURL, "https://claude.example.test")
        XCTAssertEqual(binding.model, "opus")
        XCTAssertEqual(binding.modelAliases, ["ANTHROPIC_DEFAULT_OPUS_MODEL": "relay-opus"])
        XCTAssertEqual(try providers.credentials(for: binding, environment: [:]).key, claudeKey)
        XCTAssertEqual(try Data(contentsOf: providers.database), before)
        assertNoCredentials(String(decoding: try JSONEncoder().encode(binding), as: UTF8.self))
    }

    func testCodexEmbeddedTOMLAndHeaders() throws {
        let binding = try providers.binding(app: .codex, id: "fixture")
        XCTAssertEqual(binding.baseURL, "https://codex.example.test/v1")
        XCTAssertEqual(binding.model, "relay-codex")
        XCTAssertEqual(binding.headerNames, ["x-custom-header", "x-openai-actor-authorization"])
        let credentials = try providers.credentials(for: binding, environment: [:])
        XCTAssertEqual(credentials.headers["x-openai-actor-authorization"], headerSecret)
        XCTAssertEqual(credentials.headers["x-custom-header"], "value with spaces and # not a comment")
        let plan = try TaskProviderLaunch.prepare(binding: binding, executable: "codex", arguments: ["--no-daemon"],
                                                 inherited: ["CODEX_HOME": "/tmp/custom-codex", "GLINT_PANE_ID": "pane"],
                                                 helper: "/app/glint", providers: providers)
        assertNoCredentials(plan.arguments.joined(separator: " "))
        XCTAssertEqual(plan.environment["GLINT_TASK_CODEX_KEY"], codexKey)
        XCTAssertEqual(plan.environment["GLINT_TASK_CODEX_HEADER_1"], headerSecret)
        XCTAssertEqual(plan.environment["CODEX_HOME"], "/tmp/custom-codex")
        XCTAssertEqual(plan.environment["GLINT_PANE_ID"], "pane")
        XCTAssertTrue(plan.arguments.contains("--no-daemon"))
        XCTAssertTrue(plan.arguments.contains { $0.hasSuffix(".requires_openai_auth=false") })
        XCTAssertTrue(plan.arguments.contains {
            $0.hasSuffix(#".env_http_headers={"x-custom-header"="GLINT_TASK_CODEX_HEADER_0","x-openai-actor-authorization"="GLINT_TASK_CODEX_HEADER_1"}"#)
        })
    }

    func testClaudeOverrideContainsNoSecretAndNeutralizesOtherAuth() throws {
        let binding = try providers.binding(app: .claude, id: "fixture")
        let global = directory.appendingPathComponent("settings.json")
        let old = Data(#"{"env":{"ANTHROPIC_AUTH_TOKEN":"other-token","ANTHROPIC_API_KEY":"other-key","ANTHROPIC_BASE_URL":"https://other.invalid"},"hooks":{"Stop":[]}}"#.utf8)
        try old.write(to: global)
        let plan = try TaskProviderLaunch.prepare(binding: binding, executable: "claude", arguments: ["--dangerously-skip-permissions"],
                                                 inherited: ["ANTHROPIC_AUTH_TOKEN": "other-token", "CLAUDE_CODE_OAUTH_TOKEN": "oauth", "GLINT_PANE_ID": "pane"],
                                                 helper: "/app with spaces/glint", providers: providers)
        let index = try XCTUnwrap(plan.arguments.firstIndex(of: "--settings"))
        let settings = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(plan.arguments[index + 1].utf8)) as? [String: Any])
        let overrides = try XCTUnwrap(settings["env"] as? [String: String])
        XCTAssertEqual(overrides["ANTHROPIC_AUTH_TOKEN"], "")
        XCTAssertEqual(overrides["ANTHROPIC_API_KEY"], "")
        XCTAssertEqual(overrides["CLAUDE_CODE_OAUTH_TOKEN"], "")
        XCTAssertEqual(overrides["ANTHROPIC_BASE_URL"], binding.baseURL)
        XCTAssertEqual(settings["apiKeyHelper"] as? String, "'/app with spaces/glint' provider key claude 'fixture'")
        XCTAssertNil(settings["hooks"], "Leave Glint/user hooks merged in")
        XCTAssertNil(plan.environment["ANTHROPIC_AUTH_TOKEN"])
        XCTAssertEqual(plan.environment["GLINT_PANE_ID"], "pane")
        XCTAssertEqual(try TaskProviderBinding.decode(XCTUnwrap(plan.environment[TaskProviderBinding.environmentKey])), binding)
        assertNoCredentials(plan.arguments.joined(separator: " "))
        assertNoCredentials(plan.environment.description)
        XCTAssertEqual(try Data(contentsOf: global), old)
    }

    func testCodexOverridesAreValidTOMLIncludingURLAndQuotedHeaders() throws {
        let binding = try providers.binding(app: .codex, id: "fixture")
        let plan = try TaskProviderLaunch.prepare(binding: binding, executable: "codex", arguments: [], inherited: [:],
                                                 helper: "/app/glint", providers: providers)
        let overrides = plan.arguments.indices.compactMap { index in
            plan.arguments[index] == "-c" ? plan.arguments[index + 1] : nil
        }.joined(separator: "\n")
        XCTAssertTrue(overrides.contains(".env_http_headers={"))
        for entry in overrides.split(separator: "\n") {
            XCTAssertFalse(entry.split(separator: "=", maxSplits: 1)[0].contains("\""), "Codex does not unquote -c key paths")
        }
        try insert(.codex, object: ["config": overrides])
        let parsed = try providers.binding(app: .codex, id: "fixture")
        XCTAssertEqual(parsed.baseURL, binding.baseURL)
        XCTAssertEqual(parsed.headerNames, binding.headerNames)
        let credentials = try providers.credentials(for: parsed, environment: plan.environment)
        XCTAssertEqual(credentials.key, codexKey)
        XCTAssertEqual(credentials.headers["x-openai-actor-authorization"], headerSecret)
        assertNoCredentials(overrides)
    }

    func testDefaultLaunchIsByteForByteUnchangedAndDoesNotReadDatabase() throws {
        let missing = CCSwitchProviders(database: directory.appendingPathComponent("missing.db"))
        for command in ["claude", "codex"] {
            let args = ["--model", "exact-model", "a prompt with spaces"]
            let env = ["PATH": "/bin", "CODEX_HOME": "/custom", "GLINT_PANE_ID": "pane", "UNCHANGED": "value"]
            let plan = try TaskProviderLaunch.prepare(binding: nil, executable: command, arguments: args,
                                                     inherited: env, helper: "/unused", providers: missing)
            XCTAssertEqual(plan.executable, command)
            XCTAssertEqual(plan.arguments, args)
            XCTAssertEqual(plan.environment, env)
            XCTAssertTrue(plan.injectedEnvironmentNames.isEmpty)
        }
        XCTAssertEqual(BacklogStart.commandLine(BacklogStart.withModel("claude", "opus"), promptFile: URL(fileURLWithPath: "/tmp/p.md")),
                       "claude --model opus \"$(cat '/tmp/p.md')\"")
        XCTAssertEqual(BacklogStart.launchCommand("codex", agent: .codex), "codex --no-daemon")
        XCTAssertEqual(PairStart.reviewerCommandLine("claude --model opus", promptFile: URL(fileURLWithPath: "/tmp/p.md")),
                       "claude --model opus \"$(cat '/tmp/p.md')\" --disallowedTools Edit Write NotebookEdit Agent Task Grep Glob")
    }

    func testExplicitProviderAndOriginalModelPrecedence() throws {
        let defaults = UserDefaults(suiteName: "provider-models-\(UUID())")!
        defaults.set("old-default", forKey: BacklogStart.claudeDefaultModelKey)
        defer { defaults.removeObject(forKey: BacklogStart.claudeDefaultModelKey) }
        let lookup = { (app: TaskProviderApp, id: String) in try self.providers.binding(app: app, id: id) }
        XCTAssertEqual(try StartModels(claude: "explicit", claudeProvider: .provider("fixture")).providerBinding(.claude, defaults: defaults, lookup: lookup)?.model, "explicit")
        XCTAssertEqual(try StartModels(claudeProvider: .provider("fixture")).providerBinding(.claude, defaults: defaults, lookup: lookup)?.model, "opus")
        XCTAssertEqual(try StartModels().providerBinding(.claude, defaults: defaults, lookup: { _, _ in
            XCTFail("Default must not open CC Switch"); throw TaskProviderError.database
        }), nil)
        var noModel = try lookup(.claude, "fixture")
        noModel.model = nil
        XCTAssertEqual(noModel.selecting(model: nil, fallback: "old-default").model, "old-default")
        XCTAssertEqual(StartModels().resolved(.claude, defaults), "old-default")
    }

    private func withPreferences(_ body: (UserDefaults) throws -> Void) rethrows {
        let suite = "provider-preferences-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    private func configureDefaults(_ defaults: UserDefaults) throws {
        for app in TaskProviderApp.allCases {
            let preferences = StartProviderPreferences(providers: try providers.names(app: app), defaultID: "fixture")
            defaults.set(preferences.encoded, forKey: StartProviderPreferences.key(app))
        }
    }

    func testCurrentProviderDefaultLeavesCommandsByteForByteUnchanged() throws {
        try withPreferences { defaults in
            for agent in [StartAgent.claude, .codex] {
                let app: TaskProviderApp = agent == .claude ? .claude : .codex
                let preferences = StartProviderPreferences.load(app, defaults: defaults)
                let catalog = TaskProviderCatalog.load(app: app, reader: providers)
                XCTAssertEqual(catalog.initialSelection(preferences), .current)
                XCTAssertTrue(catalog.menuProviders(preferences).isEmpty)
                let checkedButCurrent = StartProviderPreferences(providers: try providers.names(app: app))
                defaults.set(checkedButCurrent.encoded, forKey: StartProviderPreferences.key(app))
                XCTAssertEqual(catalog.initialSelection(checkedButCurrent), .current)
                XCTAssertEqual(catalog.menuProviders(checkedButCurrent).map(\.id), ["fixture"])
                let models = StartModels()
                let binding = try models.providerBinding(agent, defaults: defaults, providers: providers, lookup: { _, _ in
                    XCTFail("Current configuration must not resolve a provider"); throw TaskProviderError.database
                })
                XCTAssertNil(binding)
                let original = BacklogStart.launchCommand(app.rawValue, agent: agent)
                let command = binding.map { $0.command(original, helper: "/test/glint") } ?? original
                XCTAssertEqual(command, agent == .claude ? "claude" : "codex --no-daemon")
                let plan = try TaskProviderLaunch.prepare(binding: binding, executable: app.rawValue, arguments: ["--model", "original"],
                                                         inherited: ["EXISTING": "untouched"], helper: "/test/glint", providers: providers)
                XCTAssertEqual(plan.arguments, ["--model", "original"])
                XCTAssertEqual(plan.environment, ["EXISTING": "untouched"])
            }
        }
    }

    func testConfiguredDefaultsPreselectFilteredMenuAndBindBothAgents() throws {
        try withPreferences { defaults in
            try configureDefaults(defaults)
            try sql("INSERT INTO providers VALUES('unselected','claude','Not checked','{}',1)")
            for agent in [StartAgent.claude, .codex] {
                let app: TaskProviderApp = agent == .claude ? .claude : .codex
                let preferences = StartProviderPreferences.load(app, defaults: defaults)
                let catalog = TaskProviderCatalog.load(app: app, reader: providers)
                XCTAssertEqual(catalog.menuProviders(preferences).map(\.id), ["fixture"])
                let selected = catalog.initialSelection(preferences)
                XCTAssertEqual(selected, .provider("fixture"))
                let models = StartModels(claudeProvider: selected, codexProvider: selected)
                let lookup = { (app: TaskProviderApp, id: String) in try self.providers.binding(app: app, id: id) }
                let fromMenu = try models.providerBinding(agent, defaults: defaults, providers: providers, lookup: lookup)
                let fromClick = try StartModels().providerBinding(agent, defaults: defaults, providers: providers, lookup: lookup)
                XCTAssertEqual(fromMenu, fromClick)
                XCTAssertEqual(fromClick?.id, "fixture")
                XCTAssertEqual(fromClick?.app, app)
                XCTAssertEqual(fromClick?.model, app == .claude ? "opus" : "relay-codex")
                XCTAssertNil(try StartModels(claudeProvider: .current, codexProvider: .current)
                    .providerBinding(agent, defaults: defaults, providers: providers, lookup: lookup))
            }
        }
    }

    func testDeletedDefaultRemainsVisibleAndStopsStart() throws {
        try withPreferences { defaults in
            try configureDefaults(defaults)
            try sql("DELETE FROM providers WHERE app_type='claude'")
            let preferences = StartProviderPreferences.load(.claude, defaults: defaults)
            let catalog = TaskProviderCatalog.load(app: .claude, reader: providers)
            XCTAssertEqual(catalog.initialSelection(preferences), .provider("fixture"))
            XCTAssertEqual(catalog.menuProviders(preferences).map(\.name), ["Provider claude"])
            XCTAssertNotNil(catalog.warning(preferences))
            XCTAssertThrowsError(try StartModels().providerBinding(.claude, defaults: defaults, providers: providers)) { error in
                guard case TaskProviderError.missing = error else { return XCTFail("Expected missing provider, got \(error)") }
            }
            let selected = catalog.initialSelection(preferences)
            XCTAssertThrowsError(try StartModels(claudeProvider: selected).providerBinding(.claude, defaults: defaults,
                providers: providers, lookup: { try self.providers.binding(app: $0, id: $1) })) { error in
                guard case TaskProviderError.missing = error else { return XCTFail("Expected missing provider") }
            }
            XCTAssertEqual(StartProviderPreferences.load(.claude, defaults: defaults), preferences)
        }
    }

    func testUnreadableDatabaseKeepsDefaultAndStopsStart() throws {
        try withPreferences { defaults in
            try configureDefaults(defaults)
            try sql("DROP TABLE providers")
            let preferences = StartProviderPreferences.load(.codex, defaults: defaults)
            let catalog = TaskProviderCatalog.load(app: .codex, reader: providers)
            XCTAssertEqual(catalog.availability, .unreadable)
            XCTAssertEqual(catalog.initialSelection(preferences), .provider("fixture"))
            XCTAssertEqual(catalog.menuProviders(preferences).map(\.id), ["fixture"])
            XCTAssertNotNil(catalog.warning(preferences))
            XCTAssertThrowsError(try StartModels().providerBinding(.codex, defaults: defaults, providers: providers)) { error in
                guard case TaskProviderError.database = error else { return XCTFail("Expected database error") }
            }
        }
    }

    func testMissingDatabaseOffersOnlyCurrentWithoutChangingSavedPreferences() throws {
        try withPreferences { defaults in
            try configureDefaults(defaults)
            let missing = CCSwitchProviders(database: directory.appendingPathComponent("not-installed.db"))
            for agent in [StartAgent.claude, .codex] {
                let app: TaskProviderApp = agent == .claude ? .claude : .codex
                let preferences = StartProviderPreferences.load(app, defaults: defaults)
                let catalog = TaskProviderCatalog.load(app: app, reader: missing)
                XCTAssertEqual(catalog.availability, .notInstalled)
                XCTAssertEqual(catalog.initialSelection(preferences), .current)
                XCTAssertTrue(catalog.menuProviders(preferences).isEmpty)
                XCTAssertNotNil(catalog.warning(preferences))
                XCTAssertNil(try StartModels().providerBinding(agent, defaults: defaults, providers: missing))
                XCTAssertEqual(StartProviderPreferences.load(app, defaults: defaults), preferences)
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: missing.database.path))
        }
    }

    func testProviderPreferencesStoreOnlyIDsAndNames() throws {
        try withPreferences { defaults in
            try configureDefaults(defaults)
            for app in TaskProviderApp.allCases {
                let text = try XCTUnwrap(defaults.string(forKey: StartProviderPreferences.key(app)))
                assertNoCredentials(text)
                let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
                XCTAssertEqual(Set(object.keys), ["providers", "defaultID"])
                let selected = try XCTUnwrap(object["providers"] as? [[String: String]])
                XCTAssertEqual(Set(try XCTUnwrap(selected.first).keys), ["id", "name"])
                var preferences = StartProviderPreferences.load(app, defaults: defaults)
                preferences.setEnabled(try XCTUnwrap(preferences.providers.first), false)
                XCTAssertNil(preferences.defaultID)
                XCTAssertTrue(preferences.providers.isEmpty)
            }
        }
    }

    func testBoundModelReplacesModelFromLaunchAliasAndResume() throws {
        for app in TaskProviderApp.allCases {
            let binding = try providers.binding(app: app, id: "fixture").selecting(model: "task-model", fallback: "fallback")
            for previous in [["--model", "old-model"], ["--model=old-model"], ["-m", "old-model"], ["-mold-model"]] {
                let plan = try TaskProviderLaunch.prepare(binding: binding, executable: app.rawValue,
                                                         arguments: [app == .claude ? "--resume" : "resume", "session"] + previous, inherited: [:],
                                                         helper: "/app/glint", providers: providers)
                XCTAssertFalse(plan.arguments.contains { $0.contains("old-model") })
                let index = try XCTUnwrap(plan.arguments.firstIndex(of: "--model"))
                XCTAssertEqual(plan.arguments[index + 1], "task-model")
            }
        }
    }

    func testMissingMalformedAndChangedProvidersFailClosed() throws {
        XCTAssertThrowsError(try providers.binding(app: .claude, id: "missing"))
        let bound = try providers.binding(app: .claude, id: "fixture")
        try insert(.claude, object: ["env": ["ANTHROPIC_BASE_URL": "https://changed.example", "ANTHROPIC_AUTH_TOKEN": claudeKey]])
        XCTAssertThrowsError(try providers.credentials(for: bound, environment: [:]))
        try insert(.codex, object: ["config": "not = [valid TOML \(headerSecret)"])
        XCTAssertThrowsError(try providers.binding(app: .codex, id: "fixture")) { error in
            self.assertNoCredentials(error.localizedDescription)
        }
        try sql("DELETE FROM providers WHERE app_type='claude'")
        XCTAssertThrowsError(try providers.credentials(for: bound, environment: [:]))
        XCTAssertThrowsError(try TaskProviderBinding.decode("corrupt"))
    }

    func testPairFirstRoundResumeAndSpecContainNoSecrets() throws {
        let binding = try providers.binding(app: .codex, id: "fixture")
        let run = PairRun(number: 207, backlogDirectory: directory)
        XCTAssertTrue(run.prepare(project: directory.path, fresh: true, codexModel: binding.model, codexProvider: binding))
        let data = try Data(contentsOf: run.specFile)
        assertNoCredentials(String(decoding: data, as: UTF8.self))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let persisted = try JSONDecoder().decode(TaskProviderBinding.self, from: JSONSerialization.data(withJSONObject: XCTUnwrap(object["provider"])))
        XCTAssertEqual(persisted, binding)
        XCTAssertTrue(run.prepare(project: directory.path, fresh: false))
        XCTAssertEqual(try run.savedProvider(), binding, "Reopening must not reset a bound run to the default provider")
        for args in [["exec", "--json", "-"], ["exec", "resume", "--json", UUID().uuidString, "-"]] {
            let env = TaskProviderLaunch.pairEnvironment(["GLINT_PANE_ID": "reviewer", "GLINT_AGENT_SOCK": "sock", "GLINT_PANE_FILE": "file",
                                                         TaskProviderBinding.environmentKey: "reviewer binding", "CODEX_HOME": "/custom"])
            let plan = try TaskProviderLaunch.prepare(binding: persisted, executable: "codex", arguments: args, inherited: env,
                                                     helper: "/app/glint", providers: providers)
            for key in ["GLINT_PANE_ID", "GLINT_AGENT_SOCK", "GLINT_PANE_FILE", TaskProviderBinding.environmentKey] {
                XCTAssertNil(plan.environment[key])
            }
            XCTAssertEqual(plan.environment["CODEX_HOME"], "/custom")
            assertNoCredentials(plan.arguments.joined(separator: " "))
        }
    }

    private func runCLI(_ arguments: [String], environment: [String: String]) throws -> (Int32, String, String) {
        let process = Process()
        process.executableURL = ControlCLIIntegration.executableURL
        process.arguments = arguments
        process.currentDirectoryURL = directory
        var childEnvironment = environment
        childEnvironment["LLVM_PROFILE_FILE"] = directory.appendingPathComponent("cli-%p.profraw").path
        process.environment = childEnvironment
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let error = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self), String(decoding: error, as: UTF8.self))
    }

    func testCLIExecAndKeyHelperUseOnlyPrivateEnvironmentOrPipe() throws {
        let bin = directory.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let fake = #"""
        #!/usr/bin/python3
        import json, os, subprocess, sys
        args = sys.argv[1:]
        key = None
        if os.path.basename(sys.argv[0]) == "claude":
            settings = json.loads(args[args.index("--settings") + 1])
            key = subprocess.check_output(settings["apiKeyHelper"], shell=True, text=True).strip()
        print(json.dumps({"arguments": args, "environment": dict(os.environ), "helperKey": key}))
        """#
        for app in TaskProviderApp.allCases {
            let url = bin.appendingPathComponent(app.rawValue)
            try fake.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }
        let originalDB = try Data(contentsOf: providers.database)
        for app in TaskProviderApp.allCases {
            let binding = try providers.binding(app: app, id: "fixture")
            let environment = ["HOME": directory.path, "PATH": bin.path + ":/usr/bin:/bin", "ZDOTDIR": directory.path,
                               "CODEX_HOME": directory.appendingPathComponent("custom-codex").path,
                               "GLINT_PANE_ID": "pane", TaskProviderBinding.environmentKey: binding.encoded,
                               "ANTHROPIC_AUTH_TOKEN": "unrelated-token", "CLAUDE_CODE_OAUTH_TOKEN": "unrelated-oauth"]
            let args = ["launch", app.rawValue, "fixture", "--command", app.rawValue, "--", "prompt with spaces"]
            let (code, output, error) = try runCLI(["provider"] + args, environment: environment)
            XCTAssertEqual(code, 0, error)
            let report = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any])
            let agentArgs = try XCTUnwrap(report["arguments"] as? [String])
            let agentEnv = try XCTUnwrap(report["environment"] as? [String: String])
            assertNoCredentials(agentArgs.joined(separator: " "))
            assertNoCredentials(error)
            XCTAssertEqual(agentEnv["GLINT_PANE_ID"], "pane", "Interactive hooks must remain intact")
            XCTAssertTrue(agentArgs.contains("prompt with spaces"))
            if app == .claude {
                XCTAssertEqual(report["helperKey"] as? String, claudeKey)
                XCTAssertNil(agentEnv["ANTHROPIC_AUTH_TOKEN"])
                XCTAssertNil(agentEnv["CLAUDE_CODE_OAUTH_TOKEN"])
                assertNoCredentials(agentEnv.description)
            } else {
                XCTAssertTrue(agentArgs.contains("--no-daemon"))
                XCTAssertEqual(agentEnv["GLINT_TASK_CODEX_KEY"], codexKey)
                XCTAssertEqual(agentEnv["GLINT_TASK_CODEX_HEADER_1"], headerSecret)
                XCTAssertEqual(agentEnv["CODEX_HOME"], environment["CODEX_HOME"])
            }
            let dry = try runCLI(["provider", "dry-run"] + Array(args.dropFirst()), environment: environment)
            XCTAssertEqual(dry.0, 0, dry.2)
            assertNoCredentials(dry.1 + dry.2)
            XCTAssertTrue(dry.1.contains("***"))

            for flags in [["--settings", "{}"], ["-cmodel_provider=other"], ["--setting-sources=user"], ["-pother-profile"], ["--"]] {
                let override = try runCLI(["provider"] + args + flags, environment: environment)
                XCTAssertNotEqual(override.0, 0, "A tail argument cannot undo isolation")
                assertNoCredentials(override.1 + override.2)
            }
        }
        XCTAssertEqual(try Data(contentsOf: providers.database), originalDB)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent(".claude/settings.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent(".codex/config.toml").path))
    }

    func testPairCLIExecThenResumeKeepBindingAndRemoveReviewerHooks() throws {
        let binding = try providers.binding(app: .codex, id: "fixture")
        let number = 987_654_321_207
        let run = PairRun(number: number, backlogDirectory: directory.appendingPathComponent(".glint/backlog"))
        XCTAssertTrue(run.prepare(project: directory.path, fresh: true, codexModel: binding.model, codexProvider: binding))
        let bin = directory.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let executable = bin.appendingPathComponent("codex")
        let session = UUID().uuidString
        let fake = #"""
        #!/usr/bin/python3
        import json, os, pathlib, sys
        args = sys.argv[1:]
        assert args[0] == "exec"
        assert ("resume" in args) == (os.environ["EXPECT_RESUME"] == "yes")
        for name in ["GLINT_PANE_ID", "GLINT_AGENT_SOCK", "GLINT_PANE_FILE", "GLINT_TASK_PROVIDER_BINDING"]:
            assert name not in os.environ
        assert os.environ["GLINT_TASK_CODEX_KEY"] == "\#(codexKey)"
        assert os.environ["GLINT_TASK_CODEX_HEADER_1"] == "\#(headerSecret)"
        assert os.environ["CODEX_HOME"].endswith("custom-codex")
        for secret in ["\#(codexKey)", "\#(headerSecret)"]:
            assert secret not in " ".join(args)
        assert "glint_task_" in " ".join(args)
        assert "relay-codex" in args
        sys.stdin.read()
        pathlib.Path(args[args.index("-o") + 1]).write_text("safe-done")
        print(json.dumps({"type": "thread.started", "thread_id": "\#(session)"}))
        print(json.dumps({"type": "turn.completed"}))
        """#
        try fake.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        var environment = ["HOME": directory.path, "CFFIXED_USER_HOME": directory.path, "PATH": bin.path + ":/usr/bin:/bin",
                           "CODEX_HOME": directory.appendingPathComponent("custom-codex").path,
                           "GLINT_PANE_ID": "reviewer", "GLINT_AGENT_SOCK": "reviewer-socket", "GLINT_PANE_FILE": "reviewer-file",
                           TaskProviderBinding.environmentKey: "reviewer-binding", "EXPECT_RESUME": "no"]
        for round in 1...2 {
            environment["EXPECT_RESUME"] = round == 1 ? "no" : "yes"
            let result = try runCLI(["pair", "run", String(number), "--text", "a fake task"], environment: environment)
            XCTAssertEqual(result.0, 0, result.2)
            XCTAssertTrue(result.1.contains("safe-done"))
            assertNoCredentials(result.1 + result.2)
            XCTAssertEqual(try String(contentsOf: run.sessionFile).trimmingCharacters(in: .whitespacesAndNewlines), session)
            XCTAssertEqual(try run.savedProvider(), binding)
            for path in [run.logFile, run.specFile, run.statusFile] {
                assertNoCredentials(try String(contentsOf: path))
            }
        }
        try sql("DELETE FROM providers WHERE app_type='codex'")
        let missing = try runCLI(["pair", "run", String(number), "--text", "must stop"], environment: environment)
        XCTAssertNotEqual(missing.0, 0)
        assertNoCredentials(missing.1 + missing.2)
    }

    @MainActor
    func testPanePersistenceRestartAndHibernationUseSameBoundResume() throws {
        for app in TaskProviderApp.allCases {
            let binding = try providers.binding(app: app, id: "fixture")
            var workspace = Workspace.fresh(name: "Task", accentHex: "5E5CE6", symbol: "•")
            let paneID = PaneID(value: 0), kind = try XCTUnwrap(PaneAgentKind(rawValue: app.rawValue))
            let session = UUID().uuidString
            workspace.archived = true
            workspace.isParkedBacklog = true
            workspace.panes[paneID]?.taskProvider = binding
            workspace.panes[paneID]?.lastAgent = app.rawValue
            workspace.panes[paneID]?.sessionIds[app.rawValue] = session
            workspace.panes[paneID]?.codexHome = app == .codex ? "/tmp/custom codex" : nil
            workspace.panes[paneID]?.launchFlags[app.rawValue] = app == .codex ? ["--no-daemon"] : []
            let data = try JSONEncoder().encode(workspace)
            assertNoCredentials(String(decoding: data, as: UTF8.self))
            let restored = try JSONDecoder().decode(Workspace.self, from: data)
            let pane = try XCTUnwrap(restored.panes[paneID])
            XCTAssertEqual(pane.taskProvider, binding)
            XCTAssertNil(pane.startupCommand)
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(TaskProviderBinding.environmentKey))
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(binding.encoded))
            let store = WorkspaceStore(activity: PaneActivityStore())
            store.workspaces = [restored]
            // Explicit backlog restoration does not depend on the machine's restore preferences.
            XCTAssertFalse(store.restoreBacklogWorkspace(restored.id, pairRun: nil))
            XCTAssertEqual(store.workspaces.first?.panes[paneID]?.taskProvider, binding)
            let command = try XCTUnwrap(store.initialCommand(for: .init(workspace: restored.id, pane: paneID)))
            XCTAssertTrue(command.contains("provider launch \(app.rawValue) 'fixture'"))
            assertNoCredentials(command)
            let flags = WorkspaceStore.restoreLaunchFlags(for: kind, captured: pane.launchFlags[app.rawValue] ?? [], alwaysSkip: false)
            // Hibernation and restart call the same agentResumeCommand/restoreCommand path.
            let resume = kind.restoreCommand(sessionId: session, codexHome: pane.codexHome, launchFlags: flags,
                                             provider: pane.taskProvider, helper: "/app/glint")
            XCTAssertTrue(resume.contains(binding.encoded))
            XCTAssertTrue(resume.contains(session))
            if app == .codex {
                XCTAssertTrue(resume.contains("--no-daemon"))
                XCTAssertTrue(resume.hasPrefix("CODEX_HOME='/tmp/custom codex' "))
            }
            assertNoCredentials(resume)
        }
    }
}
