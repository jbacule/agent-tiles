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
        let view = TerminalLayer.backend?.view(for: terminalID)
        view?.palette = context.environment.themePalette
        container.host(view)
        container.setActive(isActive)
    }

    static func dismantleNSView(_ container: TerminalContainerView, coordinator: ()) {
        container.release()
    }
}

final class TerminalContainerView: NSView {
    private(set) weak var terminalView: AgentTerminalView?
    private var terminalID: UUID?
    private var isActive = false
    /// Inset around the terminal grid, like the mockup's output padding.
    private let inset = NSSize(width: 6, height: 4)

    /// Containers created later win. When a split collapses, SwiftUI briefly keeps the old pane's container
    /// alive beside the new one; without this, the old one could take the terminal back and then drop it
    /// when it is torn down, leaving the remaining pane blank.
    private static var nextGeneration = 0
    private let generation: Int
    private static var live: [UUID: [Weak]] = [:]
    private struct Weak { weak var container: TerminalContainerView? }

    override init(frame frameRect: NSRect) {
        Self.nextGeneration += 1
        generation = Self.nextGeneration
        super.init(frame: frameRect)
        // The terminal view extends past the right edge to hide SwiftTerm's reserved scroller strip.
        clipsToBounds = true
        addSubview(scroller)
    }

    /// Thin scrollbar shown while the scrollback is scrolled (see `TerminalScrollMonitor`).
    let scroller = OverlayScroller()

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    func host(_ view: AgentTerminalView?) {
        if let id = view?.terminalID, id != terminalID {
            if let old = terminalID { Self.unregister(self, from: old) }
            terminalID = id
            Self.live[id, default: []].append(Weak(container: self))
        }
        if let old = terminalView, old !== view, old.superview === self { old.removeFromSuperview() }
        terminalView = view
        guard let view else { return }
        // Only the newest live container for this terminal may hold it.
        guard Self.newest(for: view.terminalID) === self else { return }
        attach(view)
    }

    private func attach(_ view: AgentTerminalView) {
        if view.superview !== self {
            view.removeFromSuperview()
            addSubview(view, positioned: .below, relativeTo: scroller)
        }
        scroller.terminal = view
        layoutTerminal()
        view.needsDisplay = true
    }

    private static func newest(for id: UUID) -> TerminalContainerView? {
        live[id] = live[id]?.filter { $0.container != nil }
        return live[id]?.compactMap(\.container).max { $0.generation < $1.generation }
    }

    private static func unregister(_ container: TerminalContainerView, from id: UUID) {
        live[id] = live[id]?.filter { $0.container != nil && $0.container !== container }
    }

    func setActive(_ active: Bool) {
        let became = active && !isActive
        isActive = active
        if became { focusSoon() }
    }

    /// Called when SwiftUI drops this container. Leave the terminal alone if another pane already took it.
    func release() {
        let view = terminalView
        if let id = terminalID { Self.unregister(self, from: id) }
        if let view, view.superview === self { view.removeFromSuperview() }
        terminalView = nil
        scroller.terminal = nil
        terminalID = nil
        // Hand the terminal to the pane that still shows it, if any.
        if let view, let next = Self.newest(for: view.terminalID), next.terminalView === view {
            next.attach(view)
        }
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
        var frame = bounds.insetBy(dx: inset.width, dy: inset.height)
        // The grid ends `inset` from the right edge; the reserved scroller strip lies beyond it, clipped.
        frame.size.width += AgentTerminalView.reservedScrollerWidth
        if view.frame != frame, frame.width > 0, frame.height > 0 { view.frame = frame }
        scroller.frame = NSRect(x: bounds.maxX - OverlayScroller.width, y: inset.height,
                                width: OverlayScroller.width, height: max(bounds.height - inset.height * 2, 0))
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
