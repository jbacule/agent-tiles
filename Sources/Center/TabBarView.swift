import SwiftUI

/// 36pt tab bar: tabs with state dots, `+`, and split buttons for the active pane.
struct TabBarView: View {
    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context
    let profileID: UUID
    let workspace: Workspace

    @State private var endTargeted = false
    @State private var scrollWidth: CGFloat = 0

    var body: some View {
        let canCreate = store.defaultProjectID(for: profileID) != nil

        HStack(spacing: 0) {
            if !context.showSidebar {
                // Traffic lights sit here when the sidebar is hidden; the gap drags the window.
                Color.clear.frame(width: WindowChrome.trafficLightsWidth)
                    .contentShape(Rectangle())
                    .gesture(WindowDragGesture())
                SidebarToggleButton().padding(.trailing, 4)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(workspace.tabs) { tab in
                        TabItemView(tab: tab, isActive: !context.showsChannelCenter && tab.id == workspace.activeTabID,
                                    profileID: profileID)
                    }
                    // Channels belong to a profile: another profile's open channel tabs show in its own window.
                    ForEach(context.channelTabs.compactMap(ChannelHub.shared.channel)
                        .filter { $0.profileID == nil || $0.profileID == profileID }) { channel in
                        ChannelTabItemView(channel: channel, isActive: context.activeChannel == channel.id)
                    }
                    if context.newChannelOpen {
                        NewChannelTabItemView(isActive: context.activeChannel == nil && context.showingNewChannel)
                    }
                    if let page = context.page {
                        PageTabItemView(page: page)
                    }
                    Button { store.newShell(inProfile: profileID, mode: .newTab) } label: {
                        Image(systemName: "plus").font(.system(size: 13))
                    }
                    .buttonStyle(NewTabButtonStyle())
                    .disabled(!canCreate)
                    .help("New terminal tab" + ShortcutStore.shared.hint(.newTerminalTab))
                    .overlay(alignment: .trailing) {
                        Theme.accent.frame(width: 2).opacity(endTargeted ? 1 : 0).allowsHitTesting(false)
                    }
                }
                .frame(height: WindowChrome.topBarHeight)
                // Fill the visible width so the empty space reaches the split buttons. (A flexible view in
                // the row can't do this: the scroll view proposes no width, so it stays at its ideal size.)
                .frame(minWidth: scrollWidth, alignment: .leading)
                // The empty space after the tabs drags the window, and anywhere in the bar that isn't a tab
                // takes a drop "past the last tab": a pane dropped there opens in its own tab.
                .background {
                    Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture())
                }
                .contentShape(Rectangle())
                .onDrop(of: [WorkspaceDrag.type],
                        delegate: TabBarEndDropDelegate(store: store, profileID: profileID, isTargeted: $endTargeted))
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { scrollWidth = $0 }

            // Always-visible drag strip, so the window can still be moved when tabs fill the bar.
            Color.clear
                .frame(width: 32)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
                .onDrop(of: [WorkspaceDrag.type],
                        delegate: TabBarEndDropDelegate(store: store, profileID: profileID, isTargeted: $endTargeted))
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)

            ThemedMenu(items: {
                let maximized = workspace.activeTab?.maximizedPane != nil
                return [
                    .button("Split Right", icon: "rectangle.split.2x1", shortcut: .splitRight, disabled: !canCreate) {
                        store.newShell(inProfile: profileID, mode: .splitRight)
                    },
                    .button("Split Down", icon: "rectangle.split.1x2", shortcut: .splitDown, disabled: !canCreate) {
                        store.newShell(inProfile: profileID, mode: .splitDown)
                    },
                    .divider,
                    .button(maximized ? "Restore Split" : "Maximize Pane",
                            icon: maximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                            shortcut: .toggleMaximize,
                            disabled: (workspace.activeTab?.layout.terminalIDs.count ?? 0) < 2) {
                        if let id = workspace.activeTerminalID { store.toggleMaximized(id) }
                    },
                ]
            }) {
                EllipsisMenuLabel(size: 28)
            }
            .help("Tab actions")
            .padding(.horizontal, 6)
            .frame(maxHeight: .infinity)
            .overlay(alignment: .leading) { Theme.line.frame(width: 1) }

            HStack(spacing: 6) {
                AttentionPill()
                InspectorToggleButton()
            }
            .padding(.leading, 2).padding(.trailing, 8)
        }
        .frame(height: WindowChrome.topBarHeight)
        // The bottom border sits under the tabs; the active tab paints over it to blend into the content.
        .background(alignment: .bottom) {
            ZStack(alignment: .bottom) {
                Theme.panel
                Theme.line.frame(height: 1)
            }
        }
    }
}

/// A channel open in the center: `#name`, its agents' state dots, and a close button. Closing only closes the tab.
private struct ChannelTabItemView: View {
    @Environment(WindowContext.self) private var context
    let channel: Channel
    let isActive: Bool
    @State private var hovering = false

    var body: some View {
        let hub = ChannelHub.shared
        let states = hub.members(of: channel).compactMap { hub.agent(channelID: channel.id, projectID: $0.id)?.state }
        CappedWidthLayout(maxWidth: 220) {
            HStack(spacing: 7) {
                Image(systemName: "number")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isActive ? Theme.accent : Theme.faint)
                if states.contains(.needsYou) {
                    StateDot(state: .needsYou, size: 7)
                } else if states.contains(.working) {
                    StateDot(state: .working, size: 7)
                }
                Text(channel.name)
                    .font(.system(size: 12.5))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Button { context.closeChannel(channel.id) } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(IconButtonStyle(size: 20))
                .opacity(isActive || hovering ? 0.8 : 0)
                .help("Close channel tab; its sessions keep running")
            }
            .foregroundStyle(isActive || hovering ? Theme.fg : Theme.muted)
            .padding(.leading, 12)
            .padding(.trailing, 8)
            .frame(maxHeight: .infinity)
        }
        .frame(maxHeight: .infinity)
        .frame(height: 36)
        .background(isActive ? Theme.bg : ThemeColor.clear)
        .overlay(alignment: .trailing) { Theme.line.frame(width: 1) }
        .contentShape(Rectangle())
        .onTapGesture { context.openChannel(channel.id) }
        .onHover { hovering = $0 }
        .help("#\(channel.name)")
        .themedContextMenu {
            [
                .button("Close Tab", icon: "xmark", shortcut: .closeTab) { context.closeChannel(channel.id) },
                .divider,
                .button("Delete Channel", icon: "trash", destructive: true) { ChannelHub.shared.delete(channel.id) },
            ]
        }
    }
}

/// The New Channel editor open in the center. Closing it drops the draft.
private struct NewChannelTabItemView: View {
    @Environment(WindowContext.self) private var context
    let isActive: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "number")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isActive ? Theme.accent : Theme.faint)
            Text("New Channel").font(.system(size: 12.5)).lineLimit(1)
            Button { context.closeNewChannel() } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
            }
            .buttonStyle(IconButtonStyle(size: 20))
            .opacity(isActive || hovering ? 0.8 : 0)
            .help("Close without creating the channel")
        }
        .foregroundStyle(isActive || hovering ? Theme.fg : Theme.muted)
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(maxHeight: .infinity)
        .frame(height: 36)
        .background(isActive ? Theme.bg : ThemeColor.clear)
        .overlay(alignment: .trailing) { Theme.line.frame(width: 1) }
        .contentShape(Rectangle())
        .onTapGesture { context.startNewChannel() }
        .onHover { hovering = $0 }
    }
}

private struct TabItemView: View {
    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context
    let tab: WorkspaceTab
    let isActive: Bool
    let profileID: UUID
    @State private var hovering = false
    @State private var width: CGFloat = 0
    @State private var dropIndicator: TabDropIndicator?
    @State private var switchTask: Task<Void, Never>?

    var body: some View {
        // Sized to its title (up to 220pt), so wide windows don't stretch tabs into big empty boxes.
        CappedWidthLayout(maxWidth: 220) {
            content
        }
        .frame(maxHeight: .infinity)
        .frame(height: 36)
        .background(isActive ? Theme.bg : ThemeColor.clear)
        .background(dropIndicator == .into ? Theme.accent.opacity(0.16) : ThemeColor.clear)
        .overlay(alignment: .trailing) { Theme.line.frame(width: 1) }
        .overlay(alignment: dropIndicator == .before ? .leading : .trailing) {
            if dropIndicator == .before || dropIndicator == .after {
                Theme.accent.frame(width: 2).allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            context.showTerminals()
            store.selectTab(tab.id, in: profileID)
        }
        .onHover { hovering = $0 }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onDrag { WorkspaceDrag.begin(.tab(tab.id), profileID: profileID) }
        .onDrop(of: [WorkspaceDrag.type],
                delegate: TabDropDelegate(store: store, tabID: tab.id, profileID: profileID, width: width,
                                          indicator: $dropIndicator, switchTask: $switchTask))
    }

    private var content: some View {
        HStack(spacing: 7) {
            HStack(spacing: 3) {
                ForEach(tab.layout.terminalIDs, id: \.self) { id in
                    TabDot(terminalID: id)
                }
            }
            Text(tab.title)
                .font(.system(size: 12.5))
                .lineLimit(1)
                .truncationMode(.tail)
            Button { store.closeTab(tab.id, in: profileID) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
            }
            .buttonStyle(IconButtonStyle(size: 20))
            .opacity(isActive || hovering ? 0.8 : 0)
            .help("Close tab, terminals keep running in background" + ShortcutStore.shared.hint(.closeTab))
        }
        .foregroundStyle(isActive || hovering ? Theme.fg : Theme.muted)
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(maxHeight: .infinity)
    }
}

/// Its one subview at its natural width, capped at `maxWidth` (and at the space offered), never wider. A plain
/// `.frame(maxWidth:)` grows to the cap whenever there's room.
struct CappedWidthLayout: Layout {
    let maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let natural = view.sizeThatFits(.unspecified).width
        let width = min(natural, maxWidth, proposal.width ?? .infinity)
        let height = view.sizeThatFits(ProposedViewSize(width: width, height: proposal.height)).height
        return CGSize(width: width, height: proposal.height ?? height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// Observes one terminal so a state change only redraws its dot.
private struct TabDot: View {
    @Environment(AppStore.self) private var store
    let terminalID: UUID

    var body: some View {
        StateDot(state: store.terminals[terminalID]?.state, size: 6)
    }
}

private struct NewTabButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(hovering && isEnabled ? Theme.fg : Theme.muted)
            .frame(width: 36)
            .frame(maxHeight: .infinity)
            .background(hovering && isEnabled ? Theme.raise : ThemeColor.clear)
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}
