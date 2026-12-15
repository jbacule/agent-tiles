import SwiftUI

/// OWNER: sidebar agent. Profile switcher, projects + sessions, Schedules.
struct SidebarView: View {
    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context
    @State private var sheet: SidebarSheet?

    enum SidebarSheet: String, Identifiable {
        case newProfile, addFolder, profileSettings
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Traffic-light strip (the title bar is hidden), with Settings and the sidebar toggle on the right.
            HStack(spacing: 2) {
                HStack(spacing: 7) {
                    // The running app's icon (the Dev build has its own).
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 20, height: 20)
                        .accessibilityHidden(true)
                    if AppPaths.isDev { DevBuildBadge() }
                }
                .padding(.leading, 78)   // clear of the traffic lights
                Spacer()
                BrainButton()
                SettingsButton()
                SidebarToggleButton()
            }
            .padding(.trailing, 8)
            .frame(height: WindowChrome.topBarHeight)
            .contentShape(Rectangle())
            .gesture(WindowDragGesture())

            ProfileSwitcher(onNewProfile: { sheet = .newProfile }, onProfileSettings: { sheet = .profileSettings })
                .padding(.horizontal, 10).padding(.bottom, 6)

            SidebarSearchButton()
                .padding(.horizontal, 10).padding(.bottom, 4)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    PinnedSection()
                    ProjectsSection(onAddFolder: { sheet = .addFolder })
                    TasksSection()
                    ChannelsSection()
                    SchedulesSection()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.automatic)

        }
        .background(Theme.panel)
        .onChange(of: context.requestedSheet) { _, request in presentRequested(request) }
        // A request made while the sidebar was hidden arrives with the sidebar's first appearance.
        .onAppear { presentRequested(context.requestedSheet) }
        .sheet(item: $sheet) { kind in
            Group {
                switch kind {
                case .newProfile: NewProfileSheet()
                case .addFolder: AddFolderSheet()
                case .profileSettings: ProfileSettingsSheet()
                }
            }
            .environment(store)
            .environment(context)
        }
    }

    private func presentRequested(_ request: String?) {
        guard let request else { return }
        sheet = SidebarSheet(rawValue: request)
        context.requestedSheet = nil
    }
}

/// Marks the Debug build ("Agent Tiles Dev") so it isn't mistaken for the installed app.
private struct DevBuildBadge: View {
    var body: some View {
        Text("DEV")
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .tracking(1)
            .foregroundStyle(Theme.attention)
            .padding(.horizontal, 6)
            .frame(height: 18)
            .background(RoundedRectangle(cornerRadius: 4).fill(Theme.attentionSoft))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.attention.opacity(0.35), lineWidth: 1))
            .help("Agent Tiles Dev: Debug build of this working tree, with its own data in "
                  + "~/Library/Application Support/\(AppPaths.folderName)")
            .accessibilityLabel("Development build")
    }
}
