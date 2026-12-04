import SwiftUI

/// Menu bar. Every item with a shortcut takes it from `ShortcutStore`, so it can be changed in Settings (⌘,).
struct AppCommands: Commands {
    let store: AppStore
    let shortcuts = ShortcutStore.shared
    @FocusedValue(\.windowContext) private var context
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .newItem) {
            item(.newTerminalTab, enabled: projectForNew != nil) { newShell(.newTab) }
            item(.newClaudeSession, enabled: projectForNew != nil) {
                if let p = projectForNew { store.newClaude(in: p, mode: .newTab) }
            }
            item(.newClaudeWorktreeSession, enabled: projectForNew != nil) {
                if let p = projectForNew { store.newClaude(in: p, inWorktree: true, mode: .newTab) }
            }
            Divider()
            item(.addFolder, enabled: context != nil) { context?.requestSheet("addFolder") }
            item(.newProfile, enabled: context != nil) { context?.requestSheet("newProfile") }
            Divider()
            item(.revealInFinder, enabled: activeProject != nil) {
                if let p = activeProject {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p.path)])
                }
            }
        }

        CommandMenu("Terminal") {
            item(.splitRight, enabled: projectForNew != nil) { newShell(.splitRight) }
            item(.splitDown, enabled: projectForNew != nil) { newShell(.splitDown) }
            Divider()
            item(.toggleMaximize, enabled: inSplit) { if let id = activeID { store.toggleMaximized(id) } }
            item(.toggleChat, enabled: activeID.flatMap { store.terminals[$0] }?.isAgent == true) {
                if let id = activeID { store.toggleChat(id) }
            }
            item(.nextPane, enabled: inSplit) { if let p = context?.profileID { store.focusPane(offset: 1, in: p) } }
            item(.previousPane, enabled: inSplit) { if let p = context?.profileID { store.focusPane(offset: -1, in: p) } }
            item(.movePaneToNewTab, enabled: inSplit) {
                if let id = activeID, let p = context?.profileID { store.movePaneToNewTab(id, in: p) }
            }
            Divider()
            item(.clearTerminal, enabled: activeID != nil) {
                if let id = activeID { TerminalLayer.backend?.view(for: id)?.clearScreen() }
            }
            item(.sendPaneToBackground, enabled: activeID != nil) { if let id = activeID { store.detach(id) } }
            item(.endTerminal, enabled: activeID != nil) { if let id = activeID { store.kill(id) } }
            Divider()
            item(.nextTab, enabled: tabCount > 1) { if let p = context?.profileID { store.selectTab(offset: 1, in: p) } }
            item(.previousTab, enabled: tabCount > 1) { if let p = context?.profileID { store.selectTab(offset: -1, in: p) } }
            item(.closeTab, enabled: activeTabID != nil || context?.showsChannelCenter == true) {
                // A channel (or New Channel) showing in the center closes its own tab, not the terminal tab behind it.
                if let channel = context?.activeChannel {
                    context?.closeChannel(channel)
                } else if context?.showingNewChannel == true {
                    context?.closeNewChannel()
                } else if let tab = activeTabID, let p = context?.profileID {
                    store.closeTab(tab, in: p)
                }
            }
            Menu("Go to Tab") {
                ForEach(Array(ShortcutAction.tabs.enumerated()), id: \.element) { index, action in
                    item(action, enabled: index < tabCount) {
                        if let p = context?.profileID { store.selectTab(at: index, in: p) }
                    }
                }
                item(.lastTab, enabled: tabCount > 0) {
                    if let p = context?.profileID { store.selectTab(at: nil, in: p) }
                }
            }
        }

        CommandMenu("Agents") {
            item(.jumpToWaitingAgent, enabled: context != nil && store.attentionCount(in: nil) > 0) {
                context?.jumpToWaitingAgent(store: store, openWindow: openWindow)
            }
            Divider()
            item(.allow, enabled: waitingID != nil) { if let id = waitingID { store.answer(id, .yes) } }
            item(.allowAlways, enabled: waitingID != nil) { if let id = waitingID { store.answer(id, .yesDontAskAgain) } }
            item(.deny, enabled: waitingID != nil) { if let id = waitingID { store.answer(id, .no) } }
        }

        CommandGroup(before: .sidebar) {
            item(.search, enabled: context != nil) { context?.showPalette.toggle() }
            item(.toggleBrain) { BrainPanel.toggle(store: store) }
            item(.toggleChannels) {
                if let context { context.startNewChannel() } else { ChannelNavigation.newChannel() }
            }
            Divider()
            item(.toggleSidebar, enabled: context != nil) {
                withAnimation(.easeInOut(duration: 0.2)) { context?.showSidebar.toggle() }
            }
            item(.toggleInspector, enabled: context != nil) { context?.showInspector.toggle() }
            Toggle(ShortcutAction.toggleAllProfilesAgents.title, isOn: Binding(
                get: { context?.inspectorShowsAllProfiles ?? false },
                set: { context?.inspectorShowsAllProfiles = $0 }))
                .keyboardShortcut(shortcuts.shortcut(for: .toggleAllProfilesAgents))
                .disabled(context == nil)
            Divider()
            item(.zoomIn) { TerminalFontSize.increase() }
            item(.zoomOut) { TerminalFontSize.decrease() }
            item(.actualSize) { TerminalFontSize.reset() }
            Divider()
        }

        CommandMenu("Profiles") {
            ForEach(Array(store.profiles.prefix(ShortcutAction.profiles.count).enumerated()), id: \.element.id) { index, profile in
                Button(profile.name) { context?.showProfile(profile.id, store: store, openWindow: openWindow) }
                    .keyboardShortcut(shortcuts.shortcut(for: ShortcutAction.profiles[index]))
                    .disabled(context == nil)
            }
            ForEach(store.profiles.dropFirst(ShortcutAction.profiles.count)) { profile in
                Button(profile.name) { context?.showProfile(profile.id, store: store, openWindow: openWindow) }
                    .disabled(context == nil)
            }
            Divider()
            item(.nextProfile, enabled: context != nil && store.profiles.count > 1) { cycleProfile(1) }
            item(.previousProfile, enabled: context != nil && store.profiles.count > 1) { cycleProfile(-1) }
            Divider()
            item(.profileSettings, enabled: context != nil) { context?.requestSheet("profileSettings") }
        }
    }

    /// A menu item for an action, titled and bound from the shortcut settings.
    private func item(_ action: ShortcutAction, enabled: Bool = true, perform: @escaping () -> Void) -> some View {
        Button(action.title, action: perform)
            .keyboardShortcut(shortcuts.shortcut(for: action))
            .disabled(!enabled)
    }

    // MARK: Window state

    private var workspace: Workspace? { context.map { store.workspace($0.profileID) } }
    private var activeTabID: UUID? { workspace?.activeTabID }
    private var tabCount: Int { workspace?.tabs.count ?? 0 }
    private var activeID: UUID? { context.flatMap { store.activeTerminal(in: $0.profileID)?.id } }
    private var inSplit: Bool { (workspace?.activeTab?.layout.terminalIDs.count ?? 0) > 1 }
    private var activeProject: Project? {
        activeID.flatMap { store.terminals[$0] }.flatMap { store.project($0.projectID) }
    }
    /// The active pane, when it is waiting on a permission prompt (questions are answered in the terminal).
    private var waitingID: UUID? {
        activeID.flatMap {
            guard let t = store.terminals[$0], t.state == .needsYou, t.pendingPermission?.isQuestion != true
            else { return nil }
            return $0
        }
    }
    /// Project a new shell opens in: the active terminal's project, else the profile's first.
    private var projectForNew: UUID? { context.flatMap { store.defaultProjectID(for: $0.profileID) } }

    private func newShell(_ mode: OpenMode) {
        if let p = projectForNew { store.newShell(in: p, mode: mode) }
    }

    private func cycleProfile(_ step: Int) {
        guard let context, let i = store.profiles.firstIndex(where: { $0.id == context.profileID }) else { return }
        let n = store.profiles.count
        context.showProfile(store.profiles[((i + step) % n + n) % n].id, store: store, openWindow: openWindow)
    }
}
