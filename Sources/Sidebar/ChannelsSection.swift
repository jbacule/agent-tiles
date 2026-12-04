import SwiftUI

/// Sidebar list of channels (every profile's projects can be in one, so it doesn't follow the profile switcher).
/// A row opens the channel as a tab in this window's center.
struct ChannelsSection: View {
    @Environment(WindowContext.self) private var context
    @AppStorage("sidebar.channels.collapsed") private var collapsed = false

    var body: some View {
        let hub = ChannelHub.shared
        let _ = hub.revision
        SidebarAccordion(title: "Channels", isCollapsed: $collapsed) {
            // Room for the New Channel button laid over the header (a button inside the header's button
            // wouldn't take the click).
            Text("\(hub.channels.count)").padding(.trailing, 26)
        } content: {
            if hub.channels.isEmpty {
                Button { context.startNewChannel() } label: {
                    SidebarEmptyLine(text: "No channels · New Channel…")
                }
                .buttonStyle(.plain)
                .help("Create a channel to message several projects at once")
            } else {
                ForEach(hub.channels) { channel in
                    SidebarChannelRow(channel: channel)
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            SidebarIconButton(systemImage: "plus", help: "New Channel" + ShortcutStore.shared.hint(.toggleChannels),
                              isOn: context.showingNewChannel) {
                context.startNewChannel()
            }
            .padding(.top, 6).padding(.trailing, 4)
        }
    }
}

private struct SidebarChannelRow: View {
    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context
    let channel: Channel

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
            [
                .button("Open Channel", icon: "number") { context.openChannel(channel.id) },
                .divider,
                .button("Delete Channel", icon: "trash", destructive: true) { hub.delete(channel.id) },
            ]
        }
    }

    private func subline(_ members: [Project]) -> Text {
        let names = members.map(\.name).joined(separator: ", ")
        let last = channel.messages.last { $0.kind != .note }.map { RelativeTime.short($0.date) }
        return Text([names.isEmpty ? "No projects" : names, last].compactMap { $0 }.joined(separator: " · "))
    }
}
