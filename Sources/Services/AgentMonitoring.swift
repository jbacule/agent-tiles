import Foundation
import AppKit

/// Detects agent state, posts notifications, loads usage and schedules.
///
/// Signals, in order of trust:
/// 1. Claude Code hook events (see `HookEvents.swift`, installed only after the user clicks "Connect Claude Code").
/// 2. Terminal output heuristics (`AgentOutputHeuristics`) for terminals that haven't sent any hook event.
@MainActor
enum AgentMonitoring {
    // Strong references for the app's lifetime.
    private static var watcher: HookEventWatcher?
    private static var heuristics: AgentOutputHeuristics?
    /// Agent notifications; Settings uses it for the test notification and the Dock badge.
    static private(set) var notifier: NotificationPoster?
    private static var ticker: Timer?
    private static weak var store: AppStore?

    /// Terminals that have delivered at least one hook event (heuristics stand down for these).
    static private(set) var hookTerminals: Set<UUID> = []
    /// Last tool Claude was about to use, per terminal — used to describe a permission prompt.
    private static var lastTool: [UUID: String] = [:]
    /// Questions from the last `AskUserQuestion` call, per terminal.
    private static var lastQuestions: [UUID: [AgentQuestion]] = [:]
    /// When each hook terminal last sent an event.
    private static var lastHookEvent: [UUID: Date] = [:]
    /// Working terminals whose screen lacked Claude's spinner at the last check (see `settleStuckTurns`).
    private static var spinnerMissing: Set<UUID> = []

    // Providers. Swap these when a real source is available.
    static var usageProvider: UsageProvider = ClaudeOAuthUsageProvider()
    static var scheduleProvider: ScheduleProvider = DesktopScheduleProvider()
    private static var refreshTimer: Timer?

    static func install(on store: AppStore) {
        self.store = store
        HookPaths.writeScript()

        let w = HookEventWatcher(directory: HookPaths.eventsDirectory) { event in
            MainActor.assumeIsolated { handle(event) }
        }
        w.start()
        watcher = w

        let h = AgentOutputHeuristics(store: store) { id in hookTerminals.contains(id) }
        store.outputObservers.append { id, text in h.ingest(id, text) }
        heuristics = h

        let n = NotificationPoster(store: store)
        store.stateObservers.append { terminal, old in n.stateChanged(terminal, from: old) }
        notifier = n

        let t = Timer(timeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated { tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        ticker = t

        Task { await loadProviders() }
        // Usage and schedules change slowly; refresh every 5 minutes.
        let r = Timer(timeInterval: 300, repeats: true) { _ in Task { @MainActor in await loadProviders() } }
        RunLoop.main.add(r, forMode: .common)
        refreshTimer = r
    }

    /// Reload usage and schedules from their providers.
    static func loadProviders() async {
        guard let store else { return }
        // Local sources first: usage may wait on a keychain prompt.
        store.schedules = await scheduleProvider.loadSchedules()
        Task { await refreshLocalUsage() }
        await refreshUsage()
    }

    private static var localScanning = false
    private static var lastLocalScan: Date = .distantPast

    /// Re-add the last 7 days of tokens from each account's session logs. The first scan reads every recent
    /// log; later ones read only what was appended, so this is cheap enough to run when usage details open.
    /// `maxAge` skips the scan when the last one is newer than that.
    static func refreshLocalUsage(maxAge: TimeInterval = 0) async {
        guard let store, !localScanning, Date().timeIntervalSince(lastLocalScan) >= maxAge else { return }
        localScanning = true
        defer { localScanning = false; lastLocalScan = Date() }
        let accounts = Set(store.profiles.map { store.claudeDirectory(forProfile: $0.id) })
        for dir in accounts {
            let usage = await LocalUsageScanner.shared.scan(accountDirectory: dir)
            store.localUsage[dir.standardizedFileURL.path] = usage
        }
    }

    /// A plain shell started Claude: track it as an agent, titled from its session when known.
    static func promoteShell(_ terminal: TerminalSession) {
        guard let store, terminal.state == .shell else { return }
        let sessionTitle = terminal.claudeSessionID.flatMap { sid in store.sessions.first { $0.id == sid }?.title }
        terminal.title = sessionTitle ?? "Claude"
        store.update(terminal.id, state: .idle)
    }


    /// Reload usage for every Claude account folder a profile uses. A refused refresh (rate limit, network)
    /// keeps the last good reading; good readings are remembered across launches for up to an hour.
    static func refreshUsage() async {
        guard let store else { return }
        let accounts = Set(store.profiles.map { store.claudeDirectory(forProfile: $0.id) })
        for dir in accounts {
            let key = dir.standardizedFileURL.path
            if store.usage[key] == nil, let cached = cachedUsage(key) { store.usage[key] = .loaded(cached) }
            guard UsageBackoff.canRequest(dir) else {
                if store.usage[key] == nil, let at = UsageBackoff.nextAllowed(for: dir) {
                    store.usage[key] = .unavailable("Waiting to check usage again at \(at.formatted(date: .omitted, time: .shortened)).")
                }
                continue
            }
            // Space requests out even when they succeed (a 429 sets a longer wait in the provider).
            UsageBackoff.set(Date().addingTimeInterval(UsageBackoff.interval), for: dir)
            let result = await usageProvider.loadUsage(accountDirectory: dir)
            switch result {
            case .loaded(let snapshot):
                store.usage[key] = result
                saveUsage(snapshot, key)
            case .unavailable:
                if case .loaded = store.usage[key] { continue }   // keep the last good reading
                store.usage[key] = result
            }
        }
    }

    private struct CachedUsage: Codable { var snapshot: UsageSnapshot; var at: Date }

    private static func cachedUsage(_ key: String) -> UsageSnapshot? {
        guard let data = UserDefaults.standard.data(forKey: "usage.cache." + key),
              let c = try? JSONDecoder().decode(CachedUsage.self, from: data),
              Date().timeIntervalSince(c.at) < 3600 else { return nil }
        return c.snapshot
    }

    private static func saveUsage(_ snapshot: UsageSnapshot, _ key: String) {
        if let data = try? JSONEncoder().encode(CachedUsage(snapshot: snapshot, at: .now)) {
            UserDefaults.standard.set(data, forKey: "usage.cache." + key)
        }
    }

    private static func tick() {
        guard let store else { return }
        hookTerminals.formIntersection(store.terminals.keys)
        lastTool = lastTool.filter { store.terminals[$0.key] != nil }
        lastHookEvent = lastHookEvent.filter { store.terminals[$0.key] != nil }
        heuristics?.tick()
        settleStuckTurns(store)
        notifier?.updateBadge()
        syncTitles(store)
    }

    /// Agent terminals take their Claude session's title (written to the transcript after the first prompt,
    /// and renamed later by Claude or the user). Tabs are named after their project; older saved tabs and
    /// shells that started Claude may still say "zsh".
    private static func syncTitles(_ store: AppStore) {
        let live = store.terminals.values.filter { $0.claudeSessionID != nil }
        if !live.isEmpty {
            let titles = Dictionary(store.sessions.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
            for t in live {
                guard let id = t.claudeSessionID, let title = titles[id], title != "Untitled session", t.title != title
                else { continue }
                t.title = title
            }
        }
        for (profileID, ws) in store.workspaces {
            for (i, tab) in ws.tabs.enumerated() where tab.title == "zsh" {
                guard let first = tab.layout.terminalIDs.first, let terminal = store.terminals[first],
                      let project = store.project(terminal.projectID) else { continue }
                store.workspaces[profileID]?.tabs[i].title = project.name
            }
        }
    }

    /// Seconds without a hook event before a working terminal's screen is checked.
    static let hookSilence: TimeInterval = 30
    private static var lastStuckCheck: Date = .distantPast

    /// Claude Code sends no hook when a turn is interrupted (Esc) or dies on an API error, so the terminal
    /// would stay "working" forever, and its spinner with it. A turn in progress always shows "esc to
    /// interrupt" under Claude's spinner; when a hook terminal has been quiet for a while and two checks
    /// in a row don't find it on screen, the turn is over and Claude waits for a prompt.
    private static func settleStuckTurns(_ store: AppStore) {
        guard Date().timeIntervalSince(lastStuckCheck) >= 5 else { return }
        lastStuckCheck = .now
        var missing: Set<UUID> = []
        for (id, terminal) in store.terminals where terminal.state == .working && hookTerminals.contains(id) {
            guard let last = lastHookEvent[id], Date().timeIntervalSince(last) >= hookSilence,
                  let screen = store.backend?.screenText(id), turnLooksOver(screen: screen) else { continue }
            if spinnerMissing.contains(id) {
                lastTool[id] = nil
                store.update(id, state: .idle)
            } else {
                missing.insert(id)
            }
        }
        spinnerMissing = missing
    }

    /// Whether Claude's screen shows no turn in progress.
    static func turnLooksOver(screen: String) -> Bool {
        !screen.localizedCaseInsensitiveContains("esc to interrupt")
    }

    // MARK: Hook events

    static func handle(_ event: HookEvent) {
        guard let store, let terminal = store.terminals[event.terminalID] else { return }
        let id = event.terminalID
        hookTerminals.insert(id)
        lastHookEvent[id] = .now
        // Events from a subagent don't change the main agent's turn state, except tool activity.
        let isSubagent = event.payload["agent_id"] != nil

        switch event.name {
        case "SessionStart":
            // `/clear` and `/resume` start a different session in the same pane: follow it, so the pane's
            // title and state belong to the session it is actually running.
            if let sid = event.sessionID, sid != terminal.claudeSessionID {
                let switched = terminal.claudeSessionID != nil
                terminal.claudeSessionID = sid
                if switched {
                    lastTool[id] = nil
                    terminal.lastActivity = ""
                    terminal.lastReply = ""
                    terminal.pendingPermission = nil
                    let known = store.sessions.first { $0.id == sid }?.title
                    terminal.title = known.flatMap { $0 == "Untitled session" ? nil : $0 } ?? "Claude"
                }
            }
            // `claude --worktree` moves into a new worktree: follow it, so a restored pane resumes from there.
            if let cwd = event.string("cwd"), !cwd.isEmpty, cwd != terminal.workingDirectory,
               let project = store.project(terminal.projectID), cwd.hasPrefix(project.worktreesPath + "/") {
                terminal.workingDirectory = cwd
            }
            // `claude` typed into a plain shell: the pane becomes an agent.
            if terminal.state == .shell { promoteShell(terminal) }
            // Auto-compaction happens mid-turn; don't reset state for it.
            if event.string("source") != "compact" { store.update(id, state: .idle) }

        case "UserPromptSubmit":
            lastTool[id] = nil
            terminal.lastReply = ""
            store.update(id, state: .working)
            if let prompt = event.string("prompt") { setActivity(terminal, "> " + prompt) }

        case "PreToolUse":
            let summary = toolSummary(event.payload)
            lastTool[id] = summary
            lastQuestions[id] = questions(event.payload)
            store.update(id, state: .working)
            if let summary { setActivity(terminal, summary) }

        case "PostToolUse":
            store.update(id, state: .working)

        case "PermissionRequest":
            if let qs = questions(event.payload) ?? pendingQuestions(id) {
                store.update(id, state: .needsYou, permission: questionRequest(qs))
                return
            }
            let summary = toolSummary(event.payload) ?? lastTool[id] ?? "Permission needed"
            store.update(id, state: .needsYou, permission: PermissionRequest(summary: summary, message: nil))

        case "Notification":
            let message = event.string("message") ?? ""
            let type = event.string("notification_type")
            if type == "idle_prompt" || message.localizedCaseInsensitiveContains("waiting for your input") {
                return // Claude idle after a turn — keep done/idle.
            }
            if let type, !["permission_prompt", "elicitation_dialog", "agent_needs_input"].contains(type) {
                return // auth_success, quota, plugin notices, …
            }
            if terminal.state == .needsYou, terminal.pendingPermission?.isQuestion == true { return }
            if let qs = pendingQuestions(id) {
                store.update(id, state: .needsYou, permission: questionRequest(qs))
                return
            }
            let summary = permissionSummary(message: message, lastTool: lastTool[id])
            // A PermissionRequest may have already given a better summary.
            if terminal.state == .needsYou, terminal.pendingPermission != nil {
                var p = terminal.pendingPermission!
                if p.message == nil { p.message = message.isEmpty ? nil : message }
                store.update(id, state: .needsYou, permission: p)
            } else {
                store.update(id, state: .needsYou,
                             permission: PermissionRequest(summary: summary, message: message.isEmpty ? nil : message))
            }

        case "Stop":
            guard !isSubagent else { return }
            lastTool[id] = nil
            store.update(id, state: .done)
            loadReply(for: terminal, event: event)
            store.turnObservers.forEach { $0(terminal) }
            // Agent cards show each session's tokens; the scan only reads what the logs gained since the last one.
            Task { await refreshLocalUsage(maxAge: 20) }

        case "SessionEnd":
            lastTool[id] = nil
            // `/clear` ends this session only to start another; a SessionStart follows right away.
            if event.string("reason") == "clear" { return }
            if terminal.launchCommand == nil {
                // Claude exited in a pane that started as a plain shell: back to a shell.
                terminal.claudeSessionID = nil
                terminal.title = "zsh"
                terminal.lastActivity = ""
                store.update(id, state: .shell)
            } else {
                store.update(id, state: .idle)
            }

        default:
            break
        }
    }

    /// `Bash(git push origin main)`, `Edit(Sources/App.swift)`, `WebFetch(https://…)` or just the tool name.
    static func toolSummary(_ payload: [String: Any]) -> String? {
        guard let tool = payload["tool_name"] as? String, !tool.isEmpty else { return nil }
        let input = payload["tool_input"] as? [String: Any] ?? [:]
        let keys = ["command", "file_path", "notebook_path", "url", "pattern", "path", "query", "description"]
        guard let arg = keys.lazy.compactMap({ input[$0] as? String }).first(where: { !$0.isEmpty }) else { return tool }
        let oneLine = arg.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        let clipped = oneLine.count > 160 ? String(oneLine.prefix(159)) + "…" : oneLine
        return "\(tool)(\(clipped))"
    }

    /// The questions of an `AskUserQuestion` call, or nil for any other tool.
    static func questions(_ payload: [String: Any]) -> [AgentQuestion]? {
        guard payload["tool_name"] as? String == "AskUserQuestion" else { return nil }
        let input = payload["tool_input"] as? [String: Any] ?? [:]
        let raw = input["questions"] as? [[String: Any]] ?? []
        return raw.compactMap { q in
            guard let text = q["question"] as? String, !text.isEmpty else { return nil }
            let options = (q["options"] as? [Any] ?? []).compactMap { o -> (String, String)? in
                if let s = o as? String { return (s, "") }
                guard let o = o as? [String: Any], let label = o["label"] as? String else { return nil }
                return (label, o["description"] as? String ?? "")
            }
            let header = (q["header"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return AgentQuestion(header: header, question: text, options: options.map(\.0),
                                 multiSelect: q["multiSelect"] as? Bool ?? false, descriptions: options.map(\.1))
        }
    }

    /// The questions Claude is waiting on, when its last tool was `AskUserQuestion`.
    private static func pendingQuestions(_ id: UUID) -> [AgentQuestion]? {
        guard lastTool[id] == "AskUserQuestion" else { return nil }
        return lastQuestions[id] ?? []
    }

    private static func questionRequest(_ qs: [AgentQuestion]) -> PermissionRequest {
        let summary = switch qs.count {
        case 0: "Claude has questions for you"
        case 1: qs[0].question
        default: "Claude has \(qs.count) questions for you"
        }
        return PermissionRequest(summary: summary, message: nil, questions: qs)
    }

    /// From "Claude needs your permission to use Bash" → `Bash(<last command>)` when the last tool matches, else "Bash".
    static func permissionSummary(message: String, lastTool: String?) -> String {
        var tool: String?
        if let r = message.range(of: "permission to use ") {
            tool = message[r.upperBound...].trimmingCharacters(in: CharacterSet.whitespaces.union(.punctuationCharacters))
        }
        if let lastTool {
            if tool == nil || lastTool.hasPrefix(tool! + "(") || lastTool == tool { return lastTool }
        }
        if let tool, !tool.isEmpty { return tool }
        return message.isEmpty ? "Claude needs your input" : message
    }

    /// Claude's last reply for a finished turn: from the Stop payload when Claude Code sends it, else from the
    /// end of the transcript (read off the main actor).
    private static func loadReply(for terminal: TerminalSession, event: HookEvent) {
        if let message = event.string("last_assistant_message"), let reply = TranscriptTail.clean(message) {
            terminal.lastReply = reply
            return
        }
        guard let path = event.string("transcript_path") else { return }
        let sessionID = terminal.claudeSessionID
        Task.detached(priority: .utility) {
            guard let reply = TranscriptTail.lastAssistantText(URL(fileURLWithPath: path)) else { return }
            await MainActor.run {
                // Skip if a new turn or session started meanwhile.
                guard terminal.state == .done, terminal.claudeSessionID == sessionID else { return }
                terminal.lastReply = reply
            }
        }
    }

    static func setActivity(_ terminal: TerminalSession, _ line: String) {
        let clean = line.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty else { return }
        terminal.lastActivity = clean.count > 120 ? String(clean.prefix(119)) + "…" : clean
    }
}
