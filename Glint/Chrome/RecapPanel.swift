import AppKit
import SwiftUI

/// Fork: the right panel's Recap page. One day at a time: how many to-dos
/// were finished, how they split over the four quadrants, and for each one
/// the agent time and start → close time. ‹ › hop between days that have
/// records; the bars are the last two weeks; the date opens a month view.
/// Same TUI look as the To-dos page. Mounted from ContentView only.
struct RecapPanel: View {
    @EnvironmentObject var store: WorkspaceStore
    @ObservedObject private var recap = RecapStore.shared
    @State private var selected = BacklogStore.dayString(Date())
    @State private var expanded: Set<String> = []
    @State private var showDropped = false
    @State private var showOngoing = false
    @State private var calendarOpen = false

    private var today: String { BacklogStore.dayString(Date()) }

    var body: some View {
        let tui = TUIStyle(store: store)
        let day = recap.day(selected)
        VStack(alignment: .leading, spacing: 0) {
            header(tui)
            TUIRule()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    summary(day, tui)
                    quadrantGrid(day, tui)
                    TUIRule()
                    list(day, tui)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
        }
        .font(tui.font)
        .foregroundStyle(TUIStyle.fg)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.bgPane.opacity(store.terminalOpacity))
        .background(NoDragSurface())
        .environment(\.tuiStyle, tui)
        .onAppear { recap.startWatching() }
        .onDisappear { recap.stopWatching() }
    }

    // MARK: Header

    private func header(_ tui: TUIStyle) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                SidePanelTabs()
                Spacer()
                TUIButton(verbatim: "✕", help: "Hide Panel") { SidePanel.close() }
            }
            HStack(spacing: 8) {
                navButton("‹", help: "Previous day with records", target: previousDay)
                Button { calendarOpen.toggle() } label: {
                    (Text(verbatim: selected + "  ") + Text(verbatim: Self.weekday(selected)).foregroundColor(TUIStyle.dim))
                        .font(tui.bold)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Pick a Date")
                .popover(isPresented: $calendarOpen, arrowEdge: .bottom) {
                    RecapCalendar(selected: selected, today: today, counts: recap.doneCounts,
                                  active: recap.activeDays) { day in
                        selected = day
                        calendarOpen = false
                    }
                    .environment(\.tuiStyle, tui)
                }
                navButton("›", help: "Next day with records", target: nextDay)
                Spacer()
                if selected != today {
                    TUIButton("Today") { selected = today }
                }
            }
            sparkline(tui)
        }
        .padding(.horizontal, 12)
        .padding(.top, 16)
        .padding(.bottom, 9)
    }

    private func navButton(_ glyph: String, help: LocalizedStringKey, target: String?) -> some View {
        Button { if let target { selected = target } } label: {
            Text(verbatim: glyph)
                .foregroundStyle(target == nil ? TUIStyle.dimmer : TUIStyle.link)
                .padding(.horizontal, 3)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(target == nil)
        .help(help)
    }

    private var previousDay: String? {
        recap.activeDays.filter { $0 < selected }.max()
    }

    /// The next day with records, or today when nothing lies between.
    private var nextDay: String? {
        guard selected < today else { return nil }
        return recap.activeDays.filter { $0 > selected && $0 <= today }.min() ?? today
    }

    /// Fourteen days with the selected one in them (ending today at most);
    /// bar height = completed that day. Click a bar to go there.
    private func sparkline(_ tui: TUIStyle) -> some View {
        let days = Self.window(around: selected, today: today)
        let counts = recap.doneCounts
        let peak = max(1, days.map { counts[$0] ?? 0 }.max() ?? 1)
        return HStack(spacing: 2) {
            ForEach(days, id: \.self) { day in
                let count = counts[day] ?? 0
                Button { selected = day } label: {
                    Text(verbatim: Self.bar(count, peak: peak))
                        .foregroundStyle(day == selected ? TUIStyle.link
                                         : count > 0 ? TUIStyle.ansi(10) : TUIStyle.dimmer)
                        .underline(day == selected)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(Text("\(String(day.dropFirst(5))) · \(count) done"))
            }
            Text(verbatim: "  " + String(days.first?.dropFirst(5) ?? "") + " – " + String(days.last?.dropFirst(5) ?? ""))
                .foregroundStyle(TUIStyle.dimmer)
                .lineLimit(1)
        }
    }

    static func bar(_ count: Int, peak: Int) -> String {
        let blocks = ["▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"]
        guard count > 0 else { return "▁" }
        let index = Int((Double(count) / Double(peak) * Double(blocks.count - 1)).rounded())
        return blocks[min(max(index, 1), blocks.count - 1)]
    }

    static func window(around day: String, today: String) -> [String] {
        let cal = Calendar.current
        guard let date = BacklogStore.parseStamp(day)?.date,
              let now = BacklogStore.parseStamp(today)?.date else { return [] }
        let end = min(now, cal.date(byAdding: .day, value: 6, to: date) ?? date)
        return (0..<14).reversed().compactMap { back in
            cal.date(byAdding: .day, value: -back, to: end).map(BacklogStore.dayString)
        }
    }

    static func weekday(_ day: String) -> String {
        guard let date = BacklogStore.parseStamp(day)?.date else { return "" }
        let f = DateFormatter()
        f.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        f.setLocalizedDateFormatFromTemplate("EEE")
        return f.string(from: date)
    }

    // MARK: Summary

    private func summary(_ day: RecapDay, _ tui: TUIStyle) -> some View {
        let dot = Text(verbatim: " · ").foregroundColor(TUIStyle.dimmer)
        var line = Text("\(day.done.count) done").font(tui.bold)
        if day.agentSeconds > 0 {
            line = line + dot + Text("Agent \(Recap.duration(day.agentSeconds))").foregroundColor(TUIStyle.dim)
        }
        if !day.dropped.isEmpty {
            line = line + dot + Text("\(day.dropped.count) dropped").foregroundColor(TUIStyle.dim)
        }
        return line
            .lineLimit(1)
            .help("Agent time counts only while an agent in the to-do's workspace is thinking or running tools.")
    }

    /// The four counts laid out like the board.
    private func quadrantGrid(_ day: RecapDay, _ tui: TUIStyle) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                quadrantCell(.urgentImportant, day, tui)
                TUIVRule()
                quadrantCell(.important, day, tui)
            }
            TUIRule().gridCellColumns(3)
            GridRow {
                quadrantCell(.urgent, day, tui)
                TUIVRule()
                quadrantCell(.neither, day, tui)
            }
        }
        .overlay(Rectangle().stroke(TUIStyle.dimmer.opacity(0.6), lineWidth: 1))
    }

    private func quadrantCell(_ quadrant: BacklogQuadrant, _ day: RecapDay, _ tui: TUIStyle) -> some View {
        let count = day.done(in: quadrant).count
        return HStack(spacing: 6) {
            Text(BacklogStyle.title(quadrant))
                .foregroundStyle(count > 0 ? BacklogStyle.color(quadrant) : TUIStyle.dim)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 4)
            Text(verbatim: "\(count)")
                .font(count > 0 ? tui.bold : tui.font)
                .foregroundStyle(count > 0 ? TUIStyle.fg : TUIStyle.dimmer)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity)
    }

    // MARK: List

    @ViewBuilder
    private func list(_ day: RecapDay, _ tui: TUIStyle) -> some View {
        if day.done.isEmpty {
            Text("Nothing finished this day.").foregroundStyle(TUIStyle.dim)
        }
        ForEach(Self.sections, id: \.self) { section in
            let entries = day.done(in: section.quadrant)
            if !entries.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    sectionHeader(section, entries, tui)
                    ForEach(entries) { entry in row(entry) }
                }
            }
        }
        if !day.dropped.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                foldHeader(open: showDropped, title: Text("\(day.dropped.count) dropped"), seconds: nil) {
                    showDropped.toggle()
                }
                if showDropped { ForEach(day.dropped) { entry in row(entry) } }
            }
        }
        if !day.ongoing.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                foldHeader(open: showOngoing, title: Text("\(day.ongoing.count) worked on, not finished"),
                           seconds: day.ongoing.reduce(0) { $0 + $1.seconds }) {
                    showOngoing.toggle()
                }
                if showOngoing { ForEach(day.ongoing) { ongoingRow($0) } }
            }
        }
    }

    private struct Section: Hashable {
        let quadrant: BacklogQuadrant?
    }

    private static let sections = BacklogQuadrant.allCases.map { Section(quadrant: $0) } + [Section(quadrant: nil)]

    private func sectionHeader(_ section: Section, _ entries: [RecapEntry], _ tui: TUIStyle) -> some View {
        let seconds = entries.reduce(0) { $0 + recap.agentSeconds($1.number) }
        return HStack(spacing: 6) {
            if let quadrant = section.quadrant {
                Text(verbatim: "■").foregroundStyle(BacklogStyle.color(quadrant))
                Text(BacklogStyle.title(quadrant)).font(tui.bold)
            } else {
                Text(verbatim: "□").foregroundStyle(TUIStyle.dim)
                Text("Not Sorted").font(tui.bold)
            }
            Text(verbatim: "\(entries.count)").foregroundStyle(TUIStyle.dim)
            Spacer(minLength: 4)
            if seconds > 0 {
                Text(verbatim: Recap.duration(seconds)).foregroundStyle(TUIStyle.dim)
            }
        }
        .lineLimit(1)
        .padding(.top, 4)
    }

    private func foldHeader(open: Bool, title: Text, seconds: Int?, toggle: @escaping () -> Void) -> some View {
        Button(action: toggle) {
            HStack(spacing: 6) {
                Text(verbatim: open ? "▾" : "▸").foregroundStyle(TUIStyle.dim)
                title.foregroundStyle(TUIStyle.dim)
                Spacer(minLength: 4)
                if let seconds, seconds > 0 {
                    Text(verbatim: Recap.duration(seconds)).foregroundStyle(TUIStyle.dim)
                }
            }
            .lineLimit(1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 4)
    }

    private func row(_ entry: RecapEntry) -> some View {
        RecapRow(entry: entry, agentSeconds: recap.agentSeconds(entry.number),
                 expanded: expanded.contains(entry.id)) {
            if expanded.contains(entry.id) { expanded.remove(entry.id) } else { expanded.insert(entry.id) }
        }
    }

    private func ongoingRow(_ item: RecapOngoing) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(verbatim: "●").foregroundStyle(BacklogStyle.color(.doing))
            VStack(alignment: .leading, spacing: 2) {
                (Text(verbatim: "#\(item.number) ").foregroundColor(TUIStyle.dim) + Text(verbatim: item.title))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                metaText([
                    item.project.map { Text(verbatim: ($0 as NSString).lastPathComponent) },
                    Text("agent \(Recap.duration(item.seconds)) this day"),
                ])
            }
        }
        .padding(.leading, 10)
        .padding(.vertical, 3)
    }
}

/// `a · b · c` in the dim meta color, skipping nils.
func metaText(_ parts: [Text?]) -> some View {
    let present = parts.compactMap { $0 }
    let dot = Text(verbatim: " · ").foregroundColor(TUIStyle.dimmer)
    let joined = present.dropFirst().reduce(present.first?.foregroundColor(TUIStyle.dim) ?? Text(verbatim: " ")) {
        $0 + dot + $1.foregroundColor(TUIStyle.dim)
    }
    return joined.lineLimit(1)
}

// MARK: - Row

/// One closed to-do: number + title, then project · agent time · start →
/// close · close time. Click to see what was asked and open the file.
struct RecapRow: View {
    let entry: RecapEntry
    let agentSeconds: Int
    let expanded: Bool
    let toggle: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(verbatim: BacklogStyle.glyph(entry.status))
                .foregroundStyle(entry.status == .done ? TUIStyle.ansi(10) : TUIStyle.dim)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if let number = entry.number {
                        Text(verbatim: "#\(number)").foregroundStyle(TUIStyle.dim)
                    }
                    Text(verbatim: entry.title)
                        .foregroundStyle(entry.status == .dropped ? TUIStyle.dim : TUIStyle.fg)
                        .lineLimit(expanded ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                metaText([
                    entry.projectName.map { Text(verbatim: $0) },
                    agentSeconds > 0 ? Text("agent \(Recap.duration(agentSeconds))") : nil,
                    spanText,
                    entry.closedTime.map { Text(verbatim: $0) },
                    entry.closedBy == "claude" ? Text("Checked by Claude") : nil,
                ])
                if expanded { details }
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(hovering ? Theme.current.selectionBg.opacity(0.16) : .clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: toggle)
        .contextMenu {
            Button("Open File") { RecapStore.openFile(entry.url) }
            Button("Copy Prompt") { BacklogStore.copyToPasteboard(entry.prompt) }
            Divider()
            Button("Show in Finder") { RecapStore.reveal(entry.url) }
        }
    }

    private var spanText: Text? {
        switch Recap.span(started: entry.started, closed: entry.closed) {
        case let .seconds(seconds)?: return Text("took \(Recap.duration(seconds))")
        case let .days(days)?: return Text("over \(days) days")
        case nil: return nil
        }
    }

    private var details: some View {
        let body = entry.original.isEmpty ? entry.prompt : entry.original
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 7) {
                Rectangle().fill(TUIStyle.dimmer).frame(width: 1)
                Text(verbatim: body.isEmpty ? "—" : body)
                    .foregroundStyle(TUIStyle.dim)
                    .lineLimit(12)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 2)
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                TUIButton("Open File") { RecapStore.openFile(entry.url) }
                TUIButton("Show in Finder") { RecapStore.reveal(entry.url) }
            }
        }
    }
}

// MARK: - Month view

/// The date's popover: one month, days with completions in green with the
/// count, days with only agent time dim-underlined. Future days are off.
struct RecapCalendar: View {
    @Environment(\.tuiStyle) private var tui
    let selected: String
    let today: String
    let counts: [String: Int]
    let active: Set<String>
    let pick: (String) -> Void
    @State private var month: Date?

    private var calendar: Calendar { .current }

    var body: some View {
        let shown = month ?? monthStart(of: BacklogStore.parseStamp(selected)?.date ?? Date())
        VStack(spacing: 8) {
            HStack {
                step("‹", by: -1, from: shown)
                Spacer()
                Text(verbatim: Self.monthTitle(shown)).font(tui.bold)
                Spacer()
                step("›", by: 1, from: shown)
            }
            Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                GridRow {
                    ForEach(weekdaySymbols, id: \.self) { symbol in
                        Text(verbatim: symbol).foregroundStyle(TUIStyle.dim).frame(width: 30)
                    }
                }
                // Indexed: the blank cells are all "".
                let rows = weeks(of: shown)
                ForEach(rows.indices, id: \.self) { r in
                    GridRow {
                        ForEach(rows[r].indices, id: \.self) { c in cell(rows[r][c]) }
                    }
                }
            }
        }
        .font(tui.font)
        .foregroundStyle(TUIStyle.fg)
        .padding(12)
        .background(Theme.bgPane)
    }

    private func step(_ glyph: String, by months: Int, from shown: Date) -> some View {
        Button { month = calendar.date(byAdding: .month, value: months, to: shown) } label: {
            Text(verbatim: glyph).foregroundStyle(TUIStyle.link).padding(.horizontal, 4).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func cell(_ day: String) -> some View {
        if day.isEmpty {
            Color.clear.frame(width: 30, height: 30)
        } else {
            let count = counts[day] ?? 0
            let future = day > today
            Button { pick(day) } label: {
                VStack(spacing: 0) {
                    Text(verbatim: String(Int(day.suffix(2)) ?? 0))
                        .foregroundStyle(future ? TUIStyle.dimmer : day == selected ? Theme.bgPane : TUIStyle.fg)
                        .underline(day == today)
                    Text(verbatim: count > 0 ? "\(count)" : active.contains(day) ? "·" : " ")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(day == selected ? Theme.bgPane : count > 0 ? TUIStyle.ansi(10) : TUIStyle.dim)
                }
                .frame(width: 30, height: 30)
                .background(day == selected ? TUIStyle.link : Color.clear)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(future)
        }
    }

    private func monthStart(of date: Date) -> Date {
        calendar.date(from: calendar.dateComponents([.year, .month], from: date)) ?? date
    }

    /// Weekday initials starting from the locale's first weekday.
    private var weekdaySymbols: [String] {
        let f = DateFormatter()
        f.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        let symbols = f.veryShortStandaloneWeekdaySymbols ?? ["S", "M", "T", "W", "T", "F", "S"]
        let first = calendar.firstWeekday - 1
        return Array(symbols[first...] + symbols[..<first])
    }

    /// Rows of `yyyy-MM-dd`, "" for the blanks before the 1st and after the end.
    private func weeks(of month: Date) -> [[String]] {
        guard let range = calendar.range(of: .day, in: .month, for: month) else { return [] }
        let lead = (calendar.component(.weekday, from: month) - calendar.firstWeekday + 7) % 7
        var cells = Array(repeating: "", count: lead)
        for offset in 0..<range.count {
            if let date = calendar.date(byAdding: .day, value: offset, to: month) {
                cells.append(BacklogStore.dayString(date))
            }
        }
        while cells.count % 7 != 0 { cells.append("") }
        return stride(from: 0, to: cells.count, by: 7).map { Array(cells[$0..<min($0 + 7, cells.count)]) }
    }

    static func monthTitle(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        f.setLocalizedDateFormatFromTemplate("yMMMM")
        return f.string(from: date)
    }
}
