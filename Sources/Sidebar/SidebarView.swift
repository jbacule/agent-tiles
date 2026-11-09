import SwiftUI

/// OWNER: sidebar agent. Profile switcher, projects + sessions, Artifacts, Schedules.
struct SidebarView: View {
    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context
    @State private var sheet: SidebarSheet?

    enum SidebarSheet: String, Identifiable {
        case newProfile, addFolder
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Traffic-light strip (the title bar is hidden), with the sidebar toggle on the right.
            HStack {
                Spacer()
                SidebarToggleButton()
            }
            .padding(.trailing, 8)
            .frame(height: WindowChrome.topBarHeight)
            .contentShape(Rectangle())
            .gesture(WindowDragGesture())

            ProfileSwitcher(onNewProfile: { sheet = .newProfile })
                .padding(.horizontal, 10).padding(.bottom, 4)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ProjectsSection(onAddFolder: { sheet = .addFolder })
                    ArtifactsSection()
                    SchedulesSection()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.automatic)

            Text("Sessions read from ~/.claude/projects")
                .font(Theme.monoSmall)
                .foregroundStyle(Theme.faint)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
        }
        .background(Theme.panel)
        .sheet(item: $sheet) { kind in
            Group {
                switch kind {
                case .newProfile: NewProfileSheet()
                case .addFolder: AddFolderSheet()
                }
            }
            .environment(store)
            .environment(context)
        }
    }
}
