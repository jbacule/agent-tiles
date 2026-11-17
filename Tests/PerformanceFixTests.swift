import Foundation
import Testing
@testable import Agent_Tiles_Dev

@MainActor
struct StuckTurnTests {
    @Test func spinnerOnScreenMeansWorking() {
        let screen = """
        ⏺ Bash(xcodebuild build)
        ✻ Compiling… (2m 14s · ↓ 3.1k tokens · esc to interrupt)
        ╭────────────────────────╮
        │ >                      │
        ╰────────────────────────╯
        """
        #expect(!AgentMonitoring.turnLooksOver(screen: screen))
    }

    @Test func interruptedTurnIsOver() {
        let screen = """
        ⏺ Bash(xcodebuild build)
          ⎿  Interrupted · What should Claude do instead?
        ╭────────────────────────╮
        │ >                      │
        ╰────────────────────────╯
          ? for shortcuts
        """
        #expect(AgentMonitoring.turnLooksOver(screen: screen))
    }
}

struct LocalUsageStreamingTests {
    private func line(_ id: String, tokens: Int, at date: Date) -> String {
        let time = ISO8601DateFormatter.string(from: date, timeZone: .gmt,
                                               formatOptions: [.withInternetDateTime, .withFractionalSeconds])
        return #"{"type":"assistant","sessionId":"s1","timestamp":"\#(time)","message":{"id":"\#(id)","model":"claude-opus-5-5","usage":{"input_tokens":\#(tokens),"output_tokens":0}}}"#
    }

    @Test func readsLogsBiggerThanOneChunkAndWaitsForPartialLines() async throws {
        let account = FileManager.default.temporaryDirectory.appendingPathComponent("usage-\(UUID().uuidString)")
        let folder = account.appendingPathComponent("projects/p", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: account) }
        let log = folder.appendingPathComponent("s1.jsonl")

        // ~3 MB of filler between two usage lines, so the reads span several 1 MB chunks.
        let filler = #"{"type":"user","message":"\#(String(repeating: "x", count: 1000))"}"#
        var text = line("a", tokens: 10, at: .now) + "\n"
        for _ in 0..<3000 { text += filler + "\n" }
        text += line("b", tokens: 5, at: .now) + "\n"
        let partial = line("c", tokens: 100, at: .now)
        text += partial.prefix(40)
        try text.write(to: log, atomically: true, encoding: .utf8)

        let scanner = LocalUsageScanner()
        #expect(await scanner.scan(accountDirectory: account).input == 15)

        let handle = try FileHandle(forWritingTo: log)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((partial.dropFirst(40) + "\n").utf8))
        try handle.close()
        #expect(await scanner.scan(accountDirectory: account).input == 115)
    }
}
