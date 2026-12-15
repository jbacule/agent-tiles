import AppKit

/// The MCP tools `ControlServer` offers.
///
/// **Live agents: metadata only.** The agent tools share no tab titles, prompts, replies, tool or permission
/// details or terminal output: profiles, their account folder and plan usage, project folders and branches, and
/// each agent's state and timing. Prompts can go *in* (`start_session`, `send_prompt`); they run on the profile's
/// own account.
///
/// **Session history: the Session Brain.** `session_overview` and `search_sessions` return the small digests
/// from `SessionBrain` (title, first ask, files, commits, last words) across every account. They work only while
/// Settings → General → Session Brain is on.
@MainActor
enum ControlTools {
    struct Failure: Error { let message: String }
    typealias Result = Swift.Result<Any, Failure>

    static let instructions = """
    Agent Tiles runs Claude Code agents in terminals, grouped into profiles. Each profile uses its own Claude \
    account. Call list_agents to see what needs attention, list_projects to find where to start work, and \
    list_sessions or search_sessions to find past work to resume. New sessions and prompts run on the account of \
    the project's profile. Confirm with the user before answering a permission prompt or stopping a session. For past work, session_overview lists projects per account and search_sessions returns short \
    digests of past sessions (title, first ask, files, commits, last reply). \
    For disk space or cleanup, start with cleanup_recommendations, and confirm before trashing or removing anything. \
    Channels group one profile's projects messaged together: list_channels, read_channel (messages and replies), create_channel, \
    and post_to_channel (confirm with the user first; replies arrive in the channel later, so read_channel after). \
    To hand work off in the background, start_task runs a Claude session in a project (in its own worktree by default) \
    and wait_for_task follows it to its summary; list_tasks, continue_task and stop_task manage tasks.
    """

    // MARK: Definitions

    static var definitions: [[String: Any]] {
        [
            tool("list_profiles",
                 "Profiles with their Claude account folder, plan usage (5-hour and weekly limits) and agent counts by state.",
                 [:], readOnly: true),
            tool("list_projects",
                 "Project folders, optionally for one profile, with their git branch.",
                 ["profile_id": string("Only this profile's projects.")], readOnly: true),
            tool("list_agents",
                 "Claude agents running in terminals, newest activity first: profile, project, branch, state and timing. "
                    + "States: idle (waiting for a prompt), working, needs_you (permission prompt or question), done (finished a turn not yet looked at).",
                 ["profile_id": string("Only this profile's agents."),
                  "state": ["type": "string", "enum": ["idle", "working", "needs_you", "done"],
                            "description": "Only agents in this state."]],
                 readOnly: true),
            tool("start_session",
                 "Start a new Claude session in a project, on the project's profile account. Starts in the background unless show is true. Returns the agent id.",
                 ["project_id": string("Project to start in (from list_projects)."),
                  "prompt": string("First prompt. Omit to start Claude waiting for one."),
                  "worktree": ["type": "boolean", "description": "Work in a new git worktree on its own branch."],
                  "show": ["type": "boolean", "description": "Open it in a tab and bring Agent Tiles forward."]],
                 required: ["project_id"]),
            tool("send_prompt",
                 "Send a prompt to an agent that is idle or done.",
                 ["agent_id": string("Agent (from list_agents)."), "text": string("The prompt.")],
                 required: ["agent_id", "text"]),
            tool("answer_permission",
                 "Allow or deny the permission prompt an agent is waiting on (state needs_you). Questions can't be answered here; use show_agent. Confirm with the user first.",
                 ["agent_id": string("Agent (from list_agents)."),
                  "decision": ["type": "string", "enum": ["allow", "deny"], "description": "allow runs the tool once; deny stops it."]],
                 required: ["agent_id", "decision"], destructive: true),
            tool("show_agent",
                 "Bring Agent Tiles forward with this agent's terminal in view.",
                 ["agent_id": string("Agent (from list_agents).")], required: ["agent_id"]),
            tool("show_profile",
                 "Bring Agent Tiles forward on this profile: its own window if it has one, otherwise the window the user was last in switches to it.",
                 ["profile_id": string("Profile (from list_profiles).")], required: ["profile_id"]),
            tool("list_sessions",
                 "Past Claude sessions of one project that can be resumed here, newest first: id, title, branch, last activity, and whether it's open now.",
                 ["project_id": string("Project (from list_projects)."),
                  "limit": ["type": "integer", "description": "Maximum results (default 20, at most 100)."]],
                 required: ["project_id"], readOnly: true),
            tool("resume_session",
                 "Reopen a past Claude session in a tab of its project's profile (or bring it forward if it's already open). "
                    + "The session's folder must be a project in a profile; use add_project first if it isn't.",
                 ["session_id": string("Session id (from list_sessions or search_sessions; the first 8 characters are enough)."),
                  "show": ["type": "boolean", "description": "Bring Agent Tiles forward on it (default true)."]],
                 required: ["session_id"]),
            tool("stop_session",
                 "Stop a running agent and close its terminal. Its conversation stays saved and can be resumed. Confirm with the user first.",
                 ["agent_id": string("Agent (from list_agents).")], required: ["agent_id"], destructive: true),
            tool("add_project",
                 "Add a folder to a profile as a project, so its sessions are listed and can be started or resumed there.",
                 ["profile_id": string("Profile (from list_profiles)."),
                  "path": string("Folder path; ~ is allowed.")],
                 required: ["profile_id", "path"]),
            tool("create_profile",
                 "Create a profile, optionally on a Claude account folder (from list_profiles' account values, such as ~/.claude-gusi). Without one it uses the default account.",
                 ["name": string("Profile name."),
                  "account": string("Claude account folder, such as ~/.claude-work.")],
                 required: ["name"]),
            tool("session_overview",
                 "Past Claude sessions per account and project: session count, turns and last activity. From the Session Brain.",
                 ["account": string("Only this account (as named in the result).")], readOnly: true),
            tool("search_sessions",
                 "Short digests of past Claude sessions across all accounts, newest first: title, first ask, folder, branch, "
                    + "time span, turns, files edited, commits and Claude's last reply. All filters are optional.",
                 ["query": string("Words that must all appear (any case) in the title, ask, last reply, files, commits or project."),
                  "account": string("Only this account (from session_overview)."),
                  "project": string("Only this project name (from session_overview)."),
                  "since": string("Only sessions active on or after this date (YYYY-MM-DD)."),
                  "limit": ["type": "integer", "description": "Maximum results (default 30, at most 200)."]],
                 readOnly: true),
        ] + panelDefinitions + channelDefinitions + taskDefinitions
    }

    static func tool(_ name: String, _ description: String, _ properties: [String: Any],
                             required: [String] = [], readOnly: Bool = false, destructive: Bool = false) -> [String: Any] {
        [
            "name": name,
            "description": description,
            "inputSchema": ["type": "object", "properties": properties, "required": required,
                            "additionalProperties": false] as [String: Any],
            "annotations": ["readOnlyHint": readOnly, "destructiveHint": destructive, "openWorldHint": false],
        ]
    }

    static func string(_ description: String) -> [String: Any] {
        ["type": "string", "description": description]
    }

    // MARK: Calls

    static func call(_ name: String, _ args: [String: Any], store: AppStore) -> Result {
        switch name {
        case "list_profiles": return .success(["profiles": store.profiles.map { profileInfo($0, store) }])
        case "list_projects": return listProjects(args, store)
        case "list_agents": return listAgents(args, store)
        case "start_session": return startSession(args, store)
        case "send_prompt": return sendPrompt(args, store)
        case "answer_permission": return answerPermission(args, store)
        case "show_agent": return showAgent(args, store)
        case "show_profile": return showProfile(args, store)
        case "list_sessions": return listSessions(args, store)
        case "resume_session": return resumeSession(args, store)
        case "stop_session": return stopSession(args, store)
        case "add_project": return addProject(args, store)
        case "create_profile": return createProfile(args, store)
        case "session_overview": return sessionOverview(args)
        case "search_sessions": return searchSessions(args)
        default: return callChannelTool(name, args, store: store) ?? .failure(Failure(message: "Unknown tool: \(name)"))
        }
    }

    private static func listProjects(_ args: [String: Any], _ store: AppStore) -> Result {
        let profileID: UUID?
        switch optionalID(args, "profile_id") { case .failure(let e): return .failure(e); case .success(let id): profileID = id }
        if let profileID, store.profile(profileID) == nil { return .failure(Failure(message: "No profile with id \(profileID).")) }
        let projects = store.projects.filter { profileID == nil || $0.profileID == profileID }
        return .success(["projects": projects.map { p -> [String: Any] in
            ["id": p.id.uuidString, "profile_id": p.profileID.uuidString,
             "profile": store.profile(p.profileID)?.name ?? "", "name": p.name, "path": p.displayPath,
             "git_branch": p.gitBranch ?? NSNull()]
        }])
    }

    private static func listAgents(_ args: [String: Any], _ store: AppStore) -> Result {
        let profileID: UUID?
        switch optionalID(args, "profile_id") { case .failure(let e): return .failure(e); case .success(let id): profileID = id }
        let wanted = args["state"] as? String
        let agents = store.agents(in: profileID).filter { wanted == nil || stateName($0.state) == wanted }
        return .success(["agents": agents.map { agentInfo($0, store) }])
    }

    private static func startSession(_ args: [String: Any], _ store: AppStore) -> Result {
        guard case .success(let id?) = optionalID(args, "project_id"), let project = store.project(id) else {
            return .failure(Failure(message: "project_id must be a project id from list_projects."))
        }
        let prompt = (args["prompt"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let show = args["show"] as? Bool ?? false
        guard let terminalID = store.newClaude(in: project.id, prompt: prompt?.isEmpty == false ? prompt : nil,
                                               inWorktree: args["worktree"] as? Bool ?? false,
                                               mode: show ? .newTab : nil),
              let t = store.terminals[terminalID] else {
            return .failure(Failure(message: "Couldn't start a session."))
        }
        if show { reveal(t, store) }
        return .success(["agent": agentInfo(t, store)])
    }

    private static func sendPrompt(_ args: [String: Any], _ store: AppStore) -> Result {
        let t: TerminalSession
        switch agent(args, store) { case .failure(let e): return .failure(e); case .success(let a): t = a }
        guard let text = (args["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return .failure(Failure(message: "text is empty."))
        }
        guard t.state == .idle || t.state == .done else {
            return .failure(Failure(message: "The agent is \(stateName(t.state)); prompts can only go to an idle or done agent."))
        }
        // Typed as one paste, then Return on its own: Return inside the same burst is taken as a new line.
        store.backend?.send(text.replacingOccurrences(of: "\r", with: ""), to: t.id)
        let id = t.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { store.backend?.send("\r", to: id) }
        // State follows Claude's UserPromptSubmit hook (or output detection), the same as a typed prompt.
        return .success(["sent": true, "agent_id": t.id.uuidString])
    }

    private static func answerPermission(_ args: [String: Any], _ store: AppStore) -> Result {
        let t: TerminalSession
        switch agent(args, store) { case .failure(let e): return .failure(e); case .success(let a): t = a }
        guard t.state == .needsYou, let pending = t.pendingPermission else {
            return .failure(Failure(message: "The agent isn't waiting on a permission prompt."))
        }
        guard !pending.isQuestion else {
            return .failure(Failure(message: "The agent is asking questions, which are answered in its terminal. Use show_agent."))
        }
        switch args["decision"] as? String {
        case "allow": store.answer(t.id, .yes)
        case "deny": store.answer(t.id, .no)
        default: return .failure(Failure(message: "decision must be allow or deny."))
        }
        return .success(["agent": agentInfo(t, store)])
    }

    private static func showAgent(_ args: [String: Any], _ store: AppStore) -> Result {
        switch agent(args, store) {
        case .failure(let e): return .failure(e)
        case .success(let t):
            reveal(t, store)
            return .success(["shown": t.id.uuidString])
        }
    }

    private static func showProfile(_ args: [String: Any], _ store: AppStore) -> Result {
        guard case .success(let id?) = optionalID(args, "profile_id"), store.profile(id) != nil else {
            return .failure(Failure(message: "profile_id must be a profile id from list_profiles."))
        }
        ProfileNavigation.show(id, store: store)
        return .success(["shown": id.uuidString])
    }

    // MARK: Managing sessions, projects and profiles

    private static func listSessions(_ args: [String: Any], _ store: AppStore) -> Result {
        guard case .success(let id?) = optionalID(args, "project_id"), let project = store.project(id) else {
            return .failure(Failure(message: "project_id must be a project id from list_projects."))
        }
        let limit = min(max((args["limit"] as? Int) ?? 20, 1), 100)
        let sessions = store.sessions(in: project.id).sorted { $0.lastActivity > $1.lastActivity }.prefix(limit)
        return .success(["project": project.name, "sessions": sessions.map { s -> [String: Any] in
            ["id": s.id, "title": s.title, "branch": s.gitBranch ?? NSNull(), "last_activity": date(s.lastActivity),
             "in_worktree": s.worktreePath != nil, "automated": s.isAutomated,
             "open": store.terminal(forClaudeSession: s.id) != nil]
        }])
    }

    private static func resumeSession(_ args: [String: Any], _ store: AppStore) -> Result {
        let raw = ((args["session_id"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
        guard raw.count >= 8 else { return .failure(Failure(message: "session_id needs at least its first 8 characters.")) }
        let matches = store.sessions.filter { $0.id == raw || $0.id.hasPrefix(raw) }
        guard matches.count <= 1 else {
            return .failure(Failure(message: "More than one session starts with \(raw); use the full id."))
        }
        guard let session = matches.first else {
            var message = "That session isn't in any profile's projects."
            if let record = SessionBrain.records.first(where: { $0.id.hasPrefix(raw) }), let path = record.path {
                message += " Its folder is \(path): add it with add_project, then try again."
            }
            return .failure(Failure(message: message))
        }
        store.open(session, mode: .newTab)
        guard let t = store.terminal(forClaudeSession: session.id) else {
            return .failure(Failure(message: "Couldn't open the session."))
        }
        if args["show"] as? Bool ?? true { reveal(t, store) }
        return .success(["agent": agentInfo(t, store)])
    }

    private static func stopSession(_ args: [String: Any], _ store: AppStore) -> Result {
        switch agent(args, store) {
        case .failure(let e): return .failure(e)
        case .success(let t):
            let info = agentInfo(t, store)
            store.kill(t.id)
            return .success(["stopped": info])
        }
    }

    private static func addProject(_ args: [String: Any], _ store: AppStore) -> Result {
        guard case .success(let id?) = optionalID(args, "profile_id"), store.profile(id) != nil else {
            return .failure(Failure(message: "profile_id must be a profile id from list_profiles."))
        }
        guard let raw = (args["path"] as? String)?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else {
            return .failure(Failure(message: "path is empty."))
        }
        let path = ((raw as NSString).expandingTildeInPath as NSString).standardizingPath
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            return .failure(Failure(message: "No folder at \(raw)."))
        }
        if let existing = store.projects.first(where: { $0.path == path }) {
            return .failure(Failure(message: "That folder is already a project in the \(store.profile(existing.profileID)?.name ?? "other") profile (project_id \(existing.id.uuidString))."))
        }
        guard let project = store.addProject(path: path, to: id) else {
            return .failure(Failure(message: "Couldn't add the folder."))
        }
        return .success(["project": ["id": project.id.uuidString, "profile_id": id.uuidString, "name": project.name,
                                     "path": project.displayPath] as [String: Any]])
    }

    private static func createProfile(_ args: [String: Any], _ store: AppStore) -> Result {
        guard let name = (args["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return .failure(Failure(message: "name is empty."))
        }
        var account: String?
        if let raw = (args["account"] as? String)?.trimmingCharacters(in: .whitespaces), !raw.isEmpty {
            let dir = ClaudeAccounts.resolve(raw)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else {
                return .failure(Failure(message: "No Claude account folder at \(raw). Sign in with that folder first."))
            }
            account = ClaudeAccounts.displayPath(dir)
        }
        let profile = store.addProfile(named: name)
        if let account, let i = store.profiles.firstIndex(where: { $0.id == profile.id }) {
            store.profiles[i].claudeConfigDir = account
            store.save()
        }
        return .success(["profile": profileInfo(store.profile(profile.id) ?? profile, store)])
    }

    // MARK: Session Brain

    private static func brainRecords() -> Swift.Result<[BrainRecord], Failure> {
        guard SessionBrain.isEnabled else {
            return .failure(Failure(message: "The Session Brain is off. Turn it on in Agent Tiles Settings → General."))
        }
        guard SessionBrain.lastUpdated != nil else {
            return .failure(Failure(message: "The Session Brain is still reading transcripts. Try again in a minute."))
        }
        return .success(SessionBrain.records)
    }

    private static func sessionOverview(_ args: [String: Any]) -> Result {
        let records: [BrainRecord]
        switch brainRecords() { case .failure(let e): return .failure(e); case .success(let r): records = r }
        let account = (args["account"] as? String)?.lowercased()
        let filtered = records.filter { account == nil || $0.account == account }
        let groups = Dictionary(grouping: filtered) { "\($0.account)\u{0}\($0.path ?? $0.project)" }
        let projects = groups.values.compactMap { s -> [String: Any]? in
            guard let first = s.first else { return nil }
            return ["account": first.account, "project": first.project, "path": first.path ?? NSNull(),
                    "sessions": s.count, "turns": s.reduce(0) { $0 + $1.turns }, "last_active": date(first.end)]
        }.sorted { ($0["last_active"] as? String ?? "") > ($1["last_active"] as? String ?? "") }
        return .success(["accounts": Array(Set(records.map(\.account))).sorted(),
                         "total_sessions": filtered.count, "updated_at": date(SessionBrain.lastUpdated),
                         "projects": projects])
    }

    private static func searchSessions(_ args: [String: Any]) -> Result {
        let records: [BrainRecord]
        switch brainRecords() { case .failure(let e): return .failure(e); case .success(let r): records = r }
        let words = ((args["query"] as? String) ?? "").lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        let account = (args["account"] as? String)?.lowercased()
        let project = (args["project"] as? String)?.lowercased()
        var since: Date?
        if let raw = args["since"] as? String, !raw.isEmpty {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd"
            guard let d = f.date(from: raw) else { return .failure(Failure(message: "since must be a date like 2026-11-01.")) }
            since = d
        }
        let limit = min(max((args["limit"] as? Int) ?? 30, 1), 200)
        let matches = records.lazy.filter { r in
            if let account, r.account != account { return false }
            if let project, r.project.lowercased() != project { return false }
            if let since, (r.end ?? .distantPast) < since { return false }
            guard !words.isEmpty else { return true }
            let hay = ([r.title, r.ask, r.outcome, r.project, r.branch].compactMap { $0 } + r.files + r.commits)
                .joined(separator: " ").lowercased()
            return words.allSatisfy(hay.contains)
        }
        let page = Array(matches.prefix(limit))
        return .success(["count": page.count, "sessions": page.map { r -> [String: Any] in
            var info: [String: Any] = ["id": r.id, "account": r.account, "project": r.project, "turns": r.turns,
                                       "start": date(r.start), "end": date(r.end)]
            if let v = r.path { info["path"] = v }
            if let v = r.title { info["title"] = v }
            if let v = r.ask { info["ask"] = v }
            if let v = r.outcome { info["last_reply"] = v }
            if let v = r.branch { info["branch"] = v }
            if !r.files.isEmpty { info["files"] = r.files }
            if !r.commits.isEmpty { info["commits"] = r.commits }
            if r.automated { info["automated"] = true }
            return info
        }])
    }

    /// The same as clicking a notification: focus the terminal, and show its profile in a window.
    static func reveal(_ t: TerminalSession, _ store: AppStore) {
        NSApplication.shared.activate()
        store.focus(t.id)
        if store.profilesWithOpenWindow.contains(t.profileID) || store.profilesWithOpenWindow.isEmpty {
            store.openProfileWindow?(t.profileID)
        } else {
            NotificationCenter.default.post(name: .agentTilesRevealTerminal, object: t.id)
        }
    }

    // MARK: Encoding (live agents: metadata only, see the type comment)

    private static func profileInfo(_ p: Profile, _ store: AppStore) -> [String: Any] {
        let dir = store.claudeDirectory(forProfile: p.id)
        let agents = store.agents(in: p.id)
        var counts: [String: Int] = [:]
        for a in agents { counts[stateName(a.state), default: 0] += 1 }
        return [
            "id": p.id.uuidString,
            "name": p.name,
            "account": ClaudeAccounts.displayPath(dir),
            "window_open": store.profilesWithOpenWindow.contains(p.id),
            "agents": counts,
            "usage": usageInfo(store.usage[dir.standardizedFileURL.path]),
        ]
    }

    private static func usageInfo(_ status: UsageStatus?) -> Any {
        switch status {
        case .loaded(let u)?:
            var info: [String: Any] = [
                "five_hour_percent": u.fiveHourPercent, "five_hour_resets_at": date(u.fiveHourResetsAt),
                "weekly_percent": u.weeklyPercent, "weekly_resets_at": date(u.weeklyResetsAt),
            ]
            if let scoped = u.scopedWeekly, !scoped.isEmpty {
                info["weekly_by_model"] = scoped.map { ["label": $0.label, "percent": $0.percent, "resets_at": date($0.resetsAt)] }
            }
            if let resets = u.limitResets {
                info["five_hour_resets_left"] = resets.left
            }
            return info
        case .unavailable(let why)?:
            return ["unavailable": why]
        case nil:
            return ["unavailable": "Not loaded yet."]
        }
    }

    private static func agentInfo(_ t: TerminalSession, _ store: AppStore) -> [String: Any] {
        let project = store.project(t.projectID)
        let session = t.claudeSessionID.flatMap { id in store.sessions.first { $0.id == id } }
        let inWorktree = session?.worktreePath != nil
            || (project.map { t.workingDirectory.hasPrefix($0.worktreesPath + "/") } ?? false)
        var needs: Any = NSNull()
        if t.state == .needsYou, let p = t.pendingPermission { needs = p.isQuestion ? "question" : "permission" }
        return [
            "id": t.id.uuidString,
            "profile_id": t.profileID.uuidString,
            "profile": store.profile(t.profileID)?.name ?? "",
            "project_id": t.projectID.uuidString,
            "project": project?.name ?? "",
            "git_branch": session?.gitBranch ?? project?.gitBranch ?? NSNull(),
            "in_worktree": inWorktree,
            "state": stateName(t.state),
            "needs": needs,
            "in_background": store.isBackground(t.id),
            "updated_at": date(t.updatedAt),
            "turn_started_at": date(t.turnStartedAt),
            "turn_ended_at": date(t.turnEndedAt),
        ]
    }

    private static func stateName(_ s: AgentState) -> String {
        switch s {
        case .shell: "shell"
        case .idle: "idle"
        case .working: "working"
        case .needsYou: "needs_you"
        case .done: "done"
        }
    }

    private static func date(_ d: Date?) -> Any {
        guard let d else { return NSNull() }
        return ISO8601DateFormatter().string(from: d)
    }

    // MARK: Arguments

    private static func optionalID(_ args: [String: Any], _ key: String) -> Swift.Result<UUID?, Failure> {
        guard let raw = args[key] as? String, !raw.isEmpty else { return .success(nil) }
        guard let id = UUID(uuidString: raw) else { return .failure(Failure(message: "\(key) isn't a valid id.")) }
        return .success(id)
    }

    private static func agent(_ args: [String: Any], _ store: AppStore) -> Swift.Result<TerminalSession, Failure> {
        guard case .success(let id?) = optionalID(args, "agent_id"), let t = store.terminals[id], t.isAgent else {
            return .failure(Failure(message: "agent_id must be an agent id from list_agents."))
        }
        return .success(t)
    }
}
