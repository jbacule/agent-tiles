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
        font = TerminalFontSize.font
        optionAsMetaKey = true
        applyTheme()
        // SwiftTerm always shows a legacy scroller and reserves its width; hide it (the wheel and trackpad
        // still scroll). The container pushes the reserved strip past its clipped right edge.
        subviews.compactMap { $0 as? NSScroller }.forEach { $0.isHidden = true }
        registerForFileDrops()   // TerminalFileDrop.swift
    }

    /// Width SwiftTerm keeps for its (hidden) scroller at the right of the grid.
    static let reservedScrollerWidth = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Exit

    /// Our own watch on the shell's exit. SwiftTerm cancels its exit monitor when the PTY reads EOF first
    /// and then never reports the exit, so a shell that quits (`exit`) left a zombie and an open pane.
    private var exitMonitor: DispatchSourceProcess?
    private var exitReported = false

    /// Call right after `startProcess`.
    func watchExit() {
        let pid = process.shellPid
        guard pid > 0, exitMonitor == nil else { return }
        let monitor = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        monitor.setEventHandler { [weak self] in self?.childExited(pid) }
        exitMonitor = monitor
        monitor.activate()
    }

    private func childExited(_ pid: pid_t) {
        exitMonitor?.cancel()
        exitMonitor = nil
        var status: Int32 = 0
        let reaped = waitpid(pid, &status, WNOHANG) == pid
        processTerminated(process, exitCode: reaped ? status : nil)
    }

    /// Reports the exit once, whether SwiftTerm or our monitor sees it first.
    override func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        guard !exitReported else { return }
        exitReported = true
        exitMonitor?.cancel()
        exitMonitor = nil
        super.processTerminated(source, exitCode: exitCode)
    }

    // MARK: Keys

    /// macOS-style line editing, as in Terminal and iTerm. SwiftTerm's `keyDown` can't be overridden, but it
    /// hands these keys to `interpretKeyEvents`. App shortcuts bound in the menu bar still win, since menu key
    /// equivalents run before `keyDown`.
    override func interpretKeyEvents(_ eventArray: [NSEvent]) {
        guard eventArray.count == 1, let event = eventArray.first else { return super.interpretKeyEvents(eventArray) }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        switch (event.keyCode, flags) {
        case (36, .shift), (76, .shift):
            // ⇧↩ inserts a newline: ESC+CR is what Claude Code reads as a soft newline, and zsh's line
            // editor inserts a literal newline for it.
            send([0x1B, 0x0D])
        case (123, .command):
            send([0x01])  // ⌘← start of line (^A)
        case (124, .command):
            send([0x05])  // ⌘→ end of line (^E)
        case (51, .command):
            send([0x15])  // ⌘⌫ delete the line (^U)
        default:
            super.interpretKeyEvents(eventArray)
        }
    }

    /// ⌘ keys SwiftTerm handles itself before `interpretKeyEvents` (⌦ goes straight out as a forward delete)
    /// or that the Edit menu would take (⌘Z). Keys bound to an app action are left to the menu.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, let binding = KeyBinding(event: event),
              ShortcutStore.shared.action(using: binding) == nil else { return super.performKeyEquivalent(with: event) }
        switch binding {
        case KeyBinding(key: KeyBinding.Special.forwardDelete.rawValue, command: true):
            send([0x0B])  // ⌘⌦ delete to end of line (^K)
        case .cmd("z"):
            send([0x1F])  // ⌘Z undo the last edit (^_)
        default:
            return super.performKeyEquivalent(with: event)
        }
        return true
    }

    /// Clears the screen and scrollback, then asks the program to redraw (^L), so a shell shows a fresh prompt
    /// at the top and Claude Code repaints its input box.
    func clearScreen() {
        feed(text: "\u{1B}[H\u{1B}[2J\u{1B}[3J")
        send([0x0C])
    }

    // MARK: Mouse reports

    /// Replies the terminal sends to the program (mouse reports, queries); typed keys don't pass through here.
    override func send(source: Terminal, data: ArraySlice<UInt8>) {
        super.send(source: source, data: Self.fixHoverReport(data, scrolledBack: source.buffer.yDisp, rows: source.rows))
    }

    /// SwiftTerm reports a hover with no button down (any-event tracking, as Claude Code uses) in SGR form as
    /// `ESC[<32;x;ym`, which means "left button released": Claude took the pointer passing by as a click.
    /// xterm sends `ESC[<35;x;yM` (motion, no button). The row is also off by the scrollback offset.
    /// A real drag is `…M` and a real release has no motion bit, so `motion + button 0 + m` is only a hover.
    static func fixHoverReport(_ data: ArraySlice<UInt8>, scrolledBack: Int, rows: Int) -> ArraySlice<UInt8> {
        guard data.count >= 9, data.last == UInt8(ascii: "m"),
              data.starts(with: [0x1B, UInt8(ascii: "["), UInt8(ascii: "<")]) else { return data }
        let body = String(decoding: data.dropFirst(3).dropLast(), as: UTF8.self)
        let parts = body.split(separator: ";", omittingEmptySubsequences: false).compactMap { Int($0) }
        guard parts.count == 3 else { return data }
        let (button, x, y) = (parts[0], parts[1], parts[2])
        guard button & 32 != 0, button & 3 == 0, button < 64 else { return data }
        let row = min(max(y - scrolledBack, 1), max(rows, 1))
        return ArraySlice(Array("\u{1B}[<\(button | 3);\(x);\(row)M".utf8))
    }

    // MARK: Output

    private var scrollDownFix = ScrollDownFix()

    override func dataReceived(slice: ArraySlice<UInt8>) {
        for piece in scrollDownFix.split(slice) {
            switch piece {
            case .bytes(let bytes):
                super.dataReceived(slice: bytes)
            case .resetMargins:
                let terminal = getTerminal()
                terminal.buffer.marginLeft = 0
                terminal.buffer.marginRight = terminal.cols - 1
            }
        }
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

    /// The theme of the profile this terminal belongs to; set by `PTYBackend`.
    var palette: ThemePalette = .midnight {
        didSet { if palette != oldValue { applyTheme() } }
    }

    /// SwiftTerm stores concrete colors, so resolve the theme for the current appearance.
    func applyTheme() {
        let dark = palette.isDarkOnly || effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        nativeBackgroundColor = Theme.pane.nsColor(in: palette, dark: dark)
        nativeForegroundColor = Theme.fg.nsColor(in: palette, dark: dark)
        caretColor = Theme.accent.nsColor(in: palette, dark: dark)
        selectedTextBackgroundColor = Theme.accent.opacity(0.3).nsColor(in: palette, dark: dark)
        needsDisplay = true
    }
}
