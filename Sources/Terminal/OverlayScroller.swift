import AppKit

/// Thin macOS-style overlay scrollbar for a terminal's scrollback. Hidden until the user scrolls, then fades
/// out after a moment. The knob can be dragged while it shows. Replaces SwiftTerm's always-on legacy scroller.
final class OverlayScroller: NSView {
    weak var terminal: AgentTerminalView?

    private let knob = CALayer()
    private var hideWork: DispatchWorkItem?
    private var dragOffset: CGFloat?

    static let width: CGFloat = 10
    private static let knobWidth: CGFloat = 6
    private static let minKnobHeight: CGFloat = 24
    private static let padding: CGFloat = 2

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        alphaValue = 0
        knob.cornerRadius = Self.knobWidth / 2
        layer?.addSublayer(knob)
        updateKnobColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    /// Only catches the mouse while visible, so it never blocks text selection at the edge.
    override func hitTest(_ point: NSPoint) -> NSView? {
        alphaValue > 0.05 ? super.hitTest(point) : nil
    }

    /// Show at the current scroll position, then fade out after a pause.
    func flash() {
        guard let terminal, terminal.canScroll else { return fade(to: 0) }
        updateKnob()
        fade(to: 1)
        scheduleHide()
    }

    override func layout() {
        super.layout()
        updateKnob()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateKnobColor()
    }

    // MARK: Dragging the knob

    override func mouseDown(with event: NSEvent) {
        hideWork?.cancel()
        let y = convert(event.locationInWindow, from: nil).y
        // Grab the knob where it was pressed; a press on the track centers the knob there.
        dragOffset = knob.frame.contains(CGPoint(x: knob.frame.midX, y: y)) ? y - knob.frame.minY : knob.frame.height / 2
        drag(to: y)
    }

    override func mouseDragged(with event: NSEvent) {
        drag(to: convert(event.locationInWindow, from: nil).y)
    }

    override func mouseUp(with event: NSEvent) {
        dragOffset = nil
        scheduleHide()
    }

    private func drag(to y: CGFloat) {
        guard let terminal, let dragOffset else { return }
        let (track, knobHeight) = metrics(terminal)
        let travel = track - knobHeight
        guard travel > 0 else { return }
        let position = min(max((y - dragOffset - Self.padding) / travel, 0), 1)
        terminal.scroll(toPosition: Double(position))
        updateKnob()
    }

    // MARK: Drawing

    private func metrics(_ terminal: AgentTerminalView) -> (track: CGFloat, knob: CGFloat) {
        let track = max(bounds.height - Self.padding * 2, 0)
        let knob = min(track, max(Self.minKnobHeight, track * terminal.scrollThumbsize))
        return (track, knob)
    }

    private func updateKnob() {
        guard let terminal else { return }
        let (track, knobHeight) = metrics(terminal)
        let y = Self.padding + (track - knobHeight) * CGFloat(terminal.scrollPosition)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        knob.frame = CGRect(x: bounds.width - Self.knobWidth - Self.padding, y: y,
                            width: Self.knobWidth, height: knobHeight)
        CATransaction.commit()
    }

    private func updateKnobColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            knob.backgroundColor = NSColor.labelColor.withAlphaComponent(0.4).cgColor
        }
    }

    private func scheduleHide() {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.dragOffset == nil else { return }
            self.fade(to: 0)
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    private func fade(to alpha: CGFloat) {
        guard alphaValue != alpha else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = alpha > 0 ? 0.1 : 0.3
            animator().alphaValue = alpha
        }
    }
}
