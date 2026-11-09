import AppKit
import SwiftTerm

/// Makes the scroll wheel work in full-screen terminal apps (Claude Code, vim, less, …).
///
/// SwiftTerm 1.11's `scrollWheel` only scrolls its own scrollback, and it can't be overridden from outside
/// the package. On the alternate screen there is no scrollback, so the wheel did nothing. Like Terminal.app
/// and iTerm, this:
/// - sends wheel events as mouse buttons 4/5 when the program enabled mouse reporting;
/// - otherwise, on the alternate screen, sends ↑/↓ arrow keys ("alternate scroll");
/// - otherwise lets SwiftTerm scroll the scrollback as before, and flashes the pane's `OverlayScroller`.
@MainActor
final class TerminalScrollMonitor {
    private var monitor: Any?
    /// Trackpads send many small precise deltas; accumulate them into whole lines.
    private var accumulated: [ObjectIdentifier: CGFloat] = [:]

    func start() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            return MainActor.assumeIsolated { self.handle(event) ? nil : event }
        }
    }

    /// Returns true when the event was consumed.
    private func handle(_ event: NSEvent) -> Bool {
        guard let view = Self.terminalView(under: event) else { return false }
        let terminal = view.getTerminal()
        let reportsMouse = view.allowMouseReporting && terminal.mouseMode != .off
        guard reportsMouse || terminal.isCurrentBufferAlternate else {
            // SwiftTerm scrolls the scrollback; show the overlay scrollbar once it has moved.
            DispatchQueue.main.async { (view.superview as? TerminalContainerView)?.scroller.flash() }
            return false
        }

        let lines = wholeLines(for: event, view: view)
        guard lines != 0 else { return true }

        if reportsMouse {
            let (col, row) = Self.cell(for: event, in: view, terminal: terminal)
            let flags = event.modifierFlags
            let button = lines > 0 ? 4 : 5   // 4 = wheel up, 5 = wheel down
            let encoded = terminal.encodeButton(button: button, release: false,
                                                shift: flags.contains(.shift),
                                                meta: flags.contains(.option),
                                                control: flags.contains(.control))
            for _ in 0..<abs(lines) { terminal.sendEvent(buttonFlags: encoded, x: col, y: row) }
        } else {
            let up = terminal.applicationCursor ? EscapeSequences.moveUpApp : EscapeSequences.moveUpNormal
            let down = terminal.applicationCursor ? EscapeSequences.moveDownApp : EscapeSequences.moveDownNormal
            let bytes = lines > 0 ? up : down
            for _ in 0..<abs(lines) { view.send(data: bytes[...]) }
        }
        return true
    }

    /// Positive = up. Precise (trackpad) deltas are in points; ~16pt per line, at most 10 lines per event.
    private func wholeLines(for event: NSEvent, view: NSView) -> Int {
        let key = ObjectIdentifier(view)
        if !event.hasPreciseScrollingDeltas {
            let d = event.scrollingDeltaY
            return d == 0 ? 0 : (d > 0 ? max(1, Int(d.rounded())) : min(-1, Int(d.rounded())))
        }
        if event.phase == .began { accumulated[key] = 0 }
        var total = (accumulated[key] ?? 0) + event.scrollingDeltaY
        let lines = Int(total / 16)
        total -= CGFloat(lines) * 16
        accumulated[key] = total
        return max(-10, min(10, lines))
    }

    private static func terminalView(under event: NSEvent) -> AgentTerminalView? {
        guard let window = event.window, let content = window.contentView else { return nil }
        var view = content.hitTest(content.convert(event.locationInWindow, from: nil))
        while let v = view {
            if let t = v as? AgentTerminalView { return t }
            view = v.superview
        }
        return nil
    }

    /// 0-based column/row under the pointer.
    private static func cell(for event: NSEvent, in view: NSView, terminal: Terminal) -> (Int, Int) {
        let p = view.convert(event.locationInWindow, from: nil)
        let w = max(1, view.bounds.width), h = max(1, view.bounds.height)
        let col = Int(p.x / (w / CGFloat(max(1, terminal.cols))))
        let yFromTop = view.isFlipped ? p.y : h - p.y
        let row = Int(yFromTop / (h / CGFloat(max(1, terminal.rows))))
        return (min(max(0, col), terminal.cols - 1), min(max(0, row), terminal.rows - 1))
    }
}
