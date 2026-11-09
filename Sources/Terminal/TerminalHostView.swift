import AppKit
import SwiftUI

/// Hosts the registry terminal view for `terminalID`. SwiftUI owns only the container; the terminal view is
/// re-parented into whichever container currently shows it and is never destroyed by SwiftUI.
struct TerminalHostView: NSViewRepresentable {
    let terminalID: UUID
    /// The pane is the active one; it takes keyboard focus when this becomes true.
    let isActive: Bool

    func makeNSView(context: Context) -> TerminalContainerView {
        TerminalContainerView()
    }

    func updateNSView(_ container: TerminalContainerView, context: Context) {
        container.host(TerminalLayer.backend?.view(for: terminalID))
        container.setActive(isActive)
    }

    static func dismantleNSView(_ container: TerminalContainerView, coordinator: ()) {
        container.release()
    }
}

final class TerminalContainerView: NSView {
    private(set) weak var terminalView: AgentTerminalView?
    private var isActive = false
    /// Inset around the terminal grid, like the mockup's output padding.
    private let inset = NSSize(width: 6, height: 4)

    override var isFlipped: Bool { true }

    func host(_ view: AgentTerminalView?) {
        if let old = terminalView, old !== view, old.superview === self { old.removeFromSuperview() }
        terminalView = view
        guard let view else { return }
        if view.superview !== self {
            view.removeFromSuperview()
            addSubview(view)
        }
        layoutTerminal()
    }

    func setActive(_ active: Bool) {
        let became = active && !isActive
        isActive = active
        if became { focusSoon() }
    }

    /// Called when SwiftUI drops this container. Leave the terminal alone if another pane already took it.
    func release() {
        if let view = terminalView, view.superview === self { view.removeFromSuperview() }
        terminalView = nil
    }

    override func layout() {
        super.layout()
        layoutTerminal()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if isActive { focusSoon() }
    }

    private func layoutTerminal() {
        guard let view = terminalView, view.superview === self else { return }
        let frame = bounds.insetBy(dx: inset.width, dy: inset.height)
        if view.frame != frame, frame.width > 0, frame.height > 0 { view.frame = frame }
    }

    private func focusSoon() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isActive, let window = self.window,
                  let view = self.terminalView, view.superview === self,
                  window.firstResponder !== view else { return }
            window.makeFirstResponder(view)
        }
    }
}
