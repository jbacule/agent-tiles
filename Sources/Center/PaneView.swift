import SwiftUI

/// One terminal pane: header, terminal body (or, for Claude, its conversation as a chat), and a permission card
/// when Claude needs approval.
struct PaneView: View {
    @Environment(AppStore.self) private var store
    let terminal: TerminalSession
    let isActive: Bool

    @State private var size: CGSize = .zero
    @State private var dropEdge: PaneDropEdge?

    private static let radius: CGFloat = 7

    var body: some View {
        let needsYou = terminal.state == .needsYou

        VStack(spacing: 0) {
            PaneHeader(terminal: terminal)
            Theme.line.frame(height: 1)
            if terminal.showsChat && terminal.isAgent {
                PaneChatView(terminal: terminal, isActive: isActive)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TerminalHostView(terminalID: terminal.id, isActive: isActive)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if needsYou {
                if let questions = terminal.pendingPermission?.questions {
                    QuestionCard(terminalID: terminal.id, questions: questions)
                } else {
                    PermissionCard(terminalID: terminal.id, permission: terminal.pendingPermission)
                }
            }
        }
        .background(Theme.pane)
        .clipShape(RoundedRectangle(cornerRadius: Self.radius))
        .overlay(
            RoundedRectangle(cornerRadius: Self.radius)
                .strokeBorder(needsYou ? Theme.attention : (isActive ? Theme.line2 : Theme.line), lineWidth: 1)
        )
        .overlay {
            if isActive && !needsYou {
                // Faint accent ring outside the border.
                RoundedRectangle(cornerRadius: Self.radius + 1)
                    .stroke(Theme.accent.opacity(0.14), lineWidth: 1)
                    .padding(-1)
                    .allowsHitTesting(false)
            }
        }
        .overlay { PaneDropOverlay(edge: dropEdge) }
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { store.activateTerminalIfNeeded(terminal.id) })
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .onDrop(of: [WorkspaceDrag.type],
                delegate: PaneDropDelegate(store: store, terminalID: terminal.id, profileID: terminal.profileID,
                                           size: size, edge: $dropEdge))
    }
}

private struct PaneHeader: View {
    @Environment(AppStore.self) private var store
    let terminal: TerminalSession

    var body: some View {
        let tab = store.tab(containing: terminal.id)
        let paneCount = tab?.layout.terminalIDs.count ?? 1
        let isMaximized = tab?.maximizedPane == terminal.id
        let project = store.project(terminal.projectID)
        let meta = [project?.name, project?.gitBranch].compactMap { $0 }.joined(separator: " · ")

        HStack(spacing: 8) {
            StateDot(state: terminal.state)
            Text(terminal.title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.fg)
                .lineLimit(1)
                .truncationMode(.tail)
            if !meta.isEmpty {
                Text(meta)
                    .font(Theme.monoSmall)
                    .foregroundStyle(Theme.faint)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(-1)
            }
            StateChip(state: terminal.state)
            Spacer(minLength: 0)
            if terminal.isAgent { ViewModeToggle(terminal: terminal) }
            HStack(spacing: 0) {
                if isMaximized {
                    Button { store.toggleMaximized(terminal.id) } label: {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                    }
                    .help("Restore split" + ShortcutStore.shared.hint(.toggleMaximize))
                }
                PaneMenu(terminal: terminal, isMaximized: isMaximized, inSplit: paneCount > 1)
                Button { store.kill(terminal.id) } label: {
                    Image(systemName: "xmark")
                }
                .help("End terminal" + ShortcutStore.shared.hint(.endTerminal))
            }
            .buttonStyle(IconButtonStyle(size: 24))
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .frame(height: 30)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { store.toggleMaximized(terminal.id) }
        // Drag the header to move the pane: onto another pane's edge, a tab, or the end of the tab bar.
        .onDrag { WorkspaceDrag.begin(.pane(terminal.id), profileID: terminal.profileID) }
        .help("Drag to move · double-click to maximize")
    }
}

/// `…` menu in a pane header: split, maximize, move and background actions.
private struct PaneMenu: View {
    @Environment(AppStore.self) private var store
    let terminal: TerminalSession
    let isMaximized: Bool
    let inSplit: Bool

    var body: some View {
        ThemedMenu(items: {
            [
                .button("Split Right", icon: "rectangle.split.2x1", shortcut: .splitRight) {
                    store.split(terminal.id, mode: .splitRight)
                },
                .button("Split Down", icon: "rectangle.split.1x2", shortcut: .splitDown) {
                    store.split(terminal.id, mode: .splitDown)
                },
                .divider,
                .button(isMaximized ? "Restore Split" : "Maximize Pane",
                        icon: isMaximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                        shortcut: .toggleMaximize, disabled: !inSplit) {
                    store.toggleMaximized(terminal.id)
                },
                .button("Move to New Tab", icon: "macwindow.badge.plus", shortcut: .movePaneToNewTab, disabled: !inSplit) {
                    store.movePaneToNewTab(terminal.id, in: terminal.profileID)
                },
                .divider,
                .button(terminal.showsChat ? "Show Terminal" : "Show Chat",
                        icon: terminal.showsChat ? "terminal" : "bubble.left.and.text.bubble.right",
                        shortcut: .toggleChat, disabled: !terminal.isAgent) {
                    store.toggleChat(terminal.id)
                },
                .button("Send to Background", icon: "arrow.down.right.square", shortcut: .sendPaneToBackground) {
                    store.detach(terminal.id)
                },
                .button("End Terminal", icon: "xmark", shortcut: .endTerminal, destructive: true) {
                    store.kill(terminal.id)
                },
            ]
        }) {
            EllipsisMenuLabel(size: 24)
        }
        .help("Pane actions")
    }
}

/// Terminal | Chat, as two small icon segments in a Claude pane's header.
private struct ViewModeToggle: View {
    @Environment(AppStore.self) private var store
    let terminal: TerminalSession

    var body: some View {
        HStack(spacing: 1) {
            segment("terminal", chat: false, help: "Terminal")
            segment("bubble.left.and.text.bubble.right", chat: true, help: "Chat: the conversation, with pictures")
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
        .padding(.trailing, 4)
    }

    private func segment(_ icon: String, chat: Bool, help: String) -> some View {
        let on = terminal.showsChat == chat
        return Button {
            if !on { store.toggleChat(terminal.id) }
        } label: {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(on ? Theme.fg : Theme.faint)
                .frame(width: 24, height: 18)
                .background(RoundedRectangle(cornerRadius: 4).fill(on ? Theme.raise : ThemeColor.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help + ShortcutStore.shared.hint(.toggleChat))
        .accessibilityLabel(help)
    }
}

/// Mockup `.st`: state label in mono with a soft tinted background.
private struct StateChip: View {
    let state: AgentState

    var body: some View {
        let (fg, bg): (ThemeColor, ThemeColor) = switch state {
        case .shell: (Theme.muted, Theme.raise)
        case .idle: (Theme.idle, Theme.raise)
        default: (Theme.color(for: state), Theme.color(for: state).opacity(0.13))
        }
        Text(state.label)
            .font(Theme.monoSmall)
            .foregroundStyle(fg)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4).fill(bg))
    }
}

/// Claude asked questions (`AskUserQuestion`). They are answered in the terminal above, where each choice is
/// visible; this card only lists them. Never sends keys: 1/2/3 would pick or cancel answers blindly.
private struct QuestionCard: View {
    @Environment(AppStore.self) private var store
    let terminalID: UUID
    let questions: [AgentQuestion]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(questions.count == 1 ? "Claude has a question" : "Claude has questions")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.attention)
                .padding(.bottom, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(questions.enumerated()), id: \.offset) { index, q in
                        question(index + 1, q)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 180)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, 8)
            HStack(spacing: 8) {
                Button { store.focus(terminalID) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "keyboard")
                        Text("Answer in terminal")
                    }
                }
                .buttonStyle(CenterButtonStyle(primary: true))
                Text("Pick each answer in the terminal, then submit.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.attention.opacity(0.13)))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.attention, lineWidth: 1))
        .padding(.horizontal, 10)
        .padding(.top, 2)
        .padding(.bottom, 8)
    }

    private func question(_ number: Int, _ q: AgentQuestion) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(number).").font(Theme.monoSmall).foregroundStyle(Theme.faint)
                Text(q.question)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.fg)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !q.options.isEmpty {
                Text(q.options.joined(separator: "  ·  ") + (q.multiSelect ? "  (choose any)" : ""))
                    .font(Theme.monoSmall)
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 18)
            }
        }
    }
}

/// Mockup `.ask`: Claude is waiting on a permission prompt.
private struct PermissionCard: View {
    @Environment(AppStore.self) private var store
    let terminalID: UUID
    let permission: PermissionRequest?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Claude wants to run")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.attention)
                .padding(.bottom, 4)
            Text(permission?.summary ?? permission?.message ?? "a tool")
                .font(Theme.mono)
                .foregroundStyle(Theme.fg)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 8)
            HStack(spacing: 6) {
                answerButton("1", "Yes", .yes, primary: true)
                answerButton("2", "Yes, don't ask again", .yesDontAskAgain)
                answerButton("3", "No, tell Claude", .no)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.attention.opacity(0.13)))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.attention, lineWidth: 1))
        .padding(.horizontal, 10)
        .padding(.top, 2)
        .padding(.bottom, 8)
    }

    private func answerButton(_ key: String, _ title: String, _ answer: PermissionAnswer,
                              primary: Bool = false) -> some View {
        Button { store.answer(terminalID, answer) } label: {
            HStack(spacing: 5) {
                Text(key).font(Theme.monoSmall).opacity(0.6)
                Text(title)
            }
        }
        .buttonStyle(CenterButtonStyle(primary: primary))
    }
}
