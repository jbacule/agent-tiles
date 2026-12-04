import SwiftUI

/// Root of a window: sidebar | terminals + status bar | agent inspector.
struct WindowRoot: View {
    @Binding var profileID: UUID
    @Environment(AppStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    /// Saved windows are reopened once per launch.
    @MainActor private static var reopened = false
    @State private var context: WindowContext?
    @State private var nsWindow: NSWindow?

    var body: some View {
        Group {
            if let context {
                WindowContent()
                    .appTheme(store.profile(context.profileID)?.theme ?? .midnight)
                    .environment(context)
                    .focusedSceneValue(\.windowContext, context)
                    // Put the window back where this profile's window was last time: desktop, size and position.
                    .background(WindowAccessor { window in
                        nsWindow = window
                        WindowPlacement.attach(window, profileID: context.profileID, restore: true)
                    })
                    .onChange(of: context.profileID) { old, new in
                        profileID = new
                        store.lastProfileID = new
                        store.profilesWithOpenWindow.remove(old)
                        store.profilesWithOpenWindow.insert(new)
                        if let nsWindow { WindowPlacement.attach(nsWindow, profileID: new, restore: false) }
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
            store.lastProfileID = id
            store.openProfileWindow = { [openWindow] in openWindow(value: $0) }
            reopenSavedWindows(except: id)
        }
        .onDisappear {
            if let id = context?.profileID { store.profilesWithOpenWindow.remove(id) }
        }
    }

    /// Bring back a window for every profile that had one when the app last quit.
    private func reopenSavedWindows(except id: UUID) {
        guard !Self.reopened else { return }
        Self.reopened = true
        for other in WorkspacePersistence.windowsToReopen where other != id {
            openWindow(value: other)
        }
    }
}

private struct WindowContent: View {
    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context
    @Environment(\.openWindow) private var openWindow
    @Environment(\.controlActiveState) private var activeState

    /// Persisted across windows and launches. Clamped on read, so a stale value can't break the layout.
    @AppStorage("layout.sidebarWidth") private var sidebarWidth = Double(ColumnLimits.sidebar.ideal)
    @AppStorage("layout.inspectorWidth") private var inspectorWidth = Double(ColumnLimits.inspector.ideal)

    var body: some View {
        let profile = store.profile(context.profileID)

        VStack(spacing: 0) {
        GeometryReader { geo in
            let total = geo.size.width
            let sidebarW = context.showSidebar
                ? ColumnLimits.sidebar.clamp(sidebarWidth, room: total - shownInspectorWidth) : 0
            let inspectorW = context.showInspector
                ? ColumnLimits.inspector.clamp(inspectorWidth, room: total - sidebarW) : 0

            HStack(spacing: 0) {
                if context.showSidebar {
                    SidebarView()
                        .frame(width: sidebarW)
                        .overlay(alignment: .trailing) { Theme.line.frame(width: 1) }
                        .transition(.move(edge: .leading))
                }
                WorkspaceView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.bg)
                if context.showInspector {
                    InspectorView()
                        .frame(width: inspectorW)
                        .overlay(alignment: .leading) { Theme.line.frame(width: 1) }
                        .transition(.move(edge: .trailing))
                }
            }
            // Handles sit above everything (including the terminals' AppKit views) so they always get the drag.
            .overlay(alignment: .leading) {
                if context.showSidebar {
                    ColumnResizeHandle(width: sidebarW, limits: ColumnLimits.sidebar,
                                       room: total - inspectorW, edge: .trailing) { sidebarWidth = $0 }
                        .offset(x: sidebarW - ColumnResizeHandle.hitWidth / 2)
                }
            }
            .overlay(alignment: .trailing) {
                if context.showInspector {
                    ColumnResizeHandle(width: inspectorW, limits: ColumnLimits.inspector,
                                       room: total - sidebarW, edge: .leading) { inspectorWidth = $0 }
                        .offset(x: -(inspectorW - ColumnResizeHandle.hitWidth / 2))
                }
            }
        }
            // Status bar spans the whole window, under all three columns.
            StatusBarView()
        }
        .animation(.easeInOut(duration: 0.2), value: context.showInspector)
        .overlay(alignment: .top) {
            if context.showPalette {
                ZStack(alignment: .top) {
                    Color.black.opacity(0.35)
                        .contentShape(Rectangle())
                        .onTapGesture { context.showPalette = false }
                    CommandPalette(onAddFolder: { context.requestSheet("addFolder") },
                                   onNewProfile: { context.requestSheet("newProfile") })
                        .padding(.top, 90)
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: context.showPalette)
        // Run under the hidden title bar so the tab bar, sidebar toggle and agents header share the
        // traffic lights' row (see WindowChromeConfigurator).
        .ignoresSafeArea(.container, edges: .top)
        .background(WindowChromeConfigurator())
        // The title bar is hidden (see AgentTilesApp); this title only names the window in
        // Mission Control and the Window menu.
        .navigationTitle("Agent Tiles — \(profile?.name ?? "")")
        // Remember the window the user was last in, so a clicked notification switches that one.
        .onChange(of: activeState, initial: true) { _, state in
            if state == .key { store.lastProfileID = context.profileID }
        }
        .onReceive(NotificationCenter.default.publisher(for: .agentTilesRevealTerminal)) { note in
            if let id = note.object as? UUID { revealFromNotification(id) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .agentTilesSwitchProfile)) { note in
            if let id = note.object as? UUID { switchFromOutside(id) }
        }
        // A channel (or New Channel) asked for from outside a window, like the menu bar: the window the user was
        // last in shows it in its center.
        .onReceive(NotificationCenter.default.publisher(for: .agentTilesOpenChannelInWindow)) { note in
            guard isSwitcher else { return }
            if let id = note.object as? UUID { context.openChannel(id) } else { context.startNewChannel() }
            NSApplication.shared.activate()
            openWindow(value: context.profileID)
        }
    }

    /// A notification was clicked. Exactly one window acts: the one already showing the terminal's profile,
    /// or else the window the user was last in, which switches to that profile.
    private func revealFromNotification(_ id: UUID) {
        guard let t = store.terminals[id] else { return }
        if t.profileID == context.profileID {
            openWindow(value: context.profileID)
            store.focus(id)
            return
        }
        guard !store.profilesWithOpenWindow.contains(t.profileID), isSwitcher else { return }
        context.profileID = t.profileID
        store.focus(id)
    }

    /// The assistant asked to show a profile that has no window of its own (see `ProfileNavigation`): the
    /// window the user was last in switches to it and comes forward.
    private func switchFromOutside(_ id: UUID) {
        guard store.profile(id) != nil, !store.profilesWithOpenWindow.contains(id), isSwitcher else { return }
        context.profileID = id
        // Once the scene's value follows the switch, this brings the same window forward.
        DispatchQueue.main.async { openWindow(value: id) }
    }

    /// Whether this window is the one that switches profiles for actions from outside any window: the window
    /// the user was last in, or else the first open one.
    private var isSwitcher: Bool {
        let open = store.profiles.map(\.id).filter { store.profilesWithOpenWindow.contains($0) }
        let switcher = store.lastProfileID.flatMap { open.contains($0) ? $0 : nil } ?? open.first
        return switcher == context.profileID
    }

    private var shownInspectorWidth: CGFloat {
        context.showInspector ? ColumnLimits.inspector.clamp(inspectorWidth, room: .infinity) : 0
    }
}

/// Min / default / max widths for the side columns. The terminals always keep at least `minCenter`.
struct ColumnLimits {
    let min: CGFloat
    let ideal: CGFloat
    let max: CGFloat

    static let sidebar = ColumnLimits(min: 200, ideal: 250, max: 420)
    static let inspector = ColumnLimits(min: 240, ideal: 284, max: 480)
    /// Narrowest the center (terminals) column may get from dragging a side column.
    static let minCenter: CGFloat = 360

    /// `room` is the window width minus the other side column.
    func clamp(_ value: Double, room: CGFloat) -> CGFloat {
        let upper = Swift.max(min, Swift.min(max, room - Self.minCenter))
        return Swift.min(Swift.max(CGFloat(value), min), upper)
    }
}

/// Invisible drag strip over a column divider. Double-click resets the column to its default width.
private struct ColumnResizeHandle: View {
    static let hitWidth: CGFloat = 8

    let width: CGFloat
    let limits: ColumnLimits
    let room: CGFloat
    /// Which edge of its column the handle sits on; dragging toward the center shrinks the column.
    let edge: HorizontalEdge
    let onChange: (Double) -> Void

    @State private var startWidth: CGFloat?
    @State private var hovering = false

    var body: some View {
        Rectangle()
            .fill(Theme.accent.opacity(hovering || startWidth != nil ? 0.6 : 0))
            .frame(width: 2)
            .frame(width: Self.hitWidth)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .onHover { inside in
                withAnimation(.easeOut(duration: 0.12)) { hovering = inside }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { drag in
                        let start = startWidth ?? width
                        if startWidth == nil { startWidth = width }
                        let delta = edge == .trailing ? drag.translation.width : -drag.translation.width
                        onChange(Double(limits.clamp(Double(start + delta), room: room)))
                    }
                    .onEnded { _ in startWidth = nil }
            )
            .onTapGesture(count: 2) { onChange(Double(limits.ideal)) }
            .help("Drag to resize · double-click to reset")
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
        .help((context.showSidebar ? "Hide sidebar" : "Show sidebar") + ShortcutStore.shared.hint(.toggleSidebar))
    }
}

/// Opens the Settings window (⌘,). Lives in the sidebar's top strip, next to the sidebar toggle.
struct SettingsButton: View {
    @Environment(\.openSettings) private var openSettings
    @State private var hovering = false

    var body: some View {
        Button { openSettings() } label: {
            Image(systemName: "gearshape").font(.system(size: 13))
                .foregroundStyle(hovering ? Theme.fg : Theme.muted)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Settings (⌘,)")
        .accessibilityLabel("Settings")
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
        .help((context.showInspector ? "Hide agents panel" : "Show agents panel")
              + ShortcutStore.shared.hint(.toggleInspector))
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
                context.jumpToWaitingAgent(store: store, openWindow: openWindow)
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
            .help("Jump to the next agent waiting for approval" + ShortcutStore.shared.hint(.jumpToWaitingAgent))
        }
    }
}
