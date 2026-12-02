import Foundation

/// Types a message into a Claude terminal, as the chat and the phone send it: the files' paths first (as a drop
/// on the terminal would type them, so Claude attaches pictures), then the text as a paste, then Return on its own
/// (Return inside the same burst is taken as a new line). While Claude works, Claude Code queues it and Claude
/// reads it at its next step.
@MainActor
enum TerminalPrompt {
    static func send(_ raw: String, files: [URL] = [], to terminalID: UUID) {
        guard let backend = TerminalLayer.backend else { return }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\r", with: "")
        guard !text.isEmpty || !files.isEmpty else { return }
        func typeText() {
            if !text.isEmpty { backend.paste(text, to: terminalID) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { backend.send("\r", to: terminalID) }
        }
        if files.isEmpty {
            typeText()
        } else {
            backend.paste(files.map { TerminalFileDrop.escape($0.path) }.joined(separator: " ") + " ", to: terminalID)
            // Claude turns each image path into an attachment as it arrives; give it a moment.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { typeText() }
        }
    }
}

/// Messages held until Claude's current turn ends ("Send after This Turn" in the chat and on the phone), per
/// terminal. When a turn ends the oldest one is sent, starting the next turn; the rest wait for that one to end.
@MainActor
@Observable
final class PromptQueue {
    static let shared = PromptQueue()

    struct Item: Identifiable, Equatable {
        let id = UUID()
        var text: String
        var files: [URL] = []
    }

    private(set) var items: [UUID: [Item]] = [:]
    @ObservationIgnored private weak var store: AppStore?

    static func install(on store: AppStore) {
        shared.store = store
        store.stateObservers.append { terminal, old in
            MainActor.assumeIsolated { shared.stateChanged(terminal, from: old) }
        }
    }

    func waiting(_ terminalID: UUID) -> [Item] { items[terminalID] ?? [] }

    /// Holds a message, or sends it right away when Claude isn't working.
    func add(_ text: String, files: [URL] = [], to terminalID: UUID) {
        guard let t = store?.terminals[terminalID] else { return }
        guard t.state == .working || t.state == .needsYou else {
            TerminalPrompt.send(text, files: files, to: terminalID)
            return
        }
        items[terminalID, default: []].append(Item(text: text, files: files))
    }

    func sendNow(_ index: Int, of terminalID: UUID) {
        guard let item = remove(index, of: terminalID) else { return }
        TerminalPrompt.send(item.text, files: item.files, to: terminalID)
    }

    @discardableResult
    func remove(_ index: Int, of terminalID: UUID) -> Item? {
        guard var list = items[terminalID], list.indices.contains(index) else { return nil }
        let item = list.remove(at: index)
        items[terminalID] = list.isEmpty ? nil : list
        return item
    }

    private func stateChanged(_ t: TerminalSession, from old: AgentState) {
        guard store?.terminals[t.id] != nil else {
            items[t.id] = nil
            return
        }
        guard old == .working, t.state == .done || t.state == .idle, !(items[t.id]?.isEmpty ?? true) else { return }
        // Let Claude Code settle back to its prompt before typing.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self, let t = self.store?.terminals[t.id], t.state == .done || t.state == .idle else { return }
            self.sendNow(0, of: t.id)
        }
    }
}
