import AppKit
import SwiftUI

/// The Channels window: one for the whole app, since a channel can hold projects from every profile. Like the
/// Assistant, it opens on the desktop (Space) you're on.
@MainActor
final class ChannelsPanel: NSPanel {
    private static var shared: ChannelsPanel?

    /// Shows the window, or hides it when it's already in front.
    static func toggle(store: AppStore) {
        if let panel = shared, panel.isVisible, panel.isKeyWindow {
            panel.orderOut(nil)
        } else {
            show(store: store)
        }
    }

    /// Moves a channel from this window to a tab in the main window's center (the window you were last in).
    static func openInMainWindow(_ channelID: UUID) {
        shared?.orderOut(nil)
        NotificationCenter.default.post(name: .agentTilesOpenChannelInWindow, object: channelID)
    }

    /// Shows the window, on `channelID` when given.
    static func show(store: AppStore, channelID: UUID? = nil) {
        let panel = shared ?? make(store: store)
        shared = panel
        if let channelID { NotificationCenter.default.post(name: .agentTilesShowChannel, object: channelID) }
        NSApplication.shared.activate()
        panel.fitOnScreen()
        panel.makeKeyAndOrderFront(nil)
    }

    private static func make(store: AppStore) -> ChannelsPanel {
        let panel = ChannelsPanel(contentRect: NSRect(x: 0, y: 0, width: 820, height: 640),
                                  styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
        panel.title = "Channels"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = false
        panel.level = .normal
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.minSize = NSSize(width: 620, height: 420)
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        let hosting = NSHostingView(rootView: ChannelsRoot().environment(store))
        hosting.sizingOptions = []
        panel.contentView = hosting
        if !panel.setFrameUsingName("ChannelsPanel") {
            let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
            if let visible = screen?.visibleFrame {
                panel.setFrameOrigin(NSPoint(x: visible.midX - 410, y: visible.midY - 320))
            }
        }
        panel.setFrameAutosaveName("ChannelsPanel")
        return panel
    }

    private func fitOnScreen() {
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        var f = frame
        f.size.width = min(f.width, visible.width)
        f.size.height = min(f.height, visible.height)
        if !visible.contains(f) {
            f.origin.x = min(max(f.minX, visible.minX), visible.maxX - f.width)
            f.origin.y = min(max(f.minY, visible.minY), visible.maxY - f.height)
        }
        if f != frame { setFrame(f, display: false) }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        orderOut(nil)
    }
}

extension Notification.Name {
    static let agentTilesShowChannel = Notification.Name("agentTilesShowChannel")
    /// Object: a channel id. The window the user was last in opens it as a tab in its center.
    static let agentTilesOpenChannelInWindow = Notification.Name("agentTilesOpenChannelInWindow")
}

/// Applies the theme of the last-used profile, like the Assistant.
private struct ChannelsRoot: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        ChannelsView()
            .ignoresSafeArea(.container, edges: .top)
            .appTheme(store.lastProfileID.flatMap(store.profile)?.theme ?? .midnight)
    }
}

/// Opens Channels. Lives in the sidebar's top strip, next to the Assistant.
struct ChannelsButton: View {
    @Environment(AppStore.self) private var store
    @State private var hovering = false

    var body: some View {
        Button { ChannelsPanel.toggle(store: store) } label: {
            Image(systemName: "number").font(.system(size: 13))
                .foregroundStyle(hovering ? Theme.fg : Theme.muted)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Channels" + ShortcutStore.shared.hint(.toggleChannels))
        .accessibilityLabel("Channels")
    }
}
