import Foundation
import AppKit
import UserNotifications

/// Posts "Needs your approval" / "Completed" notifications for agents the user isn't looking at, handles
/// Allow / Deny from the notification, focuses the terminal when one is clicked, and keeps the Dock badge at
/// the number of agents waiting on you. Choices live in `NotificationSettings` (Settings → Notifications).
@MainActor
final class NotificationPoster: NSObject, UNUserNotificationCenterDelegate {
    private weak var store: AppStore?
    private var lastBadge: String?
    private let settings = NotificationSettings.shared

    nonisolated private static let terminalKey = "terminalID"
    nonisolated private static let approvalCategory = "agent.approval"
    nonisolated private static let allowAction = "agent.allow"
    nonisolated private static let denyAction = "agent.deny"
    /// How long to wait after a turn ends before posting "Completed", so Claude's reply (read from the
    /// transcript) can be included, and so a quick follow-up turn doesn't notify at all.
    private static let completedDelay: TimeInterval = 0.8

    init(store: AppStore) {
        self.store = store
        super.init()
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let allow = UNNotificationAction(identifier: Self.allowAction, title: "Allow", options: [])
        let deny = UNNotificationAction(identifier: Self.denyAction, title: "Deny", options: [.destructive])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.approvalCategory, actions: [allow, deny], intentIdentifiers: [])
        ])
    }

    func stateChanged(_ terminal: TerminalSession, from old: AgentState) {
        updateBadge()
        switch terminal.state {
        case .needsYou:
            guard settings.needsYou, !isOnScreen(terminal) else { return }
            post(for: terminal)
        case .done:
            guard settings.completed else { return }
            let endedAt = terminal.turnEndedAt
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.completedDelay) { [weak self, weak terminal] in
                guard let self, let terminal, terminal.state == .done, terminal.turnEndedAt == endedAt,
                      self.store?.terminals[terminal.id] != nil, !self.isOnScreen(terminal) else { return }
                self.post(for: terminal)
            }
        case .working, .idle, .shell:
            // Handled (answered in the app, seen, or a new turn): the old notification is stale.
            clear(terminal.id)
        }
    }

    func updateBadge() {
        let count = settings.dockBadge ? (store?.attentionCount(in: nil) ?? 0) : 0
        let label = count > 0 ? "\(count)" : nil
        guard label != lastBadge else { return }
        lastBadge = label
        NSApplication.shared.dockTile.badgeLabel = label
    }

    /// Remove a terminal's delivered notification, if any.
    func clear(_ terminalID: UUID) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [terminalID.uuidString])
    }

    /// Posts a sample notification (Settings → Notifications → Send Test).
    func postTest() {
        let content = UNMutableNotificationContent()
        content.title = "Completed in 12s"
        content.subtitle = "Agent Tiles"
        content.body = "Notifications are working. You'll see one when an agent finishes or needs you."
        content.sound = settings.completedSound ? .default : nil
        add(UNNotificationRequest(identifier: "agent.test", content: content, trigger: nil))
    }

    /// The terminal is in the active tab of an open window while the app is in front: the user can see it.
    private func isOnScreen(_ terminal: TerminalSession) -> Bool {
        guard let store else { return false }
        guard NSApplication.shared.isActive else { return false }
        if !settings.whileActive { return true }   // in front: treat everything as seen
        guard store.profilesWithOpenWindow.contains(terminal.profileID),
              let tab = store.workspace(terminal.profileID).activeTab, tab.layout.contains(terminal.id) else { return false }
        if let maximized = tab.maximizedPane, maximized != terminal.id { return false }
        return true
    }

    private func post(for terminal: TerminalSession) {
        guard let store else { return }
        let content = UNMutableNotificationContent()
        let project = store.project(terminal.projectID)?.name
        let profile = store.profiles.count > 1 ? store.profile(terminal.profileID)?.name : nil
        let place = [project, profile].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")

        if terminal.state == .needsYou {
            let permission = terminal.pendingPermission
            let isQuestion = permission?.isQuestion == true
            let isApproval = !isQuestion
                && (permission?.message.map { $0.localizedCaseInsensitiveContains("permission") } ?? true)
            content.title = isQuestion ? "Has questions for you" : isApproval ? "Needs your approval" : "Needs your input"
            if isApproval { content.categoryIdentifier = Self.approvalCategory }
            content.sound = settings.needsYouSound ? .default : nil
            if settings.showDetails, let detail = permission?.summary ?? permission?.message {
                content.body = detail
            }
        } else {
            content.title = Self.duration(terminal).map { "Completed in \($0)" } ?? "Completed"
            content.sound = settings.completedSound ? .default : nil
            if settings.showDetails, !terminal.lastReply.isEmpty {
                content.body = Self.clip(terminal.lastReply, 220)
            }
        }
        content.subtitle = place.isEmpty ? terminal.title : "\(terminal.title) — \(place)"
        if content.body.isEmpty { content.body = place.isEmpty ? terminal.title : place }
        content.userInfo = [Self.terminalKey: terminal.id.uuidString]
        content.threadIdentifier = terminal.id.uuidString
        // One notification per terminal: a newer state replaces the older one.
        add(UNNotificationRequest(identifier: terminal.id.uuidString, content: content, trigger: nil))
    }

    private func add(_ request: UNNotificationRequest) {
        Self.authorize { granted in
            guard granted else { return }
            UNUserNotificationCenter.current().add(request)
        }
    }

    /// Asks for permission the first time, then follows whatever the user chose in System Settings.
    static func authorize(_ then: @escaping @MainActor (Bool) -> Void) {
        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            switch await center.notificationSettings().authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                then(true)
            case .notDetermined:
                let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
                then(granted)
            default:
                then(false)
            }
        }
    }

    private static func duration(_ t: TerminalSession) -> String? {
        guard let start = t.turnStartedAt, let end = t.turnEndedAt else { return nil }
        let s = Int(end.timeIntervalSince(start).rounded())
        guard s > 0 else { return nil }
        if s < 60 { return "\(s)s" }
        if s < 3600 { return s % 60 == 0 ? "\(s / 60)m" : "\(s / 60)m \(s % 60)s" }
        return "\(s / 3600)h \(s % 3600 / 60)m"
    }

    private static func clip(_ text: String, _ limit: Int) -> String {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return flat.count > limit ? String(flat.prefix(limit - 1)) + "…" : flat
    }

    // MARK: UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let idString = response.notification.request.content.userInfo[Self.terminalKey] as? String
        let action = response.actionIdentifier
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard let idString, let id = UUID(uuidString: idString) else {
                    if action == UNNotificationDefaultActionIdentifier { NSApplication.shared.activate() }
                    return
                }
                switch action {
                case Self.allowAction, Self.denyAction:
                    // Only answer the prompt the notification was about; Claude may have moved on.
                    guard let store = self.store, store.terminals[id]?.state == .needsYou else { return }
                    store.answer(id, action == Self.allowAction ? .yes : .no)
                case UNNotificationDismissActionIdentifier:
                    break
                default:
                    NSApplication.shared.activate()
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
        // Only posted while active for agents that aren't on screen (or the test), so show it.
        completionHandler([.banner, .list, .sound])
    }
}

extension Notification.Name {
    /// Posted with a terminal `UUID` as object when the user clicks an agent notification.
    static let agentTilesRevealTerminal = Notification.Name("AgentTilesRevealTerminal")
}
