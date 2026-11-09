import SwiftUI

/// Root of a window: sidebar | terminals + status bar | agent inspector.
struct WindowRoot: View {
    @Binding var profileID: UUID
    @Environment(AppStore.self) private var store
    @State private var context: WindowContext?

    var body: some View {
        Group {
            if let context {
                WindowContent()
                    .environment(context)
                    .focusedSceneValue(\.windowContext, context)
                    .onChange(of: context.profileID) { old, new in
                        profileID = new
                        store.profilesWithOpenWindow.remove(old)
                        store.profilesWithOpenWindow.insert(new)
                    }
            } else {
                Color.clear
            }
        }
        .onAppear {
            let id = store.profile(profileID)?.id ?? store.profiles[0].id
            context = WindowContext(profileID: id)
            profileID = id
            store.profilesWithOpenWindow.insert(id)
        }
        .onDisappear {
            if let id = context?.profileID { store.profilesWithOpenWindow.remove(id) }
        }
    }
}

private struct WindowContent: View {
    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context

    var body: some View {
        @Bindable var context = context
        let profile = store.profile(context.profileID)
        let columns = Binding<NavigationSplitViewVisibility>(
            get: { context.showSidebar ? .all : .detailOnly },
            set: { context.showSidebar = $0 != .detailOnly })

        NavigationSplitView(columnVisibility: columns) {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 340)
                .toolbar(removing: .sidebarToggle)
        } detail: {
            VStack(spacing: 0) {
                WorkspaceView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                StatusBarView()
            }
            .background(Theme.bg)
            .inspector(isPresented: $context.showInspector) {
                InspectorView()
                    .inspectorColumnWidth(min: 240, ideal: 284, max: 380)
            }
        }
        // The title bar is hidden (see AgentTilesApp); this title only names the window in
        // Mission Control and the Window menu.
        .navigationTitle("Agent Tiles — \(profile?.name ?? "")")
    }
}

/// Height of the top row, shared by the tab bar, the sidebar's traffic-light strip and the
/// inspector header so their bottom edges line up.
enum WindowChrome {
    static let topBarHeight: CGFloat = 38
    /// Room for the traffic lights when the sidebar is hidden.
    static let trafficLightsWidth: CGFloat = 78
}

/// Show/hide the sidebar. Lives in the sidebar's top strip, or the tab bar when the sidebar is hidden.
struct SidebarToggleButton: View {
    @Environment(WindowContext.self) private var context

    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { context.showSidebar.toggle() }
        } label: {
            Image(systemName: "sidebar.left").font(.system(size: 13))
                .foregroundStyle(Theme.muted)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(context.showSidebar ? "Hide sidebar" : "Show sidebar")
    }
}

/// Show/hide the agents panel. Lives at the right end of the tab bar.
struct InspectorToggleButton: View {
    @Environment(WindowContext.self) private var context

    var body: some View {
        Button {
            context.showInspector.toggle()
        } label: {
            Image(systemName: "sidebar.right").font(.system(size: 13))
                .foregroundStyle(context.showInspector ? Theme.fg : Theme.muted)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(context.showInspector ? "Hide agents panel" : "Show agents panel")
    }
}

/// "3 need you" pill in the toolbar. Jumps to the next agent waiting on approval.
struct AttentionPill: View {
    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let waiting = store.agents(in: nil).filter { $0.state == .needsYou }
        if !waiting.isEmpty {
            Button {
                guard let next = waiting.first else { return }
                if next.profileID == context.profileID {
                    store.focus(next.id)
                } else if store.profilesWithOpenWindow.contains(next.profileID) {
                    store.focus(next.id)
                    openWindow(value: next.profileID)
                } else {
                    context.profileID = next.profileID
                    store.focus(next.id)
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "bell").font(.system(size: 10.5, weight: .semibold))
                    Text("\(waiting.count) need\(waiting.count == 1 ? "s" : "") you")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(Theme.attention)
                .padding(.horizontal, 9).frame(height: 24)
                .background(Capsule().fill(Theme.attention.opacity(0.13)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help("Jump to the next agent waiting for approval")
        }
    }
}
