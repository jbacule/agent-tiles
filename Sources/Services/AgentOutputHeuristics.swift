import Foundation

/// Fallback agent-state detection from PTY output, for terminals without hook events.
///
/// Output is buffered per terminal and processed at most every 250 ms. Patterns:
/// - permission prompt ("Do you want to proceed?", "Do you want to make this edit", numbered "1. Yes") → `.needsYou`
/// - "esc to interrupt" (Claude's working spinner) → `.working`; when it stops showing for a few seconds → `.done`
/// For these terminals it also keeps `terminal.lastActivity` at the last meaningful output line.
@MainActor
final class AgentOutputHeuristics {
    private weak var store: AppStore?
    private let hasHooks: (UUID) -> Bool

    private struct Buffer {
        var pending = ""        // ANSI-stripped text not yet processed
        var tail = ""           // last processed text, for context across chunk boundaries
        var scheduled = false
        var lastWorkingSignal: Date?
    }
    private var buffers: [UUID: Buffer] = [:]
    private let maxPending = 16_000
    private let tailLength = 2_000

    init(store: AppStore, hasHooks: @escaping (UUID) -> Bool) {
        self.store = store
        self.hasHooks = hasHooks
    }

    func ingest(_ id: UUID, _ text: String) {
        var b = buffers[id] ?? Buffer()
        b.pending += text
        if b.pending.count > maxPending { b.pending = String(b.pending.suffix(maxPending)) }
        let schedule = !b.scheduled
        b.scheduled = true
        buffers[id] = b
        if schedule {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                MainActor.assumeIsolated { self?.process(id) }
            }
        }
    }

    /// Called once a second: drop buffers of closed terminals; mark heuristic-only turns done.
    func tick() {
        guard let store else { return }
        buffers = buffers.filter { store.terminals[$0.key] != nil }
        for (id, b) in buffers {
            guard let t = store.terminals[id], t.state == .working, !hasHooks(id),
                  let last = b.lastWorkingSignal, Date().timeIntervalSince(last) > 4 else { continue }
            buffers[id]?.lastWorkingSignal = nil
            store.update(id, state: .done)
        }
    }

    private func process(_ id: UUID) {
        guard var b = buffers[id] else { return }
        b.scheduled = false
        let raw = b.pending
        b.pending = ""
        guard let store, let t = store.terminals[id], !raw.isEmpty else { buffers[id] = b; return }

        let text = Self.stripANSI(raw)
        let window = b.tail + text
        b.tail = String(window.suffix(tailLength))

        // `claude` typed into a plain shell: Claude's input-box hints show it is running.
        if t.state == .shell, Self.looksLikeClaude(window) {
            AgentMonitoring.promoteShell(t)
        }

        let isAgent = t.isAgent
        if !hasHooks(id) {
            let working = text.localizedCaseInsensitiveContains("esc to interrupt")
            if working { b.lastWorkingSignal = .now }
            if isAgent, let prompt = Self.permissionPrompt(newText: text, context: window) {
                store.update(id, state: .needsYou, permission: prompt)
            } else if working, t.state != .working {
                store.update(id, state: .working)
            }
        }
        buffers[id] = b

        // With hooks, activity comes from hook events. Scraped output would overwrite it with whatever Claude
        // redrew last, usually the status line (mangled by cursor moves).
        if t.isAgent, !hasHooks(id), let line = Self.lastMeaningfulLine(text) {
            AgentMonitoring.setActivity(t, line)
        }
    }

    // MARK: Text helpers

    /// Markers of Claude Code's interactive UI (input-box hints and startup banner).
    static func looksLikeClaude(_ text: String) -> Bool {
        ["? for shortcuts", "shift+tab to cycle", "esc to interrupt", "Claude Code v"].contains {
            text.localizedCaseInsensitiveContains($0)
        }
    }

    private static let cursorForward = try! NSRegularExpression(pattern: "\u{1B}\\[[0-9]*C")
    private static let ansi = try! NSRegularExpression(pattern:
        "\u{1B}\\][^\u{07}\u{1B}]*(?:\u{07}|\u{1B}\\\\)" +   // OSC
        "|\u{1B}[P^_][^\u{1B}]*\u{1B}\\\\" +                 // DCS / PM / APC
        "|\u{1B}\\[[0-?]*[ -/]*[@-~]" +                       // CSI
        "|\u{1B}[()*+][0-9A-Za-z]" +                          // charset
        "|\u{1B}[@-Z\\\\-_=>78]" +                            // other ESC
        "|[\u{00}-\u{08}\u{0B}\u{0C}\u{0E}-\u{1A}\u{1C}-\u{1F}\u{7F}]")

    static func stripANSI(_ s: String) -> String {
        let ns = NSMutableString(string: s)
        cursorForward.replaceMatches(in: ns, range: NSRange(location: 0, length: ns.length), withTemplate: " ")
        ansi.replaceMatches(in: ns, range: NSRange(location: 0, length: ns.length), withTemplate: "")
        return ns as String
    }

    private static let promptPhrases = ["Do you want to proceed?", "Do you want to make this edit",
                                        "Do you want to create", "Do you want to allow"]
    private static let questionMarkers = ["Submit answers", "Type something", "Tab/Arrow keys to navigate"]
    private static let toolHeaders:[(String, String)] = [
        ("Bash command", "Bash"), ("Edit file", "Edit"), ("Create file", "Write"), ("Write file", "Write"),
        ("Fetch", "WebFetch"), ("Read file", "Read"), ("Tool use", "Tool"),
    ]

    /// Detects a permission prompt in the new text; builds a summary like `Bash(git push)` from the surrounding context.
    static func permissionPrompt(newText: String, context: String) -> PermissionRequest? {
        let hasQuestion = promptPhrases.contains { newText.contains($0) }
        let hasChoices = newText.range(of: #"(❯|>)?\s*1\.\s*Yes"#, options: .regularExpression) != nil
            && newText.range(of: #"\b2\.\s"#, options: .regularExpression) != nil
        guard hasQuestion || hasChoices else { return nil }
        // Claude's AskUserQuestion UI also lists "1. …" choices, but it is answered in the terminal.
        if !hasQuestion, questionMarkers.contains(where: { context.localizedCaseInsensitiveContains($0) }) {
            return PermissionRequest(summary: "Claude has questions for you", message: nil, questions: [])
        }

        let lines = lines(of: context)
        let questionIndex = lines.lastIndex { l in promptPhrases.contains { l.contains($0) } }
        var summary: String?
        let searchEnd = questionIndex ?? lines.count
        if let headerIndex = lines[..<searchEnd].lastIndex(where: { l in toolHeaders.contains { l.hasPrefix($0.0) } }) {
            let tool = toolHeaders.first { lines[headerIndex].hasPrefix($0.0) }!.1
            if let arg = lines[(headerIndex + 1)..<searchEnd].first(where: { !$0.isEmpty }) {
                summary = "\(tool)(\(arg.count > 160 ? String(arg.prefix(159)) + "…" : arg))"
            } else {
                summary = tool
            }
        }
        let question = questionIndex.map { lines[$0] }
        return PermissionRequest(summary: summary ?? question ?? "Permission prompt", message: question)
    }

    private static let boxOnly = CharacterSet(charactersIn: "─│┃┄┅┆┇┈┉┊┋╭╮╯╰┌┐└┘├┤┬┴┼═║╔╗╚╝╠╣╦╩╬▔▁▏▕·•… \t")
    private static let decoration = CharacterSet(charactersIn: "│┃╭╮╯╰┌┐└┘─⏺●✻✶✳✢✽·*⎿ \t")

    /// Trimmed lines with box-drawing borders and status glyphs removed.
    static func lines(of text: String) -> [String] {
        text.components(separatedBy: CharacterSet(charactersIn: "\r\n")).map {
            $0.trimmingCharacters(in: decoration)
        }
    }

    /// Last non-empty, meaningful line (skips box-drawing-only lines and Claude's chrome).
    static func lastMeaningfulLine(_ text: String) -> String? {
        let skip = ["esc to interrupt", "? for shortcuts", "shift+tab", "ctrl+", "auto-accept", "bypass permissions"]
        for raw in lines(of: text).reversed() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.count >= 2,
                  !line.unicodeScalars.allSatisfy(boxOnly.contains),
                  !line.hasPrefix(">"), !line.hasPrefix("❯"),
                  !skip.contains(where: { line.localizedCaseInsensitiveContains($0) }),
                  line.rangeOfCharacter(from: .alphanumerics) != nil
            else { continue }
            return line.count > 120 ? String(line.prefix(119)) + "…" : line
        }
        return nil
    }
}
