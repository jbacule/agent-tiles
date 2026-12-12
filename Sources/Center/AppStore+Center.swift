import Foundation

extension AppStore {
    /// Runs `/limit-reset` in a new tab on the Claude account at `accountPath` (a `claudeDirectory` path): in a
    /// profile that uses it (the last-used one first), in that profile's default project. Claude asks before it
    /// uses a reset. Returns the profile it opened in, or nil when no profile using the account has a project.
    @discardableResult
    func startLimitReset(accountPath: String) -> UUID? {
        let profiles = profiles
            .filter { claudeDirectory(forProfile: $0.id).standardizedFileURL.path == accountPath }
            .sorted { a, b in a.id == lastProfileID && b.id != lastProfileID }
        for profile in profiles {
            guard let projectID = defaultProjectID(for: profile.id),
                  let id = newClaude(in: projectID, prompt: ClaudeCommand.limitReset, mode: .newTab) else { continue }
            focus(id)
            return profile.id
        }
        return nil
    }

    /// Project for a new shell: the active terminal's project, else the profile's first project.
    func defaultProjectID(for profileID: UUID) -> UUID? {
        let ws = workspace(profileID)
        if let active = ws.activeTerminalID, let t = terminals[active], project(t.projectID) != nil {
            return t.projectID
        }
        return projects(in: profileID).first?.id
    }

    /// New shell as a tab or a split of the active pane.
    func newShell(inProfile profileID: UUID, mode: OpenMode) {
        guard let projectID = defaultProjectID(for: profileID) else { return }
        newShell(in: projectID, mode: mode)
    }

    /// Split a specific pane with a new shell in that pane's project.
    func split(_ terminalID: UUID, mode: OpenMode) {
        guard let t = terminals[terminalID] else { return }
        setActiveTerminal(terminalID)
        let projectID = project(t.projectID) != nil ? t.projectID : projects(in: t.profileID).first?.id
        if let projectID { newShell(in: projectID, mode: mode) }
    }

    /// Show a pane alone, filling its tab, or restore the split if it already is.
    func toggleMaximized(_ terminalID: UUID) {
        guard let t = terminals[terminalID] else { return }
        var ws = workspace(t.profileID)
        guard let i = ws.tabs.firstIndex(where: { $0.layout.contains(terminalID) }),
              ws.tabs[i].layout.terminalIDs.count > 1 else { return }
        ws.tabs[i].maximizedTerminalID = ws.tabs[i].maximizedPane == terminalID ? nil : terminalID
        ws.activeTabID = ws.tabs[i].id
        ws.activeTerminalID = terminalID
        workspaces[t.profileID] = ws
    }

    /// Flip a Claude pane between its terminal and its conversation as a chat.
    func toggleChat(_ terminalID: UUID) {
        guard let t = terminals[terminalID], t.isAgent else { return }
        t.showsChat.toggle()
        activateTerminalIfNeeded(terminalID)
    }

    /// The tab holding a terminal (for menu state).
    func tab(containing terminalID: UUID) -> WorkspaceTab? {
        guard let t = terminals[terminalID] else { return nil }
        return workspace(t.profileID).tabs.first { $0.layout.contains(terminalID) }
    }

    /// Make a terminal the active one, without touching state when it already is.
    func activateTerminalIfNeeded(_ terminalID: UUID) {
        guard let t = terminals[terminalID], workspace(t.profileID).activeTerminalID != terminalID,
              workspace(t.profileID).activeTab?.layout.contains(terminalID) == true else { return }
        setActiveTerminal(terminalID)
    }
}
