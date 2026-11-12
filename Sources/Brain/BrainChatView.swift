import AppKit
import SwiftUI

/// The Brain chat: header (account and New Chat), the conversation, and a composer.
struct BrainChatView: View {
    @Environment(AppStore.self) private var store
    @State private var chat = BrainChat.shared
    @State private var draft = ""
    @FocusState private var inputFocused: Bool
    @State private var showHistory = false
    @State private var commandIndex = 0

    private static let allProfiles = "all"

    private static let suggestions = [
        "What needs my attention right now?",
        "Summarize what I worked on today",
        "Which projects have I not touched this week?",
        "How do I usually work? Update my habits",
    ]

    var body: some View {
        VStack(spacing: 0) {
            header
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
            SidebarIconButton(systemImage: "clock.arrow.circlepath", help: "Chat history", size: 24,
                              isOn: showHistory) {
                showHistory.toggle()
            }
            .themedPopup(isPresented: $showHistory, alignment: .trailing) {
                BrainHistoryList(chat: chat, store: store) {
                    showHistory = false
                    inputFocused = true
                }
            }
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

    /// The message box (send button inside), with the model and effort chip and the account's usage ring below.
    private var composer: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if !commands.isEmpty { commandMenu }
            HStack(alignment: .bottom, spacing: 6) {
                TextField("Ask the assistant, or type / for commands…", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.fg)
                    .lineLimit(1...8)
                    .focused($inputFocused)
                    .onSubmit(submit)
                    .onKeyPress(.return, phases: .down) { press in
                        if press.modifiers.contains(.shift) {
                            // Shift-Return adds a line at the cursor; Return alone sends.
                            NSApp.sendAction(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), to: nil, from: nil)
                            return .handled
                        }
                        guard let command = selectedCommand else { return .ignored }
                        complete(command)
                        return .handled
                    }
                    .onKeyPress(.tab) {
                        guard let command = selectedCommand else { return .ignored }
                        complete(command)
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        guard !commands.isEmpty else { return .ignored }
                        commandIndex = (commandIndex - 1 + commands.count) % commands.count
                        return .handled
                    }
                    .onKeyPress(.downArrow) {
                        guard !commands.isEmpty else { return .ignored }
                        commandIndex = (commandIndex + 1) % commands.count
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        // Esc closes the command menu first; otherwise the panel stops the reply or hides.
                        guard !commands.isEmpty else { return .ignored }
                        draft = ""
                        return .handled
                    }
                    .onChange(of: draft) { _, _ in commandIndex = 0 }
                    .padding(.vertical, 7)
                Button(action: chat.isBusy ? chat.stop : submit) {
                    Image(systemName: chat.isBusy ? "stop.fill" : "arrow.up")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(canSend || chat.isBusy ? Theme.accentInk : Theme.faint)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(canSend || chat.isBusy ? Theme.accent : Theme.raise))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(!canSend && !chat.isBusy)
                .help(chat.isBusy ? "Stop (Esc)" : "Send (Return) · New line (Shift-Return) · Commands (/)")
                .accessibilityLabel(chat.isBusy ? "Stop" : "Send")
                .padding(.bottom, 3)
            }
            .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.pane))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(inputFocused ? Theme.line2 : Theme.line))
            .contentShape(Rectangle())
            .onTapGesture { inputFocused = true }

            HStack(spacing: 10) {
                Spacer(minLength: 0)
                ModelEffortChip(chat: chat)
                UsageRing(directory: chat.accountDirectory(in: store))
            }
            .padding(.horizontal, 4)
        }
        .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 8)
        .background(Theme.panel)
        .overlay(alignment: .top) { Theme.line.frame(height: 1) }
    }

    private var canSend: Bool { !chat.isBusy && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func submit() {
        guard canSend else { return }
        let text = draft
        draft = ""
        if !BrainCommand.run(text, chat: chat, store: store) { chat.send(text) }
    }

    // MARK: Slash Commands

    private var commands: [BrainCommand] { BrainCommand.suggestions(for: draft) }

    private var selectedCommand: BrainCommand? {
        let list = commands
        return list.isEmpty ? nil : list[min(commandIndex, list.count - 1)]
    }

    /// Return or Tab on a menu row: a command that takes an argument is filled in for typing it; one that
    /// doesn't, or one already typed in full ("/stats" then Return), runs right away.
    private func complete(_ command: BrainCommand) {
        if command.argument != nil && draft.lowercased() != "/\(command.name)" {
            draft = "/\(command.name) "
        } else {
            draft = "/\(command.name)"
            submit()
        }
    }

    private var commandMenu: some View {
        let list = commands
        let selected = min(commandIndex, list.count - 1)
        return VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(list.enumerated()), id: \.element.id) { index, command in
                CommandRow(command: command, selected: index == selected) {
                    complete(command)
                    inputFocused = true
                }
            }
        }
        .padding(4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.pane))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line))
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

/// "/stats [profile]   Plan usage and tokens for the last 7 days"
private struct CommandRow: View {
    let command: BrainCommand
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Text("/" + command.name).foregroundStyle(Theme.fg)
                    if let argument = command.argument { Text(argument).foregroundStyle(Theme.faint) }
                }
                .font(Theme.monoSmall)
                .frame(width: 140, alignment: .leading)
                Text(command.summary).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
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

/// "Sonnet 5.5  Medium": the chat's model (bright) and effort (muted). Opens a picker for both.
private struct ModelEffortChip: View {
    let chat: BrainChat
    @State private var open = false
    @State private var hovering = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 5) {
                Text(AssistantSettings.modelTitle(chat.model)).foregroundStyle(hovering ? Theme.fg : Theme.muted)
                Text(AssistantSettings.effortTitle(chat.effort)).foregroundStyle(Theme.faint)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(Theme.faint)
            }
            .font(.system(size: 11.5))
            .padding(.horizontal, 6).frame(height: 22)
            .background(RoundedRectangle(cornerRadius: 5).fill(hovering || open ? Theme.raise : ThemeColor.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .disabled(chat.isBusy)
        .help(chat.isBusy ? "Change after this reply" : "Model and effort for this chat")
        .themedPopup(isPresented: $open, alignment: .trailing) {
            VStack(alignment: .leading, spacing: 0) {
                SectionLabel(title: "Model").padding(.horizontal, 8).padding(.top, 6).padding(.bottom, 3)
                ForEach(AssistantSettings.models, id: \.value) { option in
                    ThemedMenuRow(item: .button(option.title, checked: chat.model == option.value) {}, showsCheck: true) {
                        chat.setModel(option.value)
                    }
                }
                MenuDivider()
                SectionLabel(title: "Effort").padding(.horizontal, 8).padding(.top, 4).padding(.bottom, 3)
                ForEach(AssistantSettings.efforts, id: \.value) { option in
                    ThemedMenuRow(item: .button(option.title, checked: chat.effort == option.value) {}, showsCheck: true) {
                        chat.setEffort(option.value)
                    }
                }
            }
            .frame(width: 200)
        }
    }
}

/// The chat account's 5-hour usage as a small ring; hover for the numbers.
private struct UsageRing: View {
    let directory: URL
    @Environment(AppStore.self) private var store

    var body: some View {
        let status = store.usage[directory.standardizedFileURL.path]
        let usage: (five: Double, week: Double)? = {
            if case .loaded(let u)? = status { return (u.fiveHourPercent, u.weeklyPercent) }
            return nil
        }()
        let percent = min(100, max(0, usage?.five ?? 0))
        let color = percent >= 90 ? Theme.error : percent >= 75 ? Theme.attention : Theme.accent
        ZStack {
            Circle().stroke(Theme.raise, lineWidth: 2.5)
            Circle().trim(from: 0, to: percent / 100)
                .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 14, height: 14)
        .padding(4)
        .contentShape(Rectangle())
        .help(usage.map { "\(ClaudeAccounts.displayPath(directory)): 5-hour \(Int($0.five.rounded()))% · Weekly \(Int($0.week.rounded()))%" }
              ?? "\(ClaudeAccounts.displayPath(directory)): usage not loaded yet")
        .accessibilityLabel(usage.map { "Usage, 5-hour \(Int($0.five.rounded())) percent" } ?? "Usage not loaded")
    }
}
