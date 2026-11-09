import Foundation

/// Drag-and-drop rearranging of tabs and panes within a profile's workspace.
extension AppStore {
    /// Move a tab before or after another tab; a nil target moves it to the end.
    func moveTab(_ tabID: UUID, relativeTo targetID: UUID?, after: Bool, in profileID: UUID) {
        guard tabID != targetID else { return }
        var ws = workspace(profileID)
        guard let from = ws.tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let tab = ws.tabs.remove(at: from)
        if let targetID, let to = ws.tabs.firstIndex(where: { $0.id == targetID }) {
            ws.tabs.insert(tab, at: after ? to + 1 : to)
        } else {
            ws.tabs.append(tab)
        }
        workspaces[profileID] = ws
    }

    /// Drop a pane on another pane: beside it at `edge`, or swap places for `.center`. Works across tabs.
    func movePane(_ terminalID: UUID, onto targetID: UUID, edge: PaneDropEdge, in profileID: UUID) {
        guard terminalID != targetID else { return }
        var ws = workspace(profileID)
        guard ws.tabs.contains(where: { $0.layout.contains(targetID) }),
              ws.tabs.contains(where: { $0.layout.contains(terminalID) }) else { return }
        if edge == .center {
            for i in ws.tabs.indices { ws.tabs[i].layout = ws.tabs[i].layout.swapping(terminalID, targetID) }
        } else {
            take(terminalID, from: &ws)
            guard let i = ws.tabs.firstIndex(where: { $0.layout.contains(targetID) }) else { return }
            ws.tabs[i].layout = ws.tabs[i].layout.inserting(.pane(terminalID: terminalID), beside: targetID, edge: edge)
        }
        focus(terminalID, in: &ws)
        workspaces[profileID] = ws
    }

    /// Merge a whole tab into another tab, beside the pane `targetID`.
    func moveTab(_ tabID: UUID, onto targetID: UUID, edge: PaneDropEdge, in profileID: UUID) {
        var ws = workspace(profileID)
        guard let from = ws.tabs.firstIndex(where: { $0.id == tabID }),
              !ws.tabs[from].layout.contains(targetID) else { return }
        let moved = ws.tabs.remove(at: from).layout
        guard let i = ws.tabs.firstIndex(where: { $0.layout.contains(targetID) }) else { return }
        ws.tabs[i].layout = ws.tabs[i].layout.inserting(moved, beside: targetID, edge: edge == .center ? .right : edge)
        if let first = moved.terminalIDs.first { focus(first, in: &ws) }
        workspaces[profileID] = ws
    }

    /// Move a pane into another tab, to the right of everything there.
    func movePane(_ terminalID: UUID, intoTab tabID: UUID, in profileID: UUID) {
        var ws = workspace(profileID)
        guard let tab = ws.tabs.first(where: { $0.id == tabID }), !tab.layout.contains(terminalID),
              ws.tabs.contains(where: { $0.layout.contains(terminalID) }) else { return }
        take(terminalID, from: &ws)
        guard let i = ws.tabs.firstIndex(where: { $0.id == tabID }) else { return }
        ws.tabs[i].layout = .split(id: UUID(), axis: .horizontal, ratio: 0.5,
                                   first: ws.tabs[i].layout, second: .pane(terminalID: terminalID))
        focus(terminalID, in: &ws)
        workspaces[profileID] = ws
    }

    /// Pull a pane out of a split into its own tab at the end. A pane that is already alone just moves its tab.
    func movePaneToNewTab(_ terminalID: UUID, in profileID: UUID) {
        var ws = workspace(profileID)
        guard let i = ws.tabs.firstIndex(where: { $0.layout.contains(terminalID) }) else { return }
        if ws.tabs[i].layout.terminalIDs.count == 1 {
            ws.tabs.append(ws.tabs.remove(at: i))
        } else {
            take(terminalID, from: &ws)
            let title = terminals[terminalID].flatMap { project($0.projectID)?.name } ?? "Terminal"
            ws.tabs.append(WorkspaceTab(title: title, layout: .pane(terminalID: terminalID)))
        }
        focus(terminalID, in: &ws)
        workspaces[profileID] = ws
    }

    /// Remove a terminal from its tab, dropping the tab if it becomes empty.
    private func take(_ terminalID: UUID, from ws: inout Workspace) {
        guard let i = ws.tabs.firstIndex(where: { $0.layout.contains(terminalID) }) else { return }
        if let rest = ws.tabs[i].layout.removing(terminalID) {
            ws.tabs[i].layout = rest
        } else {
            ws.tabs.remove(at: i)
        }
    }

    /// Focus the moved terminal; its tab shows all panes again so the result of the move is visible.
    private func focus(_ terminalID: UUID, in ws: inout Workspace) {
        let i = ws.tabs.firstIndex { $0.layout.contains(terminalID) }
        if let i { ws.tabs[i].maximizedTerminalID = nil }
        ws.activeTabID = i.map { ws.tabs[$0].id }
        ws.activeTerminalID = terminalID
    }
}
