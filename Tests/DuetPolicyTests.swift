import Foundation
import Testing
@testable import Agent_Tiles_Dev

struct DuetPolicyTests {
    private let rules = DuetPolicy.rules(for: DuetAccess(enabled: true))

    private func blocked(_ command: String, _ rules: [DuetPolicy.Rule]? = nil) -> Bool {
        DuetPolicy.blockedRule(command: command, rules: rules ?? self.rules) != nil
    }

    @Test func blocksPushPRAndCloudCommands() {
        #expect(blocked("git push origin main"))
        #expect(blocked("git -C ../repo push --force"))
        #expect(blocked("/usr/bin/git push"))
        #expect(blocked("gh pr create --fill"))
        #expect(blocked("gh pr merge 12 --squash"))
        #expect(blocked("gh api repos/x/y -X DELETE"))
        #expect(blocked("aws s3 rm s3://bucket --recursive"))
        #expect(blocked("sudo aws sts get-caller-identity"))
        #expect(blocked("terraform apply -auto-approve"))
        #expect(blocked("kubectl delete ns infra"))
        #expect(blocked("npx cdk deploy"))
    }

    @Test func catchesWrappersAndChains() {
        #expect(blocked(#"bash -c "git push""#))
        #expect(blocked("sh -c 'aws s3 ls'"))
        #expect(blocked("npm test && git push"))
        #expect(blocked("echo ok; terraform destroy"))
        #expect(blocked("$(git push)"))
    }

    @Test func allowsEverydayCommands() {
        #expect(!blocked("git status"))
        #expect(!blocked("git commit -m 'push the button'"))
        #expect(!blocked("swift test"))
        #expect(!blocked("ls -la ~/.aws-notes"))
        #expect(!blocked("grep -rn deploy docs/"))
        #expect(!blocked("git log --oneline"))
    }

    @Test func workspacePatternsAddRules() {
        let access = DuetAccess(enabled: true, blockedPatterns: ["psql", "npm run release", DuetPolicy.deployScripts])
        let rules = DuetPolicy.rules(for: access)
        #expect(blocked("psql -h db.internal", rules))
        #expect(blocked("npm run release", rules))
        #expect(blocked("./scripts/deploy-prod.sh", rules))
        #expect(blocked("npm run deploy:staging", rules))
        #expect(!blocked("grep deploy README.md", rules))
        #expect(!blocked("psql", self.rules))
    }

    @Test func denyRulesUseClaudeCodeSyntax() {
        let access = DuetAccess(enabled: true, blockedPatterns: ["mcp__claude_ai_Atlassian", DuetPolicy.deployScripts])
        let deny = DuetPolicy.denyRules(for: access)
        #expect(deny.contains("Bash(git push:*)"))
        #expect(deny.contains("Bash(aws:*)"))
        #expect(deny.contains("mcp__claude_ai_Atlassian"))
        #expect(!deny.contains { $0.contains("deploy scripts") })
        // MCP names aren't Bash commands, so the guard hook doesn't get them.
        #expect(!DuetPolicy.guardLines(for: access).contains(""))
    }

    @Test func approvalsNoneRefusesEverythingButDeny() {
        let access = DuetAccess(enabled: true, approvals: .none)
        #expect(DuetPolicy.mayAllow(summary: "Read(/repo/a.swift)", access: access, taskFolder: "/repo") != .allowed)
    }

    @Test func approvalsSafeOnlyAllowsReadsAndEditsInTheFolder() {
        let access = DuetAccess(enabled: true, approvals: .safeOnly)
        #expect(DuetPolicy.mayAllow(summary: "Read(/etc/hosts)", access: access, taskFolder: "/repo") == .allowed)
        #expect(DuetPolicy.mayAllow(summary: "Edit(/repo/wt/Sources/A.swift)", access: access, taskFolder: "/repo/wt") == .allowed)
        #expect(DuetPolicy.mayAllow(summary: "Edit(Sources/A.swift)", access: access, taskFolder: "/repo/wt") == .allowed)
        #expect(DuetPolicy.mayAllow(summary: "Write(/repo/wt/../other/x)", access: access, taskFolder: "/repo/wt") != .allowed)
        #expect(DuetPolicy.mayAllow(summary: "Edit(/repo/wt-other/x)", access: access, taskFolder: "/repo/wt") != .allowed)
        #expect(DuetPolicy.mayAllow(summary: "Bash(swift test)", access: access, taskFolder: "/repo/wt") != .allowed)
        #expect(DuetPolicy.mayAllow(summary: "WebFetch", access: access, taskFolder: "/repo/wt") != .allowed)
    }

    @Test func blockedCommandsAreRefusedWhateverTheSetting() {
        let access = DuetAccess(enabled: true, approvals: .safeOnly)
        guard case .refused(let why) = DuetPolicy.mayAllow(summary: "Bash(git push origin main)", access: access,
                                                            taskFolder: "/repo") else {
            Issue.record("push was allowed")
            return
        }
        #expect(why.contains("git push"))
    }

    @Test func disabledIsTheDefault() {
        #expect(Profile(name: "GUSI").duetAccess.enabled == false)
        #expect(DuetAccess().launchPermissionMode == nil)
        #expect(DuetAccess(permissionMode: "bypassPermissions").launchPermissionMode == nil)
        #expect(DuetAccess(permissionMode: "acceptEdits").launchPermissionMode == "acceptEdits")
    }

    @Test func oldSavesStillDecode() throws {
        let json = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Personal"}"#
        let profile = try JSONDecoder().decode(Profile.self, from: Data(json.utf8))
        #expect(profile.duet == nil)
    }

    @Test func allowGitLiftsPushAndPRCreationOnly() {
        let access = DuetAccess(enabled: true, allowGit: true)
        let rules = DuetPolicy.rules(for: access)
        #expect(!blocked("git push", rules))
        #expect(!blocked("git push -u origin feat/ctp-1-login", rules))
        #expect(!blocked("git push origin HEAD:feat/x", rules))
        #expect(!blocked("git -C ../wt push --set-upstream origin feat/x", rules))
        #expect(!blocked("gh pr create --fill", rules))
        #expect(!blocked("git pull --rebase && git merge main", rules))
        // Rewriting or deleting remote history stays blocked.
        #expect(blocked("git push --force", rules))
        #expect(blocked("git push -f origin main", rules))
        #expect(blocked("git push origin main --force-with-lease", rules))
        #expect(blocked("git push -uf origin x", rules))
        #expect(blocked("git push origin +main", rules))
        #expect(blocked("git push origin --delete old", rules))
        #expect(blocked("git push origin -d old", rules))
        #expect(blocked("git push origin :old", rules))
        #expect(blocked("git push --mirror", rules))
        #expect(blocked(#"bash -c "git push --force""#, rules))
        // So do merging PRs, gh api, deploys and cloud tools.
        #expect(blocked("gh pr merge 12 --squash", rules))
        #expect(blocked("gh api repos/x/y -X DELETE", rules))
        #expect(blocked("wrangler deploy", rules))
        #expect(blocked("aws s3 ls", rules))
    }

    @Test func allowGitWritesAllowRulesThatDenyRulesStillBeat() {
        #expect(DuetPolicy.allowRules(for: DuetAccess(enabled: true)).isEmpty)
        let access = DuetAccess(enabled: true, allowGit: true)
        let allow = DuetPolicy.allowRules(for: access)
        #expect(allow.contains("Bash(git push:*)"))
        #expect(allow.contains("Bash(git commit:*)"))
        #expect(allow.contains("Bash(gh pr create:*)"))
        let deny = DuetPolicy.denyRules(for: access)
        #expect(!deny.contains("Bash(git push:*)"))
        #expect(!deny.contains("Bash(gh pr create:*)"))
        #expect(deny.contains("Bash(git push --force:*)"))
        #expect(deny.contains("Bash(git push -f:*)"))
        #expect(deny.contains("Bash(gh pr merge:*)"))
        // A workspace's own blocks win over the allow list.
        let blockingPush = DuetAccess(enabled: true, blockedPatterns: ["git push"], allowGit: true)
        #expect(!DuetPolicy.allowRules(for: blockingPush).contains("Bash(git push:*)"))
        #expect(DuetPolicy.denyRules(for: blockingPush).contains("Bash(git push:*)"))
    }

    @Test func allowGitIsOffForOlderSaves() throws {
        let json = #"{"enabled":true,"results":"summary","approvals":"none","blockedPatterns":[],"strictRedaction":false}"#
        let access = try JSONDecoder().decode(DuetAccess.self, from: Data(json.utf8))
        #expect(access.enabled)
        #expect(!access.allowsGit)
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

/// Runs the real guard script (`DuetGuard.script`) the way Claude Code would.
struct DuetGuardScriptTests {
    private func run(_ hookInput: String, duet: Bool = true, rules: [String]? = nil, audit: URL? = nil) throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("duet-guard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("guard")
        try Data(DuetGuard.script.utf8).write(to: script)
        let rulesFile = dir.appendingPathComponent("rules.txt")
        let lines = rules ?? DuetPolicy.guardLines(for: DuetAccess(enabled: true))
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: rulesFile)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path]
        var env = ["PATH": "/usr/bin:/bin"]
        if duet { env["AGENT_TILES_DUET"] = "1"; env["AGENT_TILES_DUET_RULES"] = rulesFile.path }
        if let audit { env["AGENT_TILES_DUET_AUDIT"] = audit.path; env["AGENT_TILES_DUET_TASK"] = "t-123" }
        process.environment = env
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        input.fileHandleForWriting.write(Data(hookInput.utf8))
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return String(decoding: data, as: UTF8.self)
    }

    private func bash(_ command: String) -> String {
        let payload: [String: Any] = ["hook_event_name": "PreToolUse", "tool_name": "Bash", "cwd": "/tmp/deploy-notes",
                                      "tool_input": ["command": command]]
        let data = try! JSONSerialization.data(withJSONObject: payload)
        return String(decoding: data, as: UTF8.self)
    }

    @Test func deniesBlockedCommands() throws {
        for command in ["git push origin main", #"bash -c "git push""#, "aws s3 ls", "cd x && gh pr create --fill"] {
            let out = try run(bash(command))
            #expect(out.contains(#""permissionDecision":"deny""#), "\(command) wasn't denied")
        }
    }

    @Test func allowsOrdinaryCommands() throws {
        for command in ["git status", "swift test", "git commit -m 'deploy notes'"] {
            #expect(try run(bash(command)).isEmpty, "\(command) was denied")
        }
    }

    @Test func allowGitLetsPushThroughButNotForcePush() throws {
        let lines = DuetPolicy.guardLines(for: DuetAccess(enabled: true, allowGit: true))
        for command in ["git push -u origin feat/x", "gh pr create --fill", "git pull && git push"] {
            #expect(try run(bash(command), rules: lines).isEmpty, "\(command) was denied")
        }
        for command in ["git push --force", "git push -f origin main", "git push origin :old", "git push origin +main",
                        #"bash -c "git push --delete old""#, "gh pr merge 3", "wrangler deploy"] {
            #expect(try run(bash(command), rules: lines).contains(#""permissionDecision":"deny""#), "\(command) wasn't denied")
        }
    }

    @Test func notesPushesAndPRsInTheAuditLog() throws {
        let lines = DuetPolicy.guardLines(for: DuetAccess(enabled: true, allowGit: true))
        let audit = FileManager.default.temporaryDirectory.appendingPathComponent("duet-audit-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: audit) }
        _ = try run(bash("git commit -m 'push it'"), rules: lines, audit: audit)
        _ = try run(bash("git push -u origin feat/x"), rules: lines, audit: audit)
        _ = try run(bash("gh pr create --fill"), rules: lines, audit: audit)
        let entries = try String(contentsOf: audit, encoding: .utf8).split(separator: "\n").map {
            try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
        #expect(entries.count == 2)
        #expect(entries.first??["tool"] as? String == "bash: git push")
        #expect(entries.last??["tool"] as? String == "bash: gh pr create")
        #expect(entries.first??["task_id"] as? String == "t-123")
    }

    @Test func doesNothingOutsideRemoteTasks() throws {
        #expect(try run(bash("git push"), duet: false).isEmpty)
    }

    @Test func ignoresOtherTools() throws {
        let read = #"{"tool_name":"Read","tool_input":{"file_path":"/repo/git push.txt"}}"#
        #expect(try run(read).isEmpty)
    }

    @Test func failsClosedWithoutRules() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("duet-guard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("guard")
        try Data(DuetGuard.script.utf8).write(to: script)
        process.arguments = [script.path]
        process.environment = ["PATH": "/usr/bin:/bin", "AGENT_TILES_DUET": "1", "AGENT_TILES_DUET_RULES": dir.path + "/missing"]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        input.fileHandleForWriting.write(Data(bash("ls").utf8))
        try input.fileHandleForWriting.close()
        let out = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(out.contains("deny"))
    }

    @Test func installsAlongsideOtherHooks() {
        let existing: [String: Any] = ["hooks": ["PreToolUse": [["matcher": "*", "hooks": [["type": "command", "command": "other"]]]]]]
        let updated = DuetGuard.installing(into: existing)
        #expect(DuetGuard.isInstalled(in: updated))
        let groups = (updated["hooks"] as? [String: Any])?["PreToolUse"] as? [Any]
        #expect(groups?.count == 2)
        // Idempotent, and the event hook's removal leaves it alone.
        #expect(((DuetGuard.installing(into: updated)["hooks"] as? [String: Any])?["PreToolUse"] as? [Any])?.count == 2)
        #expect(DuetGuard.isInstalled(in: HookSettings.removing(from: updated)))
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
        #expect(!local.contains("start_task"))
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
