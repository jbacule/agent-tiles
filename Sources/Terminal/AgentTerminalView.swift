import AppKit
import SwiftUI
import SwiftTerm

/// A SwiftTerm terminal view bound to one `TerminalSession`. Lives in `PTYBackend`'s registry for as long as
/// the process runs, so scrollback survives while no pane shows it; panes re-host this same view.
final class AgentTerminalView: LocalProcessTerminalView {
    let terminalID: UUID
    /// Every PTY output chunk, decoded as UTF-8.
    var onOutput: (@MainActor (UUID, String) -> Void)?
    /// The view became first responder (e.g. the user clicked it).
    var onFocus: (@MainActor (UUID) -> Void)?

    /// Bytes of a UTF-8 sequence split across two chunks.
    private var carry: [UInt8] = []

    init(terminalID: UUID) {
        self.terminalID = terminalID
        // A reasonable size before the view is hosted in a pane (background start).
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 480))
        font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        optionAsMetaKey = true
        applyTheme()
        // SwiftTerm always shows a legacy scroller and reserves its width; hide it (the wheel and trackpad
        // still scroll). The container pushes the reserved strip past its clipped right edge.
        subviews.compactMap { $0 as? NSScroller }.forEach { $0.isHidden = true }
    }

    /// Width SwiftTerm keeps for its (hidden) scroller at the right of the grid.
    static let reservedScrollerWidth = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Output

    override func dataReceived(slice: ArraySlice<UInt8>) {
        super.dataReceived(slice: slice)
        let text = decode(slice)
        guard !text.isEmpty else { return }
        let id = terminalID
        MainActor.assumeIsolated { onOutput?(id, text) }
    }

    private func decode(_ slice: ArraySlice<UInt8>) -> String {
        var bytes = carry
        bytes.append(contentsOf: slice)
        carry = []
        // Keep an incomplete trailing UTF-8 sequence for the next chunk.
        var i = bytes.count - 1
        var continuation = 0
        while i >= 0, continuation < 4 {
            let b = bytes[i]
            if b & 0xC0 == 0x80 { i -= 1; continuation += 1; continue }
            if b >= 0xC0 {
                let need = b >= 0xF0 ? 4 : b >= 0xE0 ? 3 : 2
                if bytes.count - i < need {
                    carry = Array(bytes[i...])
                    bytes.removeSubrange(i...)
                }
            }
            break
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    // MARK: Focus

    /// Only the focused pane shows a cursor; SwiftTerm would draw a hollow box in every other pane.
    private var caretFocused = false

    /// SwiftTerm's caret is an internal `CaretView` that it adds and removes as the cursor moves.
    private static func isCaret(_ view: NSView) -> Bool { String(describing: type(of: view)) == "CaretView" }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        if Self.isCaret(subview) { subview.isHidden = !caretFocused }
    }

    override var hasFocus: Bool {
        get { super.hasFocus }
        set {
            super.hasFocus = newValue
            caretFocused = newValue
            subviews.filter(Self.isCaret).forEach { $0.isHidden = !newValue }
            guard newValue else { return }
            let id = terminalID
            MainActor.assumeIsolated { onFocus?(id) }
        }
    }

    // MARK: Appearance

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme()
    }

    func applyTheme() {
        nativeBackgroundColor = resolved(Theme.pane)
        nativeForegroundColor = resolved(Theme.fg)
        caretColor = resolved(Theme.accent)
        selectedTextBackgroundColor = resolved(Theme.accent).withAlphaComponent(0.3)
        needsDisplay = true
    }

    /// Theme colors are dynamic; SwiftTerm stores concrete colors, so resolve for the current appearance.
    private func resolved(_ color: SwiftUI.Color) -> NSColor {
        let dynamic = NSColor(color)
        var out = dynamic
        effectiveAppearance.performAsCurrentDrawingAppearance {
            out = dynamic.usingColorSpace(.sRGB) ?? dynamic
        }
        return out
    }
}
