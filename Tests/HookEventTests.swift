import Foundation
import Testing
@testable import Agent_Tiles_Dev

/// Hook event files and the summaries built from their payloads.
@MainActor
struct HookEventTests {
    static let id = UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!

    private func file(_ json: String, id: UUID = HookEventTests.id) -> Data {
        Data("AGENT_TILES_TERMINAL_ID=\(id.uuidString)\n\(json)".utf8)
    }

    // MARK: Parsing

    @Test func parsesTerminalIDNameAndPayload() throws {
        let data = file(#"{"hook_event_name":"PreToolUse","session_id":"abc","tool_name":"Bash"}"#)
        let event = try #require(HookEvent.parse(data))
        #expect(event.terminalID == Self.id)
        #expect(event.name == "PreToolUse")
        #expect(event.sessionID == "abc")
        #expect(event.string("tool_name") == "Bash")
    }

    @Test func badJSONStillYieldsTheTerminal() throws {
        let event = try #require(HookEvent.parse(file("not json")))
        #expect(event.terminalID == Self.id)
        #expect(event.name.isEmpty)
    }

    @Test func rejectsMissingOrBadHeader() {
        #expect(HookEvent.parse(Data(#"{"hook_event_name":"Stop"}"#.utf8)) == nil)
        #expect(HookEvent.parse(Data("AGENT_TILES_TERMINAL_ID=nope\n{}".utf8)) == nil)
        #expect(HookEvent.parse(Data("OTHER=1\n{}".utf8)) == nil)
    }

    // MARK: Tool summaries

    @Test func summarisesBashWithItsCommand() {
        let payload: [String: Any] = ["tool_name": "Bash", "tool_input": ["command": "git status\n  --short"]]
        #expect(AgentMonitoring.toolSummary(payload) == "Bash(git status   --short)")
    }

    @Test func prefersFilePathForEdits() {
        let payload: [String: Any] = ["tool_name": "Edit", "tool_input": ["file_path": "/a/b.swift", "old_string": "x"]]
        #expect(AgentMonitoring.toolSummary(payload) == "Edit(/a/b.swift)")
    }

    @Test func fallsBackToToolName() {
        #expect(AgentMonitoring.toolSummary(["tool_name": "TodoWrite", "tool_input": ["todos": []]]) == "TodoWrite")
        #expect(AgentMonitoring.toolSummary(["tool_input": ["command": "ls"]]) == nil)
    }

    // MARK: Questions

    @Test func readsAskUserQuestionPayload() throws {
        let payload: [String: Any] = [
            "tool_name": "AskUserQuestion",
            "tool_input": ["questions": [
                ["question": "Which DB?", "header": "Storage", "multiSelect": false,
                 "options": [["label": "SQLite", "description": "local"], ["label": "Postgres"]]],
                ["question": "", "options": []],
            ]],
        ]
        let qs = try #require(AgentMonitoring.questions(payload))
        #expect(qs == [AgentQuestion(header: "Storage", question: "Which DB?", options: ["SQLite", "Postgres"],
                                     multiSelect: false, descriptions: ["local", ""])])
    }

    @Test func otherToolsHaveNoQuestions() {
        #expect(AgentMonitoring.questions(["tool_name": "Bash"]) == nil)
    }

    // MARK: Permission summaries

    @Test func permissionUsesLastToolWhenItMatches() {
        let s = AgentMonitoring.permissionSummary(message: "Claude needs your permission to use Bash",
                                                  lastTool: "Bash(rm -rf build)")
        #expect(s == "Bash(rm -rf build)")
    }

    @Test func permissionNamesTheToolWhenLastToolDiffers() {
        let s = AgentMonitoring.permissionSummary(message: "Claude needs your permission to use WebFetch",
                                                  lastTool: "Bash(ls)")
        #expect(s == "WebFetch")
    }

    @Test func permissionFallsBackToTheMessage() {
        #expect(AgentMonitoring.permissionSummary(message: "Something else", lastTool: nil) == "Something else")
        #expect(AgentMonitoring.permissionSummary(message: "", lastTool: nil) == "Claude needs your input")
    }
}
