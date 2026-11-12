import SwiftUI
import AppKit

extension View {
    /// Shows `content` in a themed card beside this view's window while the pointer is over this view or the
    /// card, like a submenu. The card never takes focus, so it can open from inside another panel (the menu bar
    /// dropdown) without closing it. `isOpen` reports whether the card is showing, for the row's highlight.
    func hoverSubmenu<Content: View>(isOpen: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) -> some View {
        background(SubmenuAnchor(isOpen: isOpen, content: { AnyView(PopupCard(content: content)) }))
    }
}

private struct SubmenuAnchor: NSViewRepresentable {
    @Binding var isOpen: Bool
    var content: () -> AnyView

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> HoverTrackingView {
        let view = HoverTrackingView()
        let c = context.coordinator
        c.anchor = view
        view.onHover = { [weak c] in c?.anchorHovered = $0 }
        return view
    }

    func updateNSView(_ view: HoverTrackingView, context: Context) {
        let c = context.coordinator
        c.setOpen = { open in if isOpen != open { isOpen = open } }
        // The panel hosts its own view tree, outside this window's environment; carry the theme over.
        let palette = context.environment.themePalette
        let scheme = context.environment.colorScheme
        c.makeContent = { AnyView(content().environment(\.themePalette, palette).environment(\.colorScheme, scheme)) }
        c.refresh()
    }

    static func dismantleNSView(_ view: HoverTrackingView, coordinator: Coordinator) { coordinator.close() }

    @MainActor
    final class Coordinator {
        weak var anchor: NSView?
        var setOpen: (Bool) -> Void = { _ in }
        var makeContent: () -> AnyView = { AnyView(EmptyView()) }
        var anchorHovered = false { didSet { schedule() } }
        private var panelHovered = false { didSet { schedule() } }
        private var panel: SubmenuPanel?
        private var pending: DispatchWorkItem?
        private var observers: [NSObjectProtocol] = []

        /// Opens after a short pause so sweeping the pointer past doesn't flash it, and closes after one so
        /// the pointer can cross the gap into the card.
        private func schedule() {
            pending?.cancel()
            let wanted = anchorHovered || panelHovered
            guard wanted != (panel != nil) else { return }
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { wanted ? self?.show() : self?.close() }
            }
            pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + (wanted ? 0.12 : 0.2), execute: work)
        }

        func refresh() {
            guard let panel else { return }
            panel.host.rootView = makeContent()
            position(panel)
        }

        private func show() {
            guard panel == nil, let window = anchor?.window, window.isVisible else { return }
            let panel = SubmenuPanel(root: makeContent())
            panel.container.onHover = { [weak self] in self?.panelHovered = $0 }
            self.panel = panel
            position(panel)
            window.addChildWindow(panel, ordered: .above)
            panel.orderFront(nil)
            observers.append(NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.close() }
                })
            setOpen(true)
        }

        /// Beside the anchor's window (right if there is room, else left), top-aligned with the anchor.
        private func position(_ panel: SubmenuPanel) {
            guard let anchor, let window = anchor.window else { return }
            let size = panel.host.fittingSize
            let row = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
            let inset = PopupCard<EmptyView>.shadowInset
            let gap: CGFloat = 2
            var x = window.frame.maxX + gap - inset
            var y = row.maxY + inset + 4 - size.height   // Card top level with the row's top.
            if let screen = (window.screen ?? NSScreen.main)?.visibleFrame {
                if x + size.width - inset > screen.maxX { x = window.frame.minX - gap + inset - size.width }
                y = min(max(y, screen.minY - inset), screen.maxY + inset - size.height)
            }
            panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        }

        func close() {
            pending?.cancel()
            pending = nil
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            panelHovered = false
            anchorHovered = false
            guard let panel else { return }
            self.panel = nil
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            setOpen(false)
        }
    }
}

/// Reports the pointer entering and leaving, whether or not its window is key. Clicks pass through.
final class HoverTrackingView: NSView {
    var onHover: (Bool) -> Void = { _ in }
    var passesClicks = true

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { onHover(true) }
    override func mouseExited(with event: NSEvent) { onHover(false) }
    override func hitTest(_ point: NSPoint) -> NSView? { passesClicks ? nil : super.hitTest(point) }
}

/// A borderless panel that never becomes key, so the window it opens from keeps focus.
private final class SubmenuPanel: NSPanel {
    let host: NSHostingView<AnyView>
    let container = HoverTrackingView()

    init(root: AnyView) {
        host = NSHostingView(rootView: root)
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false   // The card draws its own.
        level = .popUpMenu
        isReleasedWhenClosed = false
        container.passesClicks = false
        host.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            host.topAnchor.constraint(equalTo: container.topAnchor),
            host.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        contentView = container
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
