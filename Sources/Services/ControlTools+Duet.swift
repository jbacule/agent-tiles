import Foundation

/// The MCP tools Claude Duet sees through the gateway (`ControlServer.handle(_:transport: .remote)`).
///
/// A smaller, task-shaped set than `ControlTools`: workspaces are profiles with Duet turned on, work happens in
/// tasks (`DuetTasks`), and nothing that adds, removes, trashes or reveals is offered. Every result is a short line
/// plus a JSON block, with no transcripts, diffs or file contents; any text from Claude, git or a prompt goes through
/// `DuetRedactor` and the workspace's results mode. Push, PR, deploy and cloud commands are blocked inside the task
/// (`DuetPolicy`, `DuetGuard`) and can't be approved from here.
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
    workspace. Merging PRs, deploys and cloud commands are blocked for remote tasks: say so and leave that step \
    for Josh on the Mac or iPhone. Pushing and opening PRs work only in workspaces where list_workspaces shows \
    git_allowed (force pushes and deleting remote branches never do); elsewhere they're blocked too. Confirm with the user before stopping a task or answering \
    a permission prompt.
    """

    // MARK: Definitions

    static var definitions: [[String: Any]] {
        let t = ControlTools.tool
        let s = ControlTools.string
        return [
            t("list_workspaces",
              "Workspaces (Agent Tiles profiles) open to remote tasks, with their results and approvals modes, whether git "
                + "(push and PRs included) is allowed, and agent counts.",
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
              "Allow or deny the permission prompt a task waits on (state needs_you). Denying always works; allowing "
                + "only where the workspace permits it, and never for push, PR, deploy or cloud commands. Confirm with the user first.",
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
                    "approvals_mode": p.duetAccess.approvals.rawValue, "git_allowed": p.duetAccess.allowsGit,
                    "agents": counts]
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
        let account = store.claudeDirectory(forProfile: profile.id)
        let lastReply = DuetTasks.shared.terminal(for: task)?.lastReply
        let sessionID = task.sessionID
        async let reply: String? = Task.detached(priority: .userInitiated) {
            guard let sessionID, let url = SessionRename.transcript(sessionID: sessionID, accountDirectory: account) else { return nil }
            return ChannelReply.finishedTurns(url, after: nil).last?.text
        }.value
        async let git = gitDetails(task)

        let transcriptReply = await reply
        let details = await git
        let text = transcriptReply ?? (lastReply?.isEmpty == false ? lastReply : nil)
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

    private struct GitDetails {
        var branch: String?
        var stat: WorktreeDiffStat?
        var commits: [String] = []
    }

    private static func gitDetails(_ task: DuetTask) async -> GitDetails {
        let folder = task.folder
        guard FileManager.default.fileExists(atPath: folder) else { return GitDetails() }
        var details = GitDetails()
        if case .success(let b) = await GitWorktree.git(["-C", folder, "rev-parse", "--abbrev-ref", "HEAD"]) {
            let name = b.trimmingCharacters(in: .whitespacesAndNewlines)
            details.branch = name == "HEAD" || name.isEmpty ? nil : name
        }
        guard let base = task.baseCommit else { return details }
        if case .success(let numstat) = await GitWorktree.git(["-C", folder, "diff", "--numstat", base]),
           case .success(let untracked) = await GitWorktree.git(["-C", folder, "ls-files", "--others", "--exclude-standard"]) {
            details.stat = WorktreeDiffStat.parse(numstat: numstat, untracked: untracked, base: String(base.prefix(8)))
        }
        if case .success(let log) = await GitWorktree.git(["-C", folder, "log", "--format=%s", "-n", "20", "\(base)..HEAD"]) {
            details.commits = log.split(separator: "\n").map(String.init)
        }
        return details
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
        guard let prompt = (args["prompt"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty else {
            return .error("invalid_arguments", "prompt is empty.", audit)
        }
        let worktree = args["worktree"] as? Bool ?? true
        let ticket = (args["ticket"] as? String)?.trimmingCharacters(in: .whitespaces).nilIfEmpty
        var branch = (args["branch"] as? String)?.trimmingCharacters(in: .whitespaces).nilIfEmpty
        if branch != nil && !worktree {
            return .error("invalid_arguments", "branch needs worktree=true: remote tasks never switch the project folder's own branch.", audit)
        }
        if let b = branch, !isSafeBranch(b) {
            return .error("invalid_arguments", "\(b) isn't a usable branch name.", audit)
        }
        let model = (args["model"] as? String)?.trimmingCharacters(in: .whitespaces).nilIfEmpty
        if let model, !model.allSatisfy({ $0.isLetter || $0.isNumber || "-._[]".contains($0) }) {
            return .error("invalid_arguments", "model must be a model alias or id, such as sonnet.", audit)
        }
        let effort = args["effort"] as? String
        if let effort, !["low", "medium", "high", "xhigh", "max"].contains(effort) {
            return .error("invalid_arguments", "effort must be low, medium, high, xhigh or max.", audit)
        }

        let id = "t_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10).lowercased()
        let slug = slugify(ticket, prompt)
        if worktree, branch == nil { branch = "duet/" + slug }
        let title = String(prompt.split(separator: "\n", omittingEmptySubsequences: true).first ?? "").prefix(100)
        let task = DuetTask(id: id, profileID: profile.id, projectID: project.id, title: String(title), ticket: ticket,
                            branch: branch, folder: project.path, inWorktree: worktree, state: .queued,
                            startedAt: .now, updatedAt: .now)
        DuetTasks.shared.add(task)
        audit.taskID = id
        DuetGuard.installAll(store)

        // Worktree and launch happen after the reply, so Duet gets the id at once.
        Task { @MainActor in
            await prepareAndLaunch(id, project: project, profile: profile, prompt: prompt, worktree: worktree,
                                   branch: branch, ticket: ticket, slug: slug, model: model, effort: effort, store: store)
        }
        return Reply(text: "Started task \(id) in \(project.name) (\(profile.name)). Poll with wait_for_task.",
                     json: ["task_id": id, "state": "queued", "branch": branch ?? NSNull()], audit: audit)
    }

    private static func prepareAndLaunch(_ id: String, project: Project, profile: Profile, prompt: String, worktree: Bool,
                                         branch: String?, ticket: String?, slug: String, model: String?, effort: String?,
                                         store: AppStore) async {
        var folder = project.path
        if worktree, let branch {
            switch await makeWorktree(project: project, branch: branch, ticket: ticket, slug: slug) {
            case .success(let path): folder = path
            case .failure(let message):
                DuetTasks.shared.update(id) { $0.state = .failed; $0.note = message }
                return
            }
        }
        let base = try? await GitWorktree.git(["-C", folder, "rev-parse", "HEAD"]).get()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let current = store.profile(profile.id), current.duetAccess.enabled else {
            DuetTasks.shared.update(id) { $0.state = .failed; $0.note = "The workspace was closed to remote tasks." }
            return
        }
        let extras = DuetTasks.shared.launchExtras(for: current, taskID: id, model: model, effort: effort)
        guard let terminalID = store.newClaude(in: project.id, prompt: prompt + DuetTasks.summaryInstruction, mode: nil,
                                               workingDirectory: folder, extraArgs: extras.arguments,
                                               extraEnv: extras.environment) else {
            DuetTasks.shared.update(id) { $0.state = .failed; $0.note = "Couldn't start Claude." }
            return
        }
        store.terminals[terminalID]?.title = String(prompt.prefix(80))
        DuetTasks.shared.update(id) { task in
            task.terminalID = terminalID
            task.folder = folder
            task.baseCommit = base?.nilIfEmpty
            task.state = .working
            task.promptedAt = .now
        }
    }

    private enum Outcome { case success(String), failure(String) }

    /// Creates the task's worktree: with the project's own command when it has one, else with git under
    /// `.claude/worktrees/<slug>` (where Agent Tiles lists Claude's own worktrees).
    private static func makeWorktree(project: Project, branch: String, ticket: String?, slug: String) async -> Outcome {
        if let command = project.worktreeCommand?.trimmingCharacters(in: .whitespacesAndNewlines), !command.isEmpty {
            let result = await runShell(command, in: project.path, env: [
                "AGENT_TILES_BRANCH": branch, "AGENT_TILES_TICKET": ticket ?? "", "AGENT_TILES_SLUG": slug,
            ])
            switch result {
            case .failure(let message): return .failure("The project's worktree command failed: \(message)")
            case .success(let out):
                let last = out.split(separator: "\n").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
                let path = last.hasPrefix("/") ? last : (project.path as NSString).appendingPathComponent(last)
                var isDir: ObjCBool = false
                guard !last.isEmpty, FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
                    return .failure("The project's worktree command didn't print a folder path as its last line.")
                }
                return .success(path)
            }
        }
        let path = (project.worktreesPath as NSString).appendingPathComponent(slug.replacingOccurrences(of: "/", with: "-"))
        switch await GitWorktree.git(["-C", project.path, "worktree", "add", "-b", branch, path, "HEAD"]) {
        case .success: return .success(path)
        case .failure(let f): return .failure("git worktree add failed: \(f.message)")
        }
    }

    private static func runShell(_ command: String, in folder: String, env: [String: String]) async -> Result<String, ShellFailure> {
        await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-lc", command]
            process.currentDirectoryURL = URL(fileURLWithPath: folder)
            var environment = ProcessInfo.processInfo.environment
            for key in environment.keys where key.hasPrefix("CLAUDE") { environment[key] = nil }
            environment.merge(env) { $1 }
            process.environment = environment
            let out = Pipe(), err = Pipe()
            process.standardOutput = out
            process.standardError = err
            do { try process.run() } catch { return .failure(ShellFailure(message: error.localizedDescription)) }
            // A hung script mustn't hold the task forever.
            let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 180, execute: timeout)
            let outData = out.fileHandleForReading.readDataToEndOfFile()
            let errData = err.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            timeout.cancel()
            guard process.terminationStatus == 0 else {
                let text = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                return .failure(ShellFailure(message: String((text.isEmpty ? "exit status \(process.terminationStatus)" : text).suffix(300))))
            }
            return .success(String(decoding: outData, as: UTF8.self))
        }.value
    }

    private struct ShellFailure: Error { let message: String }

    private static func continueTask(_ args: [String: Any], _ store: AppStore, _ audit: DuetAudit.Entry) -> Reply {
        switch lookup(args, store, audit) {
        case .failure(let f): return f.reply
        case .success(let (task, profile, audit)):
            guard let prompt = (args["prompt"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty else {
                return .error("invalid_arguments", "prompt is empty.", audit)
            }
            guard task.state == .done || task.state == .stopped else {
                return .error("task_busy", "The task is \(task.state.rawValue); follow-ups go to a done or stopped task.", audit)
            }
            let text = (prompt + DuetTasks.summaryInstruction).replacingOccurrences(of: "\r", with: "")
            if let t = DuetTasks.shared.terminal(for: task) {
                guard t.state == .idle || t.state == .done else {
                    return .error("task_busy", "The agent is \(t.state.duetName).", audit)
                }
                store.backend?.send(text, to: t.id)
                let tid = t.id
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { store.backend?.send("\r", to: tid) }
            } else if let sid = task.sessionID {
                // The terminal is gone: resume the session; it gets the task's guard rails from `DuetTasks`.
                guard profile.duetAccess.enabled, store.resumeClaude(sid, in: task.projectID, prompt: text) != nil else {
                    return .error("not_found", "Couldn't resume the task's session.", audit)
                }
            } else {
                return .error("not_found", "The task never got a Claude session to continue.", audit)
            }
            DuetTasks.shared.update(task.id) { t in
                t.state = .working
                t.hasRun = false
                t.promptedAt = .now
                t.note = nil
            }
            return Reply(text: "Sent the follow-up to \(task.id).", json: ["task_id": task.id, "state": "working"], audit: audit)
        }
    }

    private static func answerPermission(_ args: [String: Any], _ store: AppStore, _ audit: DuetAudit.Entry) -> Reply {
        switch lookup(args, store, audit) {
        case .failure(let f): return f.reply
        case .success(let (task, profile, audit)):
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
                switch DuetPolicy.mayAllow(summary: pending.summary, access: profile.duetAccess, taskFolder: task.folder) {
                case .refused(let why):
                    return .error("blocked_by_policy", why, audit)
                case .allowed:
                    store.answer(t.id, .yes)
                    var a = audit
                    a.decision = "allowed"
                    return Reply(text: "Allowed once.", json: ["task_id": task.id, "decision": "allow"], audit: a)
                }
            default:
                return .error("invalid_arguments", "decision must be allow or deny.", audit)
            }
        }
    }

    private static func stopTask(_ args: [String: Any], _ store: AppStore, _ audit: DuetAudit.Entry) -> Reply {
        switch lookup(args, store, audit) {
        case .failure(let f): return f.reply
        case .success(let (task, _, audit)):
            if let t = DuetTasks.shared.terminal(for: task), t.state == .working || t.state == .needsYou {
                // Esc interrupts Claude Code's turn (and dismisses a prompt); the session stays open.
                store.backend?.send("\u{1b}", to: t.id)
            }
            DuetTasks.shared.update(task.id) { $0.state = .stopped; $0.note = "Stopped from Claude Duet." }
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

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
