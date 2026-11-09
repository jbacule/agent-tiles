import Foundation
import AppKit

/// Remembers each profile's tabs, split layout and terminals across launches, in
/// `~/Library/Application Support/AgentTiles/workspaces.json`.
///
/// A terminal is saved as its project + folder, and the Claude session it was running (if any). On launch,
/// Claude terminals come back as `claude --resume <id>` and plain shells as a fresh shell in the same
/// folder. Processes themselves can't survive a quit, so scrollback starts empty.
struct SavedTerminal: Codable, Hashable {
    var projectID: UUID
    var title: String
    var claudeSessionID: String?
    var workingDirectory: String
}

indirect enum SavedNode: Codable, Hashable {
    case pane(SavedTerminal)
    case split(axis: SplitAxis, ratio: Double, first: SavedNode, second: SavedNode)
}

struct SavedTab: Codable, Hashable {
    var title: String
    var layout: SavedNode
    var isActive: Bool
    /// Index (in `PaneNode.terminalIDs` order) of the focused pane.
    var activePane: Int?
}

struct SavedState: Codable, Hashable {
    var workspaces: [UUID: [SavedTab]] = [:]
    var lastProfileID: UUID?
    /// Terminals running in the background (in no tab), per profile. Optional: added after the first release.
    var background: [UUID: [SavedTerminal]]?
    /// Profiles that had a window open, so each gets its window back.
    var openWindows: [UUID]?
}

@MainActor
enum WorkspacePersistence {
    private static var timer: Timer?
    private static var lastWritten: Data?
    private static var observer: Any?
    /// Profiles to reopen windows for, read at launch (see `WindowRoot`).
    static private(set) var windowsToReopen: [UUID] = []
    /// Last non-empty set of open-window profiles. While the app quits, windows close before the final
    /// save, so an empty set then must not erase it.
    private static var lastOpenWindows: [UUID] = []

    static var url: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AgentTiles", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("workspaces.json")
    }

    /// Restore saved workspaces (call after the terminal backend is installed), then autosave.
    static func install(on store: AppStore) {
        if let data = try? Data(contentsOf: url), let state = try? JSONDecoder().decode(SavedState.self, from: data) {
            restore(state, into: store)
            lastWritten = data
            windowsToReopen = (state.openWindows ?? []).filter { store.profile($0) != nil }
            lastOpenWindows = windowsToReopen
        }
        let t = Timer(timeInterval: 3, repeats: true) { _ in MainActor.assumeIsolated { save(store) } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        observer = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                          object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { save(store) }
        }
    }

    static func save(_ store: AppStore) {
        guard let data = try? JSONEncoder().encode(snapshot(of: store)), data != lastWritten else { return }
        try? data.write(to: url, options: .atomic)
        lastWritten = data
    }

    // MARK: Snapshot

    static func snapshot(of store: AppStore) -> SavedState {
        var state = SavedState(lastProfileID: store.lastProfileID)
        let open = store.profiles.map(\.id).filter { store.profilesWithOpenWindow.contains($0) }
        if !open.isEmpty { lastOpenWindows = open }
        state.openWindows = lastOpenWindows
        var background: [UUID: [SavedTerminal]] = [:]
        for terminal in store.terminals.values.sorted(by: { $0.updatedAt < $1.updatedAt })
        where store.isBackground(terminal.id) {
            background[terminal.profileID, default: []].append(saved(terminal))
        }
        if !background.isEmpty { state.background = background }
        for profile in store.profiles {
            let ws = store.workspace(profile.id)
            let tabs: [SavedTab] = ws.tabs.compactMap { tab in
                guard let layout = save(tab.layout, store) else { return nil }
                let ids = tab.layout.terminalIDs
                return SavedTab(title: tab.title, layout: layout, isActive: tab.id == ws.activeTabID,
                                activePane: ws.activeTerminalID.flatMap { ids.firstIndex(of: $0) })
            }
            if !tabs.isEmpty { state.workspaces[profile.id] = tabs }
        }
        return state
    }

    private static func save(_ node: PaneNode, _ store: AppStore) -> SavedNode? {
        switch node {
        case .pane(let id):
            guard let t = store.terminals[id] else { return nil }
            return .pane(saved(t))
        case .split(_, let axis, let ratio, let a, let b):
            switch (save(a, store), save(b, store)) {
            case (let x?, let y?): return .split(axis: axis, ratio: ratio, first: x, second: y)
            case (let x?, nil): return x
            case (nil, let y?): return y
            default: return nil
            }
        }
    }

    private static func saved(_ t: TerminalSession) -> SavedTerminal {
        SavedTerminal(projectID: t.projectID, title: t.title,
                      claudeSessionID: t.claudeSessionID, workingDirectory: t.workingDirectory)
    }

    // MARK: Restore

    private static func restore(_ state: SavedState, into store: AppStore) {
        if let last = state.lastProfileID, store.profile(last) != nil { store.lastProfileID = last }
        for (profileID, tabs) in state.workspaces where store.profile(profileID) != nil {
            var ws = Workspace()
            for saved in tabs {
                guard let layout = restore(saved.layout, profileID: profileID, store) else { continue }
                let tab = WorkspaceTab(title: saved.title, layout: layout)
                ws.tabs.append(tab)
                if saved.isActive || ws.activeTabID == nil {
                    ws.activeTabID = tab.id
                    let ids = layout.terminalIDs
                    ws.activeTerminalID = saved.activePane.flatMap { ids.indices.contains($0) ? ids[$0] : nil } ?? ids.first
                }
            }
            if !ws.tabs.isEmpty { store.workspaces[profileID] = ws }
        }
        // Background terminals: started again, but not placed in a tab.
        for (profileID, terminals) in state.background ?? [:] where store.profile(profileID) != nil {
            for saved in terminals { _ = start(saved, profileID: profileID, store) }
        }
    }

    private static func restore(_ node: SavedNode, profileID: UUID, _ store: AppStore) -> PaneNode? {
        switch node {
        case .pane(let saved):
            return start(saved, profileID: profileID, store).map { .pane(terminalID: $0) }
        case .split(let axis, let ratio, let a, let b):
            switch (restore(a, profileID: profileID, store), restore(b, profileID: profileID, store)) {
            case (let x?, let y?): return .split(id: UUID(), axis: axis, ratio: ratio, first: x, second: y)
            case (let x?, nil): return x
            case (nil, let y?): return y
            default: return nil
            }
        }
    }

    /// Start a saved terminal; nil if its project was removed or moved to another profile.
    private static func start(_ saved: SavedTerminal, profileID: UUID, _ store: AppStore) -> UUID? {
            guard let project = store.project(saved.projectID), project.profileID == profileID else { return nil }
            let terminal = TerminalSession(
                profileID: profileID, projectID: project.id, claudeSessionID: saved.claudeSessionID,
                title: saved.claudeSessionID == nil ? "zsh" : saved.title,
                state: saved.claudeSessionID == nil ? .shell : .idle,
                workingDirectory: saved.workingDirectory,
                launchCommand: saved.claudeSessionID.map { ["claude", "--resume", $0] })
            store.terminals[terminal.id] = terminal
            store.backend?.start(terminal)
            return terminal.id
    }
}
