import XCTest
import SwiftUI
@testable import Glint

final class PairRunStatusTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    // codex-cli 0.177.4, exec --ephemeral --json --sandbox read-only, with
    // the session UUID and home path replaced. The two warnings are real.
    func testRecordedRunAcrossArbitraryReadBoundaries() throws {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "PairRun", withExtension: "jsonl"))
        let bytes = try Data(contentsOf: file)
        var run = PairRunStream(round: 2, pid: 4321, now: start)
        var lines: [String] = []
        var sawCommand = false
        for byte in bytes {
            run.receive(Data([byte]), at: start) { lines.append($0) }
            if run.status.phase == .runningCommand {
                sawCommand = true
                XCTAssertEqual(run.status.commands.first?.text, "/bin/zsh -lc 'printf glint-ok'")
                XCTAssertEqual(run.status.commands.first?.startedAt, start)
            }
        }
        XCTAssertTrue(sawCommand)
        XCTAssertEqual(run.threadID, "00000000-0000-4000-8000-000000000001")
        XCTAssertEqual(run.status.progress.map(\.kind), [.warning, .warning, .command, .message])
        XCTAssertEqual(run.status.commands.count, 0)
        XCTAssertTrue(lines.contains { $0.contains("exit 0") && $0.hasSuffix("\nglint-ok") })
        XCTAssertFalse(lines.contains { $0.hasPrefix("{") })
        run.finish(code: 0, signalled: false, at: start.addingTimeInterval(2)) { lines.append($0) }
        XCTAssertEqual(run.status.phase, .completed)
        XCTAssertEqual(run.status.exitCode, 0)
        XCTAssertEqual(run.status.lastEventAt, start)
        XCTAssertEqual(run.status.endReason, "exit")
    }

    func testUnrecognizedLinesUTF8AndLargeOutput() throws {
        var run = PairRunStream(round: 1, pid: 12, now: start)
        var log: [String] = []
        let unknown = #"{"type":"item.completed","item":{"id":"a","type":"future"}}"#
        let text = String(repeating: "测试", count: 500)
        let message = #"{"type":"item.completed","item":{"id":"b","type":"reasoning","text":"\#(text)"}}"#
        let output = String(repeating: "raw-output", count: 10000)
        let command = #"{"type":"item.completed","item":{"id":"c","type":"command_execution","command":"rg missing","aggregated_output":"\#(output)","exit_code":1}}"#
        let bytes = Data(("not JSON\n" + unknown + "\n" + String(repeating: message + "\n", count: 20) + command).utf8)
        for i in stride(from: 0, to: bytes.count, by: 257) {
            run.receive(bytes[i..<min(i + 257, bytes.count)], at: start) { log.append($0) }
        }
        run.finish(code: 0, signalled: false, at: start) { log.append($0) }
        XCTAssertEqual(log[0], "not JSON")
        XCTAssertEqual(log[1], unknown)
        XCTAssertTrue(log[2].contains(text))
        XCTAssertTrue(log.last?.contains(output) == true)
        XCTAssertEqual(run.status.progress.count, 16)
        XCTAssertEqual(run.status.progress.last?.kind, .commandFailed)
        XCTAssertTrue(run.status.progress.allSatisfy { $0.text.count <= 512 })
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(run.status), as: UTF8.self).contains("raw-output"))
        XCTAssertEqual(run.status.phase, .completed)
    }

    func testParallelCommandCompletionAndTurnFailure() {
        var run = PairRunStream(round: 1, pid: 10, now: start)
        let events = """
        {"type":"item.started","item":{"id":"a","type":"command_execution","command":"sleep 20"}}
        {"type":"item.started","item":{"id":"b","type":"command_execution","command":"rg missing"}}
        {"type":"item.completed","item":{"id":"b","type":"command_execution","command":"rg missing","exit_code":1}}
        """
        run.receive(Data((events + "\n").utf8), at: start) { _ in }
        XCTAssertEqual(run.status.commands.map(\.id), ["a"])
        XCTAssertEqual(run.status.phase, .runningCommand)
        run.receive(Data(#"{"type":"turn.failed","error":{"message":"timeout"}}"#.utf8), at: start) { _ in }
        run.finish(code: 1, signalled: false, at: start) { _ in }
        XCTAssertEqual(run.status.phase, .failed)
        XCTAssertEqual(run.status.error, "timeout")
        XCTAssertEqual(run.status.endReason, "turn.failed")
    }

    func testLimitsAreStrictAndCommandClockIsIndependent() {
        var status = PairRunStatus(phase: .processing, round: 1, pid: 42, startedAt: start, lastEventAt: start)
        func check(_ seconds: TimeInterval, _ expected: PairRunStatus.State) {
            let now = start.addingTimeInterval(seconds)
            status.heartbeatAt = now
            XCTAssertEqual(status.state(at: now) { _ in XCTFail("fresh heartbeat"); return false }, expected)
        }
        check(120, .processing)
        check(121, .quiet)
        check(300, .quiet)
        check(301, .stalled)
        status.commands = [.init(id: "a", text: "build", startedAt: start)]
        status.lastEventAt = start.addingTimeInterval(899)
        check(900, .runningCommand)
        check(901, .quiet)
        check(1800, .quiet)
        check(1801, .stalled)
    }

    func testHeartbeatAndExitPrecedence() {
        XCTAssertEqual(PairRunStatus().state(at: start) { _ in false }, .waiting)
        var run = PairRunStream(round: 1, pid: 42, now: start)
        XCTAssertEqual(run.status.state(at: start.addingTimeInterval(15)) { _ in XCTFail(); return false }, .processing)
        let late = start.addingTimeInterval(16)
        XCTAssertEqual(run.status.state(at: late) { id in id == 42 }, .heartbeatLost)
        XCTAssertEqual(run.status.state(at: late) { _ in false }, .interrupted)
        for (code, signal, expected) in [(0, false, PairRunStatus.State.completed), (1, false, .failed), (9, true, .interrupted)] {
            run.finish(code: Int32(code), signalled: signal, at: late) { _ in }
            XCTAssertEqual(run.status.state(at: late) { _ in XCTFail(); return true }, expected)
        }
    }

    @MainActor
    func testRenderPanelWhenRequested() throws {
        guard let prefix = ProcessInfo.processInfo.environment["GLINT_PAIR_SNAPSHOT"] else { return }
        let now = start.addingTimeInterval(512)
        let store = WorkspaceStore(activity: PaneActivityStore())
        let tui = TUIStyle(store: store)
        var status = PairRunStatus(phase: .runningCommand, round: 2, pid: 4082, startedAt: start,
                                   heartbeatAt: now, lastEventAt: now.addingTimeInterval(-136))
        status.record(.message, "正在核对工作区恢复流程和会话续接。", at: start)
        status.record(.command, "git diff --stat", at: start.addingTimeInterval(12))
        status.record(.command, "rg -n restoreBacklogWorkspace Glint/Workspace", at: start.addingTimeInterval(21))
        status.record(.file, "update Glint/Workspace/WorkspaceStore.swift", at: start.addingTimeInterval(94))
        status.record(.command, "xcodebuild -scheme Glint -configuration Debug build", at: start.addingTimeInterval(172))
        status.record(.message, "编译通过，接下来运行单元测试。", at: start.addingTimeInterval(175))
        status.commands = [.init(id: "a", text: "xcodebuild -scheme GlintTests -configuration Debug test", startedAt: now.addingTimeInterval(-136))]
        for name in ["running", "stalled"] {
            if name == "stalled" {
                status.commands = []
                status.phase = .processing
                status.lastEventAt = start.addingTimeInterval(175)
            }
            let view = PairRunPanel(number: 198, status: status, now: now, showLog: {})
                .environment(\.tuiStyle, tui).environment(\.locale, Locale(identifier: "zh-Hans"))
                .frame(width: 520, height: 480).background(Theme.bgPane)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.cgImage)
            let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: "\(prefix)-\(name).png"))
        }
    }
}
