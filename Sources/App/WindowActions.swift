import AppKit
import SwiftUI

/// Showing a profile from outside its windows (the assistant, its tools). Like the profile switcher: a profile
/// with its own window brings that window forward; otherwise the window the user was last in switches to it,
/// and with no window open, one opens.
@MainActor
enum ProfileNavigation {
    static func show(_ id: UUID, store: AppStore) {
        guard store.profile(id) != nil else { return }
        NSApplication.shared.activate()
        if store.profilesWithOpenWindow.contains(id) || store.profilesWithOpenWindow.isEmpty {
            store.openProfileWindow?(id)
        } else {
            NotificationCenter.default.post(name: .agentTilesSwitchProfile, object: id)
        }
    }
}

extension Notification.Name {
    static let agentTilesSwitchProfile = Notification.Name("AgentTilesSwitchProfile")
}

/// Window-level actions shared by the menus (keyboard shortcuts) and on-screen buttons.
extension WindowContext {
    /// Show a profile: bring forward its window if it has one, otherwise switch this window to it.
    func showProfile(_ id: UUID, store: AppStore, openWindow: OpenWindowAction) {
        guard id != profileID else { return }
        if store.profilesWithOpenWindow.contains(id) {
            openWindow(value: id)
        } else {
            profileID = id
        }
    }

    /// Focus the next agent waiting for approval, in whichever profile it belongs to.
    func jumpToWaitingAgent(store: AppStore, openWindow: OpenWindowAction) {
        guard let next = store.agents(in: nil).first(where: { $0.state == .needsYou }) else { return }
        if next.profileID == profileID {
            store.focus(next.id)
        } else if store.profilesWithOpenWindow.contains(next.profileID) {
            store.focus(next.id)
            openWindow(value: next.profileID)
        } else {
            profileID = next.profileID
            store.focus(next.id)
        }
    }

    /// Ask the sidebar to present a sheet ("addFolder", "newProfile", "profileSettings"). The sidebar owns
    /// the sheets, so it is shown first.
    func requestSheet(_ name: String) {
        if !showSidebar {
            withAnimation(.easeInOut(duration: 0.2)) { showSidebar = true }
        }
        requestedSheet = name
    }
}
