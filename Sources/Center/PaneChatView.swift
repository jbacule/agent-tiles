import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A pane's Chat view: the agent's conversation from its Claude transcript (prompts, replies, tool calls with their
/// output, diffs, to-dos, subagents and pictures), and a message box that types into the pane's terminal.
/// Picture thumbnails open in a viewer over the pane.
struct PaneChatView: View {
    @Environment(AppStore.self) private var store
    let terminal: TerminalSession
    let isActive: Bool

    @State private var model: PaneChatModel
    @State private var viewing: NSImage?
    @State private var dropping = false
    @State private var escMonitor: Any?
    @State private var pasteMonitor: Any?
    @State private var hostWindow: NSWindow?
    @State private var commandIndex = 0
    @FocusState private var inputFocused: Bool

    init(terminal: TerminalSession, isActive: Bool) {
        self.terminal = terminal
        self.isActive = isActive
        _model = State(initialValue: PaneChatModel.model(for: terminal.id))
    }

    var body: some View {
        VStack(spacing: 0) {
            conversation
            composer
        }
        .background(Theme.bg)
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .background(Theme.accent.opacity(0.06))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if let viewing {
                ChatImageViewer(image: viewing) { self.viewing = nil }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url, url.isFileURL else { return }
                    DispatchQueue.main.async {
                        if !model.attachments.contains(url) { model.attachments.append(url) }
                    }
                }
            }
            inputFocused = true
            return true
        }
        .onAppear {
            model.appear(store: store)
            if isActive { inputFocused = true }
        }
        .onDisappear {
            model.disappear()
            viewing = nil
            watchEscape(false)
            watchPaste(false)
        }
        .onChange(of: isActive) { _, active in if active { inputFocused = true } }
        .onChange(of: viewing != nil) { _, open in watchEscape(open) }
        .onChange(of: inputFocused, initial: true) { _, focused in watchPaste(focused) }
        .background(WindowAccessor { hostWindow = $0 })
    }

    /// While the message box has focus, ⌘V with a picture or copied files on the clipboard attaches them instead
    /// of pasting text. Plain text pastes as usual.
    private func watchPaste(_ on: Bool) {
        if let pasteMonitor { NSEvent.removeMonitor(pasteMonitor) }
        pasteMonitor = nil
        guard on else { return }
        pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.window === hostWindow,
                  event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                  event.charactersIgnoringModifiers?.lowercased() == "v" else { return event }
            return model.attachPasteboard(.general) ? nil : event
        }
    }

    /// While a picture is open, Esc closes it wherever focus is (the message box or the pane).
    private func watchEscape(_ on: Bool) {
        if let escMonitor { NSEvent.removeMonitor(escMonitor) }
        escMonitor = nil
        guard on else { return }
        escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53 else { return event }
            viewing = nil
            return nil
        }
    }

    // MARK: Conversation

    private var conversation: some View {
        let entries = model.entries
        let working = terminal.state == .working
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if let entries {
                        if entries.isEmpty {
                            VStack(spacing: 10) {
                                Text("No messages yet.")
                                    .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                                Text("Claude's startup screens, like trusting a folder or signing in, show in the terminal.")
                                    .font(.system(size: 11.5)).foregroundStyle(Theme.faint)
                                    .multilineTextAlignment(.center)
                                Button("Show Terminal") { store.toggleChat(terminal.id) }
                                    .buttonStyle(CenterButtonStyle())
                            }
                            .frame(maxWidth: .infinity).padding(.top, 40)
                        }
                        let results = Dictionary(entries.compactMap { e in e.parentID.map { ($0, e) } },
                                                 uniquingKeysWith: { _, last in last })
                        let lastTool = entries.last(where: { $0.kind == .tool && $0.subagent == nil })?.id
                        // Subagent steps go inside their Agent card; its status entry says whether it's done.
                        let steps = Dictionary(grouping: entries.filter { $0.subagent != nil && $0.kind != .note && $0.kind != .result },
                                               by: { $0.subagent! })
                        let finished = Dictionary(entries.compactMap { e in e.subagent.flatMap { s in e.finished.map { (s, $0) } } },
                                                  uniquingKeysWith: { _, last in last })
                        // Messages still in Claude Code's queue go last, under the working row.
                        ForEach(entries.filter { $0.kind != .result && $0.subagent == nil && $0.pending != true
                                                 && !($0.kind == .note && $0.text.isEmpty) }) { entry in
                            ChatEntryRow(entry: entry, result: results[entry.id], images: model.images,
                                         running: working && entry.id == lastTool && results[entry.id] == nil,
                                         steps: steps[entry.id] ?? [], finished: finished[entry.id], agentWorking: working,
                                         open: { viewing = $0 })
                        }
                    } else {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Loading the conversation…").font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                        }
                        .frame(maxWidth: .infinity).padding(.top, 40)
                    }
                    if working { workingRow }
                    ForEach(entries?.filter { $0.pending == true } ?? []) { entry in
                        ChatEntryRow(entry: entry, result: nil, images: model.images, running: false, steps: [],
                                     finished: nil, agentWorking: working, open: { viewing = $0 })
                    }
                    Color.clear.frame(height: 1).id(Self.bottomID)
                }
                .padding(.horizontal, 16).padding(.vertical, 14)
                .frame(maxWidth: 860)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: entries?.last?.id) { old, _ in
                // The first load jumps to the end; later messages scroll there smoothly, once laid out.
                let animate = old != nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    if animate {
                        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
                    } else {
                        proxy.scrollTo(Self.bottomID, anchor: .bottom)
                    }
                }
                // Pictures change row heights once laid out; land on the end again after the first load.
                if !animate {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
                }
            }
            .onChange(of: working) { _, _ in
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            }
        }
    }

    private static let bottomID = "bottom"

    private var workingRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            StateDot(state: .working, size: 7)
            // "> …" is the terminal echoing a message you sent, not what Claude is doing.
            Text(terminal.lastActivity.isEmpty || terminal.lastActivity.hasPrefix(">") ? "Working…" : terminal.lastActivity)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.working)
                .lineLimit(2)
        }
        .padding(.top, 2)
    }

    // MARK: Message Box

    private var composer: some View {
        let blocked = model.blockedReason(terminal)
        let working = terminal.state == .working
        let empty = model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && model.attachments.isEmpty
        let suggestion = model.draft.isEmpty && !working ? model.suggestion : nil
        let waiting = PromptQueue.shared.waiting(terminal.id)
        return VStack(alignment: .leading, spacing: 6) {
            if !matches.isEmpty { commandMenu }
            if !waiting.isEmpty { waitingList(waiting) }
            if !model.attachments.isEmpty { attachmentStrip }
            HStack(alignment: .bottom, spacing: 6) {
                Button(action: pickFiles) {
                    Image(systemName: "paperclip")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Attach files or pictures (or drop them on the chat, or paste with ⌘V)")
                .padding(.bottom, 3)
                TextField(blocked ?? suggestion ?? (working ? "Message Claude while it works…"
                                                    : "Message Claude, or / for commands…"),
                          text: $model.draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.fg)
                    .lineLimit(1...8)
                    .focused($inputFocused)
                    .onSubmit(send)
                    .onKeyPress(.return, phases: .down) { press in
                        if press.modifiers.contains(.shift) {
                            // Shift-Return adds a line at the cursor; Return alone sends.
                            NSApp.sendAction(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), to: nil, from: nil)
                            return .handled
                        }
                        if press.modifiers.contains(.option), working {
                            sendAfterTurn()
                            return .handled
                        }
                        guard let command = selectedCommand else { return .ignored }
                        complete(command)
                        return .handled
                    }
                    .onKeyPress(.tab) {
                        if let command = selectedCommand {
                            complete(command)
                            return .handled
                        }
                        return model.acceptSuggestion() ? .handled : .ignored
                    }
                    .onKeyPress(.upArrow) {
                        guard !matches.isEmpty else { return .ignored }
                        commandIndex = (commandIndex - 1 + matches.count) % matches.count
                        return .handled
                    }
                    .onKeyPress(.downArrow) {
                        guard !matches.isEmpty else { return .ignored }
                        commandIndex = (commandIndex + 1) % matches.count
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        if !matches.isEmpty {
                            model.draft = ""
                            return .handled
                        }
                        guard working else { return .ignored }
                        model.interrupt()
                        return .handled
                    }
                    .onChange(of: model.draft) { _, _ in commandIndex = 0 }
                    .padding(.vertical, 7)
                    .disabled(blocked != nil)
                if suggestion != nil {
                    Text("Tab to edit · Return to send")
                        .font(.system(size: 10.5)).foregroundStyle(Theme.faint)
                        .fixedSize()
                        .padding(.bottom, 9)
                }
                if working && empty {
                    roundButton("stop.fill", fill: Theme.error.opacity(0.18), ink: Theme.error,
                                help: "Interrupt Claude (Esc)") { model.interrupt() }
                } else {
                    if working {
                        roundButton("clock", fill: Theme.raise, ink: Theme.muted,
                                    help: "Send after this turn ends (Option-Return)", action: sendAfterTurn)
                            .disabled(blocked != nil)
                    }
                    let ready = (!empty || suggestion != nil) && blocked == nil
                    roundButton("arrow.up", fill: ready ? Theme.accent : Theme.raise,
                                ink: ready ? Theme.accentInk : Theme.faint,
                                help: working ? "Send now: Claude reads it at its next step (Return)"
                                    : "Send (Return) · New line (Shift-Return)", action: send)
                        .disabled(!ready)
                }
            }
            .padding(.leading, 6).padding(.trailing, 5).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.pane))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(inputFocused ? Theme.line2 : Theme.line))
            .contentShape(Rectangle())
            .onTapGesture { inputFocused = true }
        }
        .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 9)
        .frame(maxWidth: 880)
        .frame(maxWidth: .infinity)
        .background(Theme.panel)
        .overlay(alignment: .top) { Theme.line.frame(height: 1) }
    }

    // MARK: Slash Commands

    private var matches: [RemoteCommand] { RemoteCommand.matches(model.draft, in: model.commands) }

    private var selectedCommand: RemoteCommand? {
        let list = matches
        return list.isEmpty ? nil : list[min(commandIndex, list.count - 1)]
    }

    /// Return or Tab on a row: a command that takes text is filled in to finish typing; one that doesn't, or one
    /// typed in full, is sent.
    private func complete(_ command: RemoteCommand) {
        if command.takesArgument == true && model.draft.lowercased() != "/\(command.name)" {
            model.draft = "/\(command.name) "
            return
        }
        model.draft = "/\(command.name)"
        send()
    }

    private var commandMenu: some View {
        let list = matches
        let selected = min(commandIndex, list.count - 1)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(list.enumerated()), id: \.element.name) { index, command in
                        ChatCommandRow(command: command, selected: index == selected) {
                            complete(command)
                            inputFocused = true
                        }
                        .id(command.name)
                    }
                }
                .padding(4)
            }
            .frame(maxHeight: 220)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: selected) { _, i in
                if list.indices.contains(i) { proxy.scrollTo(list[i].name) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.pane))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line))
    }

    // MARK: Waiting

    /// Messages held until Claude's turn ends: send one now, or drop it.
    private func waitingList(_ items: [PromptQueue.Item]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: "clock").font(.system(size: 10.5)).foregroundStyle(Theme.faint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.text.isEmpty ? item.files.map(\.lastPathComponent).joined(separator: ", ") : item.text)
                            .font(.system(size: 12.5)).foregroundStyle(Theme.fg).lineLimit(2)
                        Text("Sends when Claude finishes this turn")
                            .font(.system(size: 10.5)).foregroundStyle(Theme.faint)
                    }
                    Spacer(minLength: 6)
                    Button { PromptQueue.shared.sendNow(index, of: terminal.id) } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(Theme.accentInk)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(Theme.accent))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Send now: Claude reads it at its next step")
                    .accessibilityLabel("Send Now")
                    Button { PromptQueue.shared.remove(index, of: terminal.id) } label: { Image(systemName: "xmark") }
                        .buttonStyle(IconButtonStyle(size: 24))
                        .help("Don't send")
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
            }
        }
    }

    private func roundButton(_ symbol: String, fill: ThemeColor, ink: ThemeColor, help: String,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(ink)
                .frame(width: 24, height: 24)
                .background(Circle().fill(fill))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .padding(.bottom, 3)
    }

    private var attachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(model.attachments, id: \.self) { url in
                    AttachmentChip(url: url) { model.attachments.removeAll { $0 == url } }
                }
            }
        }
    }

    private func send() {
        model.send(store: store)
        inputFocused = true
    }

    /// Holds the message on the Mac until Claude's turn ends, instead of Claude reading it mid-turn.
    private func sendAfterTurn() {
        model.send(store: store, afterTurn: true)
        inputFocused = true
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Attach"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !model.attachments.contains(url) { model.attachments.append(url) }
        inputFocused = true
    }
}

/// A file waiting to be sent: its picture (or icon) and name, with a remove button.
private struct AttachmentChip: View {
    let url: URL
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: Self.preview(url))
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 22, height: 22)
                .clipShape(RoundedRectangle(cornerRadius: 4))
            Text(url.lastPathComponent)
                .font(.system(size: 11.5)).foregroundStyle(Theme.fg)
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: 160)
            Button(action: remove) {
                Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold)).foregroundStyle(Theme.muted)
                    .frame(width: 16, height: 16).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Remove")
        }
        .padding(.leading, 4).padding(.trailing, 3).padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.raise))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
    }

    private static func preview(_ url: URL) -> NSImage {
        if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image),
           let image = NSImage(contentsOf: url) {
            return image
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}

// MARK: - Entries

/// One conversation item: your prompt (right), Claude's reply (left), a tool call, a subagent or a note.
private struct ChatEntryRow: View {
    let entry: RemoteEntry
    let result: RemoteEntry?
    let images: [String: [NSImage]]
    let running: Bool
    let steps: [RemoteEntry]
    let finished: Bool?
    let agentWorking: Bool
    let open: (NSImage) -> Void

    var body: some View {
        switch entry.kind {
        case .user:
            HStack {
                Spacer(minLength: 60)
                VStack(alignment: .trailing, spacing: 6) {
                    if entry.pending == true {
                        Label("Queued · Claude reads it at its next step", systemImage: "clock")
                            .font(.system(size: 10.5)).foregroundStyle(Theme.faint)
                    } else if entry.queued == true {
                        Text("Sent while Claude worked").font(.system(size: 10.5)).foregroundStyle(Theme.faint)
                    }
                    if let pictures = images[entry.id] { ChatImageGallery(images: pictures, alignment: .trailing, open: open) }
                    if !entry.text.isEmpty {
                        Text(entry.text)
                            .font(.system(size: 13)).foregroundStyle(Theme.fg)
                            .lineSpacing(2)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, 7).padding(.horizontal, 11)
                            .background(RoundedRectangle(cornerRadius: 10)
                                .fill(Theme.accent.opacity(entry.pending == true ? 0.07 : 0.18)))
                            .overlay(RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(Theme.accent.opacity(0.3),
                                              style: StrokeStyle(lineWidth: 1, dash: entry.pending == true ? [4, 3] : [])))
                    }
                }
            }
        case .assistant:
            VStack(alignment: .leading, spacing: 8) {
                BrainMessageView(text: entry.text, done: true)
                if let pictures = images[entry.id] { ChatImageGallery(images: pictures, open: open) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .tool where entry.tool == "Agent" || entry.tool == "Task":
            ChatSubagentCard(entry: entry, result: result, steps: steps, finished: finished, agentWorking: agentWorking)
        case .tool:
            ChatToolCard(entry: entry, result: result, resultImages: result.flatMap { images[$0.id] }, running: running,
                         open: open)
        case .result:
            EmptyView()
        case .note where entry.tool == "turn":
            // "Worked for 2m 4s · done 9:30 AM", as the terminal prints after each turn.
            HStack(spacing: 6) {
                Image(systemName: "asterisk").font(.system(size: 9, weight: .bold))
                Text(entry.text + (entry.date.map { " · done " + $0.formatted(date: .omitted, time: .shortened) } ?? ""))
            }
            .font(.system(size: 11.5))
            .foregroundStyle(Theme.faint)
            .frame(maxWidth: .infinity, alignment: .leading)
        case .note:
            Text(entry.text)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.faint)
                .frame(maxWidth: .infinity)
        }
    }

    static func icon(_ tool: String?) -> String {
        switch tool {
        case "Bash": "terminal"
        case "Read": "doc.text"
        case "Edit", "MultiEdit", "Write", "NotebookEdit": "pencil"
        case "Grep", "Glob": "magnifyingglass"
        case "WebFetch", "WebSearch": "globe"
        case "Task", "Agent": "person.2"
        case "TodoWrite": "checklist"
        default: "wrench.and.screwdriver"
        }
    }
}

/// A tool call like the terminal shows it: name and input, then a preview of its output (or its diff or to-do
/// list). Click to see all of it.
private struct ChatToolCard: View {
    let entry: RemoteEntry
    let result: RemoteEntry?
    let resultImages: [NSImage]?
    let running: Bool
    let open: (NSImage) -> Void
    @State private var expanded = false
    @State private var hovering = false

    private static let collapsedLines = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: ChatEntryRow.icon(entry.tool))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Theme.faint)
                    .frame(width: 13)
                (Text(entry.tool ?? "Tool").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted)
                    + Text(entry.text.isEmpty ? "" : "  " + entry.text).font(Theme.monoSmall).foregroundStyle(Theme.faint))
                    .lineLimit(expanded ? nil : 2)
                Spacer(minLength: 4)
                if running {
                    ProgressView().controlSize(.mini)
                } else if result?.isError == true {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(Theme.error)
                }
            }
            if let detail = entry.detail {
                if entry.detailKind == .todos { todos(detail) } else { block(detail, diff: entry.detailKind == .diff) }
            }
            if let result {
                if !result.text.isEmpty { block(result.text, diff: false, error: result.isError == true) }
                if let resultImages { ChatImageGallery(images: resultImages, open: open) }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7).fill(Theme.pane))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(
            result?.isError == true ? Theme.error.opacity(0.5) : (hovering ? Theme.line2 : Theme.line)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() } }
    }

    /// Output or a diff, cut to a few lines until expanded.
    private func block(_ text: String, diff: Bool, error: Bool = false) -> some View {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let shown = expanded ? lines : Array(lines.prefix(Self.collapsedLines))
        let hidden = lines.count - shown.count
        return VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(shown.enumerated()), id: \.offset) { _, line in
                Text(line.isEmpty ? " " : line)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(color(line, diff: diff, error: error))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(background(line, diff: diff))
                    .lineLimit(expanded ? nil : 1)
            }
            if hidden > 0 {
                Text("+\(hidden) more line\(hidden == 1 ? "" : "s"), click to show")
                    .font(.system(size: 11)).foregroundStyle(Theme.faint).padding(.top, 3)
            }
        }
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 5).fill(Theme.bg))
        .textSelection(.enabled)
    }

    private func color(_ line: String, diff: Bool, error: Bool) -> ThemeColor {
        if error { return Theme.error }
        if diff, line.hasPrefix("+ ") { return Theme.done }
        if diff, line.hasPrefix("- ") { return Theme.error }
        return Theme.muted
    }

    private func background(_ line: String, diff: Bool) -> ThemeColor {
        guard diff else { return ThemeColor.clear }
        if line.hasPrefix("+ ") { return Theme.done.opacity(0.1) }
        if line.hasPrefix("- ") { return Theme.error.opacity(0.1) }
        return ThemeColor.clear
    }

    private func todos(_ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(detail.split(separator: "\n").enumerated()), id: \.offset) { _, raw in
                let line = String(raw)
                let done = line.hasPrefix("[x] "), active = line.hasPrefix("[~] ")
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: done ? "checkmark.square.fill" : active ? "arrow.right.square" : "square")
                        .font(.system(size: 11))
                        .foregroundStyle(done ? Theme.done : active ? Theme.working : Theme.faint)
                    Text(String(line.dropFirst(4)))
                        .font(.system(size: 12.5, weight: active ? .semibold : .regular))
                        .foregroundStyle(done ? Theme.faint : Theme.fg)
                        .strikethrough(done)
                }
            }
        }
        .padding(.leading, 2)
    }
}

/// A subagent like the terminal shows it: its task, "Running · 5 tool uses" or "Done · 12 tool uses · 1m 4s", and
/// its latest steps under it. Click to see every step and its report.
private struct ChatSubagentCard: View {
    let entry: RemoteEntry
    let result: RemoteEntry?
    let steps: [RemoteEntry]
    let finished: Bool?
    let agentWorking: Bool
    @State private var expanded = false
    @State private var hovering = false

    private var tools: [RemoteEntry] { steps.filter { $0.kind == .tool } }
    private var done: Bool { finished ?? (result != nil || !agentWorking) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: "person.2")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 13)
                (Text("Agent").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.fg)
                    + Text(entry.text.isEmpty ? "" : "  " + entry.text).font(.system(size: 12.5)).foregroundStyle(Theme.muted))
                    .lineLimit(expanded ? nil : 2)
                Spacer(minLength: 4)
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Theme.faint)
            }
            HStack(spacing: 6) {
                if done {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 10.5)).foregroundStyle(Theme.done)
                } else {
                    ProgressView().controlSize(.mini)
                }
                Text(statusLine)
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(done ? Theme.muted : Theme.working)
            }
            if !steps.isEmpty { stepList }
            // A background subagent's result is only Claude Code's launch notice, not its report.
            if expanded, let result, !result.text.isEmpty, !result.text.hasPrefix("Async agent launched") {
                Text(result.text)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Theme.bg))
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7).fill(Theme.pane))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(
            done ? (hovering ? Theme.line2 : Theme.line) : Theme.working.opacity(0.45)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() } }
    }

    private var statusLine: String {
        let count = tools.count
        var parts = [done ? "Done" : "Running", "\(count) tool use\(count == 1 ? "" : "s")"]
        // Up to its last step: a background subagent's result arrives as soon as it starts.
        let end = [result?.date, steps.last?.date].compactMap { $0 }.max()
        if done, let start = entry.date, let end, end.timeIntervalSince(start) >= 1 {
            parts.append(Self.duration(end.timeIntervalSince(start)))
        }
        return parts.joined(separator: " · ")
    }

    /// "8s", "2m 10s", "1h 4m".
    private static func duration(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return s % 60 == 0 || s >= 600 ? "\(s / 60)m" : "\(s / 60)m \(s % 60)s" }
        return "\(s / 3600)h \(s % 3600 / 60)m"
    }

    /// `/Users/…/agent-tiles/Shared/RemoteProtocol.swift` → `Shared/RemoteProtocol.swift`.
    private static func short(_ text: String) -> String {
        guard text.hasPrefix("/"), !text.contains(" ") else { return text }
        let parts = text.split(separator: "/")
        return parts.count > 2 ? parts.suffix(2).joined(separator: "/") : text
    }

    /// Collapsed: the last 3 tool uses. Expanded: every step, with the subagent's own messages.
    private var stepList: some View {
        let shown = expanded ? steps : Array(tools.suffix(3))
        let hidden = expanded ? 0 : tools.count - shown.count
        return VStack(alignment: .leading, spacing: 4) {
            if hidden > 0 {
                Text("+\(hidden) more tool use\(hidden == 1 ? "" : "s")")
                    .font(.system(size: 11)).foregroundStyle(Theme.faint)
            }
            ForEach(shown) { step in
                if step.kind == .tool {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: ChatEntryRow.icon(step.tool))
                            .font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.faint).frame(width: 12)
                        (Text(step.tool ?? "Tool").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.muted)
                            + Text(step.text.isEmpty ? "" : "  " + Self.short(step.text)).font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(Theme.faint))
                            .lineLimit(expanded ? 3 : 1)
                    }
                } else if step.kind == .assistant {
                    Text(step.text)
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                        .lineLimit(expanded ? 12 : 2)
                        .textSelection(.enabled)
                } else if step.kind == .user, expanded {
                    Text(step.text)
                        .font(.system(size: 12)).foregroundStyle(Theme.faint)
                        .lineLimit(6)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(.leading, 10)
        .overlay(alignment: .leading) { Theme.line2.frame(width: 1.5) }
    }
}

// MARK: - Pictures

/// Pictures in a message or tool result, sized to their own shape. Click one to open it larger.
private struct ChatImageGallery: View {
    let images: [NSImage]
    var alignment: HorizontalAlignment = .leading
    let open: (NSImage) -> Void

    var body: some View {
        Group {
            if images.count == 1, let image = images.first {
                thumb(image, maxHeight: 320)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(images.enumerated()), id: \.offset) { _, image in thumb(image, maxHeight: 170) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: alignment == .trailing ? .trailing : .leading)
    }

    private func thumb(_ image: NSImage, maxHeight: CGFloat) -> some View {
        ChatImageThumb(image: image, maxHeight: maxHeight) { open(image) }
    }
}

private struct ChatImageThumb: View {
    let image: NSImage
    let maxHeight: CGFloat
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let ratio = image.size.height > 0 ? image.size.width / image.size.height : 1
        Button(action: action) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(ratio, contentMode: .fit)
                .frame(maxWidth: min(maxHeight * ratio, 640), maxHeight: maxHeight)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(hovering ? Theme.line2 : Theme.line))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Click to view larger")
        .accessibilityLabel("Picture")
    }
}

/// A picture over the whole pane, fitted to it. Esc, the close button or a click outside closes it; it can also be
/// opened in Preview or copied.
private struct ChatImageViewer: View {
    let image: NSImage
    let close: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Theme.bg.opacity(0.94)
                .contentShape(Rectangle())
                .onTapGesture(perform: close)
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(maxWidth: image.size.width, maxHeight: image.size.height)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .padding(.horizontal, 20).padding(.top, 44).padding(.bottom, 20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 6) {
                Button("Open in Preview", action: openInPreview).buttonStyle(CenterButtonStyle())
                Button("Copy", action: copy).buttonStyle(CenterButtonStyle())
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(IconButtonStyle(size: 26))
                    .help("Close (Esc)")
            }
            .padding(10)
        }
    }

    private func openInPreview() {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Agent Tiles Pictures", isDirectory: true)
            .appendingPathComponent("Picture \(UUID().uuidString.prefix(6)).png")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? png.write(to: url)) != nil else { return }
        NSWorkspace.shared.open(url)
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
    }
}

private struct ChatCommandRow: View {
    let command: RemoteCommand
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text("/" + command.name)
                    .font(Theme.monoSmall).foregroundStyle(Theme.fg)
                    .lineLimit(1)
                    .frame(width: 170, alignment: .leading)
                Text(command.detail).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 5).padding(.horizontal, 8)
            .hoverRow(hovering, selected: selected)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
