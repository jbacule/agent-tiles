import SwiftUI
import AppKit

/// Right-hand panel: agents (scope, tally, cards grouped by state), files agents left behind, and worktrees.
struct InspectorView: View {
    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context
    @Environment(\.openWindow) private var openWindow

    /// Agents, minus channel sessions that don't need you: those show as one row per channel (`channelRows`).
    private var agents: [TerminalSession] {
        store.agents(in: context.inspectorShowsAllProfiles ? nil : context.profileID)
            .filter { $0.state == .needsYou || ChannelHub.shared.membership(of: $0.id) == nil }
    }

    /// Channels with running sessions that aren't in `agents`, and those sessions.
    private var channelRows: [(Channel, [TerminalSession])] {
        let hub = ChannelHub.shared
        let hidden = store.agents(in: context.inspectorShowsAllProfiles ? nil : context.profileID)
            .filter { $0.state != .needsYou }
            .compactMap { t in hub.membership(of: t.id).map { ($0.channel, t) } }
        return hub.channels.compactMap { c in
            let sessions = hidden.filter { $0.0 == c.id }.map(\.1)
            return sessions.isEmpty ? nil : (c, sessions)
        }
    }

    /// Tally tile the user clicked to show only that state; nil shows every group.
    @State private var filter: AgentState?

    var body: some View {
        let list = agents
        let focusedID = store.activeTerminal(in: context.profileID)?.id
        let groups = InspectorGroup.allCases.filter { filter == nil || $0.state == filter }
            .map { group in (group, list.filter { $0.state == group.state }) }
            .filter { !$0.1.isEmpty }
        VStack(alignment: .leading, spacing: 0) {
            header
            switch context.inspectorTab {
            case .agents: agentsTab(list: list, groups: groups, focusedID: focusedID)
            case .files: FilesTab()
            case .worktrees: WorktreesTab()
            }
        }
        .background(Theme.panel)
    }

    @ViewBuilder
    private func agentsTab(list: [TerminalSession], groups: [(InspectorGroup, [TerminalSession])],
                           focusedID: UUID?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            InspectorSegments(options: [(false, "This Profile"), (true, "All Profiles")],
                              selection: Binding(get: { context.inspectorShowsAllProfiles },
                                                 set: { context.inspectorShowsAllProfiles = $0 }))
                .accessibilityLabel("Agent scope")
            TallyView(agents: list, filter: $filter)
            Rectangle().fill(Theme.line).frame(height: 1)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if groups.isEmpty {
                        Text(emptyMessage)
                            .font(.system(size: 12)).foregroundStyle(Theme.faint)
                            .padding(.horizontal, 4).padding(.top, 12)
                    }
                    ForEach(groups, id: \.0) { group, items in
                        GroupHeader(title: group.title, count: items.count,
                                    action: group == .done ? ("Clear", { items.forEach { store.markSeen($0.id) } }) : nil)
                        ForEach(items) { t in
                            AgentCard(terminal: t, showsProfile: context.inspectorShowsAllProfiles,
                                      isFocused: t.id == focusedID,
                                      showProfile: { showProfile(of: t) })
                                .padding(.bottom, 6)
                        }
                    }
                    let channels = filter == nil ? channelRows : []
                    if !channels.isEmpty {
                        GroupHeader(title: "Channels", count: channels.count, action: nil)
                        ForEach(channels, id: \.0.id) { channel, sessions in
                            InspectorChannelRow(channel: channel, sessions: sessions)
                                .padding(.bottom, 4)
                        }
                    }
                }
                .padding(.horizontal, 8).padding(.bottom, 12)
            }
        }
    }

    private var emptyMessage: String {
        switch filter {
        case nil: "No agents running."
        case .needsYou: "Nothing waiting on you."
        case let state?: "No agents \(InspectorGroup.allCases.first { $0.state == state }?.title.lowercased() ?? state.label)."
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            ForEach(InspectorTab.allCases, id: \.self) { tab in
                InspectorTabButton(tab: tab, selected: context.inspectorTab == tab) { context.inspectorTab = tab }
            }
            Spacer()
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
}

/// Groups in the order they're shown: what needs action first, then what's running, finished, and idle.
/// Titles match the tally tiles.
private enum InspectorGroup: CaseIterable {
    case needsYou, working, done, idle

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
        case .idle: "Waiting"
        case .done: "Done"
        }
    }
}

// MARK: - Pieces

/// Tabs of the agents panel, shown in its top band. Files and Worktrees always cover every profile.
enum InspectorTab: String, CaseIterable {
    case agents, files, worktrees

    var title: String {
        switch self {
        case .agents: "Agents"
        case .files: "Files"
        case .worktrees: "Worktrees"
        }
    }
}

private struct InspectorTabButton: View {
    let tab: InspectorTab
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(tab.title.uppercased())
                .font(Theme.sectionLabel).tracking(0.8)
                .foregroundStyle(selected ? Theme.fg : (hovering ? Theme.muted : Theme.faint))
                .padding(.vertical, 4)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(selected ? Theme.accent : .clear).frame(height: 1.5).offset(y: 3)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Two or three equal segments under the panel's top band (scope on Agents, Images / All Files on Files).
struct InspectorSegments<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { value, title in
                segment(title, selected: selection == value) { selection = value }
            }
        }
        .padding(2)
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
        .padding(.horizontal, 10).padding(.bottom, 8)
        .accessibilityElement(children: .contain)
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

/// Count per state. Each tile filters the list to that state; clicking it again shows everything.
private struct TallyView: View {
    var agents: [TerminalSession]
    @Binding var filter: AgentState?

    var body: some View {
        HStack(spacing: 6) {
            ForEach(InspectorGroup.allCases, id: \.self) { group in
                TallyTile(state: group.state, label: group.title,
                          count: agents.filter { $0.state == group.state }.count,
                          selected: filter == group.state) {
                    filter = filter == group.state ? nil : group.state
                }
            }
        }
        .padding(.horizontal, 10).padding(.bottom, 10)
    }
}

private struct TallyTile: View {
    let state: AgentState
    let label: String
    let count: Int
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 1) {
                Text("\(count)")
                    .font(.system(size: 16, weight: .medium, design: .monospaced).monospacedDigit())
                    .foregroundStyle(count == 0 ? Theme.faint : Theme.color(for: state))
                Text(label)
                    .font(.system(size: 10.5)).foregroundStyle(selected ? Theme.fg : Theme.muted)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 7).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.raise))
            .overlay(RoundedRectangle(cornerRadius: 6)
                .strokeBorder(selected ? Theme.color(for: state) : (hovering ? Theme.line2 : .clear)))
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(selected ? "Show all agents" : "Show only \(label.lowercased())")
        .accessibilityLabel("\(count) \(label)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A channel's running sessions as one card: how many are working or done, click to open the channel.
private struct InspectorChannelRow: View {
    @Environment(WindowContext.self) private var context
    let channel: Channel
    let sessions: [TerminalSession]
    @State private var hovering = false

    var body: some View {
        let working = sessions.filter { $0.state == .working }.count
        let done = sessions.filter { $0.state == .done }.count
        let detail = [working > 0 ? "\(working) working" : nil, done > 0 ? "\(done) done" : nil,
                      "\(sessions.count) session\(sessions.count == 1 ? "" : "s")"].compactMap { $0 }
        Button { context.openChannel(channel.id) } label: {
            HStack(spacing: 8) {
                Image(systemName: "number").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(channel.name).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.fg).lineLimit(1)
                    Text(detail.joined(separator: " · ")).font(.system(size: 11)).foregroundStyle(Theme.faint)
                }
                Spacer(minLength: 4)
                if working > 0 { StateDot(state: .working, size: 7) }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 8).fill(hovering ? Theme.raise : Theme.pane))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Open #\(channel.name)")
    }
}

struct GroupHeader: View {
    var title: String
    var count: Int
    /// Optional trailing text button, e.g. "Clear" on Done.
    var action: (String, () -> Void)?
    var actionHelp = "Move every done agent to Waiting"
    /// Optional faint text on the right, e.g. a project's total size.
    var trailing: String?
    /// Optional `…` menu at the end, e.g. a project's bulk actions.
    var menu: (() -> [ThemedMenuItem])?
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Text(title.uppercased())
            Text("\(count)").monospacedDigit()
            Spacer()
            if let trailing { Text(trailing).tracking(0).monospacedDigit() }
            if let menu {
                ThemedMenu(items: menu) { EllipsisMenuLabel(size: 18) }
                    .help("Project Actions")
            }
            if let action {
                Button(action: action.1) {
                    Text(action.0).tracking(0)
                        .foregroundStyle(hovering ? Theme.fg : Theme.muted)
                }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .help(actionHelp)
            }
        }
        .font(.system(size: 11)).tracking(0.77).foregroundStyle(Theme.faint)
        .padding(.horizontal, 4).padding(.top, 12).padding(.bottom, 6)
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
