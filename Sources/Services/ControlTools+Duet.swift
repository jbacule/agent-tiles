import Foundation

/// The MCP tools Claude Duet sees through the gateway (`ControlServer.handle(_:transport: .remote)`).
///
/// A smaller, task-shaped set than `ControlTools`: workspaces are profiles with Duet turned on, work happens in
/// tasks (`DuetTasks`), and nothing that adds, removes, trashes or reveals is offered. Every result is a short line
/// plus a JSON block, with no transcripts, diffs or file contents; any text from Claude, git or a prompt goes through
/// `DuetRedactor` and the workspace's results mode. What a task may run is the workspace's access level
/// (`DuetAccess.Access`): ask, auto or full.
@MainActor
enum DuetTools {
    /// A tool result: the lead line, the JSON block, and what the audit log records.
    struct Reply {
        var text: String
        var json: [String: Any]?
        var isError = false
        var audit: DuetAudit.Entry

        static func error(_ code: String, _ message: String, _ audit: DuetAudit.Entry) -> Reply {
            var a = audit
            a.decision = code
            return Reply(text: "\(code): \(message)", json: nil, isError: true, audit: a)
        }
    }

    static let instructions = """
    Agent Tiles runs Claude Code on Josh's Mac, one Claude account per workspace. Use list_workspaces and \
    list_projects to find where to work, then start_task with a clear prompt. Tasks run in the background, \
    usually in their own git worktree: poll with wait_for_task (up to 20 seconds per call) or get_task, and send \
    follow-ups with continue_task once a task is done. Results come back as a summary or less, depending on the \
    workspace. Each workspace has an access level (list_workspaces): ask (Claude asks before edits and commands, \
    and the task waits in needs_you), auto (Claude decides what's safe and asks about the rest) or full (no \
    prompts). Answer a task's permission prompt with answer_task_permission. Confirm with the user before \
    stopping a task or answering a permission prompt.
    """

    // MARK: Definitions

    static var definitions: [[String: Any]] {
        let t = ControlTools.tool
        let s = ControlTools.string
        return [
            t("list_workspaces",
              "Workspaces (Agent Tiles profiles) open to remote tasks, with their access level (ask, auto or full), "
                + "results mode and agent counts.",
              [:], [], true, false),
            t("list_projects",
              "Projects in the enabled workspaces: id, name, workspace, default branch and how task worktrees are made.",
              ["workspace_id": s("Only this workspace's projects (from list_workspaces).")], [], true, false),
            t("list_tasks",
              "Tasks started from here, newest first: id, project, title, state, what they need, start time and branch.",
              ["workspace_id": s("Only this workspace's tasks."),
               "state": ["type": "string", "enum": ["queued", "working", "needs_you", "done", "stopped", "failed"],
                         "description": "Only tasks in this state."],
               "limit": ["type": "integer", "description": "Maximum results (default 20, at most 100)."]],
              [], true, false),
            t("get_task",
              "One task: state (queued, working, needs_you, done, stopped, failed), what it needs, timing, branch, "
                + "diff size, commit subjects, and its result as the workspace's results mode allows.",
              ["task_id": s("Task (from start_task or list_tasks).")], ["task_id"], true, false),
            t("wait_for_task",
              "Like get_task, but waits until the task's state changes or the time runs out. Use it to poll.",
              ["task_id": s("Task (from start_task or list_tasks)."),
               "seconds": ["type": "integer", "description": "How long to wait, 1 to 20 (default 20)."]],
              ["task_id"], true, false),
            t("start_task",
              "Start Claude Code on a task in a project, on its workspace's account, in the background. Returns the "
                + "task id at once (state queued); poll with wait_for_task.",
              ["project_id": s("Project (from list_projects)."),
               "prompt": s("What Claude should do. Be specific; it can't ask you follow-up questions mid-task."),
               "worktree": ["type": "boolean", "description": "Work in a new git worktree on its own branch (default true)."],
               "branch": s("Branch name for the worktree. Default: made from the ticket and prompt."),
               "ticket": s("Ticket key such as CTP-123, used in the branch name."),
               "model": s("Claude model alias or id, such as sonnet or opus."),
               "effort": ["type": "string", "enum": ["low", "medium", "high", "xhigh", "max"],
                          "description": "Effort level."]],
              ["project_id", "prompt"], false, false),
            t("continue_task",
              "Send a follow-up prompt to a task that is done or stopped (resumes it if its terminal closed).",
              ["task_id": s("Task (from list_tasks)."), "prompt": s("The follow-up.")],
              ["task_id", "prompt"], false, false),
            t("answer_task_permission",
              "Allow or deny the permission prompt a task waits on (state needs_you). Confirm with the user first.",
              ["task_id": s("Task (from list_tasks)."),
               "decision": ["type": "string", "enum": ["allow", "deny"], "description": "allow runs the tool once; deny refuses it."]],
              ["task_id", "decision"], false, true),
            t("stop_task",
              "Interrupt a task's agent and mark the task stopped. Its worktree and branch stay. Confirm with the user first.",
              ["task_id": s("Task (from list_tasks).")], ["task_id"], false, true),
        ]
    }

    // MARK: Dispatch

    static func call(_ name: String, _ args: [String: Any], store: AppStore) async -> Reply {
        let audit = DuetAudit.Entry(tool: name, decision: "ok")
        switch name {
        case "list_workspaces": return listWorkspaces(store, audit)
        case "list_projects": return listProjects(args, store, audit)
        case "list_tasks": return listTasks(args, store, audit)
        case "get_task": return await getTask(args, store, audit)
        case "wait_for_task": return await waitForTask(args, store, audit)
        case "start_task": return await startTask(args, store, audit)
        case "continue_task": return continueTask(args, store, audit)
        case "answer_task_permission": return answerPermission(args, store, audit)
        case "stop_task": return stopTask(args, store, audit)
        default: return .error("not_found", "There's no tool named \(name).", audit)
        }
    }

    // MARK: Read tools

    private static func enabledProfiles(_ store: AppStore) -> [Profile] {
        store.profiles.filter { $0.duetAccess.enabled }
    }

    private static func listWorkspaces(_ store: AppStore, _ audit: DuetAudit.Entry) -> Reply {
        let list = enabledProfiles(store).map { p -> [String: Any] in
            var counts: [String: Int] = [:]
            for a in store.agents(in: p.id) { counts[a.state.duetName, default: 0] += 1 }
            return ["id": p.id.uuidString, "name": p.name, "results_mode": p.duetAccess.results.rawValue,
                    "access": p.duetAccess.level.rawValue, "agents": counts]
        }
        let names = list.compactMap { $0["name"] as? String }.joined(separator: ", ")
        return Reply(text: list.isEmpty ? "No workspace is open to remote tasks. Turn one on in Agent Tiles Settings → Claude Duet."
                        : "\(list.count) workspace\(list.count == 1 ? "" : "s"): \(names).",
                     json: ["workspaces": list], audit: audit)
    }

    private static func listProjects(_ args: [String: Any], _ store: AppStore, _ audit: DuetAudit.Entry) -> Reply {
        var audit = audit
        let enabled = Set(enabledProfiles(store).map(\.id))
        var wanted: UUID?
        if let raw = args["workspace_id"] as? String, !raw.isEmpty {
            guard let id = UUID(uuidString: raw), let p = store.profile(id) else {
                return .error("not_found", "No workspace with id \(raw). Use list_workspaces.", audit)
            }
            guard enabled.contains(id) else { return .error("workspace_disabled", "\(p.name) isn't open to remote tasks.", audit) }
            wanted = id
            audit.workspace = p.name
        }
        let projects = store.projects.filter { enabled.contains($0.profileID) && (wanted == nil || $0.profileID == wanted) }
        let list = projects.map { p -> [String: Any] in
            ["id": p.id.uuidString, "name": p.name, "workspace_id": p.profileID.uuidString,
             "workspace": store.profile(p.profileID)?.name ?? "", "default_branch": p.gitBranch ?? NSNull(),
             "worktree_mode": p.worktreeCommand?.isEmpty == false ? "project_command" : "claude_worktrees"]
        }
        return Reply(text: "\(list.count) project\(list.count == 1 ? "" : "s").", json: ["projects": list], audit: audit)
    }

    private static func listTasks(_ args: [String: Any], _ store: AppStore, _ audit: DuetAudit.Entry) -> Reply {
        let tasks = DuetTasks.shared
        tasks.syncAll()
        let enabled = Set(enabledProfiles(store).map(\.id))
        let workspace = (args["workspace_id"] as? String).flatMap(UUID.init(uuidString:))
        let state = args["state"] as? String
        let limit = min(max((args["limit"] as? Int) ?? 20, 1), 100)
        var redactions = 0
        let list = tasks.tasks.lazy
            .filter { enabled.contains($0.profileID) }
            .filter { workspace == nil || $0.profileID == workspace }
            .filter { state == nil || $0.state.rawValue == state }
            .prefix(limit)
            .map { task -> [String: Any] in
                let access = store.profile(task.profileID)?.duetAccess ?? .disabled
                let title = DuetRedactor.redact(task.title, strict: access.strictRedaction)
                redactions += title.count
                return ["task_id": task.id, "project": store.project(task.projectID)?.name ?? "",
                        "workspace": store.profile(task.profileID)?.name ?? "", "title": title.text,
                        "state": task.state.rawValue, "needs": needs(task, store, access).text ?? NSNull(),
                        "started_at": iso(task.startedAt), "branch": task.branch ?? NSNull()]
            }
        let array = Array(list)
        var audit = audit
        audit.redactions = redactions
        let working = array.filter { ($0["state"] as? String) == "working" }.count
        return Reply(text: "\(array.count) task\(array.count == 1 ? "" : "s")\(working > 0 ? ", \(working) working" : "").",
                     json: ["tasks": array], audit: audit)
    }

    private static func getTask(_ args: [String: Any], _ store: AppStore, _ audit: DuetAudit.Entry) async -> Reply {
        switch lookup(args, store, audit) {
        case .failure(let f): return f.reply
        case .success(let (task, profile, audit)):
            return await describe(task, profile, store, audit)
        }
    }

    private static func waitForTask(_ args: [String: Any], _ store: AppStore, _ audit: DuetAudit.Entry) async -> Reply {
        switch lookup(args, store, audit) {
        case .failure(let f): return f.reply
        case .success(let (start, profile, audit)):
            let seconds = min(max((args["seconds"] as? Int) ?? 20, 1), 20)
            let deadline = Date.now.addingTimeInterval(TimeInterval(seconds))
            let startNeeds = needs(start, store, profile.duetAccess).text
            var current = start
            while Date.now < deadline {
                try? await Task.sleep(for: .milliseconds(500))
                guard let t = DuetTasks.shared.sync(start.id) else { break }
                current = t
                if t.state != start.state || needs(t, store, profile.duetAccess).text != startNeeds { break }
            }
            return await describe(current, profile, store, audit)
        }
    }

    /// The full `get_task` answer. Reads the result and git details off the main actor.
    private static func describe(_ task: DuetTask, _ profile: Profile, _ store: AppStore, _ audit: DuetAudit.Entry) async -> Reply {
        var audit = audit
        let access = profile.duetAccess
        let details = await DuetTasks.shared.details(task)
        let text = details.reply
        var json: [String: Any] = [
            "task_id": task.id, "workspace": profile.name, "project": store.project(task.projectID)?.name ?? "",
            "state": task.state.rawValue, "started_at": iso(task.startedAt), "updated_at": iso(task.updatedAt),
            "finished_at": task.finishedAt.map(iso) ?? NSNull(), "in_worktree": task.inWorktree,
            "branch": (details.branch ?? task.branch).map { $0 as Any } ?? NSNull(), "results_mode": access.results.rawValue,
        ]
        let n = needs(task, store, access)
        json["needs"] = n.text ?? NSNull()
        audit.redactions += n.count
        if let note = task.note { json["note"] = note }
        if let stat = details.stat {
            json["diff_stat"] = ["files": stat.files, "added": stat.added, "removed": stat.removed, "untracked": stat.untracked]
        }
        switch access.results {
        case .statusOnly:
            json["commit_count"] = details.commits.count
        case .summary, .full:
            let subjects = details.commits.map { DuetRedactor.redact($0, strict: access.strictRedaction) }
            audit.redactions += subjects.reduce(0) { $0 + $1.count }
            json["commits"] = subjects.map(\.text)
        }
        if task.state == .done || task.state == .stopped || task.state == .needs_you {
            switch access.results {
            case .statusOnly:
                break
            case .summary:
                if let block = text.flatMap(DuetRedactor.summaryBlock) {
                    let r = DuetRedactor.redact(block, dropCode: true, strict: access.strictRedaction)
                    json["result"] = r.text
                    audit.redactions += r.count
                } else if task.state == .done {
                    json["result"] = NSNull()
                    json["result_note"] = "Claude didn't end with a <duet-summary> block. Ask for one with continue_task."
                }
            case .full:
                if let text {
                    let r = DuetRedactor.redact(text, strict: access.strictRedaction)
                    json["result"] = r.text
                    audit.redactions += r.count
                }
            }
        }
        let lead: String = switch task.state {
        case .queued: "Queued: preparing the worktree."
        case .working: "Working."
        case .needs_you: "Waiting on \(n.text ?? "you")."
        case .done: "Done."
        case .stopped: "Stopped."
        case .failed: "Failed: \(task.note ?? "unknown error")."
        }
        return Reply(text: lead, json: json, audit: audit)
    }

    /// `permission: <summary>` or `question`, or nil. Redacted; the summary is left out in status-only mode.
    private static func needs(_ task: DuetTask, _ store: AppStore, _ access: DuetAccess) -> (text: String?, count: Int) {
        guard task.state == .needs_you, let t = DuetTasks.shared.terminal(for: task), let p = t.pendingPermission else {
            return (nil, 0)
        }
        if p.isQuestion { return ("question (answer it on the Mac or iPhone)", 0) }
        guard access.results != .statusOnly else { return ("permission", 0) }
        let r = DuetRedactor.redact(p.summary, strict: access.strictRedaction)
        return ("permission: " + r.text, r.count)
    }

    // MARK: Write tools

    private static func startTask(_ args: [String: Any], _ store: AppStore, _ audit: DuetAudit.Entry) async -> Reply {
        var audit = audit
        guard let raw = args["project_id"] as? String, let pid = UUID(uuidString: raw), let project = store.project(pid) else {
            return .error("project_not_found", "project_id must be a project id from list_projects.", audit)
        }
        audit.project = project.name
        guard let profile = store.profile(project.profileID) else {
            return .error("project_not_found", "That project has no workspace.", audit)
        }
        audit.workspace = profile.name
        guard profile.duetAccess.enabled else {
            return .error("workspace_disabled", "\(profile.name) isn't open to remote tasks.", audit)
        }
        let options = DuetTasks.StartOptions(
            worktree: args["worktree"] as? Bool ?? true, branch: args["branch"] as? String, ticket: args["ticket"] as? String,
            model: args["model"] as? String, effort: args["effort"] as? String, access: nil)
        switch DuetTasks.shared.start(project: project, prompt: args["prompt"] as? String ?? "", options: options, source: .duet) {
        case .failure(let error):
            return .error("invalid_arguments", error.message, audit)
        case .success(let task):
            audit.taskID = task.id
            return Reply(text: "Started task \(task.id) in \(project.name) (\(profile.name)). Poll with wait_for_task.",
                         json: ["task_id": task.id, "state": "queued", "branch": task.branch ?? NSNull()], audit: audit)
        }
    }

    private static func continueTask(_ args: [String: Any], _ store: AppStore, _ audit: DuetAudit.Entry) -> Reply {
        switch lookup(args, store, audit) {
        case .failure(let f): return f.reply
        case .success(let (task, _, audit)):
            if let error = DuetTasks.shared.continueTask(task.id, prompt: args["prompt"] as? String ?? "") {
                let code = error.hasPrefix("The task is") || error.hasPrefix("The agent is") ? "task_busy"
                    : error.hasPrefix("The prompt") ? "invalid_arguments" : "not_found"
                return .error(code, error, audit)
            }
            return Reply(text: "Sent the follow-up to \(task.id).", json: ["task_id": task.id, "state": "working"], audit: audit)
        }
    }

    private static func answerPermission(_ args: [String: Any], _ store: AppStore, _ audit: DuetAudit.Entry) -> Reply {
        switch lookup(args, store, audit) {
        case .failure(let f): return f.reply
        case .success(let (task, _, audit)):
            guard let t = DuetTasks.shared.terminal(for: task), t.state == .needsYou, let pending = t.pendingPermission else {
                return .error("not_found", "The task isn't waiting on a permission prompt.", audit)
            }
            guard !pending.isQuestion else {
                return .error("blocked_by_policy", "The task is asking questions, which are answered on the Mac or iPhone.", audit)
            }
            switch args["decision"] as? String {
            case "deny":
                store.answer(t.id, .no)
                var a = audit
                a.decision = "denied"
                return Reply(text: "Denied.", json: ["task_id": task.id, "decision": "deny"], audit: a)
            case "allow":
                store.answer(t.id, .yes)
                var a = audit
                a.decision = "allowed"
                return Reply(text: "Allowed once.", json: ["task_id": task.id, "decision": "allow"], audit: a)
            default:
                return .error("invalid_arguments", "decision must be allow or deny.", audit)
            }
        }
    }

    private static func stopTask(_ args: [String: Any], _ store: AppStore, _ audit: DuetAudit.Entry) -> Reply {
        switch lookup(args, store, audit) {
        case .failure(let f): return f.reply
        case .success(let (task, _, audit)):
            DuetTasks.shared.stop(task.id, note: "Stopped from Claude Duet.")
            return Reply(text: "Stopped \(task.id). Its worktree and branch are kept.",
                         json: ["task_id": task.id, "state": "stopped", "branch": task.branch ?? NSNull()], audit: audit)
        }
    }

    // MARK: Helpers

    private static func lookup(_ args: [String: Any], _ store: AppStore, _ audit: DuetAudit.Entry)
        -> Result<(DuetTask, Profile, DuetAudit.Entry), ReplyFailure> {
        var audit = audit
        guard let id = args["task_id"] as? String, !id.isEmpty, let task = DuetTasks.shared.sync(id) else {
            return .failure(ReplyFailure(.error("not_found", "No task with that id. Use list_tasks.", audit)))
        }
        audit.taskID = task.id
        audit.project = store.project(task.projectID)?.name
        guard let profile = store.profile(task.profileID) else {
            return .failure(ReplyFailure(.error("not_found", "The task's workspace was removed.", audit)))
        }
        audit.workspace = profile.name
        guard profile.duetAccess.enabled else {
            return .failure(ReplyFailure(.error("workspace_disabled", "\(profile.name) isn't open to remote tasks.", audit)))
        }
        return .success((task, profile, audit))
    }

    struct ReplyFailure: Error {
        let reply: Reply
        init(_ reply: Reply) { self.reply = reply }
    }

    nonisolated static func slugify(_ ticket: String?, _ prompt: String) -> String {
        let words = prompt.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty && !["the", "a", "an", "to", "and", "of", "in", "for", "on", "please"].contains($0) }
            .prefix(4)
        var parts: [String] = []
        if let ticket { parts.append(ticket.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" }) }
        parts.append(contentsOf: words)
        let base = parts.joined(separator: "-").prefix(48)
        let suffix = UUID().uuidString.prefix(4).lowercased()
        return (base.isEmpty ? "task" : String(base)) + "-" + suffix
    }

    nonisolated static func isSafeBranch(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 100, !name.hasPrefix("-"), !name.hasPrefix("/"), !name.hasSuffix("/"),
              !name.hasSuffix(".lock"), !name.contains(".."), !name.contains("//"), !name.contains("@{") else { return false }
        return name.allSatisfy { $0.isLetter || $0.isNumber || "-_./".contains($0) }
    }

    private static func iso(_ d: Date) -> String { ISO8601DateFormatter().string(from: d) }
}

extension AgentState {
    /// The state names the MCP tools use.
    var duetName: String {
        switch self {
        case .shell: "shell"
        case .idle: "idle"
        case .working: "working"
        case .needsYou: "needs_you"
        case .done: "done"
        }
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
