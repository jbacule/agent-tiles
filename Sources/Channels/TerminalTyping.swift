import AppKit

/// Notices you typing into a terminal, so channel messages aren't typed into the middle of your unsent line
/// (`ChannelHub` holds them until `hasDraft` is false). A terminal has a draft from your first key until you
/// press Return (send), ⌃C or ⌃U (clear), or stop typing for two minutes. It can't see the line itself, so
/// clearing it with Delete counts once the two minutes pass.
@MainActor
final class TerminalTyping {
    static let shared = TerminalTyping()

    /// Terminal id → when you last typed into its unsent line.
    private var drafts: [UUID: Date] = [:]
    private var monitor: Any?
    static let staleAfter: TimeInterval = 120

    static func install() {
        guard shared.monitor == nil else { return }
        shared.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { shared.keyDown(event) }
            return event
        }
    }

    func hasDraft(_ terminalID: UUID) -> Bool {
        guard let date = drafts[terminalID] else { return false }
        if Date.now.timeIntervalSince(date) > Self.staleAfter {
            drafts[terminalID] = nil
            return false
        }
        return true
    }

    private func keyDown(_ event: NSEvent) {
        guard let terminal = Self.terminal(for: event) else { return }
        let id = terminal.terminalID
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        // Return sends the line (Shift- and Option-Return add a line to it).
        if event.keyCode == 36 || event.keyCode == 76, !mods.contains(.shift), !mods.contains(.option) {
            drafts[id] = nil
            return
        }
        if mods.contains(.control), key == "c" || key == "u" {
            drafts[id] = nil
            return
        }
        // ⌘V pastes into the line; other ⌘ shortcuts are the app's.
        if mods.contains(.command), key != "v" { return }
        // Arrows, Escape and function keys don't add text.
        if event.specialKey != nil, event.specialKey != .delete, event.specialKey != .tab { return }
        if event.keyCode == 53 { return }
        drafts[id] = .now
    }

    /// The terminal view the key goes to, if the focused view is one.
    private static func terminal(for event: NSEvent) -> AgentTerminalView? {
        var responder = event.window?.firstResponder
        while let r = responder {
            if let view = r as? AgentTerminalView { return view }
            responder = r.nextResponder
        }
        return nil
    }
}
