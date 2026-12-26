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
        open(folder: folder, prompt: prompt, submit: nil)
    }

    @MainActor
    static func start(folder: String, prompt: String, model: String, onSent: @escaping () -> Void) {
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showError(String(localized: "Add a prompt before using AY Start."))
            return
        }
        guard AXIsProcessTrusted() else {
            let alert = NSAlert()
            alert.messageText = String(localized: "AY Start needs Accessibility access")
            alert.informativeText = String(localized: "Allow Glint in System Settings → Privacy & Security → Accessibility, then try again. Glint uses this to select the model and send the prompt in Antigravity.")
            alert.addButton(withTitle: String(localized: "Open System Settings"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            if alert.runModal() == .alertFirstButtonReturn,
               let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(settings)
            }
            return
        }
        open(folder: folder, prompt: prompt, submit: (model, onSent))
    }

    @MainActor
    private static func open(folder: String, prompt: String?, submit: (model: String, onSent: () -> Void)?) {
        guard let path = WebRemoteProjectPath.resolveExistingDirectory(folder) else {
            showError(String(localized: "Project folder not found: \(folder)"))
            return
        }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.antigravity") else {
            showError(String(localized: "Install the Antigravity desktop app. Antigravity IDE and the CLI are separate."))
            return
        }
        guard !opening else {
            showError(String(localized: "Glint is already opening an Antigravity conversation. Wait for it to finish."))
            return
        }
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
                guard let url = conversationURL(projectID: project.id, prompt: prompt) else { throw URLError(.badURL) }
                if let submit, let prompt {
                    guard let home = conversationURL(projectID: project.id, prompt: nil) else { throw URLError(.badURL) }
                    let running = try await NSWorkspace.shared.open([home], withApplicationAt: app, configuration: .init())
                    guard running.bundleIdentifier == "com.google.antigravity" else { throw AntigravityComposer.Failure.composer }
                    let name = selected?.name ?? local.resolvingSymlinksInPath().lastPathComponent
                    let composer = AntigravityComposer(app: running, project: name, model: submit.model)
                    try await composer.prepare()
                    try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init())
                    try await composer.send(prompt)
                    submit.onSent()
                } else {
                    try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init())
                }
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

struct AntigravityComposer {
    let app: NSRunningApplication
    let project: String
    let model: String

    enum Failure: LocalizedError {
        case composer, draft, model(String), prompt, unconfirmed

        var errorDescription: String? {
            switch self {
            case .composer: String(localized: "Could not verify a new Antigravity conversation in the selected project. Nothing was sent.")
            case .draft: String(localized: "Antigravity already has a draft. Save or clear it, then try AY Start again.")
            case .model(let name): String(localized: "Could not select \(name) in Antigravity. Check the model name in Settings → Agents. Nothing was sent.")
            case .prompt: String(localized: "The Antigravity project, model or prompt did not match. Nothing was sent.")
            case .unconfirmed: String(localized: "Could not confirm delivery. Check Antigravity before starting this to-do again.")
            }
        }
    }

    static func matchesProject(_ label: String, name: String) -> Bool {
        !name.isEmpty && (label == "选择项目，当前：" + name || label == "Select project, current: " + name)
    }

    static func matchesModel(_ label: String, name: String) -> Bool {
        guard !name.isEmpty else { return false }
        if label == name { return true }
        guard label.hasPrefix(name + " ") else { return false }
        let suffix = label.dropFirst(name.count + 1)
        if name == "Orchestrator" { return suffix.hasPrefix("Gemini ") }
        guard let effort = suffix.split(separator: " ").first else { return false }
        return ["低", "中", "高", "极高", "超高", "low", "medium", "high", "extra", "xhigh", "max"].contains(effort.lowercased())
    }

    static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\u{200B}", with: "")
    }

    private static func selectedModel(_ label: String) -> String? {
        for prefix in ["选择模型，当前：", "Select model, current: "] where label.hasPrefix(prefix) {
            return String(label.dropFirst(prefix.count))
        }
        return nil
    }

    private struct Input {
        let editor: AXUIElement
        let picker: AXUIElement
        let send: AXUIElement?
        var model: String? { AntigravityComposer.selectedModel(picker.ayLabel) }
        var text: String? { editor.ayString(kAXValueAttribute).map(AntigravityComposer.normalized) }
    }

    private func input(_ root: AXUIElement) -> Input? {
        guard app.isActive, let focused = root.ayElement(kAXFocusedUIElementAttribute),
              focused.ayString(kAXRoleAttribute) == kAXTextAreaRole,
              let box = focused.ayAncestor({ $0.ayString("AXDOMIdentifier") == "antigravity.agentSidePanelInputBox" }) else { return nil }
        let buttons = box.ayControls().map { (element: $0, label: $0.ayLabel) }
        if let location = buttons.first(where: { $0.label.hasPrefix("智能体运行位置，当前：") || $0.label.hasPrefix("Where the agent runs, current: ") }),
           !["智能体运行位置，当前：此计算机", "Where the agent runs, current: This Computer", "Where the agent runs, current: This computer"].contains(location.label) {
            return nil
        }
        guard buttons.contains(where: { Self.matchesProject($0.label, name: project) }),
              let picker = buttons.first(where: { Self.selectedModel($0.label) != nil })?.element else { return nil }
        let send = buttons.first { ["发送消息", "Send message", "Send Message"].contains($0.label) }?.element
        return Input(editor: focused, picker: picker, send: send)
    }

    private func wait<Value>(_ failure: Failure, seconds: Int = 5, for check: () -> Value?) async throws -> Value {
        let deadline = ContinuousClock.now + .seconds(seconds)
        repeat {
            if let value = check() { return value }
            try await Task.sleep(for: .milliseconds(120))
        } while !app.isTerminated && ContinuousClock.now < deadline
        throw failure
    }

    func prepare() async throws {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 1)
        AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        let current = try await wait(.composer, seconds: 15) { input(root) }
        guard current.text == "" else { throw Failure.draft }
        guard !model.isEmpty, !Self.matchesModel(current.model ?? "", name: model) else { return }
        let menuTitle = current.picker.ayLabel
        guard app.isActive, current.picker.ayPress() else { throw Failure.model(model) }
        let option = try await wait(.model(model)) { () -> AXUIElement? in
            guard app.isActive, let focused = root.ayElement(kAXFocusedUIElementAttribute),
                  let menu = focused.ayAncestor({ $0.ayString(kAXTitleAttribute) == menuTitle }) else { return nil }
            let matches = menu.ayControls().filter {
                $0.ayString(kAXRoleAttribute) == kAXMenuItemRole && Self.matchesModel($0.ayLabel, name: model)
            }
            return matches.count == 1 ? matches.first : nil
        }
        guard app.isActive, current.text == "", option.ayPress() else { throw Failure.model(model) }
        _ = try await wait(.model(model)) {
            app.isActive && Self.matchesModel(current.model ?? "", name: model) && current.text == "" ? true : nil
        }
    }

    func send(_ prompt: String) async throws {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        let expected = Self.normalized(prompt)
        let target = try await wait(.prompt) { () -> Input? in
            guard let current = input(root), current.text == expected, !expected.isEmpty,
                  model.isEmpty || Self.matchesModel(current.model ?? "", name: model),
                  current.send?.ayAttribute(kAXEnabledAttribute) as? Bool == true else { return nil }
            return current
        }
        guard app.isActive, target.text == expected,
              model.isEmpty || Self.matchesModel(target.model ?? "", name: model),
              target.editor.ayAttribute(kAXFocusedAttribute) as? Bool == true,
              target.send?.ayPress() == true else { throw Failure.unconfirmed }
        _ = try await wait(.unconfirmed) {
            if target.text == "" { return true }
            guard let next = root.ayElement(kAXFocusedUIElementAttribute),
                  next.ayString(kAXRoleAttribute) == kAXTextAreaRole,
                  next.ayString(kAXValueAttribute) == "",
                  next.ayAncestor({ $0.ayString("AXDOMIdentifier") == "antigravity.agentSidePanelInputBox" }) != nil else { return nil }
            return true
        }
    }
}

private extension AXUIElement {
    func ayAttribute(_ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, key as CFString, &value) == .success else { return nil }
        return value
    }

    func ayString(_ key: String) -> String? { ayAttribute(key) as? String }

    func ayElement(_ key: String) -> AXUIElement? {
        guard let value = ayAttribute(key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    var ayLabel: String {
        let label = ayString(kAXDescriptionAttribute) ?? ""
        return label.isEmpty ? ayString(kAXTitleAttribute) ?? "" : label
    }

    func ayAncestor(_ matches: (AXUIElement) -> Bool) -> AXUIElement? {
        var node = self
        for _ in 0..<16 {
            guard let parent = node.ayElement(kAXParentAttribute) else { return nil }
            if matches(parent) { return parent }
            node = parent
        }
        return nil
    }

    func ayControls() -> [AXUIElement] {
        let children = ayAttribute(kAXChildrenAttribute) as? [AXUIElement] ?? []
        return children.flatMap { child -> [AXUIElement] in
            switch child.ayString(kAXRoleAttribute) {
            case kAXButtonRole, kAXPopUpButtonRole, kAXMenuItemRole: return [child]
            case kAXGroupRole, kAXMenuRole: return child.ayControls()
            default: return []
            }
        }
    }

    func ayPress() -> Bool { AXUIElementPerformAction(self, kAXPressAction as CFString) == .success }
}
