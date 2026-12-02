import AppKit
import Foundation

/// The conversation a pane's Chat view shows, read from the agent's Claude transcript (`ConversationTail`, the same
/// reader the iPhone app uses). The terminal stays the one Claude: messages typed here are pasted into it.
///
/// One model per terminal, kept while its chat is on screen and for a minute after, so flipping between Terminal
/// and Chat is instant. Reading and picture decoding run on a background queue, every half second while shown.
@MainActor
@Observable
final class PaneChatModel {
    let terminalID: UUID
    /// nil until the first read finishes.
    private(set) var entries: [RemoteEntry]?
    /// Decoded pictures by entry id (the entries themselves keep none).
    private(set) var images: [String: [NSImage]] = [:]
    /// What's typed in the message box, and files to send with it. Kept while the pane flips to Terminal and back.
    var draft = ""
    var attachments: [URL] = []
    /// Claude Code's suggested next prompt, while its prompt box is empty.
    private(set) var suggestion: String?
    /// What the `/` menu offers.
    private(set) var commands: [RemoteCommand] = SlashCommands.builtIn

    @ObservationIgnored private var viewers = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var releaseWork: DispatchWorkItem?
    @ObservationIgnored private var reading = false
    @ObservationIgnored private let reader = Reader()

    private static var models: [UUID: PaneChatModel] = [:]

    static func model(for terminalID: UUID) -> PaneChatModel {
        if let m = models[terminalID] { return m }
        let m = PaneChatModel(terminalID: terminalID)
        models[terminalID] = m
        return m
    }

    private init(terminalID: UUID) {
        self.terminalID = terminalID
    }

    // MARK: Showing

    func appear(store: AppStore) {
        if Self.models[terminalID] == nil { Self.models[terminalID] = self }
        viewers += 1
        releaseWork?.cancel()
        releaseWork = nil
        guard timer == nil else { return }
        poll(store)
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self, weak store] _ in
            MainActor.assumeIsolated {
                guard let self, let store else { return }
                self.poll(store)
            }
        }
    }

    func disappear() {
        viewers = max(0, viewers - 1)
        guard viewers == 0 else { return }
        timer?.invalidate()
        timer = nil
        // Let go of the conversation (and its pictures) when the chat stays hidden.
        let work = DispatchWorkItem { [terminalID] in
            MainActor.assumeIsolated {
                guard let m = Self.models[terminalID], m.viewers == 0 else { return }
                Self.models[terminalID] = nil
            }
        }
        releaseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: work)
    }

    private func poll(_ store: AppStore) {
        guard !reading, let t = store.terminals[terminalID] else { return }
        // Only offered while Claude waits for a prompt; the box shows it greyed out, as the terminal does.
        let suggested = t.state == .working || t.state == .needsYou ? nil
            : TerminalLayer.backend?.emulator(terminalID).flatMap(PromptSuggestion.read)
        if suggested != suggestion { suggestion = suggested }
        let sessionID = t.claudeSessionID
        let directory = store.project(t.projectID).map { store.claudeDirectory(forProject: $0) }
        let project = t.workingDirectory
        reading = true
        reader.queue.async { [reader] in
            let result = reader.poll(sessionID: sessionID, directory: directory, project: project)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.apply(result) }
            }
        }
    }

    private func apply(_ result: Reader.Result) {
        reading = false
        switch result {
        case .missing:
            if entries == nil { entries = [] }
            if entries?.isEmpty == false {
                entries = []
                images = [:]
            }
        case .unchanged:
            if entries == nil { entries = [] }
        case .entries(let new, let pictures, let reset, let commands):
            if let commands { self.commands = commands }
            var list = reset ? [] : (entries ?? [])
            ConversationTail.merge(new, into: &list)
            if reset { images = [:] }
            images.merge(pictures) { _, new in new }
            if !reset, !images.isEmpty {
                let ids = Set(list.map(\.id))
                images = images.filter { ids.contains($0.key) }
            }
            entries = list
        }
    }

    // MARK: Sending

    /// Why the message box can't send right now, or nil.
    func blockedReason(_ t: TerminalSession?) -> String? {
        guard let t, t.isAgent else { return "This terminal isn't running Claude." }
        if t.state == .needsYou { return "Answer Claude's request first." }
        return nil
    }

    /// Types the message into the terminal now (`TerminalPrompt`). While Claude works, Claude Code queues it and
    /// Claude reads it at its next step. With an empty box, the suggested prompt is sent, as Return does in the
    /// terminal. With `afterTurn`, it's held until the turn ends (`PromptQueue`).
    func send(store: AppStore, afterTurn: Bool = false) {
        guard let t = store.terminals[terminalID], blockedReason(t) == nil else { return }
        var text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let files = attachments
        if text.isEmpty, files.isEmpty, t.state != .working, let suggestion { text = suggestion }
        guard !text.isEmpty || !files.isEmpty else { return }
        draft = ""
        attachments = []
        suggestion = nil
        if afterTurn {
            PromptQueue.shared.add(text, files: files, to: terminalID)
        } else {
            TerminalPrompt.send(text, files: files, to: terminalID)
        }
    }

    /// Tab in an empty box: the suggestion becomes the draft, to edit before sending.
    func acceptSuggestion() -> Bool {
        guard draft.isEmpty, let suggestion else { return false }
        draft = suggestion
        return true
    }

    /// Attaches what ⌘V would paste when it's files (copied in Finder) or a picture (a screenshot, an image copied
    /// from a browser or Preview). Returns false for anything else, which then pastes as text.
    func attachPasteboard(_ pasteboard: NSPasteboard) -> Bool {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if let files = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !files.isEmpty {
            for url in files where !attachments.contains(url) { attachments.append(url) }
            return true
        }
        // Text wins over a picture that comes with it (rich text copied from a page).
        if pasteboard.string(forType: .string)?.isEmpty == false { return false }
        guard let png = Self.pngData(pasteboard) else { return false }
        let number = attachments.filter { $0.lastPathComponent.hasPrefix("Pasted Image") }.count + 1
        guard let url = try? RemoteImages.saveUploads([RemoteFile(name: "Pasted Image \(number).png", data: png)]).first
        else { return false }
        attachments.append(url)
        return true
    }

    private static func pngData(_ pasteboard: NSPasteboard) -> Data? {
        if let png = pasteboard.data(forType: .png) { return png }
        guard let image = NSImage(pasteboard: pasteboard), let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    /// Esc: stops Claude's current turn.
    func interrupt() {
        TerminalLayer.backend?.send("\u{1b}", to: terminalID)
    }

    // MARK: Reader

    /// The transcript tail and picture decoding, confined to `queue`.
    private final class Reader: @unchecked Sendable {
        let queue = DispatchQueue(label: "PaneChatModel.reader", qos: .userInitiated)
        private var tail = ConversationTail()

        private var skillCount = -1
        private var commandsRead = Date.distantPast

        enum Result {
            case missing, unchanged
            case entries([RemoteEntry], images: [String: [NSImage]], reset: Bool, commands: [RemoteCommand]?)
        }

        func poll(sessionID: String?, directory: URL?, project: String) -> Result {
            let poll = tail.poll(sessionID: sessionID) { id in
                directory.flatMap { SessionRename.transcript(sessionID: id, accountDirectory: $0) }
            }
            // The command list: when the session's skills change, and every half minute for edited command files.
            var commands: [RemoteCommand]?
            if let directory, tail.skills.count != skillCount || commandsRead.timeIntervalSinceNow < -30 {
                skillCount = tail.skills.count
                commandsRead = .now
                commands = SlashCommands.list(account: directory, project: project, skills: tail.skills)
            }
            switch poll {
            case .missing: return commands.map { .entries([], images: [:], reset: false, commands: $0) } ?? .missing
            case .unchanged: return commands.map { .entries([], images: [:], reset: false, commands: $0) } ?? .unchanged
            case .entries(var entries, let reset):
                var images: [String: [NSImage]] = [:]
                for i in entries.indices {
                    guard let data = entries[i].images else { continue }
                    let decoded = data.compactMap(NSImage.init(data:))
                    if !decoded.isEmpty { images[entries[i].id] = decoded }
                    entries[i].images = nil
                }
                return .entries(entries, images: images, reset: reset, commands: commands)
            }
        }
    }
}
