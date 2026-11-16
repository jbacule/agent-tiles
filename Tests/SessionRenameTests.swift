import Foundation
import Testing
@testable import Agent_Tiles_Dev

struct SessionRenameTests {
    private func tempTranscript(_ contents: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("abc.jsonl")
        try Data(contents.utf8).write(to: url)
        return url
    }

    @Test func recordMatchesClaudeCodesRenameLine() throws {
        let data = try #require(SessionRename.record(title: "Fix \"login\" bug", sessionID: "abc"))
        #expect(data.last == 0x0A)
        let obj = try #require(try JSONSerialization.jsonObject(with: data.dropLast()) as? [String: String])
        #expect(obj == ["type": "custom-title", "customTitle": "Fix \"login\" bug", "sessionId": "abc"])
    }

    @Test func appendsAfterTheLastLine() throws {
        let url = try tempTranscript(#"{"type":"user"}"# + "\n")
        let record = try #require(SessionRename.record(title: "New name", sessionID: "abc"))
        #expect((try? SessionRename.append(record, to: url).get()) != nil)
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 2)
        #expect(lines[1].contains(#""customTitle":"New name""#))
    }

    @Test func refusesWhileALineIsHalfWritten() throws {
        let url = try tempTranscript(#"{"type":"user","mess"#)
        let record = try #require(SessionRename.record(title: "New name", sessionID: "abc"))
        #expect((try? SessionRename.append(record, to: url).get()) == nil)
    }

    @Test func findsTheTranscriptInAnyProjectFolder() throws {
        let account = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = account.appendingPathComponent("projects/-Users-me-app")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("s1.jsonl"))
        #expect(SessionRename.transcript(sessionID: "s1", accountDirectory: account)?.lastPathComponent == "s1.jsonl")
        #expect(SessionRename.transcript(sessionID: "s2", accountDirectory: account) == nil)
    }
}
