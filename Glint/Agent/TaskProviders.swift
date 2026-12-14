import Foundation

/// The UI reads names only. Full configuration and credentials stay on the CLI side.
enum TaskProviders {
    static func binding(app: TaskProviderApp, id: String) throws -> TaskProviderBinding {
        try TaskProviderCatalog.load(app: app).validate(id)
        let process = Process()
        process.executableURL = ControlCLIIntegration.executableURL
        process.arguments = ["provider", "describe", app.rawValue, id]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw TaskProviderError.database }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let binding = try? JSONDecoder().decode(TaskProviderBinding.self, from: data) else {
            throw TaskProviderError.invalidConfiguration
        }
        return binding
    }
}

/// Preferences deliberately cannot represent endpoints, credentials or headers.
struct StartProviderPreferences: Codable, Equatable {
    var providers: [CCSwitchProviderName] = []
    var defaultID: String?

    static let claudeKey = "glint.backlog.claudeProviders"
    static let codexKey = "glint.backlog.codexProviders"

    static func key(_ app: TaskProviderApp) -> String { app == .claude ? claudeKey : codexKey }

    static func decode(_ text: String) -> Self {
        (try? JSONDecoder().decode(Self.self, from: Data(text.utf8))) ?? Self()
    }

    var encoded: String { String(decoding: try! JSONEncoder().encode(self), as: UTF8.self) }

    static func load(_ app: TaskProviderApp, defaults: UserDefaults = .standard) -> Self {
        decode(defaults.string(forKey: key(app)) ?? "{}")
    }

    mutating func setEnabled(_ provider: CCSwitchProviderName, _ enabled: Bool) {
        providers.removeAll { $0.id == provider.id }
        if enabled { providers.append(provider) }
        else if defaultID == provider.id { defaultID = nil }
    }
}

/// A nil ID is an explicit opt-out; the default is resolved only when starting.
enum StartProviderSelection: Equatable {
    case configuredDefault, current, provider(String)

    func selectedID(defaultID: String?) -> String? {
        switch self {
        case .configuredDefault: return defaultID
        case .current: return nil
        case .provider(let id): return id
        }
    }
}

struct TaskProviderCatalog {
    enum Availability { case available, notInstalled, unreadable }
    var availability: Availability
    var providers: [CCSwitchProviderName] = []

    static func load(app: TaskProviderApp, reader: CCSwitchProviders = CCSwitchProviders()) -> Self {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: reader.database.path)
        } catch {
            let missing = (error as NSError).domain == NSCocoaErrorDomain
                && (error as NSError).code == NSFileReadNoSuchFileError
            return Self(availability: missing ? .notInstalled : .unreadable)
        }
        do { return Self(availability: .available, providers: try reader.names(app: app)) }
        catch { return Self(availability: .unreadable) }
    }

    func validate(_ id: String) throws {
        guard availability == .available else { throw TaskProviderError.database }
        guard providers.contains(where: { $0.id == id }) else { throw TaskProviderError.missing }
    }

    // Deleted selections remain visible and selectable so they cannot silently fall back.
    func selected(_ preferences: StartProviderPreferences) -> [CCSwitchProviderName] {
        var selected = preferences.providers.map { saved in providers.first { $0.id == saved.id } ?? saved }
        if let id = preferences.defaultID, !selected.contains(where: { $0.id == id }) {
            selected.append(providers.first { $0.id == id } ?? CCSwitchProviderName(id: id, name: id))
        }
        return selected
    }

    func menuProviders(_ preferences: StartProviderPreferences) -> [CCSwitchProviderName] {
        availability == .notInstalled ? [] : selected(preferences)
    }

    func defaultID(_ preferences: StartProviderPreferences) -> String? {
        availability == .notInstalled ? nil : preferences.defaultID
    }

    func initialSelection(_ preferences: StartProviderPreferences) -> StartProviderSelection {
        defaultID(preferences).map { .provider($0) } ?? .current
    }

    func label(_ provider: CCSwitchProviderName) -> String {
        providers.contains(where: { $0.id == provider.id }) ? provider.name
            : provider.name + " · " + String(localized: "Unavailable provider")
    }

    func warning(_ preferences: StartProviderPreferences) -> String? {
        switch availability {
        case .notInstalled:
            return String(localized: "CC Switch database not found. Starts use the current configuration.")
        case .unreadable:
            return String(localized: "Cannot read CC Switch. Selected providers will stop with an error at start.")
        case .available:
            if selected(preferences).contains(where: { saved in !providers.contains { $0.id == saved.id } }) {
                return String(localized: "A selected provider was deleted in CC Switch. Choose another provider or use the current configuration.")
            }
            return nil
        }
    }
}
