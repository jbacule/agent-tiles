import SwiftUI

struct SubagentRef: Identifiable { let id: String }

/// One subagent's full conversation: its task, every step with its output, and its messages (its last one is the
/// report it gave Claude).
/// Messages typed here go to the main Claude, which passes them on to the subagent (Claude Code has no outside way to
/// type to a subagent directly); the subagent's reply shows here when it answers. Open in Terminal switches the agent
/// screen to its live terminal, where the subagent view can be used directly.
struct SubagentView: View {
    @Environment(RemoteClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    let agentID: UUID
    /// The main conversation's Agent/Task entry that started the subagent.
    let parentEntryID: String
    let openInTerminal: () -> Void

    @State private var message = ""
    @State private var busy = false
    @State private var error: String?
    @State private var sent = false
    @State private var taskExpanded = false
    @FocusState private var focused: Bool

    private var all: [RemoteEntry] { client.transcripts[agentID] ?? [] }
    private var parent: RemoteEntry? { all.first { $0.id == parentEntryID } }
    private var entries: [RemoteEntry] { all.filter { $0.subagent == parentEntryID } }
    private var status: RemoteEntry? { entries.last { $0.kind == .note && $0.finished != nil } }
    private var agent: RemoteAgent? { client.agent(agentID) }
    /// The subagent's own id, for the message to the main Claude.
    private var subagentID: String? { status?.tool }

    var body: some View {
        VStack(spacing: 0) {
            header
            Theme.line.frame(height: 1)
            conversation
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { composer }
        .background(Theme.panel.ignoresSafeArea())
    }

    // MARK: Header

    private var header: some View {
        let done = status?.finished ?? false
        let tools = entries.filter { $0.kind == .tool }.count
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "person.2").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.accent)
                Text("Subagent").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.muted)
                if done {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(Theme.done)
                } else {
                    ProgressView().controlSize(.mini).tint(Theme.working)
                }
                Text((done ? "Done" : "Running") + " · \(tools) tool use\(tools == 1 ? "" : "s")")
                    .font(.system(size: 13).monospacedDigit())
                    .foregroundStyle(done ? Theme.faint : Theme.working)
                Spacer()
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
            Text(parent?.text.isEmpty == false ? parent!.text : "Subagent")
                .font(.system(size: 19, weight: .bold))
                .foregroundStyle(Theme.fg)
                .lineLimit(2)
            HStack(spacing: 6) {
                if let type = status?.text, !type.isEmpty { Badge(text: type) }
                if let model = entries.last(where: { $0.model != nil })?.model { Badge(text: model) }
                Spacer()
                Button {
                    openInTerminal()
                } label: {
                    Label("Open in Terminal", systemImage: "terminal")
                }
                .buttonStyle(TileButtonStyle(compact: true))
            }
        }
        .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 12)
    }

    // MARK: Conversation

    private var conversation: some View {
        let list = entries
        let results = Dictionary(list.compactMap { e in e.parentID.map { ($0, e) } }, uniquingKeysWith: { _, last in last })
        let firstUser = list.first { $0.kind == .user }?.id
        let lastTool = list.last { $0.kind == .tool }?.id
        let done = status?.finished ?? false
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if list.isEmpty {
                        Text("No steps yet.")
                            .font(.system(size: 14)).foregroundStyle(Theme.faint)
                            .frame(maxWidth: .infinity).padding(.top, 40)
                    }
                    ForEach(list.filter { $0.kind != .result && $0.kind != .note }) { entry in
                        if entry.id == firstUser {
                            taskCard(entry.text)
                        } else {
                            EntryView(entry: entry, result: results[entry.id],
                                      running: !done && entry.id == lastTool && results[entry.id] == nil)
                        }
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .readableWidth()
                .padding(.horizontal, 16).padding(.vertical, 14)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: list.last?.id) { _, _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
            .onAppear {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
    }

    /// The prompt the subagent was given, folded to a few lines.
    private func taskCard(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SectionLabel(title: "Task")
                Image(systemName: taskExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.faint)
            }
            ProseText(text: text, size: 13.5)
                .lineLimit(taskExpanded ? nil : 4)
        }
        .card(padding: 12)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { taskExpanded.toggle() } }
    }

    // MARK: Message box

    private var composer: some View {
        let empty = message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let blocked = agent?.state == .needsYou
        return VStack(alignment: .leading, spacing: 6) {
            if let error {
                Text(error).font(.system(size: 13)).foregroundStyle(Theme.error)
            } else {
                Text(sent ? "Sent to Claude to pass on. The reply shows here when the subagent answers."
                     : "Claude passes your message on to this subagent.")
                    .font(.system(size: 12)).foregroundStyle(Theme.faint)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(blocked ? "Answer Claude's request first" : "Message this subagent…", text: $message,
                          axis: .vertical)
                    .lineLimit(1...6)
                    .font(.system(size: 15.5))
                    .foregroundStyle(Theme.fg)
                    .tint(Theme.accent)
                    .focused($focused)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 20).fill(Theme.raise))
                    .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(focused ? Theme.accent : Theme.line2))
                Button(action: send) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(empty ? Theme.faint : Theme.accentInk)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(empty ? Theme.raise : Theme.accent))
                }
                .buttonStyle(.plain)
                .disabled(empty)
                .accessibilityLabel("Send")
            }
            .disabled(busy || blocked || client.status != .connected)
        }
        .readableWidth()
        .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 8)
        .background(Theme.panel)
        .overlay(alignment: .top) { Theme.line.frame(height: 1) }
    }

    private func send() {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let name = parent?.text.isEmpty == false ? "\"\(parent!.text)\"" : "the subagent"
        let id = subagentID.map { " (agent ID \($0))" } ?? ""
        let forward = "Send this message to the \(name) subagent\(id), as is, and show me its reply:\n\n\(text)"
        busy = true
        error = nil
        Task {
            do {
                try await client.perform(.sendPrompt(agentID: agentID, text: forward))
                message = ""
                sent = true
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}
