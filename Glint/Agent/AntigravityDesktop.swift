import AppKit

enum AntigravityDesktop {
    @MainActor private static var opening = false

    struct Project: Decodable {
        struct Resources: Decodable {
            struct Resource: Decodable {
                let folderUri: URL?
            }
            let resources: [Resource]
        }

        let id: String
        let name: String
        let projectResources: Resources
    }

    static func projects(for folder: URL, in directory: URL) throws -> [Project] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                               options: .skipsHiddenFiles)
        let target = folder.resolvingSymlinksInPath().path
        return files.compactMap { file -> Project? in
            guard file.pathExtension == "json", let data = try? Data(contentsOf: file),
                  let project = try? JSONDecoder().decode(Project.self, from: data),
                  project.id == file.deletingPathExtension().lastPathComponent,
                  project.id != "default-cli-project",
                  project.projectResources.resources.contains(where: { resource in
                      guard let url = resource.folderUri, url.isFileURL, (url.host ?? "").isEmpty else { return false }
                      return url.resolvingSymlinksInPath().path == target
                  }) else { return nil }
            return project
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private struct CLISettings: Decodable {
        struct Permissions: Decodable {
            let ask: [String]?
            let deny: [String]?
        }
        let permissions: Permissions?
    }

    static func prepareProject(_ selected: Project?, folder: URL, in directory: URL,
                               cliSettings: URL) throws -> (id: String, changed: Bool) {
        let manager = FileManager.default
        let permissions = manager.fileExists(atPath: cliSettings.path)
            ? try JSONDecoder().decode(CLISettings.self, from: Data(contentsOf: cliSettings)).permissions : nil
        let id = selected?.id ?? UUID().uuidString.lowercased()
        let file = directory.appendingPathComponent(id + ".json")
        let original = try selected.map { _ in try Data(contentsOf: file) }
        var record: [String: Any]
        if let original {
            guard let existing = try JSONSerialization.jsonObject(with: original) as? [String: Any],
                  existing["id"] as? String == id else { throw CocoaError(.fileReadCorruptFile) }
            record = existing
        } else {
            let local = folder.resolvingSymlinksInPath()
            guard local.path != "/", local.path != manager.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path else {
                throw CocoaError(.fileWriteNoPermission)
            }
            let uri = URL(fileURLWithPath: local.path, isDirectory: false).absoluteString
            record = ["id": id, "name": local.lastPathComponent, "isWorkspaceOnly": false,
                      "projectResources": ["resources": [["folderUri": uri]]],
                      "permissionGrants": ["v2Migrated": true], "settings": [String: Any]()]
        }
        guard var container = (record["permissionGrants"] ?? [:]) as? [String: Any],
              var grants = (container["permissionGrants"] ?? [:]) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var changed = false
        for (key, additions) in [("ask", permissions?.ask), ("deny", permissions?.deny)] {
            guard let additions, !additions.isEmpty else { continue }
            guard var rules = (grants[key] ?? []) as? [String] else { throw CocoaError(.fileReadCorruptFile) }
            for rule in additions where !rules.contains(rule) {
                rules.append(rule)
                changed = true
            }
            grants[key] = rules
        }
        if changed {
            container["permissionGrants"] = grants
            record["permissionGrants"] = container
        } else if original != nil {
            return (id, false)
        }
        let data = try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .withoutEscapingSlashes])
        if let original {
            guard try Data(contentsOf: file) == original else { throw CocoaError(.fileWriteFileExists) }
            try data.write(to: file, options: .atomic)
        } else {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: file, options: .withoutOverwriting)
        }
        return (id, true)
    }

    static func conversationURL(projectID: String, prompt: String?) -> URL? {
        var link = URLComponents()
        link.scheme = "antigravity"
        link.host = "open"
        var items = [URLQueryItem(name: "project", value: projectID)]
        if let prompt, !prompt.isEmpty { items.append(URLQueryItem(name: "prompt", value: prompt)) }
        link.queryItems = items
        link.percentEncodedQuery = link.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return link.url
    }

    @MainActor
    static func open(folder: String, prompt: String? = nil) {
        guard let path = WebRemoteProjectPath.resolveExistingDirectory(folder) else {
            showError(String(localized: "Project folder not found: \(folder)"))
            return
        }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.antigravity") else {
            showError(String(localized: "Install the Antigravity desktop app. Antigravity IDE and the CLI are separate."))
            return
        }
        guard !opening else { return }
        opening = true
        let gemini = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini")
        let directory = gemini.appendingPathComponent("config/projects")
        let local = URL(fileURLWithPath: path, isDirectory: true)
        Task {
            defer { opening = false }
            do {
                let matches = try await Task.detached(priority: .userInitiated) {
                    try projects(for: local, in: directory)
                }.value
                let selected = choose(matches)
                guard matches.isEmpty || selected != nil else { return }
                let project = try await Task.detached(priority: .userInitiated) {
                    try prepareProject(selected, folder: local, in: directory,
                                       cliSettings: gemini.appendingPathComponent("antigravity-cli/settings.json"))
                }.value
                if project.changed, !NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.antigravity").isEmpty {
                    try await Task.sleep(for: .seconds(1))
                }
                guard let url = conversationURL(projectID: project.id, prompt: prompt) else { return }
                try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init())
            } catch {
                showError(error.localizedDescription)
            }
        }
    }

    @MainActor
    private static func choose(_ projects: [Project]) -> Project? {
        guard projects.count > 1 else { return projects.first }
        let alert = NSAlert()
        alert.messageText = String(localized: "Choose an Antigravity project for this folder")
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 340, height: 26))
        for project in projects { picker.addItem(withTitle: "\(project.name) · \(project.id.prefix(8))") }
        alert.accessoryView = picker
        alert.addButton(withTitle: String(localized: "Open"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return projects[picker.indexOfSelectedItem]
    }

    @MainActor
    private static func showError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Couldn't open a new conversation in Antigravity")
        alert.informativeText = message
        alert.runModal()
    }
}
