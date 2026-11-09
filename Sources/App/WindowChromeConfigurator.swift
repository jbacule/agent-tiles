import SwiftUI
import AppKit

/// Makes the window's top row one 38pt band shared by the traffic lights, the sidebar toggle, the tab bar
/// and the agents header.
///
/// The title bar is hidden and content runs under it (`.ignoresSafeArea` in `WindowRoot`). An empty
/// compact toolbar sets the title-bar height to ~38pt, which vertically centers the traffic lights in that
/// band; the toolbar has no items, so clicks fall through to the tab bar underneath.
struct WindowChromeConfigurator: NSViewRepresentable {
    /// Main windows move only from areas with `WindowDragGesture`; Settings can move from anywhere empty.
    var isMovable = false

    func makeNSView(context: Context) -> NSView {
        let view = ChromeView()
        view.isMovable = isMovable
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class ChromeView: NSView {
        var isMovable = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            configure()
            // The Settings scene sets up its own title bar after the view lands in the window; apply again.
            DispatchQueue.main.async { [weak self] in self?.configure() }
        }

        private func configure() {
            guard let window else { return }
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask.insert(.fullSizeContentView)
            if window.toolbar == nil {
                let toolbar = NSToolbar(identifier: "AgentTilesChrome")
                toolbar.allowsUserCustomization = false
                window.toolbar = toolbar
            }
            window.toolbarStyle = .unifiedCompact
            window.titlebarSeparatorStyle = .none
            // Otherwise any press in the title-bar band (the tab bar) moves the window, which hijacks
            // tab drags. The window is moved only from the empty areas that use `WindowDragGesture`.
            window.isMovable = isMovable
        }
    }
}
