import Foundation
import AppKit
import UserNotifications

/// Posts "Needs your approval" / "Completed" notifications while the app is in the background,
/// focuses the terminal when one is clicked, and keeps the Dock badge at the number of agents waiting on you.
@MainActor
final class NotificationPoster: NSObject, UNUserNotificationCenterDelegate {
    private weak var store: AppStore?
    private var authorization: Bool?   // nil = not asked yet
    private var lastBadge: String?
    nonisolated private static let terminalKey = "terminalID"

    init(store: AppStore) {
        self.store = store
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    func stateChanged(_ terminal: TerminalSession, from old: AgentState) {
        updateBadge()
        guard terminal.state == .needsYou || terminal.state == .done else { return }
        guard !NSApplication.shared.isActive else { return }
        post(for: terminal)
    }

    func updateBadge() {
        let count = store?.attentionCount(in: nil) ?? 0
        let label = count > 0 ? "\(count)" : nil
        guard label != lastBadge else { return }
        lastBadge = label
        NSApplication.shared.dockTile.badgeLabel = label
    }

    private func post(for terminal: TerminalSession) {
        guard let store else { return }
        let content = UNMutableNotificationContent()
        let needsYou = terminal.state == .needsYou
        content.title = needsYou ? "Needs your approval" : "Completed"
        let profile = store.profile(terminal.profileID)?.name ?? ""
        var body = profile.isEmpty ? terminal.title : "\(terminal.title) · \(profile)"
        if needsYou, let summary = terminal.pendingPermission?.summary { body += "\n" + summary }
        content.body = body
        content.sound = needsYou ? .default : nil
        content.userInfo = [Self.terminalKey: terminal.id.uuidString]
        content.threadIdentifier = terminal.id.uuidString
        // One notification per terminal: a newer state replaces the older one.
        let request = UNNotificationRequest(identifier: terminal.id.uuidString, content: content, trigger: nil)

        withAuthorization { granted in
            guard granted else { return }
            UNUserNotificationCenter.current().add(request)
        }
    }

    private func withAuthorization(_ then: @escaping (Bool) -> Void) {
        if let authorization { then(authorization); return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.authorization = granted }
                then(granted)
            }
        }
    }

    // MARK: UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let idString = response.notification.request.content.userInfo[Self.terminalKey] as? String
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                NSApplication.shared.activate()
                if let idString, let id = UUID(uuidString: idString) {
                    self.store?.focus(id)
                    // Lets a window switch to (or bring forward) the terminal's profile. See InspectorView.
                    NotificationCenter.default.post(name: .agentTilesRevealTerminal, object: id)
                }
            }
            completionHandler()
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // The app is active: the inspector already shows it.
        completionHandler([])
    }
}

extension Notification.Name {
    /// Posted with a terminal `UUID` as object when the user clicks an agent notification.
    static let agentTilesRevealTerminal = Notification.Name("AgentTilesRevealTerminal")
}
