import SwiftUI

/// Tab bar + resizable pane tree of terminals for the window's profile.
struct WorkspaceView: View {
    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context

    var body: some View {
        let profileID = context.profileID
        let ws = store.workspace(profileID)

        VStack(spacing: 0) {
            TabBarView(profileID: profileID, workspace: ws)
            if let page = context.page {
                CenterPageView(page: page)
                    .id(page)
            } else if let channelID = context.activeChannel, ChannelHub.shared.channel(channelID) != nil {
                ChannelCenterView(channelID: channelID)
                    .id(channelID)
            } else if context.showingNewChannel {
                NewChannelCenterView()
            } else if let tab = ws.activeTab {
                PaneTreeView(node: tab.maximizedPane.map { .pane(terminalID: $0) } ?? tab.layout,
                             tabID: tab.id, profileID: profileID,
                             activeTerminalID: ws.activeTerminalID)
                    .id(tab.id)
                    .padding(6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.projects(in: profileID).isEmpty {
                WelcomeView()
            } else {
                EmptyWorkspaceView(profileID: profileID)
            }
        }
        .background(Theme.bg)
        // Focusing a terminal from anywhere (a tab, the sidebar, a notification, a split) brings the terminals back.
        .onChange(of: ws.activeTerminalID) { context.showTerminals() }
        .onChange(of: ws.activeTabID) { context.showTerminals() }
        .onChange(of: store.lastFocusRequest) { _, request in
            if request?.profileID == profileID { context.showTerminals() }
        }
        // Deleted channels lose their tabs.
        .onChange(of: ChannelHub.shared.channels.map(\.id)) { _, ids in
            for id in context.channelTabs where !ids.contains(id) { context.closeChannel(id) }
        }
    }
}

/// Shown when the profile has no tabs.
private struct EmptyWorkspaceView: View {
    @Environment(AppStore.self) private var store
    let profileID: UUID

    var body: some View {
        let name = store.profile(profileID)?.name ?? "this profile"
        let hasProjects = !store.projects(in: profileID).isEmpty

        VStack(spacing: 6) {
            Text("No terminals open in \(name)")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.fg)
            Text("Open a session from the left, or start a shell. Closed tabs keep their terminals running in the background.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
                .padding(.bottom, 8)
            Button("New terminal") { store.newShell(inProfile: profileID, mode: .newTab) }
                .buttonStyle(CenterButtonStyle(primary: true))
                .disabled(!hasProjects)
            if !hasProjects {
                Text("Add a folder to this profile first.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.faint)
                    .padding(.top, 4)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Shared button styles

/// Mockup `.btn` / `.btn.pri`.
struct CenterButtonStyle: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .lineLimit(1)
            .foregroundStyle(primary ? Theme.accentInk : Theme.fg)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 5).fill(primary ? Theme.accent : Theme.panel))
            .overlay(RoundedRectangle(cornerRadius: 5)
                .strokeBorder(primary ? Theme.accent : (hovering ? Theme.fg : Theme.line2), lineWidth: 1))
            .brightness(primary && hovering ? 0.06 : 0)
            .opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1) : 0.45)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// Mockup `.ib`: square icon button with a raised hover background.
struct IconButtonStyle: ButtonStyle {
    var size: CGFloat = 24
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12))
            .foregroundStyle(hovering && isEnabled ? Theme.fg : Theme.muted)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: 6).fill(hovering && isEnabled ? Theme.raise : .clear))
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}
