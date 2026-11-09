import SwiftUI

/// 36pt tab bar: tabs with state dots, `+`, and split buttons for the active pane.
struct TabBarView: View {
    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context
    let profileID: UUID
    let workspace: Workspace

    var body: some View {
        let canCreate = store.defaultProjectID(for: profileID) != nil

        HStack(spacing: 0) {
            if !context.showSidebar {
                // Traffic lights sit here when the sidebar is hidden.
                Color.clear.frame(width: WindowChrome.trafficLightsWidth)
                SidebarToggleButton().padding(.trailing, 4)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(workspace.tabs) { tab in
                        TabItemView(tab: tab, isActive: tab.id == workspace.activeTabID, profileID: profileID)
                    }
                    Button { store.newShell(inProfile: profileID, mode: .newTab) } label: {
                        Image(systemName: "plus").font(.system(size: 13))
                    }
                    .buttonStyle(NewTabButtonStyle())
                    .disabled(!canCreate)
                    .help("New terminal tab")
                }
                .frame(height: WindowChrome.topBarHeight)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)

            HStack(spacing: 2) {
                Button { store.newShell(inProfile: profileID, mode: .splitRight) } label: {
                    Image(systemName: "rectangle.split.2x1")
                }
                .help("Split active pane right")
                Button { store.newShell(inProfile: profileID, mode: .splitDown) } label: {
                    Image(systemName: "rectangle.split.1x2")
                }
                .help("Split active pane down")
            }
            .buttonStyle(IconButtonStyle(size: 28))
            .disabled(!canCreate)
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
        // The title bar is hidden, so the tab bar is where the window is dragged from.
        .gesture(WindowDragGesture())
        // The bottom border sits under the tabs; the active tab paints over it to blend into the content.
        .background(alignment: .bottom) {
            ZStack(alignment: .bottom) {
                Theme.panel
                Theme.line.frame(height: 1)
            }
        }
    }
}

private struct TabItemView: View {
    @Environment(AppStore.self) private var store
    let tab: WorkspaceTab
    let isActive: Bool
    let profileID: UUID
    @State private var hovering = false

    var body: some View {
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
            .help("Close tab (terminals keep running in background)")
        }
        .foregroundStyle(isActive || hovering ? Theme.fg : Theme.muted)
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(maxWidth: 220, maxHeight: .infinity)
        .frame(height: 36)
        .background(isActive ? Theme.bg : Color.clear)
        .overlay(alignment: .trailing) { Theme.line.frame(width: 1) }
        .contentShape(Rectangle())
        .onTapGesture { store.selectTab(tab.id, in: profileID) }
        .onHover { hovering = $0 }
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
            .background(hovering && isEnabled ? Theme.raise : Color.clear)
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}
