import Foundation
import GhosttyKit

struct TerminalDocument {
    struct Preview: Identifiable {
        let id = UUID()
        let url: URL

        func readText() async -> String? {
            guard textExtensions.contains(url.pathExtension.lowercased()),
                  let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size <= 1_048_576 else { return nil }
            return try? String(contentsOf: url, encoding: .utf8)
        }
    }

    private static let textExtensions: Set<String> = [
        "md", "markdown", "mdown", "mdx", "txt", "text", "rst", "org", "adoc", "tex",
        "log", "json", "jsonl", "yaml", "yml", "toml", "xml", "mermaid", "mmd"
    ]
    private static let extensions = textExtensions.union([
        "pdf", "rtf", "doc", "docx", "odt", "pages", "epub", "html", "htm", "csv", "tsv", "xls", "xlsx", "ods",
        "numbers", "ppt", "pptx", "odp", "key", "png", "jpg", "jpeg", "gif", "webp", "heic", "svg"
    ])

    private let directories: [URL]

    init(directories: [String?]) {
        var roots: [URL] = []
        for case let path? in directories where path.hasPrefix("/") {
            let root = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            if !roots.contains(root) { roots.append(root) }
        }
        self.directories = roots
    }

    static func canPreview(_ url: URL) -> Bool {
        guard url.isFileURL, extensions.contains(url.pathExtension.lowercased()),
              let values = try? url.resourceValues(forKeys: [
                .isRegularFileKey, .isExecutableKey, .isAliasFileKey, .isSymbolicLinkKey
              ]) else { return false }
        return values.isRegularFile == true && values.isExecutable == false
            && values.isAliasFile != true && values.isSymbolicLink != true
    }

    func resolve(_ target: String) -> URL? {
        let path: String
        if target.lowercased().hasPrefix("file:") {
            guard let url = URL(string: target), url.isFileURL,
                  [nil, "", "localhost"].contains(url.host?.lowercased()),
                  url.path.hasPrefix("/") else { return nil }
            path = url.path
        } else {
            guard !target.contains("://") else { return nil }
            path = target.replacingOccurrences(of: "\\ ", with: " ")
        }
        let trimmed = path.replacingOccurrences(of: #"(?::\d+(?::\d+)?|#[^/\s]+)$"#,
                                               with: "", options: .regularExpression)
        guard !trimmed.contains("\0"), Self.extensions.contains((trimmed as NSString).pathExtension.lowercased()) else { return nil }
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("~/") {
            let url = URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath, isDirectory: false)
            return Self.canPreview(url) ? url : nil
        }
        let paths = trimmed.contains("/") ? [trimmed] : [trimmed, "docs/" + trimmed]
        for relative in paths {
            for root in directories {
                let url = root.appendingPathComponent(relative, isDirectory: false).standardizedFileURL
                if Self.canPreview(url) { return url }
            }
        }
        return nil
    }

    private static let markdownLink = try! NSRegularExpression(pattern: #"\[[^\]\n]+\]\(<?([^)>\n]+)>?\)"#)
    private static let fileEnd = try! NSRegularExpression(
        pattern: #"\.[a-zA-Z0-9]{1,10}(?::\d+(?::\d+)?|#L\d+(?:C\d+)?(?:-L?\d+)?)?(?=$|[\s`'"<>:;,!?。！？；：，、【】「」《》“”‘’（）()\[\]{}|│*#]|\.(?:\s|$))"#)

    func document(in line: String, at hit: String.Index) -> URL? {
        guard hit < line.endIndex, !line[hit].isWhitespace else { return nil }
        let range = NSRange(line.startIndex..., in: line)
        for match in Self.markdownLink.matches(in: line, range: range) {
            if let span = Range(match.range, in: line), span.contains(hit),
               let target = Range(match.range(at: 1), in: line) {
                return resolve(String(line[target]))
            }
        }
        let delimiters = "`'\"<>;,!?。！？；：，、【】「」《》“”‘’[]{}|│*"
        let start = line[..<hit].lastIndex(where: { delimiters.contains($0) }).map { line.index(after: $0) } ?? line.startIndex
        for match in Self.fileEnd.matches(in: line, range: range) {
            guard let end = Range(match.range, in: line)?.upperBound, end > hit else { continue }
            if line[hit..<end].contains(where: { delimiters.contains($0) }) { break }
            let prefix = line[start..<hit]
            let boundaries = prefix.indices.reversed().filter { index in
                (prefix[index].isWhitespace && !line[line.index(after: index)].isWhitespace) || "(（".contains(prefix[index])
            }
            for candidate in [start] + boundaries.prefix(8).reversed().map({ line.index(after: $0) }) {
                let path = line[candidate..<end].trimmingCharacters(in: .whitespaces)
                if let url = resolve(path) { return url }
            }
        }
        return nil
    }

    static func cell(at point: CGPoint, grid: ghostty_surface_size_s, scale: CGFloat,
                     inset: UInt32) -> ghostty_point_s? {
        let width = Int(grid.cell_width_px), height = Int(grid.cell_height_px)
        guard width > 0, height > 0 else { return nil }
        let extra = Int(CGFloat(inset) * scale) / height * height
        let left = (Int(grid.width_px) - Int(grid.columns) * width) / 2
        let top = min((Int(grid.height_px) - extra - Int(grid.rows) * height) / 2,
                      Int(CGFloat(GhosttyManager.terminalPadding) * scale) + width / 2) + extra
        let column = Int(point.x * scale) - left, row = Int(point.y * scale) - top
        guard column >= 0, row >= 0, column / width < Int(grid.columns), row / height < Int(grid.rows) else { return nil }
        return ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_EXACT,
                               x: UInt32(column / width), y: UInt32(row / height))
    }

    func document(on surface: ghostty_surface_t, grid: ghostty_surface_size_s, at cell: ghostty_point_s) -> URL? {
        func read(_ first: ghostty_point_s, _ last: ghostty_point_s) -> String? {
            let selection = ghostty_selection_s(top_left: first, bottom_right: last, rectangle: false)
            var text = ghostty_text_s()
            guard ghostty_surface_read_text(surface, selection, &text) else { return nil }
            defer { ghostty_surface_free_text(surface, &text) }
            guard let bytes = text.text, text.text_len > 0 else { return nil }
            return String(decoding: UnsafeRawBufferPointer(start: bytes, count: Int(text.text_len)), as: UTF8.self)
        }
        var start = cell, end = cell
        start.x = 0
        start.y = cell.y > 2 ? cell.y - 2 : 0
        end.x = UInt32(grid.columns) - 1
        end.y = min(cell.y + 2, UInt32(grid.rows) - 1)
        guard let character = read(cell, cell)?.first, !character.isWhitespace,
              let left = read(start, cell)?.split(separator: "\n").last, left.last == character,
              let right = read(cell, end)?.split(separator: "\n").first, right.first == character else { return nil }
        let line = String(left.dropLast()) + right
        return document(in: line, at: line.index(line.startIndex, offsetBy: left.count - 1))
    }
}
