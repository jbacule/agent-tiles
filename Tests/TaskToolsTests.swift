import Foundation
import Testing
@testable import Agent_Tiles_Dev

/// The local MCP server's task tools (`ControlTools+Tasks`).
@MainActor
struct TaskToolsTests {
    private var definitions: [[String: Any]] { ControlTools.definitions }

    private func tool(_ name: String) -> [String: Any]? {
        definitions.first { $0["name"] as? String == name }
    }

    @Test func offersEveryTaskTool() {
        for name in ["list_tasks", "start_task", "get_task", "wait_for_task", "continue_task", "stop_task"] {
            #expect(tool(name) != nil, "missing \(name)")
        }
    }

    @Test func toolNamesAreUnique() {
        let names = definitions.compactMap { $0["name"] as? String }
        #expect(names.count == Set(names).count)
    }

    @Test func requiredArgumentsAreDeclared() {
        for def in definitions {
            let schema = def["inputSchema"] as? [String: Any]
            let properties = schema?["properties"] as? [String: Any] ?? [:]
            let required = schema?["required"] as? [String] ?? []
            for key in required {
                #expect(properties[key] != nil, "\(def["name"] ?? "?") requires undeclared \(key)")
            }
        }
    }

    @Test func startTaskOffersTheThreeAccessLevels() {
        let properties = (tool("start_task")?["inputSchema"] as? [String: Any])?["properties"] as? [String: Any]
        let access = properties?["access"] as? [String: Any]
        #expect(access?["enum"] as? [String] == ["ask", "auto", "full"])
    }

    @Test func stateFilterMatchesEveryState() {
        let states = [DuetTask.State.queued, .working, .needs_you, .done, .stopped, .failed].map(\.rawValue)
        #expect(DuetTask.State.allNames == states)
    }

    @Test func stopTaskIsMarkedDestructive() {
        let annotations = tool("stop_task")?["annotations"] as? [String: Any]
        #expect(annotations?["destructiveHint"] as? Bool == true)
    }

    @Test func sessionSourceRoundTrips() throws {
        let data = try JSONEncoder().encode(DuetTask.Source.session)
        #expect(String(data: data, encoding: .utf8) == "\"session\"")
        #expect(try JSONDecoder().decode(DuetTask.Source.self, from: data) == .session)
        #expect(DuetTask.Source.session.title == "Claude Code")
    }
}
