import Foundation

/// Keyboard navigation between tabs and panes of a profile's workspace.
extension AppStore {
    /// Select the tab `offset` places from the active one, wrapping around.
    func selectTab(offset: Int, in profileID: UUID) {
        let ws = workspace(profileID)
        guard !ws.tabs.isEmpty else { return }
        let current = ws.tabs.firstIndex { $0.id == ws.activeTabID } ?? 0
        let n = ws.tabs.count
        selectTab(ws.tabs[((current + offset) % n + n) % n].id, in: profileID)
    }

    /// Select a tab by position; `nil` selects the last tab.
    func selectTab(at index: Int?, in profileID: UUID) {
        let tabs = workspace(profileID).tabs
        guard let tab = index.map({ tabs.indices.contains($0) ? tabs[$0] : nil }) ?? tabs.last else { return }
        selectTab(tab.id, in: profileID)
    }

    /// Focus the pane `offset` places from the active one in the active tab, wrapping around.
    /// A maximized pane hands its maximized state to the newly focused pane.
    func focusPane(offset: Int, in profileID: UUID) {
        var ws = workspace(profileID)
        guard let t = ws.tabs.firstIndex(where: { $0.id == ws.activeTabID }) else { return }
        let ids = ws.tabs[t].layout.terminalIDs
        guard ids.count > 1 else { return }
        let current = ws.activeTerminalID.flatMap { ids.firstIndex(of: $0) } ?? 0
        let next = ids[((current + offset) % ids.count + ids.count) % ids.count]
        if ws.tabs[t].maximizedPane != nil { ws.tabs[t].maximizedTerminalID = next }
        ws.activeTerminalID = next
        workspaces[profileID] = ws
    }

    /// The active pane of a profile, if its tab still shows it.
    func activeTerminal(in profileID: UUID) -> TerminalSession? {
        let ws = workspace(profileID)
        guard let id = ws.activeTerminalID, ws.activeTab?.layout.contains(id) == true else { return nil }
        return terminals[id]
    }
}
