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

    /// SwiftUI reuses containers by position, not by terminal: when a session opens or the layout is
    /// rearranged, a container can be handed a different terminal while another container takes over its old
    /// one, and SwiftUI briefly keeps old containers alive beside new ones. So a container never decides alone
    /// who holds a terminal view: every change re-places the affected views among all containers that want
    /// them, preferring one that is actually on screen (in a visible window, not hidden, with a size), then
    /// the newest. A container that wants a view but lacks it claims it again on layout, so a pane can't stay
    /// blank because a stale container (a closed window, a pane SwiftUI is still tearing down) held on to it.
    private static var nextGeneration = 0
    private let generation: Int
    private static let all = NSHashTable<TerminalContainerView>.weakObjects()

    override init(frame frameRect: NSRect) {
        Self.nextGeneration += 1
        generation = Self.nextGeneration
        super.init(frame: frameRect)
        // The terminal view extends past the right edge to hide SwiftTerm's reserved scroller strip.
        clipsToBounds = true
        addSubview(scroller)
        Self.all.add(self)
        Self.observeWindowsOnce()
    }

    /// Thin scrollbar shown while the scrollback is scrolled (see `TerminalScrollMonitor`).
    let scroller = OverlayScroller()

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    func host(_ view: AgentTerminalView?) {
        let old = terminalView
        guard old !== view else {
            if let view { Self.place(view) }
            return
        }
        terminalView = view
        if let old {
            if old.superview === self { old.removeFromSuperview() }
            if scroller.terminal === old { scroller.terminal = nil }
            // Another pane may show the old terminal now; hand it over.
            Self.place(old)
        }
        if let view { Self.place(view) }
    }

    /// How likely the user sees this container: in a visible window, not hidden, laid out with a size.
    private var visibility: Int {
        guard let window else { return 0 }
        var score = 1
        if window.isVisible { score += 4 }
        if !isHiddenOrHasHiddenAncestor { score += 2 }
        if bounds.width > 0, bounds.height > 0 { score += 1 }
        return score
    }

    /// Puts `view` in the best container that wants it: the most visible, then the newest.
    private static func place(_ view: AgentTerminalView) {
        let wanting = all.allObjects.filter { $0.terminalView === view }
        guard let best = wanting.max(by: { a, b in
            let av = a.visibility, bv = b.visibility
            return av != bv ? av < bv : a.generation < b.generation
        }) else { return }
        for other in wanting where other !== best && other.scroller.terminal === view { other.scroller.terminal = nil }
        best.attach(view)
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

    func setActive(_ active: Bool) {
        let became = active && !isActive
        isActive = active
        if became { focusSoon() }
    }

    /// Called when SwiftUI drops this container. Hands the terminal to the pane that still shows it, if any.
    func release() {
        let view = terminalView
        terminalView = nil
        scroller.terminal = nil
        Self.all.remove(self)
        if let view {
            if view.superview === self { view.removeFromSuperview() }
            Self.place(view)
        }
    }

    override func layout() {
        super.layout()
        reclaimIfNeeded()
        layoutTerminal()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let wasEmpty = bounds.width <= 0 || bounds.height <= 0
        super.setFrameSize(newSize)
        // Getting a size makes this container a better holder than one that has none.
        if wasEmpty, newSize.width > 0, newSize.height > 0 { reclaimIfNeeded() }
        layoutTerminal()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        reclaimIfNeeded()
    }

    override func viewDidHide() {
        super.viewDidHide()
        if let view = terminalView, view.superview === self { Self.place(view) }
    }

    /// This container shows a terminal it doesn't hold: re-place it, which hands it here if this is now the
    /// best holder.
    private func reclaimIfNeeded() {
        guard let view = terminalView, view.superview !== self else { return }
        Self.place(view)
    }

    /// Re-place every shown terminal. Run after windows open, close or change visibility, since a closed
    /// window can keep its containers (and so a terminal) alive without telling them.
    private static func placeAll() {
        var seen = Set<ObjectIdentifier>()
        for container in all.allObjects {
            guard let view = container.terminalView, seen.insert(ObjectIdentifier(view)).inserted else { continue }
            place(view)
        }
    }

    private static var observingWindows = false

    private static func observeWindowsOnce() {
        guard !observingWindows else { return }
        observingWindows = true
        let names: [Notification.Name] = [NSWindow.willCloseNotification, NSWindow.didBecomeKeyNotification,
                                          NSWindow.didChangeOcclusionStateNotification,
                                          NSWindow.didDeminiaturizeNotification]
        for name in names {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                // After the window has finished closing or showing.
                DispatchQueue.main.async { MainActor.assumeIsolated { placeAll() } }
            }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Entering or leaving a window changes which container should hold the terminal.
        if let view = terminalView { Self.place(view) }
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
