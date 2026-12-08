import AppKit
import SwiftUI
import UniformTypeIdentifiers

// Fork: the lanes of BacklogPanel's four-quadrant board (the inbox and the
// quadrants) with drop-to-position. Dragging only moves cards between
// lanes; status changes live in each card's right-click menu. The panel
// itself (header, layout) lives in BacklogPanel.swift.

/// Where a card can be dropped on the board.
enum BacklogLane: Hashable {
    case inbox
    case quadrant(BacklogQuadrant)

    static let all: [BacklogLane] = [.inbox] + BacklogQuadrant.allCases.map { .quadrant($0) }

    var quadrant: BacklogQuadrant? {
        if case let .quadrant(q) = self { return q }
        return nil
    }

    var key: String { quadrant?.rawValue ?? "inbox" }
}

/// The lane under a drag and where in it the card would land.
@MainActor
final class BacklogDragState: ObservableObject {
    @Published var lane: BacklogLane?
    @Published var insertIndex: Int?

    func end() {
        lane = nil
        insertIndex = nil
    }
}

// MARK: - Lane

private struct LaneRowFramesKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// The inbox or one quadrant: a header and its cards. Dropping a card
/// shows a line where it will land; the drop writes quadrant + rank.
struct BacklogLaneView: View {
    enum Height: Equatable {
        /// Fills the exact height it's given and scrolls inside (wide layout).
        case fill
        /// As tall as its cards; the panel scrolls (narrow layout).
        case natural
    }

    @Environment(\.tuiStyle) private var tui
    let lane: BacklogLane
    let items: [BacklogItem]
    let height: Height
    var collapsed = false
    /// Non-nil makes the header a collapse toggle (narrow layout).
    var toggleCollapsed: (() -> Void)?
    var emptyHint: LocalizedStringKey?
    let expanded: Set<String>
    let toggleExpanded: (String) -> Void
    @ObservedObject var drag: BacklogDragState
    /// (dropped card id, id of the card it lands above — nil for the end)
    let onDrop: (String, String?) -> Void

    @State private var frames: [String: CGRect] = [:]

    private var space: String { "backlog-lane-\(lane.key)" }
    private var targeted: Bool { drag.lane == lane }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if !collapsed { content }
        }
        .frame(maxWidth: .infinity, maxHeight: height == .fill ? .infinity : nil, alignment: .topLeading)
        .background(targeted ? Theme.current.selectionBg.opacity(0.10) : Color.clear)
        .overlay(alignment: .topLeading) { insertionLine }
        .clipped()
        .coordinateSpace(name: space)
        .onPreferenceChange(LaneRowFramesKey.self) { frames = $0 }
        .contentShape(Rectangle())
        .onDrop(of: [.plainText], delegate: LaneDropDelegate(
            lane: lane, ids: items.map(\.id), frames: frames, drag: drag, perform: onDrop))
    }

    private var header: some View {
        HStack(spacing: 6) {
            if toggleCollapsed != nil {
                Text(verbatim: collapsed ? "▸" : "▾").foregroundStyle(TUIStyle.dim)
            }
            switch lane {
            case .inbox:
                Text("Inbox").font(tui.bold)
                Text(verbatim: "\(items.count)").foregroundStyle(TUIStyle.dim)
                Text("not in a quadrant").foregroundStyle(TUIStyle.dimmer).lineLimit(1)
                Spacer(minLength: 0)
            case let .quadrant(q):
                Text(verbatim: "■").foregroundStyle(BacklogStyle.color(q))
                Text(BacklogStyle.title(q)).font(tui.bold).foregroundStyle(BacklogStyle.color(q)).lineLimit(1)
                Text(verbatim: "\(items.count)").foregroundStyle(TUIStyle.dim)
                Spacer(minLength: 4)
                Text(BacklogStyle.hint(q)).foregroundStyle(TUIStyle.dimmer).lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 7)
        .padding(.bottom, 4)
        .contentShape(Rectangle())
        .onTapGesture { toggleCollapsed?() }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(items) { item in
                BacklogRow(item: item,
                           expanded: expanded.contains(item.id),
                           toggleExpanded: { toggleExpanded(item.id) })
                    .background(GeometryReader { g in
                        Color.clear.preference(key: LaneRowFramesKey.self,
                                               value: [item.id: g.frame(in: .named(space))])
                    })
            }
            if items.isEmpty { empty }
        }
        .padding(.bottom, 6)
    }

    @ViewBuilder
    private var content: some View {
        switch height {
        case .natural:
            rows
        case .fill:
            ScrollView { rows }
                .frame(maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var empty: some View {
        if targeted {
            Text("Drop here")
                .foregroundStyle(TUIStyle.link)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        } else if let emptyHint {
            Text(emptyHint)
                .foregroundStyle(TUIStyle.dim)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10)
                .padding(.vertical, 2)
        } else {
            (Text(verbatim: "┄┄ ") + Text("Empty") + Text(verbatim: " ┄┄"))
                .foregroundStyle(TUIStyle.dimmer)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }
    }

    /// Where the dragged card will land. The inbox has no order, so no line.
    @ViewBuilder
    private var insertionLine: some View {
        if targeted, lane.quadrant != nil, let index = drag.insertIndex, let y = lineY(index) {
            Rectangle()
                .fill(TUIStyle.link)
                .frame(height: 2)
                .padding(.horizontal, 6)
                .offset(y: y - 1)
                .allowsHitTesting(false)
        }
    }

    private func lineY(_ index: Int) -> CGFloat? {
        if index < items.count, let f = frames[items[index].id] { return f.minY }
        if let last = items.last, let f = frames[last.id] { return f.maxY }
        return nil
    }
}

/// Hover → insertion index; drop → (card id, id it lands above).
private struct LaneDropDelegate: DropDelegate {
    let lane: BacklogLane
    let ids: [String]
    let frames: [String: CGRect]
    let drag: BacklogDragState
    let perform: (String, String?) -> Void

    private func index(at y: CGFloat) -> Int {
        for (i, id) in ids.enumerated() {
            if let f = frames[id], y < f.midY { return i }
        }
        return ids.count
    }

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.plainText])
    }

    func dropEntered(info: DropInfo) {
        hover(info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        hover(info)
        return DropProposal(operation: .move)
    }

    private func hover(_ info: DropInfo) {
        let i = index(at: info.location.y)
        if drag.lane != lane { drag.lane = lane }
        if drag.insertIndex != i { drag.insertIndex = i }
    }

    func dropExited(info: DropInfo) {
        if drag.lane == lane {
            drag.lane = nil
            drag.insertIndex = nil
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        let i = index(at: info.location.y)
        let before = i < ids.count ? ids[i] : nil
        drag.end()
        guard let provider = info.itemProviders(for: [.plainText]).first else { return false }
        let perform = self.perform
        _ = provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let id = object as? NSString else { return }
            let card = id as String
            DispatchQueue.main.async { perform(card, before) }
        }
        return true
    }
}

// MARK: - Splitter

/// A 1pt rule between two board areas that drags up and down. The grab
/// area is 10pt tall, laid over the neighbours rather than taking space;
/// on hover the rule lights up with a grip in the middle. Double-click
/// puts the default split back.
struct BoardSplitter: View {
    let onBegin: () -> Void
    /// Vertical distance since the drag began.
    let onDrag: (CGFloat) -> Void
    let onEnd: () -> Void
    let onReset: () -> Void
    @State private var hovering = false
    @State private var dragging = false
    @State private var cursorPushed = false

    static let grabHeight: CGFloat = 10

    var body: some View {
        let lit = hovering || dragging
        Rectangle()
            .fill(lit ? TUIStyle.link : TUIStyle.dimmer)
            .frame(height: 1)
            .opacity(lit ? 1 : 0.6)
            .overlay {
                ZStack {
                    Color.clear
                    if lit {
                        Capsule().fill(TUIStyle.link).frame(width: 32, height: 4)
                    }
                }
                .frame(height: Self.grabHeight)
                .contentShape(Rectangle())
                .background(NoDragSurface())
                .onHover { inside in
                    hovering = inside
                    syncCursor()
                }
                .gesture(
                    DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { value in
                            if !dragging {
                                dragging = true
                                onBegin()
                            }
                            onDrag(value.translation.height)
                        }
                        .onEnded { _ in
                            dragging = false
                            onEnd()
                            syncCursor()
                        }
                )
                .onTapGesture(count: 2, perform: onReset)
                .help("Drag to resize · Double-click to reset")
            }
            // Above the area below, which would otherwise cover the lower
            // half of the grab strip.
            .zIndex(1)
            .onDisappear {
                if cursorPushed { NSCursor.pop(); cursorPushed = false }
            }
    }

    /// Keep the up-down cursor while hovering or dragging (the pointer can
    /// leave the strip mid-drag).
    private func syncCursor() {
        let want = hovering || dragging
        if want && !cursorPushed {
            NSCursor.resizeUpDown.push()
            cursorPushed = true
        } else if !want && cursorPushed {
            NSCursor.pop()
            cursorPushed = false
        }
    }
}
