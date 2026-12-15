import SwiftUI

/// Channel pages, pushed onto the agents screen's navigation stack (no sheets): the list, a channel, and the
/// editor for a new or existing channel.
enum ChannelRoute: Hashable {
    case list
    case channel(UUID)
    case new
    case edit(UUID)
    case tasks
    case task(String)
    case newTask
    case schedules
    case schedule(UUID)
    case newSchedule
    /// An agent pushed from a task.
    case agent(UUID)
}

/// What a pushed route shows. Every page hides the system bar and draws its own header with a back button.
struct ChannelRouteView: View {
    let route: ChannelRoute
    @Binding var path: [ChannelRoute]

    var body: some View {
        Group {
            switch route {
            case .list:
                ChannelListView(path: $path)
            case .channel(let id):
                ChannelDetailView(channelID: id) { path.append(.edit(id)) }
            case .new:
                ChannelEditorView(channelID: nil) { finish($0) }
            case .edit(let id):
                ChannelEditorView(channelID: id) { finish($0) }
            case .tasks:
                TasksListView(path: $path)
            case .task(let id):
                TaskDetailView(taskID: id, path: $path)
            case .newTask:
                NewTaskView(path: $path)
            case .schedules:
                SchedulesListView(path: $path)
            case .schedule(let id):
                ScheduleEditorView(scheduleID: id, path: $path)
            case .newSchedule:
                ScheduleEditorView(scheduleID: nil, path: $path)
            case .agent(let id):
                AgentDetailView(agentID: id, embedded: true, onClose: { if !path.isEmpty { path.removeLast() } })
                    .background(Theme.bg.ignoresSafeArea())
            }
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    /// Leaves the editor: a new channel opens in its place, a deleted one takes its pages with it.
    private func finish(_ outcome: ChannelEditorView.Outcome) {
        switch outcome {
        case .cancelled, .saved:
            if !path.isEmpty { path.removeLast() }
        case .created(let id):
            if !path.isEmpty { path.removeLast() }
            if let id { path.append(.channel(id)) }
        case .deleted(let id):
            path.removeAll { $0 == .channel(id) || $0 == .edit(id) }
        }
    }
}

/// Every channel, most recently active first, with New Channel.
struct ChannelListView: View {
    @Environment(RemoteClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @AppStorage("filter.profile") private var profileFilter = ""
    @Binding var path: [ChannelRoute]
    /// The group being named: a new one (nil id) or a rename.
    @State private var naming: GroupDraft?

    struct GroupDraft: Identifiable {
        var groupID: UUID?
        var profileID: UUID
        var name: String
        var id: String { groupID?.uuidString ?? "new-\(profileID)" }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                let channels = MobileChannels.visible(client.snapshot, profileFilter)
                if client.snapshot?.channels == nil, client.snapshot != nil {
                    Text("Update Agent Tiles on your Mac to use channels.")
                        .font(.system(size: 15)).foregroundStyle(Theme.muted)
                        .padding(.top, 30)
                } else if channels.isEmpty, MobileChannels.groups(client.snapshot, profileFilter).isEmpty {
                    empty
                }
                ForEach(MobileChannels.profiles(client.snapshot, profileFilter)) { profile in
                    profileSection(profile, channels: channels.filter { $0.profileID == profile.id || $0.profileID == nil })
                }
            }
            .readableWidth()
            .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 32)
        }
        .background(Theme.bg.ignoresSafeArea())
        .safeAreaInset(edge: .top, spacing: 0) { header }
    }

    private var header: some View {
        HStack(spacing: 10) {
            CircleButton(symbol: "chevron.left", label: "Back") { dismiss() }
            Text("Channels").font(.system(size: 28, weight: .bold)).foregroundStyle(Theme.fg)
            Spacer()
            if client.snapshot?.channelGroups != nil {
                CircleButton(symbol: "folder.badge.plus", label: "New Group") {
                    let profile = UUID(uuidString: profileFilter) ?? client.snapshot?.profiles.first?.id
                    if let profile { naming = GroupDraft(groupID: nil, profileID: profile, name: "") }
                }
                .disabled(client.status != .connected)
            }
            CircleButton(symbol: "plus", label: "New Channel") { path.append(.new) }
                .disabled(client.status != .connected || client.snapshot?.channels == nil)
        }
        .readableWidth()
        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 10)
        .background(Theme.bg)
        .sheet(item: $naming) { draft in
            GroupNameView(draft: draft) { naming = nil }
                .presentationDetents([.height(260)])
                .presentationBackground { Theme.panel }
        }
    }

    /// One profile's groups (each with its channels), then its channels in no group.
    @ViewBuilder private func profileSection(_ profile: RemoteProfile, channels: [RemoteChannel]) -> some View {
        let groups = (client.snapshot?.channelGroups ?? []).filter { $0.profileID == profile.id }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let groupIDs = Set(groups.map(\.id))
        let ungrouped = channels.filter { $0.groupID.map { !groupIDs.contains($0) } ?? true }
        if !channels.isEmpty || !groups.isEmpty {
            if MobileChannels.profiles(client.snapshot, profileFilter).count > 1 {
                Text(profile.name).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.fg).padding(.top, 8)
            }
            ForEach(groups) { group in
                let members = channels.filter { $0.groupID == group.id }
                HStack(spacing: 6) {
                    Image(systemName: "folder").font(.system(size: 12)).foregroundStyle(Theme.faint)
                    SectionLabel(title: group.name, count: members.count)
                    Menu {
                        Button("Rename Group", systemImage: "pencil") {
                            naming = GroupDraft(groupID: group.id, profileID: profile.id, name: group.name)
                        }
                        Button("Delete Group", systemImage: "trash", role: .destructive) {
                            Task { try? await client.perform(.groupDelete(groupID: group.id)) }
                        }
                    } label: {
                        Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.muted).frame(width: 36, height: 30)
                    }
                    .disabled(client.status != .connected)
                }
                .padding(.top, 6)
                if members.isEmpty {
                    Text("No channels. Move one here with a long press.")
                        .font(.system(size: 13)).foregroundStyle(Theme.faint)
                }
                ForEach(members) { card($0, groups: groups) }
            }
            if !ungrouped.isEmpty && !groups.isEmpty {
                SectionLabel(title: "Other Channels", count: ungrouped.count).padding(.top, 6)
            }
            ForEach(ungrouped) { card($0, groups: groups) }
        }
    }

    private func card(_ c: RemoteChannel, groups: [RemoteChannelGroup]) -> some View {
        Button { path.append(.channel(c.id)) } label: { ChannelCard(channel: c) }
            .buttonStyle(.plain)
            .contextMenu {
                ForEach(groups.filter { $0.id != c.groupID }) { g in
                    Button("Move to \(g.name)", systemImage: "folder") {
                        Task { try? await client.perform(.channelSetGroup(channelID: c.id, groupID: g.id)) }
                    }
                }
                if c.groupID != nil {
                    Button("Remove from Group", systemImage: "folder.badge.minus") {
                        Task { try? await client.perform(.channelSetGroup(channelID: c.id, groupID: nil)) }
                    }
                }
            }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Talk to Several Projects at Once")
                .font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.fg)
            Text(ChannelEditorView.intro)
                .font(.system(size: 14)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            Button("New Channel") { path.append(.new) }
                .buttonStyle(TileButtonStyle(kind: .primary, compact: true))
                .disabled(client.status != .connected)
        }
        .card()
        .padding(.top, 8)
    }
}


/// A round icon button like the agents screen's header buttons.
struct CircleButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.fg)
                .frame(width: 42, height: 42)
                .background(Circle().fill(Theme.raise))
                .overlay(Circle().strokeBorder(Theme.line2))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// A channel in the list: name, its projects' states, and the last message.
struct ChannelCard: View {
    @Environment(RemoteClient.self) private var client
    let channel: RemoteChannel

    var body: some View {
        let states = channel.members.compactMap { $0.agentID.flatMap(client.agent)?.state }
        let needsYou = states.filter { $0 == .needsYou }.count
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("#").font(.system(size: 17, weight: .bold)).foregroundStyle(Theme.accent)
                Text(channel.name).font(.system(size: 16.5, weight: .semibold)).foregroundStyle(Theme.fg).lineLimit(1)
                Spacer(minLength: 6)
                if needsYou > 0 {
                    Text("\(needsYou)")
                        .font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.accentInk)
                        .padding(.horizontal, 7).padding(.vertical, 1)
                        .background(Capsule().fill(Theme.attention))
                } else if states.contains(.working) {
                    StateDot(state: .working, size: 8)
                }
                if let date = channel.lastDate {
                    Text(date.formatted(.relative(presentation: .named)))
                        .font(.system(size: 12)).foregroundStyle(Theme.faint)
                }
            }
            Text(channel.members.map(\.name).joined(separator: " · "))
                .font(.system(size: 13)).foregroundStyle(Theme.muted).lineLimit(1)
            if let last = channel.lastMessage {
                Text(last).font(.system(size: 13.5)).foregroundStyle(Theme.fg.opacity(0.8)).lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
        }
        .card(highlight: needsYou > 0 ? Theme.attention.opacity(0.55) : nil)
    }
}

// MARK: - Channel

struct ChannelDetailView: View {
    @Environment(RemoteClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    let channelID: UUID
    let onEdit: () -> Void
    @State private var draft = ""
    @State private var targets: Set<UUID> = []
    @State private var busy = false
    @State private var error: String?
    @State private var openedAgent: AgentLink?
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if let channel = client.channel(channelID) {
                VStack(spacing: 0) {
                    header(channel)
                    Theme.line.frame(height: 1)
                    messages(channel)
                }
                .safeAreaInset(edge: .bottom, spacing: 0) { bottom(channel) }
            } else {
                VStack(spacing: 12) {
                    Text("This channel was deleted.").font(.system(size: 16)).foregroundStyle(Theme.muted)
                    Button("Back") { dismiss() }.buttonStyle(TileButtonStyle(compact: true))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .onAppear { client.watchChannel(channelID) }
        .onDisappear { if client.watchingChannel == channelID { client.watchChannel(nil) } }
        .sheet(item: $openedAgent) { link in
            AgentDetailView(agentID: link.id)
                .presentationDetents([.large])
                .presentationBackground { Theme.panel }
        }
    }

    private func header(_ channel: RemoteChannel) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                CircleButton(symbol: "chevron.left", label: "Back") { dismiss() }
                HStack(spacing: 4) {
                    Text("#").foregroundStyle(Theme.accent)
                    Text(channel.name).foregroundStyle(Theme.fg)
                }
                .font(.system(size: 20, weight: .bold)).lineLimit(1)
                Spacer()
                CircleButton(symbol: "pencil", label: "Edit Channel", action: onEdit)
                    .disabled(client.status != .connected)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(channel.members) { m in
                        let agent = m.agentID.flatMap(client.agent)
                        Button { if let agent { openedAgent = AgentLink(id: agent.id) } } label: {
                            HStack(spacing: 6) {
                                if let agent { StateDot(state: agent.state, size: 7) } else {
                                    Circle().fill(Theme.faint.opacity(0.5)).frame(width: 7, height: 7)
                                }
                                Text(m.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.fg)
                            }
                            .padding(.horizontal, 10).frame(height: 30)
                            .background(Capsule().fill(Theme.raise))
                            .overlay(Capsule().strokeBorder(Theme.line2))
                        }
                        .buttonStyle(.plain)
                        .disabled(agent == nil)
                    }
                }
            }
        }
        .readableWidth()
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 10)
    }

    private func messages(_ channel: RemoteChannel) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    let list = client.channelMessages[channelID]
                    if list == nil {
                        ProgressView().tint(Theme.accent).frame(maxWidth: .infinity).padding(.top, 40)
                    } else if list?.isEmpty == true {
                        Text("Send a message to start each project's session.")
                            .font(.system(size: 14)).foregroundStyle(Theme.faint)
                            .frame(maxWidth: .infinity).padding(.top, 40)
                    }
                    ForEach(list ?? []) { m in
                        MessageRow(message: m) {
                            if let id = m.agentID, client.agent(id) != nil { openedAgent = AgentLink(id: id) }
                        }
                        .id(m.id)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .readableWidth()
                .padding(.horizontal, 16).padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: client.channelMessages[channelID]?.count) { _, _ in
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
    }

    private func bottom(_ channel: RemoteChannel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            let agents = channel.members.compactMap { m in m.agentID.flatMap(client.agent) }
            ForEach(agents.filter { $0.state == .needsYou }) { agent in
                AgentRow(agent: agent, showProfile: false, profileName: nil, now: .now) {
                    openedAgent = AgentLink(id: agent.id)
                }
            }
            ForEach(agents.filter { $0.state == .working }) { agent in
                HStack(spacing: 8) {
                    StateDot(state: .working, size: 8)
                    Text(agent.project).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.fg)
                    Text(agent.activity ?? "working…").font(.system(size: 13)).foregroundStyle(Theme.working)
                        .lineLimit(1)
                }
            }
            if channel.members.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        target("All", on: targets.isEmpty) { targets = [] }
                        ForEach(channel.members) { m in
                            target(m.name, on: targets.contains(m.projectID)) {
                                if targets.contains(m.projectID) { targets.remove(m.projectID) } else { targets.insert(m.projectID) }
                            }
                        }
                    }
                }
            }
            if let error {
                Text(error).font(.system(size: 13)).foregroundStyle(Theme.error)
            } else if !channel.members.isEmpty {
                recipientLine(channel)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(placeholder(channel), text: $draft, axis: .vertical)
                    .lineLimit(1...6)
                    .font(.system(size: 15.5))
                    .foregroundStyle(Theme.fg)
                    .tint(Theme.accent)
                    .focused($focused)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 20).fill(Theme.raise))
                    .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(focused ? Theme.accent : Theme.line2))
                let ready = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !channel.members.isEmpty
                Button(action: send) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(ready ? Theme.accentInk : Theme.faint)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(ready ? Theme.accent : Theme.raise))
                }
                .buttonStyle(.plain)
                .disabled(!ready)
                .accessibilityLabel("Send")
            }
        }
        .disabled(busy || client.status != .connected)
        .readableWidth()
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 8)
        .background(Theme.panel)
        .overlay(alignment: .top) { Theme.line.frame(height: 1) }
    }

    /// Who the message will go to, as the Mac picks them: the chips, else @mentions, else every project. Every
    /// project of a bigger channel is shown in the attention color, since each one uses its account's usage.
    private func recipientLine(_ channel: RemoteChannel) -> some View {
        let members = channel.members
        let mentioned = ChannelNames.mentioned(in: draft, members: members, name: \.name)
        let to = !targets.isEmpty ? members.filter { targets.contains($0.projectID) }
            : (mentioned.isEmpty ? members : mentioned)
        let everyone = to.count == members.count && members.count > 1
        let text = everyone
            ? "To all \(members.count) projects" + (members.count > 2 ? ": each uses its account's usage. Pick projects or @name one to narrow it." : "")
            : "To " + to.map(\.name).joined(separator: ", ")
        return Text(text)
            .font(.system(size: 12.5))
            .foregroundStyle(everyone && members.count > 2 ? Theme.attention : Theme.faint)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func placeholder(_ channel: RemoteChannel) -> String {
        if channel.members.isEmpty { return "Add projects to this channel first" }
        let picked = channel.members.filter { targets.contains($0.projectID) }.map(\.name)
        return picked.isEmpty ? "Message #\(channel.name)…" : "Message \(picked.joined(separator: ", "))…"
    }

    private func target(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(on ? Theme.accentInk : Theme.fg)
                .padding(.horizontal, 12).frame(height: 30)
                .background(Capsule().fill(on ? Theme.accent : Theme.raise))
                .overlay(Capsule().strokeBorder(on ? ThemeColor.clear : Theme.line2))
        }
        .buttonStyle(.plain)
    }

    private func send() {
        let text = draft
        busy = true
        error = nil
        Task {
            do {
                try await client.perform(.channelSend(channelID: channelID, text: text,
                                                      targets: targets.isEmpty ? nil : Array(targets)))
                draft = ""
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}

private struct AgentLink: Identifiable { let id: UUID }

private struct MessageRow: View {
    let message: ChannelMessage
    let openAgent: () -> Void

    var body: some View {
        switch message.kind {
        case .user:
            VStack(alignment: .trailing, spacing: 4) {
                Text(message.text)
                    .font(.system(size: 15)).foregroundStyle(Theme.fg)
                    .textSelection(.enabled)
                    .padding(.horizontal, 13).padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 16).fill(Theme.accent.opacity(0.18)))
                if let targets = message.targets, !targets.isEmpty {
                    Text((message.from.map { "\($0) to " } ?? "To ") + targets.joined(separator: ", ") + " · " + time)
                        .font(.system(size: 11.5)).foregroundStyle(Theme.faint)
                }
            }
            .padding(.leading, 40)
            .frame(maxWidth: .infinity, alignment: .trailing)
        case .agent:
            VStack(alignment: .leading, spacing: 8) {
                Button(action: openAgent) {
                    HStack(spacing: 6) {
                        Text(message.project ?? "Agent").font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                        if let targets = message.targets, !targets.isEmpty {
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.right").font(.system(size: 10, weight: .semibold))
                                Text(targets.joined(separator: ", ")).font(.system(size: 13, weight: .medium))
                            }
                            .foregroundStyle(Theme.muted)
                            .accessibilityLabel("Passed to \(targets.joined(separator: ", "))")
                        }
                        Text(time).font(.system(size: 12)).foregroundStyle(Theme.faint)
                    }
                }
                .buttonStyle(.plain)
                MarkdownText(text: message.text)
            }
            .card(padding: 12)
        case .note:
            Text(message.text)
                .font(.system(size: 12.5)).foregroundStyle(Theme.faint)
                .frame(maxWidth: .infinity)
        }
    }

    private var time: String { message.date.formatted(date: .omitted, time: .shortened) }
}

// MARK: - Editor

/// Create a channel, or rename it, change its projects or delete it.
struct ChannelEditorView: View {
    @Environment(RemoteClient.self) private var client
    let channelID: UUID?
    /// Called when done.
    let done: (Outcome) -> Void

    enum Outcome {
        case cancelled, saved
        /// The new channel, once the Mac's snapshot has it (nil if it didn't show up in time).
        case created(UUID?)
        case deleted(UUID)
    }

    static let intro = "A channel groups projects in one profile. Each gets its own Claude session on your Mac. "
        + "Messages go to every project, or to the ones you pick, and each agent's reply comes back here."
    @State private var name = ""
    @State private var picked: [UUID] = []
    @State private var busy = false
    @State private var error: String?
    @State private var confirmDelete = false
    /// Set once you flip the switch; until then the Mac's default applies (on).
    @State private var agentsCanMessage: Bool?
    @State private var original: Set<UUID> = []
    @AppStorage("filter.profile") private var profileFilter = ""
    /// The channel's profile: its own, the one picked on the agents screen, or the first.
    @State private var profileID: UUID?
    @State private var groupID: UUID?

    private var relayOn: Bool {
        if let agentsCanMessage { return agentsCanMessage }
        if let channelID, let saved = client.channel(channelID)?.agentsCanMessage { return saved }
        return true
    }

    var body: some View {
        let snapshot = client.snapshot
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 10) {
                    CircleButton(symbol: "chevron.left", label: "Back") { done(.cancelled) }
                    Text(channelID == nil ? "New Channel" : "Edit Channel")
                        .font(.system(size: 22, weight: .bold)).foregroundStyle(Theme.fg)
                    Spacer()
                }
                if channelID == nil {
                    Text(Self.intro)
                        .font(.system(size: 14)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(title: "Name")
                    TextField("e.g. client-x", text: $name)
                        .textInputAutocapitalization(.never)
                        .font(.system(size: 15.5)).foregroundStyle(Theme.fg).tint(Theme.accent)
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.raise))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line2))
                }
                if let snapshot {
                    if channelID == nil, snapshot.profiles.count > 1 {
                        VStack(alignment: .leading, spacing: 8) {
                            SectionLabel(title: "Profile")
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(snapshot.profiles) { p in
                                        pill(p.name, on: profileID == p.id) {
                                            if profileID != p.id { profileID = p.id; picked = []; groupID = nil }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    let projects = snapshot.projects.filter { $0.profileID == profileID }
                    VStack(alignment: .leading, spacing: 8) {
                        SectionLabel(title: "Projects")
                        if projects.isEmpty {
                            Text("This profile has no projects yet.").font(.system(size: 14)).foregroundStyle(Theme.muted)
                        } else {
                            VStack(spacing: 0) {
                                ForEach(projects) { p in row(p, last: p.id == projects.last?.id) }
                            }
                            .background(RoundedRectangle(cornerRadius: 14).fill(Theme.pane))
                            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.line))
                        }
                    }
                    let groups = (snapshot.channelGroups ?? []).filter { $0.profileID == profileID }
                    if !groups.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            SectionLabel(title: "Group")
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    pill("No Group", on: groupID == nil) { groupID = nil }
                                    ForEach(groups) { g in pill(g.name, on: groupID == g.id) { groupID = g.id } }
                                }
                            }
                        }
                    }
                }
                Toggle(isOn: Binding(get: { relayOn }, set: { agentsCanMessage = $0 })) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Agents Can Message Each Other").font(.system(size: 15.5, weight: .medium)).foregroundStyle(Theme.fg)
                        Text("A reply that @mentions another project here is passed to its agent, a few times per "
                             + "message you send. Each one uses the profile's usage.")
                            .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .tint(Theme.accent)
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 14).fill(Theme.pane))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.line))
                Text("Each project gets its own Claude session for this channel on your Mac, on the profile's account.")
                    .font(.system(size: 13)).foregroundStyle(Theme.faint)
                if let error { Text(error).font(.system(size: 14)).foregroundStyle(Theme.error) }
                Button(channelID == nil ? "Create Channel" : "Save Changes", action: save)
                    .buttonStyle(TileButtonStyle(kind: .primary))
                    .disabled(busy || name.trimmingCharacters(in: .whitespaces).isEmpty || picked.isEmpty
                              || client.status != .connected)
                if let channelID {
                    Button(confirmDelete ? "Tap Again to Delete" : "Delete Channel") {
                        if confirmDelete { delete(channelID) } else { confirmDelete = true }
                    }
                    .buttonStyle(TileButtonStyle(kind: .destructive))
                    .disabled(busy || client.status != .connected)
                    Text("Its sessions keep running on your Mac.")
                        .font(.system(size: 12.5)).foregroundStyle(Theme.faint)
                }
            }
            .readableWidth()
            .padding(20)
        }
        .background(Theme.bg.ignoresSafeArea())
        .onAppear {
            if let channelID, let c = client.channel(channelID) {
                name = c.name
                picked = c.members.map(\.projectID)
                original = Set(picked)
                groupID = c.groupID
                profileID = c.profileID ?? c.members.first.flatMap { m in
                    client.snapshot?.projects.first { $0.id == m.projectID }?.profileID
                }
            } else {
                profileID = UUID(uuidString: profileFilter) ?? client.snapshot?.profiles.first?.id
            }
        }
    }

    private func pill(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 14, weight: .medium))
                .foregroundStyle(on ? Theme.accentInk : Theme.fg)
                .padding(.horizontal, 14).frame(height: 34)
                .background(Capsule().fill(on ? Theme.accent : Theme.raise))
                .overlay(Capsule().strokeBorder(on ? ThemeColor.clear : Theme.line2))
        }
        .buttonStyle(.plain)
    }

    private func row(_ p: RemoteProject, last: Bool) -> some View {
        let on = picked.contains(p.id)
        return Button {
            if let i = picked.firstIndex(of: p.id) { picked.remove(at: i) } else { picked.append(p.id) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 19)).foregroundStyle(on ? Theme.accent : Theme.faint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.name).font(.system(size: 15.5, weight: .medium)).foregroundStyle(Theme.fg)
                    if let branch = p.branch { Text(branch).font(.system(size: 12.5)).foregroundStyle(Theme.muted) }
                }
                Spacer()
            }
            .padding(.horizontal, 14).frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { if !last { Theme.line.frame(height: 1).padding(.leading, 45) } }
    }

    private func save() {
        busy = true
        error = nil
        Task {
            do {
                let before = Set((client.snapshot?.channels ?? []).map(\.id))
                try await client.perform(.channelSave(channelID: channelID, name: name, projectIDs: picked,
                                                      agentsCanMessage: agentsCanMessage))
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                let hasGroups = client.snapshot?.channelGroups != nil
                if let channelID {
                    if hasGroups, client.channel(channelID)?.groupID != groupID {
                        try await client.perform(.channelSetGroup(channelID: channelID, groupID: groupID))
                    }
                    done(.saved); busy = false; return
                }
                // The Mac doesn't answer with the new id: wait for the next snapshot to carry the channel.
                var created: UUID?
                for _ in 0..<20 where created == nil {
                    created = client.snapshot?.channels?.first { !before.contains($0.id) }?.id
                    if created == nil { try? await Task.sleep(for: .milliseconds(150)) }
                }
                if let created, let groupID, hasGroups {
                    try? await client.perform(.channelSetGroup(channelID: created, groupID: groupID))
                }
                done(.created(created))
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }

    private func delete(_ id: UUID) {
        busy = true
        Task {
            do {
                try await client.perform(.channelDelete(channelID: id))
                done(.deleted(id))
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}


/// Filtering shared by the agents screen and the channel list. Channels belong to one profile, so the profile
/// picked on the agents screen filters them.
enum MobileChannels {
    static func visible(_ snapshot: RemoteSnapshot?, _ profileFilter: String) -> [RemoteChannel] {
        let filter = UUID(uuidString: profileFilter)
        return (snapshot?.channels ?? []).filter { filter == nil || $0.profileID == nil || $0.profileID == filter }
            .sorted { ($0.lastDate ?? .distantPast) > ($1.lastDate ?? .distantPast) }
    }

    static func groups(_ snapshot: RemoteSnapshot?, _ profileFilter: String) -> [RemoteChannelGroup] {
        let filter = UUID(uuidString: profileFilter)
        return (snapshot?.channelGroups ?? []).filter { filter == nil || $0.profileID == filter }
    }

    static func profiles(_ snapshot: RemoteSnapshot?, _ profileFilter: String) -> [RemoteProfile] {
        let filter = UUID(uuidString: profileFilter)
        return (snapshot?.profiles ?? []).filter { filter == nil || $0.id == filter }
    }
}

/// Names a new channel group, or renames one.
struct GroupNameView: View {
    @Environment(RemoteClient.self) private var client
    let draft: ChannelListView.GroupDraft
    let done: () -> Void
    @State private var name = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(draft.groupID == nil ? "New Group" : "Rename Group")
                .font(.system(size: 20, weight: .bold)).foregroundStyle(Theme.fg)
            TextField("e.g. Clients", text: $name)
                .font(.system(size: 15.5)).foregroundStyle(Theme.fg).tint(Theme.accent)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.raise))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line2))
            if let error { Text(error).font(.system(size: 14)).foregroundStyle(Theme.error) }
            HStack(spacing: 10) {
                Button("Cancel", action: done).buttonStyle(TileButtonStyle())
                Button(draft.groupID == nil ? "Create Group" : "Rename") {
                    busy = true
                    Task {
                        do {
                            try await client.perform(.groupSave(groupID: draft.groupID, profileID: draft.profileID, name: name))
                            done()
                        } catch {
                            self.error = error.localizedDescription
                        }
                        busy = false
                    }
                }
                .buttonStyle(TileButtonStyle(kind: .primary))
                .disabled(busy || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .onAppear { name = draft.name }
    }
}
