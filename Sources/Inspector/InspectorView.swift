import SwiftUI
import AppKit

/// Right-hand agents panel: scope, tally, and agent cards grouped by state.
struct InspectorView: View {
    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context
    @Environment(\.openWindow) private var openWindow
    /// Hooks for this window's profile's Claude account.
    private var hooks: ClaudeHooksConnection {
        ClaudeHooksConnection.forAccount(store.claudeDirectory(forProfile: context.profileID))
    }
    @State private var confirmDisconnect = false

    private var agents: [TerminalSession] {
        store.agents(in: context.inspectorShowsAllProfiles ? nil : context.profileID)
    }

    var body: some View {
        let list = agents
        VStack(alignment: .leading, spacing: 0) {
            header
            if !hooks.isConnected { ConnectClaudeBanner(hooks: hooks) }
            ScopeControl(showsAll: Binding(get: { context.inspectorShowsAllProfiles },
                                           set: { context.inspectorShowsAllProfiles = $0 }))
            TallyView(agents: list)
            Rectangle().fill(Theme.line).frame(height: 1)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(InspectorGroup.allCases, id: \.self) { group in
                        let items = list.filter { $0.state == group.state }
                        if group == .needsYou || !items.isEmpty {
                            GroupHeader(title: group.title, count: items.count)
                            if items.isEmpty {
                                Text("Nothing waiting on you.")
                                    .font(.system(size: 12)).foregroundStyle(Theme.faint)
                                    .padding(.horizontal, 4).padding(.top, 2).padding(.bottom, 4)
                            }
                            ForEach(items) { t in
                                AgentCard(terminal: t, showsProfile: context.inspectorShowsAllProfiles,
                                          showProfile: { showProfile(of: t) })
                                    .padding(.bottom, 6)
                            }
                        }
                    }
                }
                .padding(.horizontal, 8).padding(.bottom, 12)
            }
        }
        .background(Theme.panel)
        .onAppear { hooks.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            hooks.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: .agentTilesRevealTerminal)) { note in
            if let id = note.object as? UUID { revealFromNotification(id) }
        }
        .confirmationDialog("Disconnect Claude Code?", isPresented: $confirmDisconnect) {
            Button("Disconnect", role: .destructive) { hooks.disconnect() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes only the Agent Tiles hooks from \(hooks.displayPath). A backup is saved as settings.json.agent-tiles-backup. Agent state falls back to reading terminal output.")
        }
    }

    private var header: some View {
        HStack {
            Text("AGENTS")
                .font(Theme.sectionLabel).tracking(0.8).foregroundStyle(Theme.faint)
            Spacer()
            if hooks.isConnected {
                Menu {
                    Button("Disconnect Claude Code…") { confirmDisconnect = true }
                } label: {
                    Image(systemName: "ellipsis").foregroundStyle(Theme.muted)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Claude Code hooks are connected")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: WindowChrome.topBarHeight)
        .contentShape(Rectangle())
        .gesture(WindowDragGesture())
    }

    /// Switch to, or bring forward the window of, the terminal's profile. The card then focuses the terminal.
    private func showProfile(of t: TerminalSession) {
        guard t.profileID != context.profileID else { return }
        if store.profilesWithOpenWindow.contains(t.profileID) {
            openWindow(value: t.profileID)
        } else {
            context.profileID = t.profileID
        }
    }

    /// A notification was clicked. Exactly one window acts: the one showing the terminal's profile, or else
    /// the window of the first open profile, which switches to it.
    private func revealFromNotification(_ id: UUID) {
        guard let t = store.terminals[id] else { return }
        if t.profileID == context.profileID {
            openWindow(value: context.profileID)
            store.focus(id)
        } else if !store.profilesWithOpenWindow.contains(t.profileID),
                  store.profiles.first(where: { store.profilesWithOpenWindow.contains($0.id) })?.id == context.profileID {
            context.profileID = t.profileID
            store.focus(id)
        }
    }
}

private enum InspectorGroup: CaseIterable {
    case needsYou, working, idle, done

    var state: AgentState {
        switch self {
        case .needsYou: .needsYou
        case .working: .working
        case .idle: .idle
        case .done: .done
        }
    }

    var title: String {
        switch self {
        case .needsYou: "Needs you"
        case .working: "Working"
        case .idle: "Waiting for prompt"
        case .done: "Completed"
        }
    }
}

// MARK: - Pieces

private struct ScopeControl: View {
    @Binding var showsAll: Bool

    var body: some View {
        HStack(spacing: 2) {
            segment("This profile", selected: !showsAll) { showsAll = false }
            segment("All profiles", selected: showsAll) { showsAll = true }
        }
        .padding(2)
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
        .padding(.horizontal, 10).padding(.bottom, 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agent scope")
    }

    private func segment(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(selected ? Theme.fg : Theme.muted)
                .frame(maxWidth: .infinity).frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 4).fill(selected ? Theme.raise : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct TallyView: View {
    var agents: [TerminalSession]

    var body: some View {
        HStack(spacing: 6) {
            tile(.needsYou, "Needs you")
            tile(.working, "Working")
            tile(.done, "Done")
            tile(.idle, "Waiting")
        }
        .padding(.horizontal, 10).padding(.bottom, 10)
    }

    private func tile(_ state: AgentState, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("\(agents.filter { $0.state == state }.count)")
                .font(.system(size: 16, weight: .medium, design: .monospaced).monospacedDigit())
                .foregroundStyle(Theme.color(for: state))
            Text(label)
                .font(.system(size: 10.5)).foregroundStyle(Theme.muted)
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 7).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.raise))
        .accessibilityElement(children: .combine)
    }
}

private struct GroupHeader: View {
    var title: String
    var count: Int

    var body: some View {
        HStack {
            Text(title.uppercased())
            Spacer()
            Text("\(count)").monospacedDigit()
        }
        .font(.system(size: 11)).tracking(0.77).foregroundStyle(Theme.faint)
        .padding(.horizontal, 4).padding(.top, 12).padding(.bottom, 6)
    }
}

/// "Connect Claude Code" banner, shown while our hooks aren't in ~/.claude/settings.json.
private struct ConnectClaudeBanner: View {
    var hooks: ClaudeHooksConnection
    @State private var confirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Connect Claude Code")
                .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.fg)
            Text("Adds Agent Tiles hooks to \(hooks.displayPath) so the app can tell when agents need you.")
                .font(.system(size: 11.5)).foregroundStyle(Theme.muted)
                .lineLimit(nil)
            if let error = hooks.lastError {
                Text(error).font(.system(size: 11)).foregroundStyle(Theme.error)
                    .lineLimit(nil)
            }
            Button("Connect…") { confirming = true }
                .buttonStyle(TileButtonStyle(primary: true))
                .padding(.top, 2)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7).fill(Theme.accent.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.accent.opacity(0.45)))
        .padding(.horizontal, 10).padding(.bottom, 10)
        .confirmationDialog("Connect Claude Code?", isPresented: $confirming) {
            Button("Connect") { hooks.connect() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Agent Tiles will add its hook to \(hooks.displayPath) for SessionStart, UserPromptSubmit, PreToolUse, PostToolUse, PermissionRequest, Notification, Stop and SessionEnd. Your existing settings and hooks are kept, and the current file is backed up to settings.json.agent-tiles-backup. The hook only acts in terminals opened by Agent Tiles. You can disconnect at any time.")
        }
    }
}

/// Small button used in cards and banners (mockup `.btn`, 24pt tall).
struct TileButtonStyle: ButtonStyle {
    var primary = false

    func makeBody(configuration: Configuration) -> some View {
        TileButtonBody(configuration: configuration, primary: primary)
    }

    private struct TileButtonBody: View {
        let configuration: ButtonStyleConfiguration
        let primary: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(primary ? Theme.accentInk : Theme.fg)
                .lineLimit(1)
                .padding(.horizontal, 8).frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 5).fill(primary ? Theme.accent : Theme.panel))
                .overlay(RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(primary ? Theme.accent : (hovering ? Theme.fg : Theme.line2)))
                .brightness(primary && hovering ? 0.06 : 0)
                .opacity(configuration.isPressed ? 0.8 : 1)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}
