import Foundation
import Observation

/// User choices for agent notifications (Settings → Notifications), stored in UserDefaults.
@MainActor
@Observable
final class NotificationSettings {
    static let shared = NotificationSettings()

    /// Notify when an agent asks for permission or input.
    var needsYou: Bool { didSet { save("needsYou", needsYou) } }
    /// Notify when an agent finishes its turn.
    var completed: Bool { didSet { save("completed", completed) } }
    var needsYouSound: Bool { didSet { save("needsYouSound", needsYouSound) } }
    var completedSound: Bool { didSet { save("completedSound", completedSound) } }
    /// Also notify while Agent Tiles is in front, for agents not shown in the active tab of a window.
    var whileActive: Bool { didSet { save("whileActive", whileActive) } }
    /// Include Claude's last reply (completed) or the pending tool (needs you) in the notification.
    var showDetails: Bool { didSet { save("showDetails", showDetails) } }
    /// Dock badge with the number of agents waiting on you.
    var dockBadge: Bool { didSet { save("dockBadge", dockBadge) } }
    /// Status item in the menu bar: agents that need you, working and finished, and usage.
    var menuBarIcon: Bool { didSet { save("menuBarIcon", menuBarIcon) } }

    private init() {
        let d = UserDefaults.standard
        func read(_ key: String, _ fallback: Bool) -> Bool {
            d.object(forKey: Self.prefix + key) as? Bool ?? fallback
        }
        needsYou = read("needsYou", true)
        completed = read("completed", true)
        needsYouSound = read("needsYouSound", true)
        completedSound = read("completedSound", false)
        whileActive = read("whileActive", true)
        showDetails = read("showDetails", true)
        dockBadge = read("dockBadge", true)
        menuBarIcon = read("menuBarIcon", true)
    }

    private static let prefix = "notifications."

    private func save(_ key: String, _ value: Bool) {
        UserDefaults.standard.set(value, forKey: Self.prefix + key)
    }
}
