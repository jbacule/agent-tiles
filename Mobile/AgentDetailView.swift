import SwiftUI

/// One agent, two ways: Terminal mirrors its Mac terminal live (tap to type, with Esc, Tab and arrows), and Chat
/// shows its conversation (prompts, replies, tool calls) with a message box. While Claude works, a chat message is
/// queued for after the current turn, and Interrupt stops the turn (Esc). Permission requests show in both.
struct AgentDetailView: View {
    @Environment(RemoteClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    let agentID: UUID
    @State private var prompt = ""
    @State private var busy = false
    @State private var error: String?
    @State private var confirmStop = false
    @FocusState private var promptFocused: Bool
    @AppStorage("agent.mode") private var mode = Mode.terminal

    enum Mode: String, CaseIterable {
        case terminal = "Terminal"
        case chat = "Chat"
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
                    Button("Close") { dismiss() }.buttonStyle(TileButtonStyle(compact: true))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.panel.ignoresSafeArea())
        .onAppear { follow(mode) }
        .onChange(of: mode) { _, new in follow(new) }
        .onDisappear {
            client.watch(nil)
            client.mirror(nil)
            client.terminalSink = nil
        }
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
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text("· " + Durations.timing(agent, now: context.date))
                        .font(.system(size: 13.5).monospacedDigit()).foregroundStyle(Theme.faint)
                }
                Spacer()
                Button(confirmStop ? "Tap Again to Stop" : "Stop Session") {
                    if confirmStop {
                        run(.stop(agentID: agent.id)) { dismiss() }
                    } else {
                        confirmStop = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { confirmStop = false }
                    }
                }
                .buttonStyle(TileButtonStyle(kind: .destructive, compact: true))
                .disabled(busy || client.status != .connected)
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Theme.raise))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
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
    }

    // MARK: Conversation

    private func conversation(_ agent: RemoteAgent) -> some View {
        let entries = client.transcripts[agentID]
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if let entries {
                        if entries.isEmpty {
                            Text("No messages yet.")
                                .font(.system(size: 14)).foregroundStyle(Theme.faint)
                                .frame(maxWidth: .infinity).padding(.top, 40)
                        }
                        ForEach(entries) { EntryView(entry: $0) }
                    } else {
                        HStack(spacing: 10) {
                            ProgressView().tint(Theme.accent)
                            Text(client.status == .connected ? "Loading the conversation…" : "Not connected to your Mac.")
                                .font(.system(size: 14)).foregroundStyle(Theme.muted)
                        }
                        .frame(maxWidth: .infinity).padding(.top, 40)
                    }
                    if agent.state == .working { LiveRow(agent: agent) }
                    Color.clear.frame(height: 1).id(Self.bottomID)
                }
                .padding(.horizontal, 16).padding(.vertical, 14)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: entries?.last?.id) { _, _ in
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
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
        .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 8)
        .background(Theme.panel)
        .overlay(alignment: .top) { Theme.line.frame(height: 1) }
    }

    private func requestCard(_ agent: RemoteAgent, _ request: RemoteAgent.Request) -> some View {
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
                Text("Questions are answered on your Mac, where you can see every option.")
                    .font(.system(size: 13)).foregroundStyle(Theme.muted)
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
        let empty = prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let working = agent.state == .working
        return HStack(alignment: .bottom, spacing: 8) {
            TextField(working ? "Queue a message for Claude…" : "Message Claude…", text: $prompt, axis: .vertical)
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
                roundButton("arrow.up", label: "Send", fill: empty ? Theme.raise : Theme.accent,
                            ink: empty ? Theme.faint : Theme.accentInk) {
                    let text = prompt
                    run(.sendPrompt(agentID: agent.id, text: text)) { prompt = "" }
                }
                .disabled(empty)
            }
        }
        .disabled(busy || client.status != .connected)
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
private struct EntryView: View {
    let entry: RemoteEntry

    var body: some View {
        switch entry.kind {
        case .user:
            HStack {
                Spacer(minLength: 48)
                Text(entry.text)
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.fg)
                    .textSelection(.enabled)
                    .padding(.horizontal, 13).padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 16).fill(Theme.accent.opacity(0.22)))
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.accent.opacity(0.35)))
            }
        case .assistant:
            MarkdownText(text: entry.text)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .tool:
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: Self.icon(entry.tool))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.faint)
                    .frame(width: 14)
                (Text(entry.tool ?? "Tool").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.muted)
                    + Text(entry.text.isEmpty ? "" : "  " + entry.text).font(Theme.monoSmall).foregroundStyle(Theme.faint))
                    .lineLimit(2)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9).fill(Theme.pane))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.line))
        case .note:
            Text(entry.text)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Theme.faint)
                .frame(maxWidth: .infinity)
        }
    }

    private static func icon(_ tool: String?) -> String {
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

/// Reply text: inline Markdown (bold, code, links), with ``` fences shown as code blocks.
private struct MarkdownText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                if segment.isCode {
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(segment.text)
                            .font(Theme.monoSmall)
                            .foregroundStyle(Theme.fg)
                            .textSelection(.enabled)
                            .padding(10)
                    }
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.raise))
                } else {
                    Text(Self.attributed(segment.text))
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.fg)
                        .tint(Theme.accent)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var segments: [(text: String, isCode: Bool)] {
        text.components(separatedBy: "```").enumerated().compactMap { i, part in
            if i % 2 == 1 {
                // Drop the language name on the fence line.
                let body = part.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
                let code = body.count > 1 ? String(body[1]) : part
                let trimmed = code.trimmingCharacters(in: .newlines)
                return trimmed.isEmpty ? nil : (trimmed, true)
            }
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : (trimmed, false)
        }
    }

    private static func attributed(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text,
                               options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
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
