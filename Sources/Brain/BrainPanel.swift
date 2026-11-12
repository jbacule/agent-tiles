import AppKit
import SwiftUI

/// The Brain chat's window: one floating panel for the whole app. Opening it from any profile window, the menu
/// bar or the shortcut brings it to the desktop (Space) you're on, over full-screen windows too.
@MainActor
final class BrainPanel: NSPanel {
    private static var shared: BrainPanel?

    /// Shows the panel, or hides it when it's already in front. With `anchor` (a menu bar icon's screen frame)
    /// it drops down right under it.
    static func toggle(store: AppStore, below anchor: NSRect? = nil) {
        if let panel = shared, panel.isVisible, panel.isKeyWindow {
            panel.orderOut(nil)
        } else {
            show(store: store, below: anchor)
        }
    }

    static func show(store: AppStore, below anchor: NSRect? = nil) {
        let panel = shared ?? make(store: store)
        shared = panel
        NSApplication.shared.activate()
        if let anchor {
            panel.setFrameTopLeftPoint(NSPoint(x: anchor.midX - panel.frame.width / 2, y: anchor.minY - 6))
        }
        panel.fitOnScreen()
        panel.makeKeyAndOrderFront(nil)
        NotificationCenter.default.post(name: .agentTilesBrainFocusInput, object: nil)
    }

    private static func make(store: AppStore) -> BrainPanel {
        BrainChat.shared.store = store
        let panel = BrainPanel(contentRect: NSRect(x: 0, y: 0, width: 480, height: 640),
                               styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                               backing: .buffered, defer: false)
        panel.title = "Agent Tiles Assistant"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.minSize = NSSize(width: 360, height: 420)
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        let hosting = NSHostingView(rootView: BrainRoot().environment(store))
        hosting.sizingOptions = []   // The panel keeps its own size instead of growing to fit the content.
        panel.contentView = hosting
        if !panel.setFrameUsingName("BrainPanel") {
            let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
            if let visible = screen?.visibleFrame {
                panel.setFrameOrigin(NSPoint(x: visible.midX - 240, y: visible.midY - 320))
            }
        }
        panel.setFrameAutosaveName("BrainPanel")
        return panel
    }

    /// Keeps the panel inside the visible part of the screen under the mouse (the saved frame may be from
    /// another display, or taller than this one).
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

    /// Esc hides the panel.
    override func cancelOperation(_ sender: Any?) { orderOut(nil) }
}

extension Notification.Name {
    static let agentTilesBrainFocusInput = Notification.Name("agentTilesBrainFocusInput")
}

/// Applies the theme of the last-used profile, like the menu bar dropdown.
private struct BrainRoot: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        BrainChatView()
            .ignoresSafeArea(.container, edges: .top)   // The header shares the title bar band with the close button.
            .appTheme(store.lastProfileID.flatMap(store.profile)?.theme ?? .midnight)
    }
}

/// Opens the Brain chat. Lives in the sidebar's top strip, next to Settings.
struct BrainButton: View {
    @Environment(AppStore.self) private var store
    @State private var hovering = false

    var body: some View {
        Button { BrainPanel.toggle(store: store) } label: {
            Image(systemName: "brain").font(.system(size: 13))
                .foregroundStyle(hovering ? Theme.fg : Theme.muted)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Agent Tiles Assistant" + ShortcutStore.shared.hint(.toggleBrain))
        .accessibilityLabel("Agent Tiles Assistant")
    }
}
