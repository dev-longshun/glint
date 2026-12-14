import SwiftUI
import Darwin

/// Mount the terminal only in log mode, so a hidden surface cannot take focus.
struct PairRunPane<Log: View>: View {
    @EnvironmentObject private var store: WorkspaceStore
    let run: PairRun
    @ViewBuilder let log: () -> Log
    @State private var status: PairRunStatus?
    @State private var loaded = false
    @State private var showLog = false

    var body: some View {
        let tui = TUIStyle(store: store)
        VStack(spacing: 0) {
            if let status, !showLog {
                TimelineView(.periodic(from: .now, by: 1)) { tick in
                    PairRunPanel(number: run.number, status: status, now: tick.date) { showLog = true }
                }
            } else if loaded {
                if status != nil {
                    HStack {
                        Text(verbatim: "Codex · #\(run.number)").foregroundStyle(TUIStyle.dim)
                        Spacer()
                        TUIButton("Show status", primary: true) {
                            showLog = false
                            if let ws = store.selectedWorkspace, ws.selectedTab?.focusedPane == PairStart.logPane,
                               ws.selectedTab?.root.leaves.contains(PairStart.reviewerPane) == true {
                                store.focus(PairStart.reviewerPane)
                            }
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    TUIRule()
                }
                log()
            }
        }
        .environment(\.tuiStyle, tui)
        .font(tui.font)
        .foregroundStyle(TUIStyle.fg)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.bgPane.opacity(store.terminalOpacity))
        .task(id: run.statusFile) {
            // Atomic renames change the inode. Coalesce bursts, and only stat
            // (never reread) an unchanged snapshot. Old CLIs have no snapshot.
            var previous: NSNumber?
            while !Task.isCancelled {
                let file = run.statusFile
                let inode = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.systemFileNumber] as? NSNumber
                if inode != previous {
                    status = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(PairRunStatus.self, from: $0) }
                    previous = inode
                }
                if !loaded { loaded = true }
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            }
        }
    }
}

struct PairRunPanel: View {
    @Environment(\.tuiStyle) private var tui
    let number: Int
    let status: PairRunStatus
    let now: Date
    let showLog: () -> Void

    var body: some View {
        let state = status.state(at: now) { pid in pid > 0 && (kill(pid, 0) == 0 || errno == EPERM) }
        let color = tint(state)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(verbatim: "Codex").font(tui.bold).foregroundStyle(TUIStyle.link)
                Text(verbatim: "#\(number)").foregroundStyle(TUIStyle.dim)
                if status.round > 0 {
                    Text(verbatim: "│").foregroundStyle(TUIStyle.dimmer)
                    Text("Round \(status.round)")
                    if let start = status.startedAt {
                        Text(verbatim: elapsed(start, state: state)).foregroundStyle(TUIStyle.dim)
                    }
                }
                Spacer(minLength: 0)
                TUIButton("Full log", primary: true, action: showLog)
            }
            .lineLimit(1)
            .padding(.horizontal, 12).padding(.top, 16).padding(.bottom, 9)
            TUIRule()
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 7) {
                    Text(verbatim: glyph(state))
                    Text(title(state)).font(tui.bold)
                    Spacer(minLength: 4)
                }
                .foregroundStyle(color)
                if !status.commands.isEmpty && state != .interrupted {
                    ForEach(status.commands.prefix(3), id: \.id) { command in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(verbatim: "$").foregroundStyle(TUIStyle.link)
                            Text(verbatim: command.text).lineLimit(2).truncationMode(.middle)
                            Spacer(minLength: 0)
                            Text(verbatim: elapsed(command.startedAt)).foregroundStyle(color)
                        }
                    }
                }
                if state == .completed { Text("Waiting for Claude to review").foregroundStyle(TUIStyle.dim) }
                if let error = status.error { Text(verbatim: error).lineLimit(3).foregroundStyle(TUIStyle.warn) }
            }
            .padding(.horizontal, 12).padding(.vertical, 11)
            .background(color.opacity(0.07))
            .overlay(alignment: .leading) { Rectangle().fill(color).frame(width: 2) }
            TUIRule()
            HStack(spacing: 7) {
                Text(verbatim: "▾").foregroundStyle(TUIStyle.dim)
                Text("Recent progress").font(tui.bold)
                Text(verbatim: "\(status.progress.count)").foregroundStyle(TUIStyle.dim)
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            ViewThatFits(in: .vertical) {
                progressList.fixedSize(horizontal: false, vertical: true)
                ScrollView { progressList }
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
            TUIRule()
            HStack(spacing: 9) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Process").foregroundStyle(TUIStyle.dim)
                    HStack(spacing: 5) {
                        Text(processLabel(state)).foregroundStyle(color)
                        if let code = status.exitCode {
                            if status.endReason == "signal" { Text("Signal \(code)") } else { Text("Exit \(code)") }
                        } else if let pid = status.pid { Text(verbatim: "PID \(pid)") }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                TUIVRule()
                VStack(alignment: .leading, spacing: 4) {
                    Text("Last event").foregroundStyle(TUIStyle.dim)
                    if let event = status.lastEventAt {
                        HStack(spacing: 6) {
                            Text(verbatim: clock(event))
                            if status.endedAt == nil { Text("\(elapsed(event)) ago").foregroundStyle(TUIStyle.dim) }
                        }
                    } else { Text(verbatim: "—") }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .lineLimit(1).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12).padding(.vertical, 10)
        }
        .font(tui.font).foregroundStyle(TUIStyle.fg)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .border(TUIStyle.dimmer.opacity(0.6))
        .padding(10)
    }

    private var progressList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(status.progress.indices.reversed(), id: \.self) { i in
                progressRow(status.progress[i])
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
    }

    private func progressRow(_ entry: PairRunStatus.Progress) -> some View {
        let warning = entry.kind == .warning || entry.kind == .commandFailed
        let command = entry.kind == .command || entry.kind == .commandFailed
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: clock(entry.at)).foregroundStyle(TUIStyle.dim)
            Text(verbatim: warning ? "!" : (command ? "✓" : "›"))
                .foregroundStyle(warning ? TUIStyle.highlight : (command ? BacklogStyle.color(.doing) : TUIStyle.link))
            Text(verbatim: entry.text).lineLimit(2).truncationMode(.middle)
                .foregroundStyle(command ? Theme.text2 : TUIStyle.fg)
        }
        .padding(.vertical, 5)
    }

    private func clock(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute().second())
    }

    private func elapsed(_ start: Date, state: PairRunStatus.State? = nil) -> String {
        let end = status.endedAt ?? (state == .interrupted ? status.heartbeatAt : nil) ?? now
        let seconds = max(0, Int(end.timeIntervalSince(start)))
        return String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }

    private func title(_ state: PairRunStatus.State) -> LocalizedStringKey {
        switch state {
        case .waiting: return "Waiting for Claude to assign work"
        case .processing: return "Processing"
        case .runningCommand: return "Running command"
        case .quiet: return status.commands.isEmpty ? "No recent progress" : "Long-running command"
        case .stalled: return "Possibly stalled, process still alive"
        case .heartbeatLost: return "Status updates interrupted, process still alive"
        case .completed: return "Round completed"
        case .failed: return "Run failed"
        case .interrupted: return "Run interrupted unexpectedly"
        }
    }

    private func processLabel(_ state: PairRunStatus.State) -> LocalizedStringKey {
        if state == .waiting { return "Not started" }
        if status.endReason == "launch" { return "Launch failed" }
        if state == .interrupted || status.endedAt != nil { return "Exited" }
        return "Alive"
    }

    private func tint(_ state: PairRunStatus.State) -> Color {
        switch state {
        case .quiet: return TUIStyle.highlight
        case .stalled, .heartbeatLost: return Theme.orange
        case .failed, .interrupted: return TUIStyle.warn
        case .waiting: return TUIStyle.dim
        default: return BacklogStyle.color(.doing)
        }
    }

    private func glyph(_ state: PairRunStatus.State) -> String {
        switch state {
        case .failed, .interrupted: return BacklogStyle.glyph(.dropped)
        case .quiet, .stalled, .heartbeatLost: return "!"
        case .completed: return BacklogStyle.glyph(.done)
        case .waiting: return BacklogStyle.glyph(.todo)
        default: return BacklogStyle.glyph(.doing)
        }
    }
}
