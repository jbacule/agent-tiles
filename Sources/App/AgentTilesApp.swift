import SwiftUI

@main
struct AgentTilesApp: App {
    @State private var store: AppStore
    @State private var notificationSettings = NotificationSettings.shared

    init() {
        let store = AppStore()
        // Unit tests run inside the Dev app: skip the wiring that touches terminals, hooks and settings files.
        guard !AppPaths.isRunningTests else { _store = State(initialValue: store); return }
        // Each layer wires itself to the store. See the files these live in.
        TerminalLayer.install(on: store)        // Sources/Terminal
        SessionDiscovery.install(on: store)     // Sources/Services (projects, sessions, folder watching)
        AgentMonitoring.install(on: store)      // Sources/Services (agent state, notifications, usage, schedules)
        WorkspacePersistence.install(on: store) // Sources/Store (restore + autosave tabs and terminals per profile)
        ControlServer.install(on: store)        // Sources/Services (MCP server for outside controllers, when on)
        SessionBrain.install(on: store)         // Sources/Services (local digest of every session in every account)
        ClaudeHooksConnection.install(on: store) // Sources/Services (Claude Code hooks for each profile's account)
        RemoteServer.install(on: store)         // Sources/Services (server for the iPhone app, when on)
        PromptQueue.install(on: store)          // Sources/Services (chat messages held until a turn ends)
        ChannelHub.install(on: store)           // Sources/Channels (groups of projects messaged together)
        DuetTasks.install(on: store)            // Sources/Services (Claude Duet tasks, guard rails, keep-awake)
        Scheduler.install(on: store)            // Sources/Services (schedules Agent Tiles runs as tasks)
        GatewayClient.install()                 // Sources/Services (outbound link to the Claude Duet gateway)
        _store = State(initialValue: store)
    }

    var body: some Scene {
        // One window per profile. `openWindow(value: profileID)` brings an existing window forward.
        WindowGroup("Agent Tiles", for: UUID.self) { $profileID in
            WindowRoot(profileID: $profileID)
                .environment(store)
                .frame(minWidth: 900, minHeight: 560)
        } defaultValue: {
            // New Window opens a profile that has no window yet, so one profile never gets two windows.
            let open = store.profilesWithOpenWindow
            if let last = store.lastProfileID, !open.contains(last) { return last }
            return store.profiles.first(where: { !open.contains($0.id) })?.id
                ?? store.lastProfileID ?? store.profiles.first?.id ?? UUID()
        }
        // One compact top row (tab bar) instead of a title bar + tab bar.
        .windowStyle(.hiddenTitleBar)
        .commands {
            AppCommands(store: store)
            CheckForUpdatesCommand(updater: AppUpdater.shared)
        }

        // ⌘, opens this (Agent Tiles ▸ Settings…).
        Settings {
            SettingsRoot()
                .environment(store)
        }

        // Status item with a dropdown (Sources/MenuBar). Settings → Notifications turns it off.
        AgentTilesMenuBar(store: store, settings: notificationSettings)
    }
}

/// Per-window state: which profile this window shows, and inspector visibility.
@MainActor
@Observable
final class WindowContext {
    var profileID: UUID
    // Panel visibility and agents scope are remembered (the last change becomes the default for windows).
    var showInspector = UserDefaults.standard.object(forKey: "window.showInspector") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showInspector, forKey: "window.showInspector") }
    }
    var showSidebar = UserDefaults.standard.object(forKey: "window.showSidebar") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showSidebar, forKey: "window.showSidebar") }
    }
    /// The search palette is open.
    var showPalette = false
    /// A sheet the sidebar should present ("addFolder" / "newProfile"), requested from elsewhere (the palette).
    var requestedSheet: String?

    /// Agents panel tab: Agents, Files or Worktrees.
    var inspectorTab = UserDefaults.standard.string(forKey: "window.inspectorTab").flatMap(InspectorTab.init) ?? .agents {
        didSet { UserDefaults.standard.set(inspectorTab.rawValue, forKey: "window.inspectorTab") }
    }

    /// Channels open as tabs after the terminal tabs (remembered, like the panels), and the one filling the center
    /// instead of the terminals, if any.
    var channelTabs: [UUID] = (UserDefaults.standard.stringArray(forKey: "window.channelTabs") ?? []).compactMap(UUID.init) {
        didSet { UserDefaults.standard.set(channelTabs.map(\.uuidString), forKey: "window.channelTabs") }
    }
    var activeChannel: UUID?
    /// The New Channel editor is open as a tab (after the channel tabs) and fills the center while `activeChannel`
    /// is nil and `showingNewChannel` is true.
    var newChannelOpen = false
    var showingNewChannel = false
    /// The group a new channel goes in (New Channel in Group).
    var newChannelGroup: UUID?

    /// A task or schedule page filling the center (one at a time, as its own tab after the channels).
    enum CenterPage: Hashable {
        case task(String)
        case newTask(projectID: UUID?)
        case schedule(UUID)
        case newSchedule(projectID: UUID?)
    }

    var page: CenterPage?

    /// The center shows a channel, the New Channel editor or a page instead of the terminals.
    var showsChannelCenter: Bool { activeChannel != nil || showingNewChannel || page != nil }

    func openPage(_ page: CenterPage) {
        activeChannel = nil
        showingNewChannel = false
        self.page = page
    }

    func closePage() { page = nil }

    /// Shows a channel in the center, adding its tab if it isn't open.
    func openChannel(_ id: UUID) {
        if !channelTabs.contains(id) { channelTabs.append(id) }
        showingNewChannel = false
        page = nil
        activeChannel = id
    }

    func closeChannel(_ id: UUID) {
        channelTabs.removeAll { $0 == id }
        if activeChannel == id { activeChannel = nil }
    }

    /// Opens (or shows) the New Channel tab.
    func startNewChannel() {
        newChannelOpen = true
        activeChannel = nil
        page = nil
        showingNewChannel = true
    }

    func closeNewChannel() {
        newChannelOpen = false
        showingNewChannel = false
    }

    /// Back to the terminals (a terminal tab or terminal was picked). Channel tabs stay open.
    func showTerminals() {
        activeChannel = nil
        showingNewChannel = false
        page = nil
    }

    init(profileID: UUID) {
        self.profileID = profileID
        #if DEBUG
        // Testing: `defaults write <bundle id> debug.openChannel <channel id or "new">` opens it in the next window.
        if let raw = UserDefaults.standard.string(forKey: "debug.openChannel") {
            UserDefaults.standard.removeObject(forKey: "debug.openChannel")
            if raw == "new" { startNewChannel() } else if let id = UUID(uuidString: raw) { openChannel(id) }
        }
        #endif
    }
}

extension FocusedValues {
    @Entry var windowContext: WindowContext?
}

/// Settings has no profile of its own; it uses the theme of the last profile shown in a window.
private struct SettingsRoot: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        SettingsView()
            .appTheme(store.lastProfileID.flatMap(store.profile)?.theme ?? .midnight)
    }
}
