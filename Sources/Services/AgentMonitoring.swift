import Foundation
import AppKit

/// Detects agent state, posts notifications, loads usage/artifacts/schedules.
///
/// Signals, in order of trust:
/// 1. Claude Code hook events (see `HookEvents.swift`, installed only after the user clicks "Connect Claude Code").
/// 2. Terminal output heuristics (`AgentOutputHeuristics`) for terminals that haven't sent any hook event.
@MainActor
enum AgentMonitoring {
    // Strong references for the app's lifetime.
    private static var watcher: HookEventWatcher?
    private static var heuristics: AgentOutputHeuristics?
    private static var notifier: NotificationPoster?
    private static var ticker: Timer?
    private static weak var store: AppStore?

    /// Terminals that have delivered at least one hook event (heuristics stand down for these).
    static private(set) var hookTerminals: Set<UUID> = []
    /// Last tool Claude was about to use, per terminal — used to describe a permission prompt.
    private static var lastTool: [UUID: String] = [:]

    // Providers. Swap these when a real source is available.
    static var usageProvider: UsageProvider = NotConnectedUsageProvider()
    static var artifactProvider: ArtifactProvider = NotConnectedArtifactProvider()
    static var scheduleProvider: ScheduleProvider = NotConnectedScheduleProvider()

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
    }

    /// Reload usage, artifacts and schedules from their providers.
    static func loadProviders() async {
        guard let store else { return }
        store.usage = await usageProvider.loadUsage()
        store.artifacts = await artifactProvider.loadArtifacts()
        store.schedules = await scheduleProvider.loadSchedules()
    }

    private static func tick() {
        guard let store else { return }
        hookTerminals.formIntersection(store.terminals.keys)
        lastTool = lastTool.filter { store.terminals[$0.key] != nil }
        heuristics?.tick()
        notifier?.updateBadge()
    }

    // MARK: Hook events

    static func handle(_ event: HookEvent) {
        guard let store, let terminal = store.terminals[event.terminalID] else { return }
        let id = event.terminalID
        hookTerminals.insert(id)
        // Events from a subagent don't change the main agent's turn state, except tool activity.
        let isSubagent = event.payload["agent_id"] != nil

        switch event.name {
        case "SessionStart":
            if terminal.claudeSessionID == nil, let sid = event.sessionID { terminal.claudeSessionID = sid }
            // Auto-compaction happens mid-turn; don't reset state for it.
            if event.string("source") != "compact" { store.update(id, state: .idle) }

        case "UserPromptSubmit":
            lastTool[id] = nil
            store.update(id, state: .working)
            if let prompt = event.string("prompt") { setActivity(terminal, "> " + prompt) }

        case "PreToolUse":
            let summary = toolSummary(event.payload)
            lastTool[id] = summary
            store.update(id, state: .working)
            if let summary { setActivity(terminal, summary) }

        case "PostToolUse":
            store.update(id, state: .working)

        case "PermissionRequest":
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

        case "SessionEnd":
            lastTool[id] = nil
            store.update(id, state: .idle)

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

    static func setActivity(_ terminal: TerminalSession, _ line: String) {
        let clean = line.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty else { return }
        terminal.lastActivity = clean.count > 120 ? String(clean.prefix(119)) + "…" : clean
    }
}
