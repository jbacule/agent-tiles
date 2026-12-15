import Foundation
import Testing
@testable import Agent_Tiles_Dev

struct DuetPolicyTests {
    @Test func accessLevelsMapToClaudeCodeModes() {
        #expect(DuetAccess.Access.ask.permissionMode == "default")
        #expect(DuetAccess.Access.auto.permissionMode == "auto")
        #expect(DuetAccess.Access.full.permissionMode == "bypassPermissions")
        #expect(DuetAccess.Access.allCases.map(\.title) == ["Ask for Approval", "Auto", "Full Access"])
        // The one-time warning for each mode is skipped, since no one is at the Mac to answer it.
        #expect(DuetAccess.Access.ask.settings.isEmpty)
        #expect(DuetAccess.Access.auto.settings["skipAutoPermissionPrompt"] as? Bool == true)
        #expect(DuetAccess.Access.full.settings["skipDangerousModePermissionPrompt"] as? Bool == true)
    }

    @Test func disabledIsTheDefault() {
        #expect(Profile(name: "GUSI").duetAccess.enabled == false)
        #expect(DuetAccess().level == .ask)
        #expect(DuetAccess(access: .full).level == .full)
    }

    @Test func oldSavesStillDecode() throws {
        let json = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Personal"}"#
        let profile = try JSONDecoder().decode(Profile.self, from: Data(json.utf8))
        #expect(profile.duet == nil)
    }

    @Test func olderAccessSettingsDecodeAsAsk() throws {
        let json = #"{"enabled":true,"results":"full","approvals":"safeOnly","blockedPatterns":["psql"],"#
            + #""permissionMode":"acceptEdits","strictRedaction":true,"allowGit":true}"#
        let access = try JSONDecoder().decode(DuetAccess.self, from: Data(json.utf8))
        #expect(access.enabled)
        #expect(access.results == .full)
        #expect(access.strictRedaction)
        #expect(access.level == .ask)
    }

    @Test func branchNamesAndSlugs() {
        #expect(DuetTools.isSafeBranch("feat/ctp-123-short-desc"))
        #expect(!DuetTools.isSafeBranch("-rf"))
        #expect(!DuetTools.isSafeBranch("a..b"))
        #expect(!DuetTools.isSafeBranch("a b"))
        let slug = DuetTools.slugify("CTP-123", "Fix the login redirect on Safari please")
        #expect(slug.hasPrefix("ctp-123-fix-login-redirect-safari-"))
    }
}

/// Older builds installed a `PreToolUse` guard hook for remote tasks; this build takes it out again.
struct DuetGuardRemovalTests {
    private var guardHandler: [String: Any] {
        ["type": "command", "command": "'/x/\(DuetGuard.marker)'", "timeout": 10]
    }

    @Test func removesOnlyTheGuard() {
        let other: [String: Any] = ["matcher": "*", "hooks": [["type": "command", "command": "other"]]]
        let settings: [String: Any] = ["model": "opus", "hooks": [
            "PreToolUse": [other, ["matcher": "Bash", "hooks": [guardHandler]]],
            "Stop": [["hooks": [["type": "command", "command": "stop-hook"]]]],
        ]]
        #expect(DuetGuard.isInstalled(in: settings))
        let cleaned = DuetGuard.removing(from: settings)
        #expect(!DuetGuard.isInstalled(in: cleaned))
        #expect(cleaned["model"] as? String == "opus")
        let hooks = cleaned["hooks"] as? [String: Any]
        #expect((hooks?["PreToolUse"] as? [Any])?.count == 1)
        #expect(hooks?["Stop"] != nil)
    }

    @Test func dropsEmptyGroupsAndKeepsSharedOnes() {
        let shared: [String: Any] = ["matcher": "Bash", "hooks": [guardHandler, ["type": "command", "command": "mine"]]]
        let cleaned = DuetGuard.removing(from: ["hooks": ["PreToolUse": [shared]]])
        let groups = (cleaned["hooks"] as? [String: Any])?["PreToolUse"] as? [[String: Any]]
        #expect((groups?.first?["hooks"] as? [Any])?.count == 1)
        let onlyGuard = DuetGuard.removing(from: ["hooks": ["PreToolUse": [["matcher": "Bash", "hooks": [guardHandler]]]]])
        #expect(onlyGuard["hooks"] == nil)
    }

    @Test func leavesTheOtherBuildsGuard() {
        let otherBuild: [String: Any] = ["type": "command", "command": "'/x/SomeOtherBuild/hooks/agent-tiles-duet-guard'"]
        let settings: [String: Any] = ["hooks": ["PreToolUse": [["matcher": "Bash", "hooks": [otherBuild]]]]]
        #expect(!DuetGuard.isInstalled(in: settings))
        #expect((DuetGuard.removing(from: settings)["hooks"] as? [String: Any]) != nil)
    }
}

struct DuetRemoteToolsTests {
    @MainActor
    private func call(_ method: String, transport: ControlTransport) async throws -> [String: Any] {
        let line = #"{"jsonrpc":"2.0","id":1,"method":"\#(method)","params":{}}"#
        let reply = try #require(await ControlServer.handle(line, transport: transport))
        return try #require(try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
    }

    @MainActor
    private func toolNames(_ transport: ControlTransport) async throws -> Set<String> {
        let reply = try await call("tools/list", transport: transport)
        let tools = (reply["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
        return Set(tools.compactMap { $0["name"] as? String })
    }

    @Test @MainActor func remoteListHidesLocalOnlyTools() async throws {
        let remote = try await toolNames(.remote)
        #expect(remote == ["list_workspaces", "list_projects", "list_tasks", "get_task", "wait_for_task",
                           "start_task", "continue_task", "answer_task_permission", "stop_task"])
        for local in ["add_project", "create_profile", "show_agent", "send_prompt", "answer_permission",
                      "trash_agent_files", "remove_worktree", "search_sessions", "resume_session"] {
            #expect(!remote.contains(local))
        }
        let local = try await toolNames(.local)
        #expect(local.contains("send_prompt"))
        // The local server has its own task tools (ControlTools+Tasks); Claude Duet's never reach it, and its own
        // never reach Claude Duet: only the local start_task takes an access level.
        #expect(local.contains("start_task"))
        #expect(try await startTaskProperties(.local).contains("access"))
        #expect(try await !startTaskProperties(.remote).contains("access"))
    }

    private func startTaskProperties(_ transport: ControlTransport) async throws -> Set<String> {
        let reply = try await call("tools/list", transport: transport)
        let tools = (reply["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
        let start = tools.first { $0["name"] as? String == "start_task" }
        let properties = (start?["inputSchema"] as? [String: Any])?["properties"] as? [String: Any] ?? [:]
        return Set(properties.keys)
    }

    @Test @MainActor func remoteInitializeNamesTheConnector() async throws {
        let reply = try await call("initialize", transport: .remote)
        let info = (reply["result"] as? [String: Any])?["serverInfo"] as? [String: Any]
        #expect(info?["name"] as? String == "agent-tiles")
    }

    @Test @MainActor func everyRemoteToolIsAnnotated() {
        for tool in DuetTools.definitions {
            let annotations = tool["annotations"] as? [String: Any]
            #expect(annotations?["readOnlyHint"] != nil)
            #expect(annotations?["destructiveHint"] != nil)
        }
        let stop = DuetTools.definitions.first { $0["name"] as? String == "stop_task" }
        #expect((stop?["annotations"] as? [String: Any])?["destructiveHint"] as? Bool == true)
    }
}
