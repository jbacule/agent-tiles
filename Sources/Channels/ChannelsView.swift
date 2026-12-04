import AppKit
import SwiftUI

/// Channels: the list on the left, the open channel (or its editor) on the right.
struct ChannelsView: View {
    @Environment(AppStore.self) private var store
    @State private var hub = ChannelHub.shared
    @AppStorage("channels.selected") private var selectedRaw = ""
    @State private var editing: Editing?

    enum Editing: Equatable {
        case new
        case channel(UUID)
    }

    private var selected: Channel? {
        UUID(uuidString: selectedRaw).flatMap(hub.channel) ?? (editing == nil ? hub.channels.first : nil)
    }

    var body: some View {
        HStack(spacing: 0) {
            list.frame(width: 220)
            Theme.line.frame(width: 1)
            Group {
                if let editing {
                    ChannelEditor(channel: editingChannel(editing)) { saved in
                        if let saved { selectedRaw = saved.uuidString }
                        self.editing = nil
                    }
                    .id(editing == .new ? "new" : selectedRaw)
                } else if let channel = selected {
                    ChannelDetail(channelID: channel.id,
                                  move: ("Open in Main Window", "macwindow", { ChannelsPanel.openInMainWindow(channel.id) })) {
                        editing = .channel(channel.id)
                    }
                    .id(channel.id)
                } else {
                    emptyState
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.bg)
        }
        .background(Theme.bg)
        .onReceive(NotificationCenter.default.publisher(for: .agentTilesShowChannel)) { note in
            guard let id = note.object as? UUID else { return }
            editing = nil
            selectedRaw = id.uuidString
        }
    }

    private func editingChannel(_ e: Editing) -> Channel? {
        if case .channel(let id) = e { return hub.channel(id) }
        return nil
    }

    // MARK: List

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("Channels").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.fg)
                Spacer(minLength: 4)
                SidebarIconButton(systemImage: "plus", help: "New Channel", size: 24, isOn: editing == .new) {
                    editing = .new
                }
            }
            .padding(.leading, 34)   // clear of the close button
            .padding(.trailing, 10)
            .frame(height: WindowChrome.topBarHeight)
            .contentShape(Rectangle())
            .gesture(WindowDragGesture())

            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(hub.channels) { c in
                        ChannelListRow(channel: c, selected: editing == nil && selected?.id == c.id) {
                            editing = nil
                            selectedRaw = c.id.uuidString
                        }
                        .themedContextMenu {
                            [
                                .button("Edit Channel…", icon: "pencil") {
                                    selectedRaw = c.id.uuidString
                                    editing = .channel(c.id)
                                },
                                .divider,
                                .button("Delete Channel", icon: "trash", destructive: true) { hub.delete(c.id) },
                            ]
                        }
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.panel)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Talk to Several Projects at Once")
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.fg)
            Text("A channel groups projects from any profile. Each project gets its own Claude session for the "
                 + "channel, on its profile's account. Messages go to every project, or to the ones you @mention, "
                 + "and each agent's reply comes back here and on your phone.")
                .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            Button("New Channel") { editing = .new }
                .buttonStyle(SidebarButtonStyle(primary: true))
                .padding(.top, 4)
        }
        .frame(maxWidth: 420, alignment: .leading)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) {
            Color.clear.frame(height: WindowChrome.topBarHeight).contentShape(Rectangle()).gesture(WindowDragGesture())
        }
    }
}

// MARK: - List Row

private struct ChannelListRow: View {
    @Environment(AppStore.self) private var store
    let channel: Channel
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let hub = ChannelHub.shared
        let states = hub.members(of: channel).compactMap { hub.agent(channelID: channel.id, projectID: $0.id)?.state }
        let needsYou = states.filter { $0 == .needsYou }.count
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: "number").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(selected ? Theme.accent : Theme.faint)
                Text(channel.name).font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(Theme.fg).lineLimit(1)
                Spacer(minLength: 4)
                if needsYou > 0 {
                    Text("\(needsYou)")
                        .font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.accentInk)
                        .padding(.horizontal, 5).frame(height: 15)
                        .background(Capsule().fill(Theme.attention))
                } else if states.contains(.working) {
                    StateDot(state: .working, size: 7)
                } else {
                    Text("\(channel.projectIDs.count)").font(.system(size: 11)).foregroundStyle(Theme.faint)
                }
            }
            .padding(.horizontal, 8).frame(height: 28)
            .hoverRow(hovering, selected: selected)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - Channel

private struct ChannelDetail: View {
    @Environment(AppStore.self) private var store
    let channelID: UUID
    /// Moves the channel between the Channels window and a tab in the main window's center (first in the … menu).
    var move: (title: String, icon: String, action: () -> Void)?
    let onEdit: () -> Void
    @State private var hub = ChannelHub.shared
    @State private var draft = ""
    /// Projects picked to send to; empty sends to all (or to the ones @mentioned).
    @State private var targets: Set<UUID> = []
    @State private var error: String?
    @FocusState private var inputFocused: Bool

    var body: some View {
        if let channel = hub.channel(channelID) {
            let members = hub.members(of: channel)
            VStack(spacing: 0) {
                header(channel, members)
                Theme.line.frame(height: 1)
                conversation(channel)
                live(channel, members)
                composer(channel, members)
            }
            .onAppear { inputFocused = true }
        }
    }

    // MARK: Header

    private func header(_ channel: Channel, _ members: [Project]) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 3) {
                Image(systemName: "number").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accent)
                Text(channel.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.fg).lineLimit(1)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(members) { p in
                        MemberChip(name: p.name, state: hub.agent(channelID: channel.id, projectID: p.id)?.state,
                                   profile: store.profiles.count > 1 ? store.profile(p.profileID)?.name : nil) {
                            if let t = hub.agent(channelID: channel.id, projectID: p.id) { ControlTools.reveal(t, store) }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            ThemedMenu(items: {
                (move.map { [.button($0.title, icon: $0.icon, action: $0.action), .divider] } ?? []) + [
                    .button("Edit Channel…", icon: "pencil", action: onEdit),
                    .button("Clear Messages", icon: "eraser", disabled: channel.messages.isEmpty) {
                        hub.clearMessages(channel.id)
                    },
                    .divider,
                    .button("Delete Channel", icon: "trash", destructive: true) { hub.delete(channel.id) },
                ]
            }) { EllipsisMenuLabel() }
        }
        .padding(.horizontal, 14)
        .frame(height: WindowChrome.topBarHeight)
        .contentShape(Rectangle())
        .gesture(WindowDragGesture())
    }

    // MARK: Conversation

    private func conversation(_ channel: Channel) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if channel.messages.isEmpty {
                        Text(channel.projectIDs.isEmpty
                             ? "Add projects to this channel from Edit Channel in the … menu."
                             : "Send a message to start each project's session. Use @name to message one project.")
                            .font(.system(size: 12)).foregroundStyle(Theme.faint)
                            .frame(maxWidth: .infinity).padding(.top, 30)
                    }
                    ForEach(channel.messages) { m in
                        ChannelMessageRow(message: m) {
                            if let id = m.agentID, let t = store.terminals[id] { ControlTools.reveal(t, store) }
                        }
                        .id(m.id)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 18).padding(.vertical, 14)
            }
            .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: channel.messages.count) { _, _ in
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
    }

    // MARK: Live Agents

    /// Approvals the channel's agents wait on, and what the working ones are doing.
    private struct LiveAgent: Identifiable {
        let project: Project
        let terminal: TerminalSession
        var id: UUID { terminal.id }
    }

    private func busyAgents(_ channel: Channel, _ members: [Project]) -> [LiveAgent] {
        var list: [LiveAgent] = []
        for p in members {
            guard let t = hub.agent(channelID: channel.id, projectID: p.id),
                  t.state == .needsYou || t.state == .working else { continue }
            list.append(LiveAgent(project: p, terminal: t))
        }
        return list
    }

    @ViewBuilder private func live(_ channel: Channel, _ members: [Project]) -> some View {
        let agents = busyAgents(channel, members)
        if !agents.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(agents) { agent in
                    let project = agent.project, t = agent.terminal
                    if t.state == .needsYou {
                        ApprovalCard(project: project.name, terminal: t)
                    } else {
                        HStack(spacing: 7) {
                            StateDot(state: .working, size: 7)
                            Text(project.name).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.fg)
                            Text(t.lastActivity.isEmpty || t.lastActivity.hasPrefix(">") ? "working…" : t.lastActivity)
                                .font(.system(size: 11.5)).foregroundStyle(Theme.working).lineLimit(1)
                        }
                    }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { Theme.line.frame(height: 1) }
        }
    }

    // MARK: Composer

    private func composer(_ channel: Channel, _ members: [Project]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if members.count > 1 {
                HStack(spacing: 5) {
                    TargetChip(title: "All", on: targets.isEmpty) { targets = [] }
                    ForEach(members) { p in
                        TargetChip(title: p.name, on: targets.contains(p.id)) {
                            if targets.contains(p.id) { targets.remove(p.id) } else { targets.insert(p.id) }
                        }
                    }
                }
            }
            HStack(alignment: .bottom, spacing: 6) {
                TextField(placeholder(channel, members), text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.fg)
                    .lineLimit(1...8)
                    .focused($inputFocused)
                    .onSubmit { send(channel) }
                    .onKeyPress(.return, phases: .down) { press in
                        guard press.modifiers.contains(.shift) else { return .ignored }
                        NSApp.sendAction(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), to: nil, from: nil)
                        return .handled
                    }
                    .padding(.vertical, 7)
                Button { send(channel) } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(canSend(members) ? Theme.accentInk : Theme.faint)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(canSend(members) ? Theme.accent : Theme.raise))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(!canSend(members))
                .help("Send (Return) · New line (Shift-Return)")
                .accessibilityLabel("Send")
                .padding(.bottom, 3)
            }
            .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.pane))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(inputFocused ? Theme.line2 : Theme.line))
            .contentShape(Rectangle())
            .onTapGesture { inputFocused = true }
            if let error {
                Text(error).font(.system(size: 11.5)).foregroundStyle(Theme.error)
            } else if !members.isEmpty {
                recipientLine(channel, members)
            }
        }
        .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 10)
        .background(Theme.panel)
        .overlay(alignment: .top) { Theme.line.frame(height: 1) }
    }

    /// Who the message will go to, worked out as `ChannelHub.send` will: each one starts or uses a session.
    /// Messaging every project of a bigger channel is shown in the attention color.
    private func recipientLine(_ channel: Channel, _ members: [Project]) -> some View {
        let to = hub.recipients(of: draft, in: channel, targets: targets)
        let everyone = to.count == members.count && members.count > 1
        let text = everyone
            ? "To all \(members.count) projects" + (members.count > 2 ? ": each one uses its account's usage. Pick projects or @name one to narrow it." : "")
            : "To " + to.map(\.name).joined(separator: ", ")
        return Text(text)
            .font(.system(size: 11))
            .foregroundStyle(everyone && members.count > 2 ? Theme.attention : Theme.faint)
            .lineLimit(2)
            .padding(.leading, 4)
    }

    private func placeholder(_ channel: Channel, _ members: [Project]) -> String {
        if members.isEmpty { return "Add projects to this channel first" }
        if !targets.isEmpty {
            return "Message " + members.filter { targets.contains($0.id) }.map(\.name).joined(separator: ", ") + "…"
        }
        return "Message #\(channel.name), or @name one project…"
    }

    private func canSend(_ members: [Project]) -> Bool {
        !members.isEmpty && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func send(_ channel: Channel) {
        guard canSend(hub.members(of: channel)) else { return }
        error = hub.send(draft, to: channel.id, targets: targets.isEmpty ? nil : Array(targets))
        if error == nil { draft = "" }
    }
}

// MARK: - In the Window

/// A channel shown in the main window's center, as a tab next to the terminals (`WindowContext.channelTabs`).
/// The same conversation as the Channels window, with its editor in place.
struct ChannelCenterView: View {
    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context
    let channelID: UUID
    @State private var editing = false

    var body: some View {
        Group {
            if editing {
                ChannelEditor(channel: ChannelHub.shared.channel(channelID)) { _ in editing = false }
            } else {
                ChannelDetail(channelID: channelID,
                              move: ("Open in Separate Window", "rectangle.on.rectangle", {
                                  context.closeChannel(channelID)
                                  ChannelsPanel.show(store: store, channelID: channelID)
                              })) { editing = true }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Not into the safe area: the window runs under its hidden title bar, so it would paint over the tab bar.
        .background(Theme.bg, ignoresSafeAreaEdges: [])
    }
}

// MARK: - Pieces

/// A project in the channel header: its session's state, click to show its terminal.
private struct MemberChip: View {
    let name: String
    let state: AgentState?
    let profile: String?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                StateDot(state: state, size: 6)
                Text(name).font(.system(size: 11.5)).foregroundStyle(hovering ? Theme.fg : Theme.muted).lineLimit(1)
            }
            .padding(.horizontal, 7).frame(height: 22)
            .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? Theme.raise : Theme.pane))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .disabled(state == nil)
        .help(state == nil
              ? "\(name)\(profile.map { " · \($0)" } ?? ""): no session yet. One starts with the first message to it."
              : "\(name)\(profile.map { " · \($0)" } ?? ""): \(state!.label). Click to show its terminal.")
    }
}

private struct TargetChip: View {
    let title: String
    let on: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? Theme.accent : (hovering ? Theme.fg : Theme.muted))
                .padding(.horizontal, 8).frame(height: 20)
                .background(Capsule().fill(on ? Theme.accentSoft : (hovering ? Theme.raise : ThemeColor.clear)))
                .overlay(Capsule().strokeBorder(on ? ThemeColor.clear : Theme.line))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// A permission prompt (or question) one of the channel's agents is waiting on.
private struct ApprovalCard: View {
    @Environment(AppStore.self) private var store
    let project: String
    let terminal: TerminalSession

    var body: some View {
        let request = terminal.pendingPermission
        HStack(alignment: .center, spacing: 8) {
            StateDot(state: .needsYou, size: 7)
            VStack(alignment: .leading, spacing: 2) {
                Text(request?.isQuestion == true ? "\(project) has a question" : "\(project) needs approval")
                    .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.fg)
                Text(request?.questions?.first?.question ?? request?.summary ?? "Waiting for you")
                    .font(Theme.monoSmall).foregroundStyle(Theme.muted).lineLimit(2)
            }
            Spacer(minLength: 6)
            if request?.isQuestion == true {
                Button("Answer…") { ControlTools.reveal(terminal, store) }
                    .buttonStyle(SidebarButtonStyle(compact: true))
            } else {
                Button("Deny") { store.answer(terminal.id, .no) }
                    .buttonStyle(SidebarButtonStyle(compact: true))
                Button("Allow") { store.answer(terminal.id, .yes) }
                    .buttonStyle(SidebarButtonStyle(primary: true, compact: true))
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.attentionSoft))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.attention.opacity(0.35)))
    }
}

private struct ChannelMessageRow: View {
    let message: ChannelMessage
    let showAgent: () -> Void

    var body: some View {
        switch message.kind {
        case .user:
            VStack(alignment: .trailing, spacing: 3) {
                HStack {
                    Spacer(minLength: 60)
                    Text(message.text)
                        .font(.system(size: 13)).foregroundStyle(Theme.fg)
                        .textSelection(.enabled)
                        .padding(.vertical, 7).padding(.horizontal, 11)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.raise))
                }
                if let targets = message.targets, !targets.isEmpty {
                    Text((message.from.map { "\($0) to " } ?? "To ") + targets.joined(separator: ", ") + " · " + time)
                        .font(.system(size: 10.5)).foregroundStyle(Theme.faint)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        case .agent:
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Button(action: showAgent) {
                        Text(message.project ?? "Agent")
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accent)
                    }
                    .buttonStyle(.plain)
                    .help("Show its terminal")
                    if let targets = message.targets, !targets.isEmpty {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.right").font(.system(size: 9, weight: .semibold))
                            Text(targets.joined(separator: ", ")).font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(Theme.muted)
                        .help("Its reply mentioned \(targets.joined(separator: ", ")), so it was passed on.")
                    }
                    Text(time).font(.system(size: 10.5)).foregroundStyle(Theme.faint)
                }
                BrainMessageView(text: message.text, done: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.pane))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line))
        case .note:
            Text(message.text)
                .font(.system(size: 11)).foregroundStyle(Theme.faint)
                .frame(maxWidth: .infinity)
        }
    }

    private var time: String { message.date.formatted(date: .omitted, time: .shortened) }
}

// MARK: - Editor

/// Name and projects of a new or existing channel.
private struct ChannelEditor: View {
    @Environment(AppStore.self) private var store
    let channel: Channel?
    /// The saved channel's id, or nil when cancelled.
    let done: (UUID?) -> Void
    @State private var name = ""
    @State private var picked: [UUID] = []
    /// Set once you flip the switch; until then it follows the default (off when profiles are mixed).
    @State private var agentsCanMessage: Bool?

    private var crossProfile: Bool {
        Set(picked.compactMap { store.project($0)?.profileID }).count > 1
    }

    private var relayOn: Bool { agentsCanMessage ?? channel?.agentsCanMessage ?? !crossProfile }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(channel == nil ? "New Channel" : "Edit #\(channel!.name)")
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.fg)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18)
                .frame(height: WindowChrome.topBarHeight)
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
            Theme.line.frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    SheetField(label: "Name") {
                        SheetTextField(placeholder: "e.g. client-x", text: $name, onSubmit: save)
                    }
                    SheetField(label: "Projects") {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(store.profiles) { profile in
                                let projects = store.projects(in: profile.id)
                                if !projects.isEmpty {
                                    VStack(alignment: .leading, spacing: 2) {
                                        if store.profiles.count > 1 {
                                            SectionLabel(title: profile.name).padding(.leading, 4).padding(.bottom, 2)
                                        }
                                        ForEach(projects) { p in
                                            ProjectPickRow(project: p, on: picked.contains(p.id)) {
                                                if let i = picked.firstIndex(of: p.id) { picked.remove(at: i) } else { picked.append(p.id) }
                                            }
                                        }
                                    }
                                }
                            }
                            if store.projects.isEmpty {
                                Text("Add a project folder in a profile first.")
                                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
                            }
                        }
                    }
                    if crossProfile {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 12)).foregroundStyle(Theme.attention)
                            Text("These projects are in different profiles, so they use different Claude accounts. "
                                 + "Your messages, and agents' replies when they message each other, are shared "
                                 + "across those accounts. Keep client work in its own channel.")
                                .font(.system(size: 12)).foregroundStyle(Theme.fg)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.attentionSoft))
                        .padding(.bottom, 12)
                    }
                    SettingsSwitchRow(
                        title: "Agents Can Message Each Other",
                        detail: "An agent's reply that @mentions another project here is passed to that project's agent, "
                            + "up to \(ChannelHub.relayLimit) times per message you send. Each one uses that account's usage."
                            + (crossProfile ? " Off by default when profiles are mixed." : ""),
                        dot: nil,
                        isOn: Binding(get: { relayOn }, set: { agentsCanMessage = $0 }))
                        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
                        .padding(.bottom, 12)
                    Text("Each project gets its own Claude session for this channel, on its profile's account. "
                         + "Removing a project or deleting the channel leaves its session running.")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(18)
                .frame(maxWidth: 520, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Theme.line.frame(height: 1)
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { done(nil) }
                    .buttonStyle(SidebarButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(channel == nil ? "Create Channel" : "Save Changes", action: save)
                    .buttonStyle(SidebarButtonStyle(primary: true))
                    .disabled(!canSave)
            }
            .padding(12)
            .background(Theme.panel)
        }
        .onAppear {
            name = channel?.name ?? ""
            picked = channel?.projectIDs ?? []
        }
    }

    private var canSave: Bool { !ChannelNames.clean(name).isEmpty && !picked.isEmpty }

    private func save() {
        guard canSave else { return }
        let hub = ChannelHub.shared
        if let channel {
            hub.update(channel.id, name: name, projectIDs: picked, agentsCanMessage: agentsCanMessage)
            done(channel.id)
        } else {
            done(hub.create(name: name, projectIDs: picked, agentsCanMessage: agentsCanMessage).id)
        }
    }
}

private struct ProjectPickRow: View {
    let project: Project
    let on: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: on ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13)).foregroundStyle(on ? Theme.accent : Theme.faint)
                Text(project.name).font(.system(size: 12.5)).foregroundStyle(Theme.fg)
                Text(project.displayPath).font(Theme.monoSmall).foregroundStyle(Theme.faint).lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6).frame(height: 26)
            .hoverRow(hovering)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
