import Foundation

/// Fork: automatic layout for the project map. Everything is measured in
/// terminal cells (a column is one character wide, a row one line high) so
/// the drawing lines up like box-drawing characters. The tree grows down:
/// the project on top, its areas side by side, and inside each area one
/// column where features and their to-dos (oldest first) step in like a
/// directory listing; the stages of one piece of work (`after:` chains) come
/// one under another in the order they get done. Features are not laid side
/// by side: a real project has dozens, and the map would turn into a strip
/// twenty screens wide. Positions are never stored; they come from the tree
/// every time.

/// What the map shows. The user plans on it, so the default leaves out what
/// is finished: a project that is mostly built would otherwise be a wall of
/// done boxes with the two open ones lost in it.
enum MapViewMode: String {
    /// Features with work still open, plus one "N built" line per area.
    case planned
    case everything
}

struct MapBox: Equatable, Identifiable {
    enum Content: Equatable {
        case root(name: String, counts: MapCounts)
        case area(name: String, counts: MapCounts)
        /// The lane for to-dos that hang nowhere.
        case unsorted(counts: MapCounts)
        case feature(area: String, feature: MapFeature, counts: MapCounts)
        case todo(MapTodo)
        /// "6 built ▸": the area's features with nothing open, folded away.
        case folded(area: String, count: Int, expanded: Bool)
    }

    let id: String
    var x: Int
    var y: Int
    var w: Int
    var h: Int
    var content: Content
    /// Place in its chain of stages (1 = first); nil for a to-do on its own.
    var stage: Int?
    /// What can happen to the to-do next; nil for everything else.
    var phase: MapPhase?

    var midX: Double { Double(x) + Double(w) / 2 }
    var maxX: Int { x + w }
    var maxY: Int { y + h }

    func contains(cellX: Double, cellY: Double) -> Bool {
        cellX >= Double(x) && cellX < Double(maxX) && cellY >= Double(y) && cellY < Double(maxY)
    }

    func overlaps(_ other: MapBox) -> Bool {
        x < other.maxX && other.x < maxX && y < other.maxY && other.y < maxY
    }
}

/// A connector, as a polyline through cell coordinates (`.5` = the middle
/// of a cell, where a box-drawing character would put its stroke).
struct MapLine: Equatable {
    var points: [CGPoint]
    /// Leads to something finished or under way; drawn brighter.
    var lit = false
}

struct MapLayout: Equatable {
    static let todoWidth = 30
    /// Each level steps in this far from the one above.
    static let indent = 3
    static let featureWidth = todoWidth + indent
    static let areaWidth = featureWidth + indent
    static let rootWidth = 26
    static let areaGap = 5
    static let headHeight = 4
    static let featureHeight = 3
    /// Cells of a to-do box not available to its title: two borders, a
    /// space each side, and the `■ ` glyph.
    static let todoChrome = 6

    var boxes: [MapBox] = []
    var lines: [MapLine] = []
    var width = 0
    var height = 0

    static let rootID = "root"
    static func areaID(_ name: String) -> String { "a:\(name)" }
    static let unsortedID = "unsorted"
    static func featureID(_ area: String, _ feature: String) -> String { "f:\(area)/\(feature)" }
    static func todoID(_ id: String) -> String { "t:\(id)" }
    static func foldID(_ area: String) -> String { "g:\(area)" }

    func box(id: String) -> MapBox? { boxes.first { $0.id == id } }

    func box(atCellX x: Double, cellY y: Double) -> MapBox? {
        boxes.last { $0.contains(cellX: x, cellY: y) }
    }

    /// `#142 ` — the part of a to-do's first line before its title.
    static func numberPrefix(_ item: BacklogItem) -> String {
        item.number.map { "#\($0) " } ?? ""
    }

    /// `阶段2 `, after the number, for a to-do that is one of several stages.
    static func stagePrefix(_ stage: Int?) -> String {
        stage.map { String(localized: "Stage \($0)") + " " } ?? ""
    }

    /// A chain in the order it gets done, each to-do with its stage number;
    /// a to-do nothing follows has none.
    static func stages(_ root: MapTodo) -> [(todo: MapTodo, stage: Int?)] {
        guard !root.children.isEmpty else { return [(root, nil)] }
        func walk(_ todo: MapTodo, _ depth: Int) -> [(todo: MapTodo, stage: Int?)] {
            [(todo, depth)] + todo.children.flatMap { walk($0, depth + 1) }
        }
        return walk(root, 1)
    }

    /// Rough width in cells: CJK and other wide characters count two.
    static func cellWidth(_ text: String) -> Double {
        text.unicodeScalars.reduce(0) { $0 + ($1.value >= 0x2E80 ? 2 : 1) }
    }

    /// - Parameter measure: width of a string in cells with the real font;
    ///   defaults to the two-cells-per-wide-character estimate.
    /// - Parameter expanded: areas whose folded features are opened up.
    init(tree: MapTree, mode: MapViewMode = .everything, expanded: Set<String> = [],
         measure: @escaping (String) -> Double = MapLayout.cellWidth) {
        var builder = Builder(tree: tree, mode: mode, expanded: expanded, measure: measure)
        var areaBoxes: [MapBox] = []
        var cursor = 0
        let top = Self.headHeight + 2

        for area in tree.areas {
            let placed = builder.area(id: Self.areaID(area.name),
                                      content: .area(name: area.name, counts: area.counts),
                                      features: area.features.map { (area.name, $0) }, todos: [],
                                      x: cursor, y: top)
            areaBoxes.append(placed.box)
            cursor += placed.width + Self.areaGap
        }
        let unsorted = builder.visible(tree.unsorted)
        if !unsorted.isEmpty {
            let counts = tree.unsorted.reduce(MapCounts()) { $0 + $1.counts }
            let placed = builder.area(id: Self.unsortedID, content: .unsorted(counts: counts),
                                      features: [], todos: unsorted, x: cursor, y: top)
            areaBoxes.append(placed.box)
            cursor += placed.width + Self.areaGap
        }

        let centers = areaBoxes.map(\.midX)
        let rootMid = centers.isEmpty ? Double(Self.rootWidth) / 2 : (centers[0] + centers[centers.count - 1]) / 2
        let root = MapBox(id: Self.rootID, x: Int((rootMid - Double(Self.rootWidth) / 2).rounded()), y: 0,
                          w: Self.rootWidth, h: Self.headHeight,
                          content: .root(name: tree.project.name, counts: tree.counts))
        builder.boxes.insert(root, at: 0)
        builder.fan(from: root, to: areaBoxes)

        // Shift so nothing sits left of column 0.
        let minX = builder.boxes.map(\.x).min() ?? 0
        if minX != 0 {
            for i in builder.boxes.indices { builder.boxes[i].x -= minX }
            for i in builder.lines.indices {
                builder.lines[i].points = builder.lines[i].points.map { CGPoint(x: $0.x - Double(minX), y: $0.y) }
            }
        }
        boxes = builder.boxes
        lines = builder.lines
        width = boxes.map(\.maxX).max() ?? 0
        height = boxes.map(\.maxY).max() ?? 0
    }

    private struct Builder {
        let tree: MapTree
        let mode: MapViewMode
        let expanded: Set<String>
        let measure: (String) -> Double
        var boxes: [MapBox] = []
        var lines: [MapLine] = []
        var project: MapProject { tree.project }

        func isOpen(_ todo: MapTodo) -> Bool {
            todo.flattened.contains { $0.status == .open || $0.status == .doing }
        }

        /// The planned view keeps a chain whole as long as any stage of it
        /// is open (the finished stages say how far it got) and drops the
        /// chains that are over.
        func visible(_ todos: [MapTodo]) -> [MapTodo] {
            mode == .everything ? todos : todos.filter(isOpen)
        }

        /// An area box with its column underneath: features stepped in once,
        /// each feature's to-dos stepped in twice. `todos` hang straight off
        /// the area (the unsorted lane). Returns the box and the width the
        /// column takes from `x`.
        mutating func area(id: String, content: MapBox.Content, features: [(String, MapTree.Feature)],
                           todos: [MapTodo], x: Int, y: Int) -> (box: MapBox, width: Int) {
            let box = MapBox(id: id, x: x, y: y, w: MapLayout.areaWidth, h: MapLayout.headHeight, content: content)
            boxes.append(box)
            var width = box.w
            var cursorY = box.maxY + 1
            var rows: [(y: Double, lit: Bool, x: Int)] = []
            var quiet: [(String, MapTree.Feature)] = []
            for (areaName, feature) in features {
                if mode == .planned, !feature.todos.contains(where: isOpen) {
                    quiet.append((areaName, feature))
                    continue
                }
                let head = MapBox(id: MapLayout.featureID(areaName, feature.feature.name),
                                  x: x + MapLayout.indent, y: cursorY,
                                  w: MapLayout.featureWidth, h: MapLayout.featureHeight,
                                  content: .feature(area: areaName, feature: feature.feature, counts: feature.counts))
                boxes.append(head)
                let counts = feature.counts
                rows.append((Double(head.y) + 1.5, counts.done + counts.doing > 0 || feature.feature.state == .existing,
                             head.x))
                let hung = hang(visible(feature.todos), under: head, x: head.x + MapLayout.indent, y: head.maxY)
                width = max(width, MapLayout.indent * 2 + hung.width)
                cursorY = hung.bottom + 1
            }
            if let areaName = quiet.first?.0 {
                let open = expanded.contains(areaName)
                let fold = MapBox(id: MapLayout.foldID(areaName), x: x + MapLayout.indent, y: cursorY,
                                  w: MapLayout.featureWidth, h: 1,
                                  content: .folded(area: areaName, count: quiet.count, expanded: open))
                boxes.append(fold)
                rows.append((Double(fold.y) + 0.5, true, fold.x))
                cursorY = fold.maxY + 1
                if open {
                    // Names only: their to-dos are all finished, and the
                    // feature's card lists them.
                    for (areaName, feature) in quiet {
                        let head = MapBox(id: MapLayout.featureID(areaName, feature.feature.name),
                                          x: x + MapLayout.indent * 2, y: cursorY,
                                          w: MapLayout.todoWidth, h: MapLayout.featureHeight,
                                          content: .feature(area: areaName, feature: feature.feature,
                                                            counts: feature.counts))
                        boxes.append(head)
                        rows.append((Double(head.y) + 1.5, true, head.x))
                        cursorY = head.maxY
                    }
                    cursorY += 1
                }
            }
            if !todos.isEmpty {
                let hung = hang(todos, under: box, x: x + MapLayout.indent, y: cursorY)
                width = max(width, MapLayout.indent + hung.width)
            }
            trunk(under: box, rows: rows)
            return (box, width)
        }

        /// A trunk down the left of `parent`'s column with an elbow into
        /// each row, the way `tree` draws `├─` and `└─`.
        mutating func trunk(under parent: MapBox, rows: [(y: Double, lit: Bool, x: Int)]) {
            guard let last = rows.last else { return }
            let trunkX = Double(parent.x) + 1.5
            lines.append(MapLine(points: [CGPoint(x: trunkX, y: Double(parent.maxY) - 0.5),
                                          CGPoint(x: trunkX, y: last.y)], lit: true))
            for row in rows {
                lines.append(MapLine(points: [CGPoint(x: trunkX, y: row.y),
                                              CGPoint(x: Double(row.x) + 0.5, y: row.y)], lit: row.lit))
            }
        }

        /// Parent's bottom center → a bus one row below → each child's top.
        mutating func fan(from parent: MapBox, to children: [MapBox]) {
            guard !children.isEmpty else { return }
            let busY = Double(parent.maxY) + 0.5
            lines.append(MapLine(points: [CGPoint(x: parent.midX, y: Double(parent.maxY) - 0.5),
                                          CGPoint(x: parent.midX, y: busY)], lit: true))
            let xs = children.map(\.midX) + [parent.midX]
            lines.append(MapLine(points: [CGPoint(x: xs.min() ?? 0, y: busY),
                                          CGPoint(x: xs.max() ?? 0, y: busY)], lit: true))
            for child in children {
                lines.append(MapLine(points: [CGPoint(x: child.midX, y: busY),
                                              CGPoint(x: child.midX, y: Double(child.y) + 0.5)], lit: true))
            }
        }

        /// To-dos one under another at `x`, hung off `parent`'s trunk; a
        /// chain's stages follow each other in order. Returns the width used
        /// from `x` and the row after the last one.
        mutating func hang(_ todos: [MapTodo], under parent: MapBox, x: Int, y: Int) -> (width: Int, bottom: Int) {
            var cursorY = y
            var rows: [(y: Double, lit: Bool, x: Int)] = []
            for (todo, stage) in todos.flatMap(MapLayout.stages) {
                let available = Double(MapLayout.todoWidth - MapLayout.todoChrome)
                let title = MapLayout.numberPrefix(todo.item) + MapLayout.stagePrefix(stage)
                    + project.displayTitle(todo.item.title)
                var box = MapBox(id: MapLayout.todoID(todo.id), x: x, y: cursorY, w: MapLayout.todoWidth,
                                 h: (measure(title) > available ? 2 : 1) + 2, content: .todo(todo))
                box.stage = stage
                box.phase = tree.phase(of: todo.item)
                boxes.append(box)
                rows.append((Double(box.y) + 1.5, todo.status == .done || todo.status == .doing, x))
                cursorY += box.h
            }
            trunk(under: parent, rows: rows)
            return (rows.isEmpty ? 0 : MapLayout.todoWidth, cursorY)
        }
    }
}
