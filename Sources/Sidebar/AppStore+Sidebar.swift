import Foundation

/// Sidebar-only helpers on the shared store.
extension AppStore {
    /// True when any profile other than `profileID` has an agent waiting on the user.
    func otherProfilesNeedAttention(than profileID: UUID) -> Bool {
        profiles.contains { $0.id != profileID && attentionCount(in: $0.id) > 0 }
    }

    /// The project whose folder is `path` (compared after standardizing, `~` allowed).
    func project(atPath path: String) -> Project? {
        let clean = Self.standardizedPath(path)
        return projects.first { $0.path == clean }
    }

    func setProjectSort(_ sort: ProjectSort, for profileID: UUID) {
        guard let i = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        profiles[i].projectSortID = sort == .manual ? nil : sort.rawValue
        save()
    }

    /// Drag-reorder: moves a project before or after another in the order shown, and switches the profile to
    /// manual order so the move sticks.
    func moveProject(_ id: UUID, relativeTo targetID: UUID, after: Bool, in profileID: UUID) {
        guard id != targetID else { return }
        var order = projects(in: profileID)
        guard let from = order.firstIndex(where: { $0.id == id }) else { return }
        let moving = order.remove(at: from)
        guard let to = order.firstIndex(where: { $0.id == targetID }) else { return }
        order.insert(moving, at: after ? to + 1 : to)
        // Refill this profile's slots in the shared list; other profiles' projects stay put.
        var next = order.makeIterator()
        projects = projects.map { $0.profileID == profileID ? (next.next() ?? $0) : $0 }
        setProjectSort(.manual, for: profileID)
    }

    /// The window's focused terminal, if it shows a Claude session.
    func activeClaudeSessionID(in profileID: UUID) -> String? {
        workspace(profileID).activeTerminalID.flatMap { terminals[$0]?.claudeSessionID }
    }

    /// Start a schedule's prompt in its project, then send it to the background.
    func runScheduleNow(_ schedule: ScheduleItem) {
        guard let path = schedule.projectPath, let project = project(atPath: path) else { return }
        let before = Set(terminals.keys)
        newClaude(in: project.id, prompt: schedule.prompt ?? schedule.name, mode: .newTab)
        if let started = terminals.keys.first(where: { !before.contains($0) }) {
            detach(started)
        }
    }

    /// Expand `~`, drop trailing slashes, resolve `.`/`..`.
    static func standardizedPath(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        return ((trimmed as NSString).expandingTildeInPath as NSString).standardizingPath
    }
}
