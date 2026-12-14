import Foundation
import Observation

/// Runs PTYs. Implemented by the terminal layer (`Sources/Terminal`) and set on `AppStore.backend` at launch.
/// Terminals must keep running when no view shows them (background terminals).
@MainActor
protocol TerminalBackend: AnyObject {
    func start(_ terminal: TerminalSession)
    func send(_ text: String, to terminalID: UUID)
    func terminate(_ terminalID: UUID)
    /// A profile's theme changed; recolor its terminals.
    func themeDidChange(forProfile profileID: UUID)
    /// The rows the terminal shows right now, or nil when it is not running.
    func screenText(_ terminalID: UUID) -> String?
}

/// Single source of truth shared by every window. Each window shows one profile (see `WindowContext`).
@MainActor
@Observable
final class AppStore {
    // Persisted
    var profiles: [Profile] = []
    var projects: [Project] = []

    // Runtime
    var sessions: [ClaudeSession] = []
    var terminals: [UUID: TerminalSession] = [:]
    var workspaces: [UUID: Workspace] = [:]
    var schedules: [ScheduleItem] = []
    /// Usage per Claude account folder path (see `ClaudeAccounts`).
    var usage: [String: UsageStatus] = [:]
    /// Last 7 days of tokens per Claude account folder path, from local session logs (see `LocalUsageScanner`).
    var localUsage: [String: LocalUsage] = [:]
    /// The profile most recently shown in a window; new windows open on it (persisted by WorkspacePersistence).
    @ObservationIgnored var lastProfileID: UUID?
    /// Profiles that currently have a window open (maintained by `WindowRoot`).
    var profilesWithOpenWindow: Set<UUID> = []

    @ObservationIgnored weak var backend: TerminalBackend?
    /// Called for every chunk of PTY output, after ANSI is passed through. Used by agent-state detection.
    @ObservationIgnored var outputObservers: [(UUID, String) -> Void] = []
    /// Called when a terminal's state changes (old, new). Used for notifications.
    @ObservationIgnored var stateObservers: [(TerminalSession, AgentState) -> Void] = []
    /// Called each time Claude ends a turn (its Stop hook), even when the terminal was already done: a message
    /// Claude Code had queued runs as a turn of its own right after, without a state change in between.
    @ObservationIgnored var turnObservers: [(TerminalSession) -> Void] = []
    /// Extra launch arguments and environment for a terminal that doesn't carry its own (one restored at launch).
    /// Set by `DuetTasks`, so a remote task resumed after a restart keeps its guard rails.
    @ObservationIgnored var launchExtras: ((TerminalSession) -> LaunchExtras?)?

    /// The last time something asked to show a terminal (`focus`): a window showing a channel in its center
    /// switches back to its terminals (`WorkspaceView`). Each request is new, even for the same terminal.
    struct FocusRequest: Equatable {
        let id = UUID()
        let terminalID: UUID
        let profileID: UUID
    }
    private(set) var lastFocusRequest: FocusRequest?
    /// Opens a window for a profile. Set by `WindowRoot` (SwiftUI's `openWindow` only exists in views), so code
    /// outside a view (the MCP control server) can show a profile that has no window.
    @ObservationIgnored var openProfileWindow: ((UUID) -> Void)?

    init() {
        load()
        if profiles.isEmpty {
            profiles = [Profile(name: "Personal")]
            save()
        }
    }

    // MARK: Lookups

    func profile(_ id: UUID) -> Profile? { profiles.first { $0.id == id } }
    func project(_ id: UUID) -> Project? { projects.first { $0.id == id } }
    /// The profile's projects in its sidebar order (see `ProjectSort`).
    func projects(in profileID: UUID) -> [Project] {
        let list = projects.filter { $0.profileID == profileID }
        switch profile(profileID)?.projectSort ?? .manual {
        case .manual:
            return list
        case .name:
            return list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .recent:
            var latest: [UUID: Date] = [:]
            for s in sessions where s.lastActivity > latest[s.projectID, default: .distantPast] {
                latest[s.projectID] = s.lastActivity
            }
            // Stable: projects with equal activity keep their manual order.
            return list.enumerated().sorted { a, b in
                let (da, db) = (latest[a.element.id] ?? .distantPast, latest[b.element.id] ?? .distantPast)
                return da != db ? da > db : a.offset < b.offset
            }.map(\.element)
        }
    }
    func sessions(in projectID: UUID) -> [ClaudeSession] {
        sessions.filter { $0.projectID == projectID }.sorted { $0.lastActivity > $1.lastActivity }
    }
    func terminal(forClaudeSession id: String) -> TerminalSession? {
        terminals.values.first { $0.claudeSessionID == id }
    }
    func workspace(_ profileID: UUID) -> Workspace { workspaces[profileID] ?? Workspace() }

    /// Terminals not shown in any tab — still running.
    func isBackground(_ terminalID: UUID) -> Bool {
        guard let t = terminals[terminalID] else { return false }
        return !workspace(t.profileID).tabs.contains { $0.layout.contains(terminalID) }
    }

    func agents(in profileID: UUID?) -> [TerminalSession] {
        terminals.values
            .filter { $0.isAgent && (profileID == nil || $0.profileID == profileID) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    func attentionCount(in profileID: UUID?) -> Int {
        agents(in: profileID).filter { $0.state == .needsYou }.count
    }

    // MARK: Profiles & projects

    @discardableResult
    func addProfile(named name: String) -> Profile {
        let p = Profile(name: name.isEmpty ? "Profile" : name)
        profiles.append(p)
        save()
        return p
    }

    func setTheme(_ theme: AppTheme, forProfile profileID: UUID) {
        guard let i = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        profiles[i].themeID = theme.rawValue
        save()
        backend?.themeDidChange(forProfile: profileID)
    }

    @discardableResult
    func addProject(path: String, to profileID: UUID) -> Project? {
        let clean = (path as NSString).standardizingPath
        guard !projects.contains(where: { $0.path == clean }) else { return nil }
        let p = Project(profileID: profileID, path: clean)
        projects.append(p)
        save()
        return p
    }

    func removeProject(_ id: UUID) {
        projects.removeAll { $0.id == id }
        sessions.removeAll { $0.projectID == id }
        save()
    }

    func toggleExpanded(_ projectID: UUID) {
        guard let i = projects.firstIndex(where: { $0.id == projectID }) else { return }
        projects[i].isExpanded.toggle()
        save()
    }

    // MARK: Opening terminals

    /// Resume a detected Claude session. Focuses it if it is already open.
    func open(_ session: ClaudeSession, mode: OpenMode) {
        guard let project = project(session.projectID) else { return }
        if let existing = terminal(forClaudeSession: session.id) {
            if !isBackground(existing.id), mode == .newTab { focus(existing.id); return }
            detach(existing.id)
            place(existing.id, mode: mode, title: project.name)
            return
        }
        let t = TerminalSession(profileID: project.profileID, projectID: project.id, claudeSessionID: session.id,
                                title: session.title, state: .idle,
                                workingDirectory: session.workingDirectory(in: project),
                                launchCommand: ["claude", "--resume", session.id])
        launch(t, mode: mode, tabTitle: project.name)
    }

    /// Start a plain shell in a project folder.
    func newShell(in projectID: UUID, mode: OpenMode) {
        guard let project = project(projectID) else { return }
        let t = TerminalSession(profileID: project.profileID, projectID: projectID, title: "zsh", state: .shell,
                                workingDirectory: project.path, launchCommand: nil)
        launch(t, mode: mode, tabTitle: project.name)
    }

    /// Start a fresh Claude session in a project (optionally with a prompt). With `inWorktree`, Claude creates a
    /// git worktree under `.claude/worktrees/` on its own branch and asks whether to keep it when it exits.
    /// With `mode` nil the terminal starts in the background (no tab), as the MCP control server does.
    /// `workingDirectory` starts Claude in another folder of the project (a worktree made beforehand);
    /// `extraArgs` go right after `claude` and `extraEnv` into the terminal's environment (remote tasks).
    @discardableResult
    func newClaude(in projectID: UUID, prompt: String? = nil, inWorktree: Bool = false, mode: OpenMode?,
                   workingDirectory: String? = nil, extraArgs: [String] = [], extraEnv: [String: String] = [:]) -> UUID? {
        guard let project = project(projectID) else { return nil }
        var cmd = ["claude"] + extraArgs
        // `--worktree` takes an optional name, so a prompt after it would be read as the name: Claude picks
        // the name unless there is a prompt to follow.
        if inWorktree {
            cmd.append("--worktree")
            if let prompt, !prompt.isEmpty { cmd.append(Self.worktreeName()) }
        }
        if let prompt, !prompt.isEmpty { cmd.append(prompt) }
        let t = TerminalSession(profileID: project.profileID, projectID: projectID, title: prompt ?? "New session",
                                state: prompt == nil ? .idle : .working, workingDirectory: workingDirectory ?? project.path,
                                launchCommand: cmd)
        if !extraEnv.isEmpty { t.launchExtras = LaunchExtras(environment: extraEnv) }
        launch(t, mode: mode, tabTitle: project.name)
        return t.id
    }

    /// Resume a Claude session in the background (no tab), optionally with a prompt for it to start on.
    /// Used by channels to bring back a project's channel session after it ended or the app restarted.
    @discardableResult
    func resumeClaude(_ sessionID: String, in projectID: UUID, prompt: String? = nil) -> UUID? {
        guard let project = project(projectID) else { return nil }
        let session = sessions.first { $0.id == sessionID }
        var cmd = ["claude", "--resume", sessionID]
        if let prompt, !prompt.isEmpty { cmd.append(prompt) }
        let t = TerminalSession(profileID: project.profileID, projectID: projectID, claudeSessionID: sessionID,
                                title: session?.title ?? "Claude", state: prompt == nil ? .idle : .working,
                                workingDirectory: session?.workingDirectory(in: project) ?? project.path,
                                launchCommand: cmd)
        launch(t, mode: nil, tabTitle: project.name)
        return t.id
    }

    private static func worktreeName() -> String {
        "session-" + UUID().uuidString.prefix(6).lowercased()
    }

    private func launch(_ t: TerminalSession, mode: OpenMode?, tabTitle: String) {
        if t.isAgent { t.showsChat = AgentViewSettings.mac == .chat }
        terminals[t.id] = t
        backend?.start(t)
        if let mode { place(t.id, mode: mode, title: tabTitle) }
    }

    /// Put an existing (background) terminal into its profile's workspace.
    func place(_ terminalID: UUID, mode: OpenMode, title: String) {
        guard let t = terminals[terminalID] else { return }
        var ws = workspace(t.profileID)
        if mode != .newTab, let tabID = ws.activeTabID, let active = ws.activeTerminalID,
           let i = ws.tabs.firstIndex(where: { $0.id == tabID }), ws.tabs[i].layout.contains(active) {
            ws.tabs[i].layout = ws.tabs[i].layout.splitting(active, with: terminalID,
                                                            axis: mode == .splitDown ? .vertical : .horizontal)
            ws.tabs[i].maximizedTerminalID = nil
        } else {
            let tab = WorkspaceTab(title: title, layout: .pane(terminalID: terminalID))
            ws.tabs.append(tab)
            ws.activeTabID = tab.id
        }
        ws.activeTerminalID = terminalID
        workspaces[t.profileID] = ws
    }

    // MARK: Focus, background, close

    func focus(_ terminalID: UUID) {
        guard let t = terminals[terminalID] else { return }
        markSeen(terminalID)   // Opening a finished agent is seeing it.
        lastFocusRequest = FocusRequest(terminalID: terminalID, profileID: t.profileID)
        var ws = workspace(t.profileID)
        if let tab = ws.tabs.first(where: { $0.layout.contains(terminalID) }) {
            ws.activeTabID = tab.id
            ws.activeTerminalID = terminalID
            workspaces[t.profileID] = ws
        } else {
            place(terminalID, mode: .newTab, title: project(t.projectID)?.name ?? "Terminal")
        }
    }

    func selectTab(_ tabID: UUID, in profileID: UUID) {
        var ws = workspace(profileID)
        guard let tab = ws.tabs.first(where: { $0.id == tabID }) else { return }
        ws.activeTabID = tabID
        ws.activeTerminalID = tab.layout.terminalIDs.first
        workspaces[profileID] = ws
    }

    func setActiveTerminal(_ terminalID: UUID) {
        guard let t = terminals[terminalID] else { return }
        markSeen(terminalID)
        workspaces[t.profileID, default: Workspace()].activeTerminalID = terminalID
    }

    /// Remove from its pane; the process keeps running in the background.
    func detach(_ terminalID: UUID) {
        guard let t = terminals[terminalID] else { return }
        var ws = workspace(t.profileID)
        guard let i = ws.tabs.firstIndex(where: { $0.layout.contains(terminalID) }) else { return }
        if let rest = ws.tabs[i].layout.removing(terminalID) {
            ws.tabs[i].layout = rest
            if ws.activeTerminalID == terminalID { ws.activeTerminalID = rest.terminalIDs.first }
        } else {
            let wasActive = ws.tabs[i].id == ws.activeTabID
            ws.tabs.remove(at: i)
            if wasActive {
                let next = ws.tabs.indices.contains(max(0, i - 1)) ? ws.tabs[max(0, i - 1)] : nil
                ws.activeTabID = next?.id
                ws.activeTerminalID = next?.layout.terminalIDs.first
            }
        }
        workspaces[t.profileID] = ws
    }

    /// Closing a tab sends its terminals to the background.
    func closeTab(_ tabID: UUID, in profileID: UUID) {
        guard let tab = workspace(profileID).tabs.first(where: { $0.id == tabID }) else { return }
        tab.layout.terminalIDs.forEach(detach)
    }

    /// End the process.
    func kill(_ terminalID: UUID) {
        detach(terminalID)
        backend?.terminate(terminalID)
        terminals[terminalID] = nil
    }

    func setSplitRatio(_ ratio: Double, splitID: UUID, tabID: UUID, profileID: UUID) {
        var ws = workspace(profileID)
        guard let i = ws.tabs.firstIndex(where: { $0.id == tabID }) else { return }
        ws.tabs[i].layout = ws.tabs[i].layout.settingRatio(ratio, forSplit: splitID)
        workspaces[profileID] = ws
    }

    // MARK: Agent state (called by detection layer)

    func update(_ terminalID: UUID, state: AgentState, permission: PermissionRequest? = nil) {
        guard let t = terminals[terminalID], t.state != state || t.pendingPermission != permission else { return }
        let old = t.state
        t.state = state
        t.pendingPermission = state == .needsYou ? permission : nil
        t.updatedAt = .now
        switch state {
        case .working where old != .working && old != .needsYou, .working where t.turnStartedAt == nil:
            t.turnStartedAt = .now
            t.turnEndedAt = nil
        case .done where old != .done:
            t.turnEndedAt = .now
        case .idle, .shell:
            t.turnStartedAt = nil
            t.turnEndedAt = nil
        default:
            break
        }
        if old != state { stateObservers.forEach { $0(t, old) } }
    }

    /// A finished turn the user has seen: back to waiting for a prompt.
    func markSeen(_ terminalID: UUID) {
        guard terminals[terminalID]?.state == .done else { return }
        update(terminalID, state: .idle)
    }

    /// Done agents nobody opened for `age`: back to idle, so the agents panel only lists recent results.
    func markStaleDoneSeen(olderThan age: TimeInterval = 4 * 3600) {
        let cutoff = Date.now.addingTimeInterval(-age)
        for t in terminals.values where t.state == .done && (t.turnEndedAt ?? t.updatedAt) < cutoff {
            markSeen(t.id)
        }
    }

    func answer(_ terminalID: UUID, _ answer: PermissionAnswer) {
        // Questions are answered in the terminal; permission keys would choose or cancel answers blindly.
        if terminals[terminalID]?.pendingPermission?.isQuestion == true {
            focus(terminalID)
            return
        }
        backend?.send(answer.rawValue, to: terminalID)
        update(terminalID, state: answer == .no ? .idle : .working)
    }

    /// Called by the terminal layer for PTY output.
    func terminalDidOutput(_ terminalID: UUID, text: String) {
        outputObservers.forEach { $0(terminalID, text) }
    }

    /// Called by the terminal layer when the process exits.
    func terminalDidExit(_ terminalID: UUID) {
        kill(terminalID)
    }

    // MARK: Persistence

    private struct Snapshot: Codable {
        var profiles: [Profile]
        var projects: [Project]
    }

    private var stateURL: URL {
        let dir = AppPaths.supportDirectory
        return dir.appendingPathComponent("state.json")
    }

    func save() {
        let snap = Snapshot(profiles: profiles, projects: projects)
        if let data = try? JSONEncoder().encode(snap) { try? data.write(to: stateURL, options: .atomic) }
    }

    private func load() {
        guard let data = try? Data(contentsOf: stateURL),
              let snap = try? JSONDecoder().decode(Snapshot.self, from: data) else { return }
        profiles = snap.profiles
        projects = snap.projects
    }
}
