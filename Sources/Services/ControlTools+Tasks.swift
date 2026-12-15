import Foundation

/// MCP tools for tasks (`DuetTasks`), so any Claude Code session connected to Agent Tiles (the Assistant, a tab, or
/// `claude` in a plain terminal) can hand work off as a background task and follow it. Tasks started here show as
/// from Claude Code in the Tasks list. `get_task` and `wait_for_task` return the task's summary: the caller asked for
/// the work, so it gets the result, like `read_channel` returns a channel's replies.
extension ControlTools {
    static var taskDefinitions: [[String: Any]] {
        let id = string("Task id (from start_task or list_tasks).")
        return [
            tool("list_tasks",
                 "Background tasks, newest first: id, profile, project, title, state, where it was started, branch, "
                    + "access level and timing. States: queued, working, needs_you, done, stopped, failed.",
                 ["profile_id": string("Only this profile's tasks."),
                  "state": ["type": "string", "enum": DuetTask.State.allNames, "description": "Only tasks in this state."]],
                 readOnly: true),
            tool("start_task",
                 "Start a background task: a Claude session in a project, on its profile's account, by default in a new "
                    + "git worktree on its own branch so the project folder is untouched. Returns the task id at once; "
                    + "follow it with wait_for_task. It shows in Agent Tiles' Tasks list.",
                 ["project_id": string("Project (from list_projects)."),
                  "prompt": string("What the task should do. Be complete: it starts with no other context."),
                  "worktree": ["type": "boolean", "description": "Work in a new worktree (default true). False works in the project folder itself."],
                  "branch": string("The worktree's branch. Default: task/<slug>."),
                  "access": ["type": "string", "enum": DuetAccess.Access.allCases.map(\.rawValue),
                             "description": "ask (default): it waits for approval of edits and commands. auto: Claude's auto mode. "
                                + "full: no permission prompts at all. Confirm with the user before full."],
                  "model": string("Model alias or id, such as sonnet or opus. Default: the account's."),
                  "effort": ["type": "string", "enum": DuetTasks.efforts, "description": "Reasoning effort. Default: the account's."]],
                 required: ["project_id", "prompt"]),
            tool("get_task",
                 "A task's state, branch, files changed, commits, what it's waiting on (when needs_you) and, when done, "
                    + "the summary of the turn (previous_summary while a follow-up runs). agent_id works with "
                    + "answer_permission and show_agent.",
                 ["task_id": id], required: ["task_id"], readOnly: true),
            tool("wait_for_task",
                 "Wait up to `seconds` (default 30, at most 60) for a queued, working or needs_you task's state to change, "
                    + "then return what get_task returns (at once for a finished task). Call it again while it's queued or working.",
                 ["task_id": id, "seconds": ["type": "integer", "description": "How long to wait (1-60)."]],
                 required: ["task_id"], readOnly: true),
            tool("continue_task",
                 "Send a follow-up prompt to a done or stopped task. Its session resumes if its terminal closed.",
                 ["task_id": id, "prompt": string("The follow-up.")], required: ["task_id", "prompt"]),
            tool("stop_task",
                 "Interrupt a task and mark it stopped. Its worktree, branch and session stay, so continue_task can resume it.",
                 ["task_id": id], required: ["task_id"], destructive: true),
        ]
    }

    /// Nil when `name` isn't a task tool.
    static func callTaskTool(_ name: String, _ args: [String: Any], store: AppStore) async -> Result? {
        switch name {
        case "list_tasks": return listTasks(args, store)
        case "start_task": return startTask(args, store)
        case "get_task": return await taskResult(args, store, wait: nil)
        case "wait_for_task": return await taskResult(args, store, wait: args["seconds"] as? Int ?? 30)
        case "continue_task": return continueTask(args)
        case "stop_task": return stopTask(args)
        default: return nil
        }
    }

    private static func listTasks(_ args: [String: Any], _ store: AppStore) -> Result {
        DuetTasks.shared.syncAll()
        var tasks = DuetTasks.shared.tasks
        if let raw = args["profile_id"] as? String {
            guard let pid = UUID(uuidString: raw), store.profile(pid) != nil else {
                return .failure(Failure(message: "profile_id must be a profile id from list_profiles."))
            }
            tasks = tasks.filter { $0.profileID == pid }
        }
        if let raw = args["state"] as? String {
            guard let state = DuetTask.State(rawValue: raw) else {
                return .failure(Failure(message: "state must be one of \(DuetTask.State.allNames.joined(separator: ", "))."))
            }
            tasks = tasks.filter { $0.state == state }
        }
        return .success(["tasks": tasks.sorted { $0.startedAt > $1.startedAt }.map { taskInfo($0, store) }])
    }

    private static func startTask(_ args: [String: Any], _ store: AppStore) -> Result {
        guard let raw = args["project_id"] as? String, let pid = UUID(uuidString: raw), let project = store.project(pid) else {
            return .failure(Failure(message: "project_id must be a project id from list_projects."))
        }
        var access = DuetAccess.Access.ask
        if let raw = args["access"] as? String {
            guard let level = DuetAccess.Access(rawValue: raw) else {
                return .failure(Failure(message: "access must be ask, auto or full."))
            }
            access = level
        }
        let options = DuetTasks.StartOptions(
            worktree: args["worktree"] as? Bool ?? true, branch: args["branch"] as? String,
            model: args["model"] as? String, effort: args["effort"] as? String, access: access)
        switch DuetTasks.shared.start(project: project, prompt: args["prompt"] as? String ?? "", options: options, source: .session) {
        case .failure(let error): return .failure(Failure(message: error.message))
        case .success(let task):
            var info = taskInfo(task, store)
            info["next"] = "Follow it with wait_for_task."
            return .success(["task": info])
        }
    }

    private static func taskResult(_ args: [String: Any], _ store: AppStore, wait: Int?) async -> Result {
        guard let id = args["task_id"] as? String, let start = DuetTasks.shared.sync(id) else {
            return .failure(Failure(message: "task_id must be a task id from start_task or list_tasks."))
        }
        var task = start
        // A done, stopped or failed task only changes when someone acts on it, so there's nothing to wait for.
        if let wait, start.state.isActive {
            let deadline = Date.now.addingTimeInterval(TimeInterval(min(max(wait, 1), 60)))
            let startWaiting = waitingOn(start)
            while Date.now < deadline {
                try? await Task.sleep(for: .milliseconds(500))
                guard let t = DuetTasks.shared.sync(id) else { break }
                task = t
                if t.state != start.state || waitingOn(t) != startWaiting { break }
            }
        }
        let details = await DuetTasks.shared.details(task)
        var info = taskInfo(task, store)
        info["branch"] = details.branch ?? task.branch ?? NSNull()
        if let stat = details.stat {
            info["changes"] = ["files": stat.files, "added": stat.added, "removed": stat.removed]
        }
        info["commits"] = details.commits
        if task.state == .done {
            info["summary"] = details.summary ?? task.summary ?? details.reply ?? NSNull()
        } else if let previous = task.summary {
            info["previous_summary"] = previous
        }
        if let waiting = waitingOn(task) { info["waiting_on"] = waiting }
        return .success(["task": info])
    }

    private static func continueTask(_ args: [String: Any]) -> Result {
        guard let id = args["task_id"] as? String, DuetTasks.shared.task(id) != nil else {
            return .failure(Failure(message: "task_id must be a task id from start_task or list_tasks."))
        }
        if let error = DuetTasks.shared.continueTask(id, prompt: args["prompt"] as? String ?? "") {
            return .failure(Failure(message: error))
        }
        return .success(["task_id": id, "state": DuetTask.State.working.rawValue, "next": "Follow it with wait_for_task."])
    }

    private static func stopTask(_ args: [String: Any]) -> Result {
        guard let id = args["task_id"] as? String, let task = DuetTasks.shared.task(id) else {
            return .failure(Failure(message: "task_id must be a task id from start_task or list_tasks."))
        }
        guard task.state.isActive else {
            return .failure(Failure(message: "The task is already \(task.state.title.lowercased())."))
        }
        DuetTasks.shared.stop(id, note: "Stopped from Claude Code.")
        return .success(["task_id": id, "state": DuetTask.State.stopped.rawValue])
    }

    // MARK: Helpers

    private static func taskInfo(_ t: DuetTask, _ store: AppStore) -> [String: Any] {
        let iso = ISO8601DateFormatter()
        var info: [String: Any] = [
            "id": t.id, "title": t.title, "state": t.state.rawValue, "started_from": t.origin.rawValue,
            "profile_id": t.profileID.uuidString, "profile": store.profile(t.profileID)?.name ?? "",
            "project_id": t.projectID.uuidString, "project": store.project(t.projectID)?.name ?? "",
            "in_worktree": t.inWorktree, "folder": t.folder,
            "started_at": iso.string(from: t.startedAt), "updated_at": iso.string(from: t.updatedAt),
        ]
        if let b = t.branch { info["branch"] = b }
        if let a = t.access { info["access"] = a.rawValue }
        if let f = t.finishedAt { info["finished_at"] = iso.string(from: f) }
        if let n = t.note { info["note"] = n }
        if let terminal = DuetTasks.shared.terminal(for: t) { info["agent_id"] = terminal.id.uuidString }
        return info
    }

    /// What a needs_you task waits on: a tool to approve (answer_permission) or a question (answered in Agent Tiles).
    private static func waitingOn(_ t: DuetTask) -> String? {
        guard t.state == .needs_you, let p = DuetTasks.shared.terminal(for: t)?.pendingPermission else { return nil }
        if p.isQuestion {
            return "A question for the user. It's answered in the task's terminal in Agent Tiles (show_agent)."
        }
        return "Permission: \(p.summary). answer_permission with the agent_id allows or denies it."
    }
}

extension DuetTask.State {
    static let allNames = ["queued", "working", "needs_you", "done", "stopped", "failed"]
}
