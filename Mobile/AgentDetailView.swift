import SwiftUI
import PhotosUI

/// One agent, two ways: Terminal mirrors its Mac terminal live (tap to type, with Esc, Tab and arrows), and Chat
/// shows its conversation (prompts, replies, tool calls) with a message box. While Claude works, a chat message is
/// queued for after the current turn, and Interrupt stops the turn (Esc). Permission requests show in both.
struct AgentDetailView: View {
    @Environment(RemoteClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    let agentID: UUID
    /// Shown in the iPad's detail column rather than a sheet: no Close button, and leaving goes through `onClose`.
    var embedded = false
    /// Called instead of `dismiss()` when the agent stops or is closed, if set.
    var onClose: (() -> Void)? = nil
    /// Opens in the terminal whatever the default, for a session whose question only shows there (`/limit-reset`).
    var startsInTerminal = false
    @State private var prompt = ""
    @State private var attachments: [PendingAttachment] = []
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var pickingPhotos = false
    @State private var pickingFiles = false
    @State private var busy = false
    @State private var error: String?
    @State private var confirmStop = false
    @FocusState private var promptFocused: Bool
    /// The view in use. It opens in the Mac's default for the phone (Settings → Mobile), or with a Mac that doesn't
    /// send one, the view used last.
    @State private var mode = Mode.terminal
    @AppStorage("agent.mode") private var lastMode = Mode.terminal
    @State private var openedSubagent: SubagentRef?

    enum Mode: String, CaseIterable {
        case terminal = "Terminal"
        case chat = "Chat"

        init(_ view: AgentViewMode) {
            self = view == .chat ? .chat : .terminal
        }
    }

    var body: some View {
        Group {
            if let agent = client.agent(agentID) {
                VStack(spacing: 0) {
                    header(agent)
                    Theme.line.frame(height: 1)
                    switch mode {
                    case .terminal: TerminalMirrorView(agentID: agentID)
                    case .chat: conversation(agent)
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar(agent) }
            } else {
                VStack(spacing: 12) {
                    Text("This agent has stopped.").font(.system(size: 16)).foregroundStyle(Theme.muted)
                    if !embedded || onClose != nil {
                        Button("Close") { close() }.buttonStyle(TileButtonStyle(compact: true))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.panel.ignoresSafeArea())
        .sheet(item: $openedSubagent) { ref in
            SubagentView(agentID: agentID, parentEntryID: ref.id) {
                openedSubagent = nil
                mode = .terminal
            }
            .presentationDetents([.large])
            .presentationBackground { Theme.panel }
        }
        .onAppear {
            let start = startsInTerminal ? .terminal : client.snapshot?.defaultAgentView.map(Mode.init) ?? lastMode
            // A change of mode starts following through onChange.
            if start != mode { mode = start } else { follow(mode) }
            #if DEBUG
            // Simulator testing: `SIMCTL_CHILD_AGENT_TILES_SUBAGENT=1` opens the first subagent once it has loaded.
            if ProcessInfo.processInfo.environment["AGENT_TILES_SUBAGENT"] != nil {
                Task {
                    for _ in 0..<40 where openedSubagent == nil {
                        if let first = client.transcripts[agentID]?.first(where: { $0.tool == "Agent" || $0.tool == "Task" }),
                           first.kind == .tool {
                            openedSubagent = SubagentRef(id: first.id)
                        }
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                }
            }
            // Simulator testing: `SIMCTL_CHILD_AGENT_TILES_ATTACH=/a.png,/b.pdf` fills the message box's attachments.
            for path in (ProcessInfo.processInfo.environment["AGENT_TILES_ATTACH"] ?? "").split(separator: ",") {
                if case .success(let item) = PendingAttachment.file(at: URL(fileURLWithPath: String(path))) {
                    attachments.append(item)
                }
            }
            #endif
        }
        .onChange(of: mode) { _, new in
            follow(new)
            if !startsInTerminal { lastMode = new }
        }
        .onDisappear {
            client.watch(nil)
            client.mirror(nil)
            client.terminalSink = nil
        }
    }

    /// Leaves the agent: through `onClose` when the host gave one (the iPad's detail column), else as a sheet.
    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    private func follow(_ mode: Mode) {
        client.watch(mode == .chat ? agentID : nil)
        client.mirror(mode == .terminal ? agentID : nil)
    }

    // MARK: Header

    private func header(_ agent: RemoteAgent) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                StateDot(state: agent.state)
                Text(agent.state.label)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Theme.color(for: agent.state))
                    .fixedSize()
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text("· " + Durations.timing(agent, now: context.date))
                        .font(.system(size: 13.5).monospacedDigit()).foregroundStyle(Theme.faint)
                }
                Spacer(minLength: 4)
                Button(confirmStop ? "Tap Again to Stop" : "Stop Session") {
                    if confirmStop {
                        run(.stop(agentID: agent.id)) { close() }
                    } else {
                        confirmStop = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { confirmStop = false }
                    }
                }
                .buttonStyle(TileButtonStyle(kind: .destructive, compact: true))
                .fixedSize()
                .disabled(busy || client.status != .connected)
                if !embedded {
                    Button { close() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 32, height: 32)
                            .background(Circle().fill(Theme.raise))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
                }
            }
            Text(agent.title.isEmpty ? agent.project : agent.title)
                .font(.system(size: 19, weight: .bold))
                .foregroundStyle(Theme.fg)
                .lineLimit(2)
            modePicker
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Badge(text: client.profile(agent.profileID)?.name ?? "Profile")
                    Badge(text: agent.project)
                    if let branch = agent.branch { Badge(text: branch, color: Theme.accent) }
                    if agent.inWorktree { Badge(text: "Worktree") }
                    if agent.inBackground { Badge(text: "Background") }
                    if let model = modelLine { Badge(text: model) }
                }
            }
        }
        .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 12)
    }

    /// Terminal | Chat, as two themed segments.
    private var modePicker: some View {
        HStack(spacing: 4) {
            ForEach(Mode.allCases, id: \.self) { m in
                Button { mode = m } label: {
                    Label(m.rawValue, systemImage: m == .terminal ? "terminal" : "bubble.left.and.bubble.right")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(mode == m ? Theme.accentInk : Theme.muted)
                        .frame(maxWidth: .infinity).frame(height: 32)
                        .background(RoundedRectangle(cornerRadius: 8).fill(mode == m ? Theme.accent : ThemeColor.clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 11).fill(Theme.raise))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Theme.line2))
        // Two segments across a wide iPad column read as a bar, not a switch.
        .frame(maxWidth: 420, alignment: .leading)
    }

    /// "Opus 5.5 · 84k", from Claude's latest reply.
    private var modelLine: String? {
        guard let last = client.transcripts[agentID]?.last(where: { $0.model != nil || $0.contextTokens != nil })
        else { return nil }
        var parts: [String] = []
        if let model = last.model { parts.append(model) }
        if let tokens = last.contextTokens, tokens > 0 {
            parts.append(tokens >= 1000 ? "\(tokens / 1000)k" : "\(tokens)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: Conversation

    private func conversation(_ agent: RemoteAgent) -> some View {
        let entries = client.transcripts[agentID]
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if let entries {
                        if entries.isEmpty {
                            Text("No messages yet.")
                                .font(.system(size: 14)).foregroundStyle(Theme.faint)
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
                        // Messages still in Claude Code's queue go last, under the live row.
                        ForEach(entries.filter { $0.kind != .result && $0.subagent == nil && $0.pending != true
                                                 && !($0.kind == .note && $0.text.isEmpty) }) { entry in
                            EntryView(entry: entry, result: results[entry.id],
                                      running: agent.state == .working && entry.id == lastTool && results[entry.id] == nil,
                                      steps: steps[entry.id], finished: finished[entry.id], agentWorking: agent.state == .working,
                                      openSubagent: { openedSubagent = SubagentRef(id: $0) })
                        }
                    } else {
                        HStack(spacing: 10) {
                            ProgressView().tint(Theme.accent)
                            Text(client.status == .connected ? "Loading the conversation…" : "Not connected to your Mac.")
                                .font(.system(size: 14)).foregroundStyle(Theme.muted)
                        }
                        .frame(maxWidth: .infinity).padding(.top, 40)
                    }
                    if agent.state == .working { LiveRow(agent: agent) }
                    ForEach(entries?.filter { $0.pending == true } ?? []) { EntryView(entry: $0) }
                    Color.clear.frame(height: 1).id(Self.bottomID)
                }
                .readableWidth()
                .padding(.horizontal, 16).padding(.vertical, 14)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: entries?.last?.id) { old, _ in
                // The first load jumps straight to the end; later messages scroll there smoothly. Waiting a beat
                // lets the lazy stack lay the new rows out first.
                let animate = old != nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    if animate {
                        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
                    } else {
                        proxy.scrollTo(Self.bottomID, anchor: .bottom)
                    }
                }
            }
            .onAppear {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            }
            .onChange(of: agent.state) { _, _ in
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            }
        }
    }

    private static let bottomID = "bottom"

    // MARK: Request and message box

    private func bottomBar(_ agent: RemoteAgent) -> some View {
        VStack(spacing: 10) {
            if let request = agent.request { requestCard(agent, request) }
            if let error {
                Text(error).font(.system(size: 13)).foregroundStyle(Theme.error)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if agent.request == nil {
                if mode == .chat {
                    composer(agent)
                } else {
                    Text("Tap the terminal to type. Drag to see long lines, pinch to zoom.")
                        .font(.system(size: 12.5)).foregroundStyle(Theme.faint)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .readableWidth()
        .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 8)
        .background(Theme.panel)
        .overlay(alignment: .top) { Theme.line.frame(height: 1) }
    }

    @ViewBuilder
    private func requestCard(_ agent: RemoteAgent, _ request: RemoteAgent.Request) -> some View {
        if let questions = request.questions, !questions.isEmpty {
            QuestionForm(questions: questions, busy: busy || client.status != .connected) { answers in
                run(.answerQuestions(agentID: agent.id, answers: answers))
            } decline: {
                run(.input(agentID: agent.id, data: Data([0x1b])))
            }
            .card(padding: 12, highlight: Theme.attention.opacity(0.55))
        } else {
            permissionCard(agent, request)
        }
    }

    private func permissionCard(_ agent: RemoteAgent, _ request: RemoteAgent.Request) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(title: request.isQuestion ? "Claude Is Asking" : "Permission Request")
            Text(request.summary)
                .font(request.isQuestion ? .system(size: 14.5) : Theme.monoSmall)
                .foregroundStyle(Theme.fg)
                .lineLimit(6)
                .textSelection(.enabled)
            if let message = request.message, !message.isEmpty, message != request.summary {
                Text(message).font(.system(size: 13)).foregroundStyle(Theme.muted).lineLimit(3)
            }
            if request.isQuestion {
                // An older Mac, or questions only the terminal shows: answer them there.
                HStack(spacing: 8) {
                    Text(mode == .terminal ? "Answer in the terminal above: tap it, then type the option's number."
                                           : "Answer these in the terminal view.")
                        .font(.system(size: 13)).foregroundStyle(Theme.muted)
                    Spacer(minLength: 0)
                    if mode == .chat {
                        Button("Open Terminal") { mode = .terminal }
                            .buttonStyle(TileButtonStyle(compact: true))
                    }
                }
            } else {
                HStack(spacing: 8) {
                    Button("Deny") { run(.answer(agentID: agent.id, decision: .deny)) }
                        .buttonStyle(TileButtonStyle(kind: .destructive, compact: true))
                    Button("Always Allow") { run(.answer(agentID: agent.id, decision: .allowAlways)) }
                        .buttonStyle(TileButtonStyle(compact: true))
                    Spacer(minLength: 0)
                    Button("Allow") { run(.answer(agentID: agent.id, decision: .allow)) }
                        .buttonStyle(TileButtonStyle(kind: .attention, compact: true))
                }
                .disabled(busy || client.status != .connected)
            }
        }
        .card(padding: 12, highlight: Theme.attention.opacity(0.55))
    }

    private func composer(_ agent: RemoteAgent) -> some View {
        let empty = prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty
        let working = agent.state == .working
        let suggestion = prompt.isEmpty && !working ? agent.suggestion : nil
        let matches = RemoteCommand.matches(prompt, in: client.commands[agent.id] ?? [], limit: 30)
        return VStack(alignment: .leading, spacing: 6) {
            if !matches.isEmpty { commandMenu(matches, agent: agent) }
            if let waiting = agent.waiting, !waiting.isEmpty { waitingList(waiting, agent: agent) }
            if let suggestion {
                Button { prompt = suggestion } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles").font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                        Text(suggestion).font(.system(size: 13.5)).foregroundStyle(Theme.muted).lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Theme.raise))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.line2))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Suggested prompt: \(suggestion). Tap to edit.")
            }
            if !attachments.isEmpty { AttachmentStrip(attachments: $attachments, firstImageNumber: nextImageNumber) }
            HStack(alignment: .bottom, spacing: 8) {
                Menu {
                    Button { pickingPhotos = true } label: { Label("Photo Library", systemImage: "photo.on.rectangle") }
                    Button { pickingFiles = true } label: { Label("Files", systemImage: "folder") }
                } label: {
                    Image(systemName: "paperclip")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(Theme.raise))
                }
                .accessibilityLabel("Attach")
                TextField(working ? "Message Claude while it works…" : "Message Claude, or / for commands…",
                          text: $prompt, axis: .vertical)
                    .lineLimit(1...6)
                    .font(.system(size: 15.5))
                    .foregroundStyle(Theme.fg)
                    .tint(Theme.accent)
                    .focused($promptFocused)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 20).fill(Theme.raise))
                    .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(promptFocused ? Theme.accent : Theme.line2))
                if working && empty {
                    roundButton("stop.fill", label: "Interrupt", fill: Theme.error.opacity(0.15), ink: Theme.error) {
                        run(.interrupt(agentID: agent.id))
                    }
                } else {
                    if working && attachments.isEmpty {
                        roundButton("clock", label: "Send after This Turn", fill: Theme.raise, ink: Theme.muted) {
                            let text = prompt
                            run(.queuePrompt(agentID: agent.id, text: text)) { prompt = "" }
                        }
                    }
                    let ready = !empty || suggestion != nil
                    roundButton("arrow.up", label: working ? "Send Now" : "Send", fill: ready ? Theme.accent : Theme.raise,
                                ink: ready ? Theme.accentInk : Theme.faint) {
                        if empty, let suggestion { prompt = suggestion }
                        send(to: agent)
                    }
                    .disabled(!ready)
                }
            }
        }
        .disabled(busy || client.status != .connected)
        .photosPicker(isPresented: $pickingPhotos, selection: $photoItems, maxSelectionCount: 6, matching: .images)
        .onChange(of: photoItems) { _, items in loadPhotos(items) }
        .fileImporter(isPresented: $pickingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            for url in urls {
                switch PendingAttachment.file(at: url) {
                case .success(let item): add(item)
                case .failure(let e): error = e.message
                }
            }
        }
    }

    /// The `/` menu: tap a command to send it, or to fill it in when it takes text.
    private func commandMenu(_ list: [RemoteCommand], agent: RemoteAgent) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(list, id: \.name) { command in
                    Button {
                        if command.takesArgument == true && prompt.lowercased() != "/\(command.name)" {
                            prompt = "/\(command.name) "
                        } else {
                            prompt = "/\(command.name)"
                            send(to: agent)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("/" + command.name).font(Theme.monoSmall).foregroundStyle(Theme.fg)
                            Text(command.detail).font(.system(size: 12.5)).foregroundStyle(Theme.muted).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxHeight: 230)
        .fixedSize(horizontal: false, vertical: true)
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.pane))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.line))
    }

    /// Messages held on the Mac until Claude's turn ends: send one now, or drop it.
    private func waitingList(_ items: [String], agent: RemoteAgent) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, text in
                HStack(spacing: 10) {
                    Image(systemName: "clock").font(.system(size: 12)).foregroundStyle(Theme.faint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(text).font(.system(size: 14)).foregroundStyle(Theme.fg).lineLimit(2)
                        Text("Sends when Claude finishes this turn").font(.system(size: 11.5)).foregroundStyle(Theme.faint)
                    }
                    Spacer(minLength: 4)
                    Button { run(.sendWaitingNow(agentID: agent.id, index: index)) } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Theme.accentInk)
                            .frame(width: 32, height: 32)
                            .background(Circle().fill(Theme.accent))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Send Now")
                    Button { run(.dropWaiting(agentID: agent.id, index: index)) } label: {
                        Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted)
                            .frame(width: 30, height: 30)
                    }
                    .accessibilityLabel("Don't Send")
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 14).fill(Theme.pane))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.line))
            }
        }
    }

    /// Claude numbers pictures per session (`[Image #3]`); the next one gets the number after those already sent.
    private var nextImageNumber: Int {
        (client.transcripts[agentID] ?? []).filter { $0.kind == .user }.reduce(0) { $0 + ($1.images?.count ?? 0) } + 1
    }

    private func send(to agent: RemoteAgent) {
        let text = prompt
        if attachments.isEmpty {
            run(.sendPrompt(agentID: agent.id, text: text)) { prompt = "" }
        } else {
            let files = attachments.map { RemoteFile(name: $0.name, data: $0.data) }
            run(.sendFiles(agentID: agent.id, text: text, files: files)) {
                prompt = ""
                attachments = []
            }
        }
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        photoItems = []
        Task {
            for (i, item) in items.enumerated() {
                guard let data = try? await item.loadTransferable(type: Data.self),
                      let photo = PendingAttachment.photo(data, index: attachments.count + i + 1) else {
                    error = "Couldn't load a photo."
                    continue
                }
                add(photo)
            }
        }
    }

    private func add(_ item: PendingAttachment) {
        let total = attachments.reduce(0) { $0 + $1.data.count } + item.data.count
        guard total <= PendingAttachment.maxTotalBytes else {
            error = "Attachments are limited to 40 MB per message."
            return
        }
        attachments.append(item)
    }

    private func roundButton(_ symbol: String, label: String, fill: ThemeColor, ink: ThemeColor,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(ink)
                .frame(width: 40, height: 40)
                .background(Circle().fill(fill))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func run(_ action: RemoteAction, then done: @escaping () -> Void = {}) {
        busy = true
        error = nil
        Task {
            do {
                try await client.perform(action)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                done()
            } catch {
                self.error = error.localizedDescription
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
            busy = false
        }
    }
}

/// One conversation item: your prompt (right), Claude's reply (left), a tool call or a note.
struct EntryView: View {
    let entry: RemoteEntry
    var result: RemoteEntry?
    var running = false
    /// For an Agent/Task call: the subagent's steps and whether it's done.
    var steps: [RemoteEntry]?
    var finished: Bool?
    var agentWorking = false
    /// Opens a subagent's own screen (by its Agent entry id).
    var openSubagent: ((String) -> Void)?

    var body: some View {
        switch entry.kind {
        case .user:
            HStack {
                Spacer(minLength: 48)
                VStack(alignment: .trailing, spacing: 6) {
                    if entry.pending == true {
                        Label("Queued · Claude reads it at its next step", systemImage: "clock")
                            .font(.system(size: 11.5)).foregroundStyle(Theme.faint)
                    } else if entry.queued == true {
                        Text("Sent while Claude worked").font(.system(size: 11.5)).foregroundStyle(Theme.faint)
                    }
                    if let images = entry.images { ImageGallery(images: images, alignment: .trailing) }
                    if !entry.text.isEmpty {
                        ProseText(text: entry.text)
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .background(RoundedRectangle(cornerRadius: 16)
                                .fill(Theme.accent.opacity(entry.pending == true ? 0.08 : 0.22)))
                            .overlay(RoundedRectangle(cornerRadius: 16)
                                .strokeBorder(Theme.accent.opacity(0.35),
                                              style: StrokeStyle(lineWidth: 1, dash: entry.pending == true ? [4, 3] : [])))
                    }
                }
            }
        case .assistant:
            VStack(alignment: .leading, spacing: 10) {
                MarkdownText(text: entry.text)
                if let images = entry.images { ImageGallery(images: images) }
            }
                .frame(maxWidth: .infinity, alignment: .leading)
        case .tool where entry.tool == "Agent" || entry.tool == "Task":
            SubagentCard(entry: entry, result: result, steps: steps ?? [], finished: finished, agentWorking: agentWorking,
                         open: openSubagent.map { open in { open(entry.id) } })
        case .tool:
            ToolCard(entry: entry, result: result, running: running, icon: Self.icon(entry.tool))
        case .result:
            EmptyView()
        case .note where entry.tool == "turn":
            // "Worked for 2m 4s · done 9:30 AM", as the terminal prints after each turn.
            HStack(spacing: 6) {
                Image(systemName: "asterisk").font(.system(size: 10, weight: .bold))
                Text(entry.text + (entry.date.map { " · done " + $0.formatted(date: .omitted, time: .shortened) } ?? ""))
            }
            .font(.system(size: 12.5))
            .foregroundStyle(Theme.faint)
            .frame(maxWidth: .infinity, alignment: .leading)
        case .note where entry.text.isEmpty:
            EmptyView()
        case .note:
            Text(entry.text)
                .font(.system(size: 12.5, weight: .medium))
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

/// A subagent like the terminal shows it: its task, "Running · 5 tool uses" or "Done · 12 tool uses · 1m 4s", and its
/// latest steps nested under it ("+9 more tool uses" above them). Tap to see every step and its final report.
private struct SubagentCard: View {
    let entry: RemoteEntry
    let result: RemoteEntry?
    let steps: [RemoteEntry]
    let finished: Bool?
    let agentWorking: Bool
    /// Opens the subagent's screen; without it, a tap expands the card.
    var open: (() -> Void)?
    @State private var expanded = false

    private var tools: [RemoteEntry] { steps.filter { $0.kind == .tool } }
    private var done: Bool { finished ?? (result != nil || !agentWorking) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "person.2")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 14)
                (Text("Agent").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.fg)
                    + Text(entry.text.isEmpty ? "" : "  " + entry.text).font(.system(size: 13)).foregroundStyle(Theme.muted))
                    .lineLimit(expanded ? nil : 2)
                Spacer(minLength: 4)
                if open != nil {
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.faint)
                }
            }
            HStack(spacing: 6) {
                if done {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 11)).foregroundStyle(Theme.done)
                } else {
                    ProgressView().controlSize(.mini).tint(Theme.working)
                }
                Text(statusLine)
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(done ? Theme.muted : Theme.working)
            }
            if !steps.isEmpty { stepList }
            // A background subagent's result is only Claude Code's launch notice, not its report.
            if expanded, let result, !result.text.isEmpty, !result.text.hasPrefix("Async agent launched") {
                Text(result.text)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.muted)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.bg))
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9).fill(Theme.pane))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(done ? Theme.line : Theme.working.opacity(0.45)))
        .contentShape(Rectangle())
        .onTapGesture {
            if let open { open() } else { withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() } }
        }
    }

    private var statusLine: String {
        let count = tools.count
        var parts = [done ? "Done" : "Running", "\(count) tool use\(count == 1 ? "" : "s")"]
        // Up to its last step: a background subagent's result arrives as soon as it starts.
        let end = [result?.date, steps.last?.date].compactMap { $0 }.max()
        if done, let start = entry.date, let end, end.timeIntervalSince(start) >= 1 {
            parts.append(Durations.short(end.timeIntervalSince(start)))
        }
        return parts.joined(separator: " · ")
    }

    /// `/Users/…/agent-tiles/Shared/RemoteProtocol.swift` → `Shared/RemoteProtocol.swift`.
    static func short(_ text: String) -> String {
        guard text.hasPrefix("/"), !text.contains(" ") else { return text }
        let parts = text.split(separator: "/")
        return parts.count > 2 ? parts.suffix(2).joined(separator: "/") : text
    }

    /// Collapsed: the last 3 tool uses. Expanded: every step, with the subagent's own messages.
    private var stepList: some View {
        let shown = expanded ? steps : Array(tools.suffix(3))
        let hidden = expanded ? 0 : tools.count - shown.count
        return VStack(alignment: .leading, spacing: 5) {
            if hidden > 0 {
                Text("+\(hidden) more tool use\(hidden == 1 ? "" : "s")")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.faint)
            }
            ForEach(shown) { step in
                if step.kind == .tool {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: EntryView.icon(step.tool))
                            .font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Theme.faint).frame(width: 12)
                        (Text(step.tool ?? "Tool").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.muted)
                            + Text(step.text.isEmpty ? "" : "  " + Self.short(step.text)).font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Theme.faint))
                            .lineLimit(expanded ? 3 : 1)
                    }
                } else if step.kind == .assistant {
                    Text(step.text)
                        .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                        .lineLimit(expanded ? 12 : 2)
                }
            }
        }
        .padding(.leading, 10)
        .overlay(alignment: .leading) { Theme.line2.frame(width: 1.5) }
    }
}

/// A tool call like the terminal shows it: name and input, then a preview of its output (or its diff or to-do list).
/// Tap to see all of it.
private struct ToolCard: View {
    let entry: RemoteEntry
    let result: RemoteEntry?
    let running: Bool
    let icon: String
    @State private var expanded = false

    private static let collapsedLines = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.faint)
                    .frame(width: 14)
                (Text(entry.tool ?? "Tool").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.muted)
                    + Text(entry.text.isEmpty ? "" : "  " + entry.text).font(Theme.monoSmall).foregroundStyle(Theme.faint))
                    .lineLimit(expanded ? nil : 2)
                Spacer(minLength: 4)
                status
            }
            if let detail = entry.detail {
                if entry.detailKind == .todos {
                    todos(detail)
                } else {
                    block(detail, diff: entry.detailKind == .diff)
                }
            }
            if let result {
                if !result.text.isEmpty { block(result.text, diff: false, error: result.isError == true) }
                if let images = result.images { ImageGallery(images: images) }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9).fill(Theme.pane))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(result?.isError == true ? Theme.error.opacity(0.5) : Theme.line))
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() } }
    }

    @ViewBuilder private var status: some View {
        if running {
            ProgressView().controlSize(.mini).tint(Theme.working)
        } else if result?.isError == true {
            Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(Theme.error)
        }
    }

    /// Output or a diff, cut to a few lines until expanded.
    private func block(_ text: String, diff: Bool, error: Bool = false) -> some View {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let shown = expanded ? lines : Array(lines.prefix(Self.collapsedLines))
        let hidden = lines.count - shown.count
        return VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(shown.enumerated()), id: \.offset) { _, line in
                Text(line.isEmpty ? " " : line)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(color(line, diff: diff, error: error))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(background(line, diff: diff))
                    .lineLimit(expanded ? nil : 1)
            }
            if hidden > 0 {
                Text("+\(hidden) more line\(hidden == 1 ? "" : "s"), tap to show")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.faint).padding(.top, 3)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.bg))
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
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(detail.split(separator: "\n").enumerated()), id: \.offset) { _, raw in
                let line = String(raw)
                let done = line.hasPrefix("[x] "), active = line.hasPrefix("[~] ")
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: done ? "checkmark.square.fill" : active ? "arrow.right.square" : "square")
                        .font(.system(size: 12))
                        .foregroundStyle(done ? Theme.done : active ? Theme.working : Theme.faint)
                    Text(String(line.dropFirst(4)))
                        .font(.system(size: 13.5, weight: active ? .semibold : .regular))
                        .foregroundStyle(done ? Theme.faint : Theme.fg)
                        .strikethrough(done)
                }
            }
        }
        .padding(.leading, 2)
    }
}

/// Reply text, set for reading on a phone: inline Markdown (bold, links, `code` in a smaller monospaced face on a
/// tint), roomy lines, a gap between paragraphs, and ``` fences as code blocks.
struct MarkdownText: View {
    let text: String
    var size: CGFloat = 14

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                if segment.isCode {
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(segment.text)
                            .font(.system(size: 12, design: .monospaced))
                            .lineSpacing(3)
                            .foregroundStyle(Theme.fg.opacity(0.88))
                            .textSelection(.enabled)
                            .padding(12)
                    }
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.raise))
                } else {
                    ProseText(text: segment.text, size: size)
                }
            }
        }
    }

    private var segments: [(text: String, isCode: Bool)] {
        text.components(separatedBy: "```").enumerated().flatMap { i, part -> [(String, Bool)] in
            if i % 2 == 1 {
                // Drop the language name on the fence line.
                let body = part.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
                let code = (body.count > 1 ? String(body[1]) : part).trimmingCharacters(in: .newlines)
                return code.isEmpty ? [] : [(code, true)]
            }
            // Paragraphs (blank-line separated) get their own spacing.
            return part.components(separatedBy: "\n\n")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .map { ($0, false) }
        }
    }
}

/// One paragraph of prose with inline Markdown.
struct ProseText: View {
    @Environment(\.themePalette) private var palette
    let text: String
    var size: CGFloat = 14

    var body: some View {
        Text(attributed)
            .font(.system(size: size))
            .lineSpacing(size * 0.3)
            .foregroundStyle(Theme.fg.opacity(0.9))
            .tint(Theme.accent)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var attributed: AttributedString {
        var a = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
        let codeBackground = Theme.raise.color(in: palette, dark: true)
        let codeColor = Theme.fg.color(in: palette, dark: true)
        for run in a.runs where run.inlinePresentationIntent?.contains(.code) == true {
            a[run.range].font = .system(size: size - 2, design: .monospaced)
            a[run.range].backgroundColor = codeBackground
            a[run.range].foregroundColor = codeColor
        }
        // Claude Code's `[Image #1]` labels, as chips like in the terminal prompt.
        var from = a.startIndex
        while let open = a[from...].range(of: "[Image #"), let close = a[open.upperBound...].range(of: "]") {
            let label = open.lowerBound..<close.upperBound
            if String(a[open.upperBound..<close.lowerBound].characters).allSatisfy(\.isNumber) {
                a[label].font = .system(size: size - 1.5, weight: .semibold)
                a[label].foregroundColor = Theme.accent.color(in: palette, dark: true)
                a[label].backgroundColor = Theme.accent.color(in: palette, dark: true).opacity(0.16)
            }
            from = close.upperBound
        }
        return a
    }
}

/// What the agent is doing right now, under the conversation while it works.
private struct LiveRow: View {
    let agent: RemoteAgent

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            StateDot(state: .working, size: 8)
            Text(agent.activity ?? "Working…")
                .font(.system(size: 13.5))
                .foregroundStyle(Theme.working)
                .lineLimit(2)
        }
        .padding(.top, 2)
    }
}
