import SwiftUI

/// OWNER: sidebar agent. Profile switcher, projects + sessions, Artifacts, Schedules.
struct SidebarView: View {
    var body: some View {
        Text("Sidebar").foregroundStyle(Theme.muted)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.panel)
    }
}
