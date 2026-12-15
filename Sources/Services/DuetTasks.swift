import Foundation
import Observation

/// A task: a Claude session started in the background in a project, usually in its own worktree, from the Mac, the
/// phone, a schedule or Claude Duet (`start_task`). Its id maps to the terminal, the Claude session, the branch and
/// the folder, and survives restarts (`<support>/duet/tasks.json`).
struct DuetTask: Codable, Identifiable, Hashable {
    enum State: String, Codable {
        case queued, working, needs_you, done, stopped, failed

        var isFinal: Bool { self == .stopped || self == .failed }
        var isActive: Bool { self == .queued || self == .working || self == .needs_you }
    }

    /// Where a task was started.
    enum Source: String, Codable {
        case mac, phone, duet, schedule
        /// A Claude Code session, through Agent Tiles' MCP server (`ControlTools.start_task`).
        case session
    }

    var id: String
    var profileID: UUID
    var projectID: UUID
    var terminalID: UUID?
    var sessionID: String?
    /// The prompt's first line, cut short. Duet wrote it, so it may go back to Duet (redacted).
    var title: String
    var ticket: String?
    var branch: String?
    var folder: String
    var inWorktree: Bool
    /// HEAD when the task started, for its diff and commits.
    var baseCommit: String?
    var state: State
    var startedAt: Date
    var updatedAt: Date
    /// When the last turn ended.
    var finishedAt: Date?
    /// The agent has started working on the latest prompt (so idle means finished, not "not started yet").
    var hasRun = false
    /// When the latest prompt was sent (the first one, or a `continue_task`).
    var promptedAt: Date?
    /// Why the task stopped or failed.
    var note: String?
    /// Nil for tasks saved before sources existed: those came from Claude Duet.
    var source: Source?
    /// The schedule that started it, for `source == .schedule`.
    var scheduleID: UUID?
    /// The access level it runs at. Nil: the workspace's Claude Duet level (older Duet tasks).
    var access: DuetAccess.Access?
    /// The whole first prompt, for the task's page on the Mac and phone. Never sent to Claude Duet.
    var prompt: String?
    var model: String?
    /// The `<duet-summary>` of its last finished turn (else the end of the reply), for the Mac and the phone only.
    var summary: String?

    var origin: Source { source ?? .duet }
}

/// The Claude Duet task list, and what follows from it: task states from the terminals, the guard rails a task's
/// terminal starts with, keep-awake while tasks work, and the audit log.
@MainActor
@Observable
final class DuetTasks {
    static let shared = DuetTasks()

    private(set) var tasks: [DuetTask] = []
    @ObservationIgnored private(set) weak var store: AppStore?
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var summaryReads: Set<String> = []
    @ObservationIgnored private var summaryTried: Set<String> = []

    nonisolated static var directory: URL { AppPaths.supportDirectory.appendingPathComponent("duet", isDirectory: true) }
    private var url: URL { Self.directory.appendingPathComponent("tasks.json") }
    static let maxTasks = 200

    /// Appended to every remote prompt so `get_task` has a short, safe result to return.
    static let summaryInstruction = """


    When you finish, end your reply with a <duet-summary> block: what changed, tests run, open questions and the \
    next step, in under 120 words. Don't put data values, emails, IDs, secrets or patient details in it.
    """

    static func install(on store: AppStore) {
        shared.store = store
        shared.load()
        store.launchExtras = { terminal in
            MainActor.assumeIsolated { shared.restoredExtras(for: terminal) }
        }
        store.stateObservers.append { terminal, _ in
            MainActor.assumeIsolated { shared.terminalChanged(terminal) }
        }
        store.turnObservers.append { terminal in
            MainActor.assumeIsolated { shared.terminalChanged(terminal) }
        }
        shared.timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in
            MainActor.assumeIsolated { shared.syncAll() }
        }
        DuetGuard.removeAll(store)
    }

    // MARK: Lookups

    func task(_ id: String) -> DuetTask? { tasks.first { $0.id == id } }

    /// The task's live terminal: by id, else by Claude session (a terminal restored or resumed after a restart).
    func terminal(for task: DuetTask) -> TerminalSession? {
        guard let store else { return nil }
        if let id = task.terminalID, let t = store.terminals[id], t.isAgent { return t }
        if let sid = task.sessionID, let t = store.terminal(forClaudeSession: sid), t.isAgent { return t }
        return nil
    }

    private func taskIndex(forTerminal t: TerminalSession) -> Int? {
        tasks.firstIndex { $0.terminalID == t.id || ($0.sessionID != nil && $0.sessionID == t.claudeSessionID) }
    }

    // MARK: Creating and updating

    func add(_ task: DuetTask) {
        tasks.insert(task, at: 0)
        if tasks.count > Self.maxTasks { tasks.removeLast(tasks.count - Self.maxTasks) }
        save()
        updateActivity()
    }

    func update(_ id: String, _ change: (inout DuetTask) -> Void) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        var task = tasks[i]
        change(&task)
        task.updatedAt = .now
        guard task != tasks[i] else { return }
        tasks[i] = task
        save()
        updateActivity()
    }

    func removeAll(where shouldRemove: (DuetTask) -> Bool) {
        let before = tasks.count
        tasks.removeAll(where: shouldRemove)
        guard tasks.count != before else { return }
        save()
        updateActivity()
    }

    private func terminalChanged(_ t: TerminalSession) {
        guard let i = taskIndex(forTerminal: t) else { return }
        sync(tasks[i].id)
    }

    func syncAll() {
        for task in tasks where !task.state.isFinal { sync(task.id) }
        updateActivity()
    }

    /// Brings a task's state in line with its terminal.
    @discardableResult
    func sync(_ id: String) -> DuetTask? {
        guard let task = task(id) else { return nil }
        guard task.state != .queued || task.terminalID != nil else { return task }
        let t = terminal(for: task)
        update(id) { task in
            if let t {
                task.terminalID = t.id
                if task.sessionID == nil { task.sessionID = t.claudeSessionID }
                if let end = t.turnEndedAt { task.finishedAt = end }
            }
            guard !task.state.isFinal else { return }
            // Right after a prompt the terminal still shows how the last turn ended (done or idle) until Claude picks
            // the prompt up. That only means finished once the agent ran, or a turn ended after the prompt went in.
            let prompted = task.promptedAt ?? task.startedAt
            let finished = task.hasRun || (t?.turnEndedAt).map { $0 > prompted } == true
                || Date.now.timeIntervalSince(prompted) > 120
            switch t?.state {
            case .working?:
                task.state = .working
                task.hasRun = true
            case .needsYou?:
                task.state = .needs_you
                task.hasRun = true
            case .done?, .idle?:
                task.state = finished ? .done : .working
            case .shell?:
                task.state = .stopped
                task.note = "Claude exited in its terminal."
            case nil:
                if task.state != .done {
                    task.state = .stopped
                    task.note = "The agent's terminal closed (it was closed, or Agent Tiles quit). Continue resumes it."
                }
            }
        }
        let now = self.task(id)
        // Keep the summary of each finished turn, for the task lists on the Mac and the phone.
        if now?.state == .done, task.state != .done || (now?.summary == nil && !summaryTried.contains(id)) {
            summaryTried.insert(id)
            refreshSummary(id)
        }
        return now
    }

    /// Reads the task's last reply and keeps its `<duet-summary>` (off the main actor).
    /// The transcript gets the turn's end a moment after the terminal reports it; until then only the terminal's
    /// shortened last line is known, so it tries again a few times before settling for that.
    func refreshSummary(_ id: String, attempt: Int = 0) {
        guard let task = task(id), !summaryReads.contains(id) else { return }
        summaryReads.insert(id)
        Task { @MainActor in
            let details = await self.details(task)
            self.summaryReads.remove(id)
            if !details.fromTranscript, attempt < 5 {
                try? await Task.sleep(for: .seconds(2))
                self.refreshSummary(id, attempt: attempt + 1)
                return
            }
            let summary = details.summary ?? details.reply.map { String($0.suffix(1200)) }
            self.update(id) { $0.summary = summary ?? $0.summary }
        }
    }

    // MARK: Guard rails

    /// The extras a remote task's terminal starts with: the workspace's access level (`--permission-mode`, and
    /// `--settings` that skip that mode's one-time warning), and optional model and effort.
    func launchExtras(for profile: Profile, taskID: String, access: DuetAccess.Access? = nil, model: String? = nil,
                      effort: String? = nil) -> LaunchExtras {
        let level = access ?? task(taskID)?.access ?? profile.duetAccess.level
        var args = ["--settings", writeSettings(level: level).path]
        if let mode = level.permissionMode { args += ["--permission-mode", mode] }
        if let model, !model.isEmpty { args += ["--model", model] }
        if let effort, !effort.isEmpty { args += ["--effort", effort] }
        return LaunchExtras(arguments: args, environment: ["AGENT_TILES_DUET": "1", "AGENT_TILES_DUET_TASK": taskID])
    }

    /// For a terminal started without its own extras (restored at launch, or resumed by `continue_task`).
    private func restoredExtras(for terminal: TerminalSession) -> LaunchExtras? {
        guard let sid = terminal.claudeSessionID, let task = tasks.first(where: { $0.sessionID == sid }),
              let profile = store?.profile(task.profileID) else { return nil }
        return launchExtras(for: profile, taskID: task.id, access: task.access)
    }

    /// One settings file per access level (they don't depend on the profile), so tasks at different levels in one
    /// profile don't overwrite each other's.
    private func writeSettings(level: DuetAccess.Access) -> URL {
        let dir = Self.directory.appendingPathComponent("settings", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("access-" + level.rawValue + ".json")
        let settings = level.settings
        if let data = try? JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
           (try? Data(contentsOf: url)) != data {
            try? data.write(to: url, options: .atomic)
        }
        return url
    }

    // MARK: Keep awake

    /// Holds off idle sleep while any task is queued or working, so a task started from the phone finishes.
    private func updateActivity() {
        let busy = tasks.contains { $0.state == .working || $0.state == .queued }
        if busy, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled],
                                                             reason: "Agent Tiles background task")
        } else if !busy, let a = activity {
            ProcessInfo.processInfo.endActivity(a)
            activity = nil
        }
    }

    var isKeepingAwake: Bool { activity != nil }

    // MARK: Persistence

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        if let data = try? encoder.encode(tasks) { try? data.write(to: url, options: .atomic) }
    }

    private func load() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url), let list = try? decoder.decode([DuetTask].self, from: data) else { return }
        tasks = list.map { task in
            guard task.state == .queued else { return task }
            var t = task
            t.state = .failed
            t.note = "Agent Tiles quit before the task started."
            return t
        }
    }
}

/// One line per remote call in `<support>/duet/audit.jsonl`: time, tool, workspace, project, task, decision and how
/// many values were redacted. Never prompts, results or the redacted values.
enum DuetAudit {
    static var url: URL { DuetTasks.directory.appendingPathComponent("audit.jsonl") }
    private static let maxBytes = 5_000_000

    struct Entry {
        var tool: String
        var workspace: String?
        var project: String?
        var taskID: String?
        var decision: String
        var redactions = 0
    }

    static func append(_ e: Entry) {
        var line: [String: Any] = ["time": ISO8601DateFormatter().string(from: .now), "tool": e.tool,
                                   "decision": e.decision, "redactions": e.redactions]
        if let v = e.workspace { line["workspace"] = v }
        if let v = e.project { line["project"] = v }
        if let v = e.taskID { line["task_id"] = v }
        guard let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys, .withoutEscapingSlashes]) else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: DuetTasks.directory, withIntermediateDirectories: true)
        // Keep one old file when it grows large.
        if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > maxBytes {
            let old = url.deletingPathExtension().appendingPathExtension("1.jsonl")
            try? fm.removeItem(at: old)
            try? fm.moveItem(at: url, to: old)
        }
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data + Data("\n".utf8))
    }
}
