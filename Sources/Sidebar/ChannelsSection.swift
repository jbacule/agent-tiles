import SwiftUI

/// Sidebar list of the window's profile's channels: groups first (collapsible), then channels in no group.
/// A row opens the channel as a tab in this window's center.
struct ChannelsSection: View {
    @Environment(WindowContext.self) private var context
    @AppStorage("sidebar.channels.collapsed") private var collapsed = false
    /// The group being named: a new one (nil id) or a rename.
    @State private var naming: GroupNaming?

    var body: some View {
        let hub = ChannelHub.shared
        let _ = hub.revision
        let channels = hub.channels(in: context.profileID)
        let groups = hub.groups(in: context.profileID)
        let ungrouped = channels.filter { c in c.groupID.flatMap(hub.group) == nil }
        SidebarAccordion(title: "Channels", isCollapsed: $collapsed) {
            // Room for the buttons laid over the header (a button inside the header's button wouldn't take the click).
            Text("\(channels.count)").padding(.trailing, 50)
        } content: {
            if channels.isEmpty && groups.isEmpty {
                Button { context.startNewChannel() } label: {
                    SidebarEmptyLine(text: "No channels · New Channel…")
                }
                .buttonStyle(.plain)
                .help("Create a channel to message several projects at once")
            }
            ForEach(groups) { group in
                ChannelGroupBlock(group: group, channels: channels.filter { $0.groupID == group.id }, groups: groups,
                                  onRename: { naming = GroupNaming(id: group.id, name: group.name) })
            }
            ForEach(ungrouped) { channel in
                SidebarChannelRow(channel: channel, groups: groups)
            }
        }
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 0) {
                SidebarIconButton(systemImage: "folder.badge.plus", help: "New Group", isOn: false) {
                    naming = GroupNaming(id: nil, name: "")
                }
                SidebarIconButton(systemImage: "plus", help: "New Channel" + ShortcutStore.shared.hint(.toggleChannels),
                                  isOn: context.showingNewChannel) {
                    context.newChannelGroup = nil
                    context.startNewChannel()
                }
            }
            .padding(.top, 6).padding(.trailing, 4)
        }
        .sheet(item: $naming) { item in
            GroupNameSheet(naming: item, profileID: context.profileID) { naming = nil }
        }
    }
}

struct GroupNaming: Identifiable {
    /// Nil for a new group.
    var id: UUID?
    var name: String
}

/// A collapsible group header with its channels under it.
private struct ChannelGroupBlock: View {
    @Environment(WindowContext.self) private var context
    let group: ChannelGroup
    let channels: [Channel]
    let groups: [ChannelGroup]
    let onRename: () -> Void
    @State private var hovering = false

    var body: some View {
        let hub = ChannelHub.shared
        VStack(alignment: .leading, spacing: 0) {
            Button { hub.setCollapsed(group.id, !group.collapsed) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .frame(width: 10)
                        .rotationEffect(.degrees(group.collapsed ? -90 : 0))
                    Image(systemName: "folder").font(.system(size: 11))
                    Text(group.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(channels.count)").font(Theme.monoSmall)
                }
                .foregroundStyle(hovering ? Theme.fg : Theme.muted)
                .padding(.horizontal, 8).frame(height: 26)
                .hoverRow(hovering)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(group.collapsed ? "Show \(group.name)" : "Hide \(group.name)")
            .themedContextMenu {
                [
                    .button("New Channel in Group", icon: "plus") {
                        context.newChannelGroup = group.id
                        context.startNewChannel()
                    },
                    .button("Rename Group", icon: "pencil", action: onRename),
                    .divider,
                    .button("Delete Group", icon: "trash", destructive: true) { hub.deleteGroup(group.id) },
                ]
            }
            if !group.collapsed {
                if channels.isEmpty {
                    SidebarEmptyLine(text: "No channels").padding(.leading, 14)
                }
                ForEach(channels) { channel in
                    SidebarChannelRow(channel: channel, groups: groups).padding(.leading, 12)
                }
            }
        }
    }
}

private struct SidebarChannelRow: View {
    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context
    let channel: Channel
    let groups: [ChannelGroup]

    var body: some View {
        let hub = ChannelHub.shared
        let members = hub.members(of: channel)
        let states = members.compactMap { hub.agent(channelID: channel.id, projectID: $0.id)?.state }
        let needsYou = states.filter { $0 == .needsYou }.count
        Button { context.openChannel(channel.id) } label: {
            SidebarItemRow(systemImage: "number", title: channel.name) {
                subline(members)
            } actions: {
                EmptyView()
            }
            .overlay(alignment: .trailing) {
                Group {
                    if needsYou > 0 {
                        Text("\(needsYou)")
                            .font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.accentInk)
                            .padding(.horizontal, 5).frame(height: 15)
                            .background(Capsule().fill(Theme.attention))
                    } else if states.contains(.working) {
                        StateDot(state: .working, size: 7)
                    }
                }
                .padding(.trailing, 10)
            }
        }
        .buttonStyle(.plain)
        .help("Open #\(channel.name)")
        .themedContextMenu {
            var items: [ThemedMenuItem] = [
                .button("Open Channel", icon: "number") { context.openChannel(channel.id) },
            ]
            let others = groups.filter { $0.id != channel.groupID }
            if !others.isEmpty || channel.groupID != nil { items.append(.divider) }
            for g in others {
                items.append(.button("Move to \(g.name)", icon: "folder") { hub.setGroup(channel.id, g.id) })
            }
            if channel.groupID != nil {
                items.append(.button("Remove from Group", icon: "folder.badge.minus") { hub.setGroup(channel.id, nil) })
            }
            items += [.divider, .button("Delete Channel", icon: "trash", destructive: true) { hub.delete(channel.id) }]
            return items
        }
    }

    private func subline(_ members: [Project]) -> Text {
        let names = members.map(\.name).joined(separator: ", ")
        let last = channel.messages.last { $0.kind != .note }.map { RelativeTime.short($0.date) }
        return Text([names.isEmpty ? "No projects" : names, last].compactMap { $0 }.joined(separator: " · "))
    }
}

/// Names a new channel group, or renames one.
private struct GroupNameSheet: View {
    let naming: GroupNaming
    let profileID: UUID
    let done: () -> Void
    @State private var name = ""

    var body: some View {
        SheetChrome(title: naming.id == nil ? "New Group" : "Rename Group",
                    subtitle: "Groups keep this profile's channels together in the sidebar.") {
            SheetField(label: "Name") {
                SheetTextField(placeholder: "e.g. Clients", text: $name, onSubmit: save)
            }
        } footer: {
            Button("Cancel", action: done)
                .buttonStyle(SidebarButtonStyle())
                .keyboardShortcut(.cancelAction)
            Button(naming.id == nil ? "Create Group" : "Rename", action: save)
                .buttonStyle(SidebarButtonStyle(primary: true))
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .onAppear { name = naming.name }
    }

    private func save() {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        ChannelHub.shared.saveGroup(naming.id, name: name, profileID: profileID)
        done()
    }
}
