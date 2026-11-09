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
        let tab = store.workspace(context.profileID).activeTab

        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 340)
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
        .navigationTitle(profile?.name ?? "Agent Tiles")
        .navigationSubtitle(tab?.title ?? "")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                AttentionPill()
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    context.showInspector.toggle()
                } label: {
                    Label("Agents", systemImage: "sidebar.right")
                }
                .help("Show or hide the agents panel")
            }
        }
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
                Label("\(waiting.count) need\(waiting.count == 1 ? "s" : "") you", systemImage: "bell")
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(Theme.attention)
            }
            .help("Jump to the next agent waiting for approval")
        }
    }
}
