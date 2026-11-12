import SwiftUI

/// Agent Tiles Assistant: header (scope and New Chat), the conversation, and a composer.
/// `compact` is the version inside the menu bar dropdown: no title or scope picker (a popup would close the
/// dropdown), and an Open in Window button instead.
struct BrainChatView: View {
    var compact = false
    var onOpenWindow: (() -> Void)? = nil
    @Environment(AppStore.self) private var store
    @State private var chat = BrainChat.shared
    @State private var draft = ""
    @FocusState private var inputFocused: Bool

    private static let allProfiles = "all"

    private static let suggestions = [
        "What needs my attention right now?",
        "Summarize what I worked on today",
        "Which projects have I not touched this week?",
        "How do I usually work? Update my habits",
    ]

    var body: some View {
        VStack(spacing: 0) {
            if compact { compactHeader } else { header }
            Theme.line.frame(height: 1)
            if chat.items.isEmpty { emptyState } else { conversation }
            composer
        }
        .background(Theme.bg)
        .onAppear { chat.store = store; inputFocused = true }
        .onReceive(NotificationCenter.default.publisher(for: .agentTilesBrainFocusInput)) { _ in inputFocused = true }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "brain").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.accent)
            Text("Agent Tiles Assistant").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.fg)
            Spacer(minLength: 8)
            ThemedDropdown(selection: chat.scope(in: store)?.uuidString ?? Self.allProfiles,
                           options: [.init(value: Self.allProfiles, title: "All Profiles"), .divider]
                                + store.profiles.map { .init(value: $0.id.uuidString, title: $0.name) }) { value in
                chat.selectScope(UUID(uuidString: value))
            }
            .frame(width: 140)
            .help("All Profiles runs on your default Claude account. A profile focuses the chat on it and runs on its account.")
            SidebarIconButton(systemImage: "square.and.pencil", help: "New chat", size: 24) {
                chat.newConversation()
                inputFocused = true
            }
        }
        .padding(.leading, 34)   // clear of the close button
        .padding(.trailing, 10)
        .frame(height: WindowChrome.topBarHeight)
        .contentShape(Rectangle())
        .gesture(WindowDragGesture())
    }

    private var compactHeader: some View {
        HStack(spacing: 6) {
            Text(chat.scope(in: store).flatMap(store.profile)?.name ?? "All Profiles")
                .font(.system(size: 11.5)).foregroundStyle(Theme.faint)
                .lineLimit(1)
            Spacer(minLength: 6)
            SidebarIconButton(systemImage: "macwindow", help: "Open in window", size: 22) { onOpenWindow?() }
            SidebarIconButton(systemImage: "square.and.pencil", help: "New chat", size: 22) {
                chat.newConversation()
                inputFocused = true
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 5)
    }

    // MARK: Conversation

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(chat.items) { BrainItemRow(item: $0).id($0.id) }
                    if chat.isBusy && !(chat.items.last.map { !$0.done } ?? false) {
                        ThinkingRow().id("thinking")
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 16).padding(.vertical, 14)
            }
            .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: chat.items.last?.text) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: chat.items.count) { _, _ in
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Spacer()
            Text("Ask about any profile, project or session")
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.fg)
            Text("It sees every account's agents and session history, can start and steer sessions, "
                 + "and keeps notes on how you work.")
                .font(.system(size: 12)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 6)
            ForEach(Self.suggestions, id: \.self) { s in
                SuggestionChip(text: s) { chat.send(s) }
            }
            Spacer()
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    // MARK: Composer

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Ask the assistant…", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(Theme.fg)
                .lineLimit(1...8)
                .focused($inputFocused)
                .onSubmit(submit)
                .padding(.vertical, 8).padding(.horizontal, 10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(inputFocused ? Theme.line2 : Theme.line))
            Button(action: chat.isBusy ? chat.stop : submit) {
                Image(systemName: chat.isBusy ? "stop.fill" : "arrow.up")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(canSend || chat.isBusy ? Theme.accentInk : Theme.faint)
                    .frame(width: 32, height: 32)
                    .background(RoundedRectangle(cornerRadius: 8)
                        .fill(canSend || chat.isBusy ? Theme.accent : Theme.raise))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canSend && !chat.isBusy)
            .help(chat.isBusy ? "Stop" : "Send (Return)")
            .accessibilityLabel(chat.isBusy ? "Stop" : "Send")
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Theme.panel)
        .overlay(alignment: .top) { Theme.line.frame(height: 1) }
    }

    private var canSend: Bool { !chat.isBusy && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func submit() {
        guard canSend else { return }
        chat.send(draft)
        draft = ""
    }
}

// MARK: - Rows

private struct BrainItemRow: View {
    let item: BrainChat.Item

    var body: some View {
        switch item.kind {
        case .user:
            HStack {
                Spacer(minLength: 40)
                Text(item.text)
                    .font(.system(size: 13)).foregroundStyle(Theme.fg)
                    .textSelection(.enabled)
                    .padding(.vertical, 7).padding(.horizontal, 11)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Theme.raise))
            }
        case .assistant:
            BrainMessageView(text: item.text, done: item.done)
        case .tool:
            HStack(spacing: 6) {
                if item.done {
                    Image(systemName: item.failed ? "xmark.circle" : "checkmark.circle")
                        .font(.system(size: 10.5))
                        .foregroundStyle(item.failed ? Theme.error : Theme.faint)
                } else {
                    ProgressView().controlSize(.mini).frame(width: 11, height: 11)
                }
                Text(item.text).font(.system(size: 11.5)).foregroundStyle(Theme.faint).lineLimit(1)
            }
        case .error:
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 11)).foregroundStyle(Theme.error)
                Text(item.text).font(.system(size: 12)).foregroundStyle(Theme.error)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .note:
            Text(item.text)
                .font(.system(size: 11)).foregroundStyle(Theme.faint)
                .frame(maxWidth: .infinity)
        }
    }
}

private struct ThinkingRow: View {
    var body: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.mini).frame(width: 11, height: 11)
            Text("Thinking…").font(.system(size: 11.5)).foregroundStyle(Theme.faint)
        }
    }
}

private struct SuggestionChip: View {
    let text: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: 12.5)).foregroundStyle(hovering ? Theme.fg : Theme.muted)
                .padding(.vertical, 7).padding(.horizontal, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(hovering ? Theme.raise : Theme.pane))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
