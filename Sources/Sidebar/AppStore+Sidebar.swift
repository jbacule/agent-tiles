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
