import Foundation

/// OWNER: sidebar agent. Scans ~/.claude/projects for each project's sessions and watches for changes.
enum SessionDiscovery {
    @MainActor static func install(on store: AppStore) {}
}
