import AppKit
import SwiftUI

/// Fork: the project map's infinite canvas. One AppKit view draws the whole
/// tree (dot grid, connectors, boxes) and owns pan / zoom / hit testing;
/// SwiftUI only supplies the scene and floats the header and detail card on
/// top. Positions come from `MapLayout` in terminal cells, so strokes run
/// through cell centers the way box-drawing characters do.

/// Fonts and colors, resolved up front so drawing never touches SwiftUI.
struct MapPalette: Equatable {
    var font: NSFont
    var bold: NSFont
    var background: NSColor
    var foreground: NSColor
    var dim: NSColor
    var dimmer: NSColor
    var done: NSColor
    var doing: NSColor
    var review: NSColor
    var feedback: NSColor
    var link: NSColor

    /// Cell size: one character wide, one roomy line high.
    var cellWidth: CGFloat { max(4, ("0" as NSString).size(withAttributes: [.font: font]).width) }
    var naturalLineHeight: CGFloat { ceil(font.ascender - font.descender + font.leading) }
    var cellHeight: CGFloat { ceil(naturalLineHeight * 1.2) }

    @MainActor
    init(tui: TUIStyle) {
        font = tui.nsFont
        bold = NSFontManager.shared.convert(tui.nsFont, toHaveTrait: .boldFontMask)
        background = NSColor(Theme.bgPane)
        foreground = NSColor(TUIStyle.fg)
        dim = NSColor(TUIStyle.dim)
        dimmer = NSColor(TUIStyle.dimmer)
        done = NSColor(TUIStyle.ansi(10))
        doing = NSColor(TUIStyle.ansi(11))
        review = NSColor(TUIStyle.ansi(13))
        feedback = NSColor(TUIStyle.ansi(14))
        link = NSColor(TUIStyle.link)
    }

    /// Fixed look for snapshots and tests.
    init(font: NSFont) {
        self.font = font
        bold = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
        background = NSColor(srgbRed: 0.043, green: 0.039, blue: 0.078, alpha: 1)
        foreground = NSColor(srgbRed: 0.90, green: 0.91, blue: 0.94, alpha: 1)
        dim = NSColor(srgbRed: 0.49, green: 0.51, blue: 0.56, alpha: 1)
        dimmer = NSColor(srgbRed: 0.36, green: 0.38, blue: 0.45, alpha: 1)
        done = NSColor(srgbRed: 0.65, green: 0.80, blue: 0.35, alpha: 1)
        doing = NSColor(srgbRed: 0.95, green: 0.78, blue: 0.35, alpha: 1)
        review = NSColor(srgbRed: 0.78, green: 0.56, blue: 0.92, alpha: 1)
        feedback = NSColor(srgbRed: 0.40, green: 0.80, blue: 0.85, alpha: 1)
        link = NSColor(srgbRed: 0.45, green: 0.65, blue: 0.98, alpha: 1)
    }

    /// Width of a string in cells with the real font, for `MapLayout`.
    func cells(_ text: String) -> Double {
        Double((text as NSString).size(withAttributes: [.font: font]).width / cellWidth)
    }
}

struct MapScene: Equatable {
    var project: MapProject
    var layout: MapLayout
    var palette: MapPalette
    var selectedID: String?
    var hoveredID: String?
    var unreadNodes: Set<String> = []
    var unreadTodoIDs: Set<String> = []
}

enum MapRenderer {
    /// Below this zoom to-dos turn into plain squares and only names stay.
    static let farScale: CGFloat = 0.45

    static func glyph(_ status: MapStatus) -> String {
        switch status {
        case .done: return "■"
        case .doing: return "◆"
        case .open: return "□"
        case .dropped: return "╳"
        }
    }

    /// The word on a to-do's top border: what the user can do with it next.
    static func label(_ phase: MapPhase) -> String? {
        switch phase {
        case .done, .dropped, .doing: return nil
        case .reported: return String(localized: "Agent Says Done")
        case .verifying: return String(localized: "To Accept")
        case .review: return String(localized: "Needs Review")
        case .parked: return String(localized: "Parked")
        case .ready: return String(localized: "Ready")
        case let .waiting(number): return String(localized: "After #\(number)")
        }
    }

    /// `■10 ◆1 □2`, each part in its own color.
    static func countsText(_ counts: MapCounts, palette: MapPalette, font: NSFont) -> NSAttributedString {
        let out = NSMutableAttributedString()
        func add(_ glyph: String, _ n: Int, _ color: NSColor) {
            guard n > 0 else { return }
            if out.length > 0 { out.append(NSAttributedString(string: " ", attributes: [.font: font])) }
            out.append(NSAttributedString(string: "\(glyph)\(n)", attributes: [.font: font, .foregroundColor: color]))
        }
        add(glyph(.done), counts.done, palette.done)
        add(glyph(.doing), counts.doing, palette.doing)
        add(glyph(.open), counts.open, palette.foreground.withAlphaComponent(0.75))
        add(glyph(.dropped), counts.dropped, palette.dimmer)
        return out
    }

    /// Draws into a flipped context (origin top-left) that is also the
    /// current NSGraphicsContext.
    static func draw(_ scene: MapScene, in ctx: CGContext, size: CGSize, offset: CGPoint, scale: CGFloat) {
        let p = scene.palette
        let cw = p.cellWidth, ch = p.cellHeight
        ctx.setFillColor(p.background.cgColor)
        ctx.fill(CGRect(origin: .zero, size: size))
        drawDots(in: ctx, size: size, offset: offset, scale: scale, palette: p)

        ctx.saveGState()
        ctx.translateBy(x: offset.x, y: offset.y)
        ctx.scaleBy(x: scale, y: scale)
        let hair = 1 / scale
        let visible = CGRect(x: -offset.x / scale, y: -offset.y / scale,
                             width: size.width / scale, height: size.height / scale).insetBy(dx: -40, dy: -40)
        let far = scale < farScale

        for lit in [false, true] {
            let path = CGMutablePath()
            for line in scene.layout.lines where line.lit == lit {
                guard let first = line.points.first else { continue }
                path.move(to: CGPoint(x: first.x * cw, y: first.y * ch))
                for point in line.points.dropFirst() { path.addLine(to: CGPoint(x: point.x * cw, y: point.y * ch)) }
            }
            ctx.addPath(path)
            ctx.setStrokeColor((lit ? p.dim : p.dimmer.withAlphaComponent(0.7)).cgColor)
            ctx.setLineWidth(hair)
            ctx.strokePath()
        }

        var fonts: [CGFloat: NSFont] = [:]
        for box in scene.layout.boxes {
            let cell = CGRect(x: CGFloat(box.x) * cw, y: CGFloat(box.y) * ch,
                              width: CGFloat(box.w) * cw, height: CGFloat(box.h) * ch)
            guard cell.intersects(visible) else { continue }
            let frame = cell.insetBy(dx: cw / 2, dy: ch / 2)
            let state = (selected: box.id == scene.selectedID, hovered: box.id == scene.hoveredID)
            switch box.content {
            case .todo(let todo):
                drawTodo(todo, box: box, cell: cell, frame: frame, far: far, hair: hair, state: state,
                         scene: scene, in: ctx)
                if scene.unreadTodoIDs.contains(todo.id) {
                    drawUnreadBadge(on: frame, label: nil, palette: p, hair: hair, in: ctx)
                }
            case .root(let name, let counts):
                drawHead(name: name, counts: counts, style: .root, cell: cell, frame: frame, far: far,
                         scale: scale, hair: hair, state: state, palette: p, fonts: &fonts, in: ctx)
            case .area(let name, let counts):
                drawHead(name: name, counts: counts, style: .area, cell: cell, frame: frame, far: far,
                         scale: scale, hair: hair, state: state, palette: p, fonts: &fonts, in: ctx)
            case .unsorted(let counts):
                drawHead(name: String(localized: "Unsorted"), counts: counts, style: .unsorted, cell: cell,
                         frame: frame, far: far, scale: scale, hair: hair, state: state, palette: p,
                         fonts: &fonts, in: ctx)
            case .feature(_, let feature, let counts):
                drawHead(name: feature.name, counts: counts, style: .feature(feature.state), cell: cell,
                         frame: frame, far: far, scale: scale, hair: hair, state: state, palette: p,
                         fonts: &fonts, in: ctx)
                if let area = box.id.hasPrefix("f:") ? box.id.dropFirst(2) : nil,
                   scene.unreadNodes.contains(String(area)) {
                    drawUnreadBadge(on: frame, label: far ? nil : String(localized: "NEW"),
                                    palette: p, hair: hair, in: ctx)
                }
            case .folded(_, let count, let expanded):
                // One plain line, no box: it stands for what needs no attention.
                let text = NSAttributedString(
                    string: String(localized: "\(count) built") + (expanded ? " ▾" : " ▸"),
                    attributes: [.font: p.font,
                                 .foregroundColor: state.hovered ? p.foreground : p.done.withAlphaComponent(0.8)])
                ctx.setFillColor(p.background.cgColor)
                ctx.fill(CGRect(x: cell.minX + cw / 2, y: cell.minY, width: text.size().width + cw, height: ch))
                draw(text, at: CGPoint(x: cell.minX + cw, y: cell.minY), palette: p)
            }
        }
        ctx.restoreGState()
    }

    /// Dots stay a readable distance apart at any zoom: the spacing doubles
    /// (or halves) as you zoom, so the grid never thins out or clots.
    private static func drawDots(in ctx: CGContext, size: CGSize, offset: CGPoint, scale: CGFloat,
                                 palette p: MapPalette) {
        var stepX = p.cellWidth * 4 * scale
        var stepY = p.cellHeight * 2 * scale
        while stepX < 22 { stepX *= 2; stepY *= 2 }
        while stepX > 44 { stepX /= 2; stepY /= 2 }
        let startX = offset.x.truncatingRemainder(dividingBy: stepX)
        let startY = offset.y.truncatingRemainder(dividingBy: stepY)
        ctx.setFillColor(p.dimmer.withAlphaComponent(0.42).cgColor)
        var y = startY - stepY
        while y < size.height + stepY {
            var x = startX - stepX
            while x < size.width + stepX {
                ctx.fill(CGRect(x: x - 0.75, y: y - 0.75, width: 1.5, height: 1.5))
                x += stepX
            }
            y += stepY
        }
    }

    private enum HeadStyle {
        case root, area, unsorted
        case feature(MapFeature.State)
    }

    private static func drawHead(name: String, counts: MapCounts, style: HeadStyle, cell: CGRect, frame: CGRect,
                                 far: Bool, scale: CGFloat, hair: CGFloat,
                                 state: (selected: Bool, hovered: Bool), palette p: MapPalette,
                                 fonts: inout [CGFloat: NSFont], in ctx: CGContext) {
        var nameColor = p.foreground
        var border = p.foreground.withAlphaComponent(0.6)
        var weight = p.bold
        var lineWidth = hair
        var dashed = false
        var strike = false
        var tag: (String, NSColor)?
        switch style {
        case .root:
            lineWidth = 2 * hair
            border = p.foreground
        case .area:
            break
        case .unsorted:
            nameColor = p.dim
            border = p.dimmer
            dashed = true
        case .feature(let featureState):
            weight = p.font
            border = p.dim
            switch featureState {
            case .normal:
                if counts.total == 0 { nameColor = p.dim }
            case .existing:
                tag = (String(localized: "Built earlier"), p.done.withAlphaComponent(0.85))
                border = p.done.withAlphaComponent(0.45)
            case .cut:
                tag = (String(localized: "Removed"), p.dimmer)
                nameColor = p.dimmer
                border = p.dimmer
                dashed = true
                strike = true
            }
        }

        if far {
            // No box at this distance: just the name, kept readable.
            let target = 10.5 / scale
            let base = weight.pointSize
            var size = max(base, target)
            let natural = (name as NSString).size(withAttributes: [.font: weight]).width
            let room = cell.width + p.cellWidth * 2
            if natural > 0 { size = min(size, base * room / natural) }
            size = (size * 2).rounded() / 2
            let font = fonts[size + (weight === p.bold ? 0.25 : 0)]
                ?? NSFont(descriptor: weight.fontDescriptor, size: size) ?? weight
            fonts[size + (weight === p.bold ? 0.25 : 0)] = font
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: nameColor]
            if strike { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            let text = NSAttributedString(string: name, attributes: attributes)
            let textSize = text.size()
            let origin = CGPoint(x: cell.midX - textSize.width / 2, y: cell.midY - textSize.height / 2)
            ctx.setFillColor(p.background.cgColor)
            ctx.fill(CGRect(origin: origin, size: textSize).insetBy(dx: -p.cellWidth / 2, dy: 0))
            text.draw(at: origin)
            if state.selected { outline(cell, color: p.link, width: 2 * hair, in: ctx) }
            return
        }

        fillAndStroke(frame, cell: cell, border: border, width: lineWidth, dashed: dashed, hair: hair,
                      state: state, palette: p, in: ctx)

        var nameAttributes: [NSAttributedString.Key: Any] = [.font: weight, .foregroundColor: nameColor]
        if strike { nameAttributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        let title = NSMutableAttributedString(string: name, attributes: nameAttributes)
        let countLine = countsText(counts, palette: p, font: p.font)
        let rows = Int((cell.height / p.cellHeight).rounded()) - 2
        if rows >= 2 {
            drawCentered(title, row: 0, cell: cell, palette: p)
            if countLine.length > 0 { drawCentered(countLine, row: 1, cell: cell, palette: p) }
        } else {
            if countLine.length > 0 {
                title.append(NSAttributedString(string: "  ", attributes: [.font: p.font]))
                title.append(countLine)
            }
            drawCentered(title, row: 0, cell: cell, palette: p)
        }
        if let tag { drawTags([tag], cell: cell, palette: p, in: ctx) }
    }

    private static func drawTodo(_ todo: MapTodo, box: MapBox, cell: CGRect, frame: CGRect, far: Bool,
                                 hair: CGFloat, state: (selected: Bool, hovered: Bool), scene: MapScene,
                                 in ctx: CGContext) {
        let p = scene.palette
        let status = todo.status
        let phase = box.phase ?? .ready
        var color: NSColor
        switch status {
        case .done: color = p.done
        case .doing: color = p.doing
        case .open: color = p.foreground.withAlphaComponent(0.55)
        case .dropped: color = p.dimmer
        }
        // What can be started right now stands out; what has to wait recedes.
        if phase == .ready { color = p.link }
        if case .waiting = phase { color = p.dimmer }

        if far {
            ctx.setFillColor(p.background.cgColor)
            ctx.fill(frame)
            switch status {
            case .done:
                ctx.setFillColor(color.withAlphaComponent(0.72).cgColor)
                ctx.fill(frame)
            case .doing:
                ctx.setFillColor(color.cgColor)
                ctx.fill(frame)
            case .open, .dropped:
                ctx.setStrokeColor(color.cgColor)
                ctx.setLineWidth(1.5 * hair)
                ctx.stroke(frame)
                if status == .dropped {
                    ctx.move(to: CGPoint(x: frame.minX, y: frame.minY))
                    ctx.addLine(to: CGPoint(x: frame.maxX, y: frame.maxY))
                    ctx.move(to: CGPoint(x: frame.maxX, y: frame.minY))
                    ctx.addLine(to: CGPoint(x: frame.minX, y: frame.maxY))
                    ctx.strokePath()
                }
            }
            if state.selected { outline(cell, color: p.link, width: 2 * hair, in: ctx) }
            else if state.hovered { outline(cell, color: p.foreground.withAlphaComponent(0.5), width: hair, in: ctx) }
            return
        }

        fillAndStroke(frame, cell: cell, border: color.withAlphaComponent(status == .done ? 0.7 : 1),
                      width: status == .doing ? 1.5 * hair : hair, dashed: status == .dropped, hair: hair,
                      state: state, palette: p, in: ctx)

        let cw = p.cellWidth, ch = p.cellHeight
        let textY = cell.minY + ch
        let glyphAttributes: [NSAttributedString.Key: Any] = [.font: p.font, .foregroundColor: color]
        draw(NSAttributedString(string: glyph(status), attributes: glyphAttributes),
             at: CGPoint(x: cell.minX + cw * 2, y: textY), palette: p)

        let dimmed = status == .dropped
        let titleColor = dimmed ? p.dimmer : (status == .open ? p.foreground.withAlphaComponent(0.82) : p.foreground)
        let paragraph = NSMutableParagraphStyle()
        // Word wrapping keeps CJK punctuation off the start of a line.
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.minimumLineHeight = ch
        paragraph.maximumLineHeight = ch
        let baseline = (ch - p.naturalLineHeight) / 2
        let text = NSMutableAttributedString(
            string: MapLayout.numberPrefix(todo.item) + MapLayout.stagePrefix(box.stage),
            attributes: [.font: p.font, .foregroundColor: p.dim, .paragraphStyle: paragraph,
                         .baselineOffset: baseline])
        var titleAttributes: [NSAttributedString.Key: Any] = [
            .font: status == .doing ? p.bold : p.font, .foregroundColor: titleColor,
            .paragraphStyle: paragraph, .baselineOffset: baseline]
        if dimmed { titleAttributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        text.append(NSAttributedString(string: scene.project.displayTitle(todo.item.title),
                                       attributes: titleAttributes))
        let rows = CGFloat(box.h - 2)
        let textRect = CGRect(x: cell.minX + cw * 4, y: textY,
                              width: cell.width - cw * CGFloat(MapLayout.todoChrome), height: rows * ch)
        text.draw(with: textRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])

        var tags: [(String, NSColor)] = []
        if todo.item.feedback != nil { tags.append((String(localized: "Feedback"), p.feedback)) }
        if let label = label(phase) {
            let tint: NSColor
            switch phase {
            case .review: tint = p.review
            case .reported, .verifying: tint = p.doing
            case .ready: tint = p.link
            default: tint = p.dim
            }
            tags.append((label, tint))
        }
        if !tags.isEmpty { drawTags(tags, cell: cell, palette: p, in: ctx) }
    }

    private static func fillAndStroke(_ frame: CGRect, cell: CGRect, border: NSColor, width: CGFloat, dashed: Bool,
                                      hair: CGFloat, state: (selected: Bool, hovered: Bool),
                                      palette p: MapPalette, in ctx: CGContext) {
        ctx.setFillColor(p.background.cgColor)
        ctx.fill(frame)
        if state.hovered || state.selected {
            ctx.setFillColor(p.foreground.withAlphaComponent(state.selected ? 0.07 : 0.045).cgColor)
            ctx.fill(frame)
        }
        ctx.saveGState()
        if dashed { ctx.setLineDash(phase: 0, lengths: [4, 3]) }
        ctx.setStrokeColor((state.selected ? p.link : border).cgColor)
        ctx.setLineWidth(state.selected ? max(width, 1.5 * hair) : width)
        ctx.stroke(frame)
        ctx.restoreGState()
    }

    private static func outline(_ rect: CGRect, color: NSColor, width: CGFloat, in ctx: CGContext) {
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(width)
        ctx.stroke(rect.insetBy(dx: width, dy: width))
    }

    /// One line of text on a cell row, vertically centered in the row.
    private static func draw(_ text: NSAttributedString, at origin: CGPoint, palette p: MapPalette) {
        text.draw(at: CGPoint(x: origin.x, y: origin.y + (p.cellHeight - p.naturalLineHeight) / 2))
    }

    private static func drawCentered(_ text: NSAttributedString, row: Int, cell: CGRect, palette p: MapPalette) {
        let width = text.size().width
        let room = cell.width - p.cellWidth * 3
        let y = cell.minY + p.cellHeight * CGFloat(row + 1)
        if width <= room {
            draw(text, at: CGPoint(x: cell.midX - width / 2, y: y), palette: p)
        } else {
            let clipped = NSMutableAttributedString(attributedString: text)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            clipped.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: clipped.length))
            clipped.draw(with: CGRect(x: cell.minX + p.cellWidth * 1.5,
                                      y: y + (p.cellHeight - p.naturalLineHeight) / 2,
                                      width: room, height: p.naturalLineHeight),
                         options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    /// Small labels sitting on the top border, right-aligned, like a titled
    /// TUI frame.
    private static func drawTags(_ tags: [(String, NSColor)], cell: CGRect, palette p: MapPalette,
                                 in ctx: CGContext) {
        var right = cell.maxX - p.cellWidth * 2
        for (label, color) in tags.reversed() {
            let text = NSAttributedString(string: label, attributes: [.font: p.font, .foregroundColor: color])
            let size = text.size()
            let origin = CGPoint(x: right - size.width, y: cell.minY + (p.cellHeight - size.height) / 2)
            ctx.setFillColor(p.background.cgColor)
            ctx.fill(CGRect(x: origin.x - p.cellWidth / 2, y: origin.y, width: size.width + p.cellWidth,
                            height: size.height))
            text.draw(at: origin)
            right = origin.x - p.cellWidth * 1.5
        }
    }

    private static func drawUnreadBadge(on frame: CGRect, label: String?, palette p: MapPalette,
                                        hair: CGFloat, in ctx: CGContext) {
        let dotR = max(3.5, 4.0 * hair)
        let dotCenter = CGPoint(x: frame.maxX - dotR * 0.4, y: frame.minY + dotR * 0.4)
        ctx.saveGState()
        ctx.setFillColor(NSColor.systemRed.cgColor)
        ctx.fillEllipse(in: CGRect(x: dotCenter.x - dotR, y: dotCenter.y - dotR,
                                   width: dotR * 2, height: dotR * 2))
        if let label {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: p.bold,
                .foregroundColor: NSColor.white,
            ]
            let text = NSAttributedString(string: label, attributes: attrs)
            let sz = text.size()
            let pillRect = CGRect(x: dotCenter.x - dotR - sz.width - p.cellWidth * 1.6,
                                  y: frame.minY - sz.height / 2,
                                  width: sz.width + p.cellWidth,
                                  height: sz.height + 2)
            let pill = CGPath(roundedRect: pillRect, cornerWidth: 3, cornerHeight: 3, transform: nil)
            ctx.addPath(pill)
            ctx.setFillColor(NSColor.systemRed.cgColor)
            ctx.fillPath()
            text.draw(at: CGPoint(x: pillRect.minX + p.cellWidth / 2, y: pillRect.minY + 1))
        }
        ctx.restoreGState()
    }
}

// MARK: - The view

/// Lets the SwiftUI chrome drive the canvas (fit, home, jump to a box) and
/// read back the zoom and selection.
@MainActor
final class MapCanvasController: ObservableObject {
    static let viewportKey = "glint.map.viewports"

    @Published var scale: CGFloat = 1
    @Published var selectedID: String?
    weak var view: MapCanvasNSView?
    /// Clicking an area's "N built" line opens or folds it.
    var toggleFold: ((String) -> Void)?

    func fit() { view?.fit(animated: true) }
    func home() { view?.home() }
    func zoom(by factor: CGFloat) { view?.zoomAtCenter(by: factor) }

    func select(_ id: String?, reveal: Bool = false) {
        selectedID = id
        view?.needsDisplay = true
        if reveal, let id { view?.reveal(id) }
    }
}

final class MapCanvasNSView: NSView {
    static let minScale: CGFloat = 0.1
    static let maxScale: CGFloat = 2.5
    /// The header floats over the top of the canvas.
    static let topInset: CGFloat = 44

    weak var controller: MapCanvasController?
    var scene: MapScene? {
        didSet {
            needsDisplay = true
            applyInitialViewportIfNeeded()
        }
    }

    private(set) var offset = CGPoint.zero
    private(set) var scale: CGFloat = 1
    private var viewportProject: String?
    private var hoveredID: String?
    private var dragStart: CGPoint?
    private var dragOrigin = CGPoint.zero
    private var dragged = false
    private var saveWork: DispatchWorkItem?
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        guard var scene else {
            NSColor.clear.setFill()
            dirtyRect.fill()
            return
        }
        scene.hoveredID = hoveredID
        MapRenderer.draw(scene, in: ctx, size: bounds.size, offset: offset, scale: scale)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        applyInitialViewportIfNeeded()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow,
                                                         .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    // MARK: Viewport

    private var cellSize: CGSize {
        guard let palette = scene?.palette else { return CGSize(width: 7, height: 18) }
        return CGSize(width: palette.cellWidth, height: palette.cellHeight)
    }

    private var contentSize: CGSize {
        guard let layout = scene?.layout else { return .zero }
        return CGSize(width: CGFloat(layout.width) * cellSize.width, height: CGFloat(layout.height) * cellSize.height)
    }

    /// First time a project shows (and the view has a size): the saved
    /// viewport, or the whole map.
    private func applyInitialViewportIfNeeded() {
        guard let scene, bounds.width > 50, bounds.height > 50, viewportProject != scene.project.id else { return }
        viewportProject = scene.project.id
        let saved = (UserDefaults.standard.dictionary(forKey: MapCanvasController.viewportKey)?[scene.project.id])
            as? [Double]
        if let saved, saved.count == 3, saved[2] > 0 {
            setViewport(offset: CGPoint(x: saved[0], y: saved[1]), scale: CGFloat(saved[2]), save: false)
        } else {
            fit(animated: false)
        }
    }

    private func setViewport(offset newOffset: CGPoint, scale newScale: CGFloat, save: Bool = true) {
        scale = min(max(newScale, Self.minScale), Self.maxScale)
        offset = newOffset
        needsDisplay = true
        if controller?.scale != scale { controller?.scale = scale }
        guard save, let id = scene?.project.id else { return }
        saveWork?.cancel()
        let value = [Double(offset.x), Double(offset.y), Double(scale)]
        let work = DispatchWorkItem {
            var all = UserDefaults.standard.dictionary(forKey: MapCanvasController.viewportKey) ?? [:]
            all[id] = value
            UserDefaults.standard.set(all, forKey: MapCanvasController.viewportKey)
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func zoom(by factor: CGFloat, around point: CGPoint) {
        let target = min(max(scale * factor, Self.minScale), Self.maxScale)
        guard target != scale else { return }
        let world = CGPoint(x: (point.x - offset.x) / scale, y: (point.y - offset.y) / scale)
        setViewport(offset: CGPoint(x: point.x - world.x * target, y: point.y - world.y * target), scale: target)
    }

    func zoomAtCenter(by factor: CGFloat) {
        zoom(by: factor, around: CGPoint(x: bounds.midX, y: bounds.midY))
    }

    /// The whole map in view, never magnified past 100%.
    func fit(animated: Bool) {
        let content = contentSize
        guard content.width > 0, content.height > 0 else { return }
        let margin: CGFloat = 36
        let room = CGSize(width: bounds.width - margin * 2, height: bounds.height - Self.topInset - margin * 2)
        let target = min(1, max(Self.minScale, min(room.width / content.width, room.height / content.height)))
        let x = (bounds.width - content.width * target) / 2
        let y = Self.topInset + margin + max(0, (room.height - content.height * target) / 2)
        setViewport(offset: CGPoint(x: x, y: y), scale: target)
    }

    /// 100%, project root at the top center.
    func home() {
        guard let root = scene?.layout.box(id: MapLayout.rootID) else { return }
        let midX = CGFloat(root.midX) * cellSize.width
        setViewport(offset: CGPoint(x: bounds.midX - midX, y: Self.topInset + 28), scale: 1)
    }

    /// Bring a box into view (keeping the zoom unless it is too far out to read).
    func reveal(_ id: String) {
        guard let box = scene?.layout.box(id: id) else { return }
        let target = max(scale, 0.8)
        let mid = CGPoint(x: CGFloat(box.midX) * cellSize.width,
                          y: (CGFloat(box.y) + CGFloat(box.h) / 2) * cellSize.height)
        setViewport(offset: CGPoint(x: bounds.midX - mid.x * target, y: bounds.midY - mid.y * target), scale: target)
    }

    private func box(at point: CGPoint) -> MapBox? {
        guard let layout = scene?.layout else { return nil }
        let x = Double((point.x - offset.x) / scale / cellSize.width)
        let y = Double((point.y - offset.y) / scale / cellSize.height)
        return layout.box(atCellX: x, cellY: y)
    }

    // MARK: Events

    override func scrollWheel(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control) {
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 8
            zoom(by: exp(delta * 0.006), around: point)
            return
        }
        let multiplier: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
        setViewport(offset: CGPoint(x: offset.x + event.scrollingDeltaX * multiplier,
                                    y: offset.y + event.scrollingDeltaY * multiplier), scale: scale)
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification, around: convert(event.locationInWindow, from: nil))
    }

    override func smartMagnify(with event: NSEvent) {
        fit(animated: true)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        dragStart = convert(event.locationInWindow, from: nil)
        dragOrigin = offset
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragStart else { return }
        let point = convert(event.locationInWindow, from: nil)
        let dx = point.x - dragStart.x, dy = point.y - dragStart.y
        if !dragged, abs(dx) + abs(dy) < 4 { return }
        if !dragged { NSCursor.closedHand.push() }
        dragged = true
        setViewport(offset: CGPoint(x: dragOrigin.x + dx, y: dragOrigin.y + dy), scale: scale)
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragStart = nil }
        if dragged {
            NSCursor.pop()
            return
        }
        let hit = box(at: convert(event.locationInWindow, from: nil))
        switch hit?.content {
        case .todo?, .feature?:
            controller?.select(hit?.id == controller?.selectedID ? nil : hit?.id)
        case let .folded(area, _, _)?:
            controller?.toggleFold?(area)
        default:
            controller?.select(nil)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let hit = box(at: convert(event.locationInWindow, from: nil))
        var id: String?
        switch hit?.content {
        case .todo?, .feature?: id = hit?.id
        default: break
        }
        if id != hoveredID {
            hoveredID = id
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredID != nil {
            hoveredID = nil
            needsDisplay = true
        }
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch (event.keyCode, flags) {
        case (53, []):   // esc
            controller?.select(nil)
        case (29, .command):   // ⌘0
            fit(animated: true)
        case (24, .command), (24, [.command, .shift]):   // ⌘= / ⌘+
            zoomAtCenter(by: 1.25)
        case (27, .command):   // ⌘-
            zoomAtCenter(by: 0.8)
        default:
            super.keyDown(with: event)
        }
    }
}

struct MapCanvas: NSViewRepresentable {
    let scene: MapScene
    let controller: MapCanvasController

    func makeNSView(context: Context) -> MapCanvasNSView {
        let view = MapCanvasNSView()
        view.controller = controller
        controller.view = view
        view.scene = scene
        return view
    }

    func updateNSView(_ view: MapCanvasNSView, context: Context) {
        view.controller = controller
        controller.view = view
        // The workspace store publishes constantly; only a real change
        // (files, theme, font, selection) is worth a redraw.
        if view.scene != scene { view.scene = scene }
    }
}
