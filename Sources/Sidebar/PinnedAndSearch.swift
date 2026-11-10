import SwiftUI

extension AppStore {
    func isPinned(_ session: ClaudeSession) -> Bool {
        guard let project = project(session.projectID), let p = profile(project.profileID) else { return false }
        return p.pinnedSessionIDs?.contains(session.id) == true
    }

    func togglePin(_ session: ClaudeSession) {
        guard let project = project(session.projectID),
              let i = profiles.firstIndex(where: { $0.id == project.profileID }) else { return }
        var ids = profiles[i].pinnedSessionIDs ?? []
        if let at = ids.firstIndex(of: session.id) { ids.remove(at: at) } else { ids.append(session.id) }
        profiles[i].pinnedSessionIDs = ids
        save()
    }

    /// Pinned sessions of a profile that still exist, in pin order.
    func pinnedSessions(in profileID: UUID) -> [ClaudeSession] {
        (profile(profileID)?.pinnedSessionIDs ?? []).compactMap { id in sessions.first { $0.id == id } }
    }
}

/// Search field look-alike that opens the search palette.
struct SidebarSearchButton: View {
    @Environment(WindowContext.self) private var context
    @State private var hovering = false

    var body: some View {
        Button { context.showPalette = true } label: {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").font(.system(size: 11.5, weight: .medium))
                Text("Search")
                Spacer(minLength: 4)
                if let keys = ShortcutStore.shared.binding(for: .search)?.display {
                    Text(keys).font(Theme.monoSmall).foregroundStyle(Theme.faint)
                }
            }
            .font(.system(size: 12.5))
            .foregroundStyle(hovering ? Theme.fg : Theme.muted)
            .padding(.horizontal, 9).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7).fill(hovering ? Theme.raise : Theme.pane))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.line))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Search sessions, projects, terminals and schedules" + ShortcutStore.shared.hint(.search))
    }
}

/// Pinned sessions. Only shown when this profile has at least one.
struct PinnedSection: View {
    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context

    var body: some View {
        let pinned = store.pinnedSessions(in: context.profileID)
        if !pinned.isEmpty {
            let current = store.workspace(context.profileID).activeTerminalID.flatMap { store.terminals[$0]?.claudeSessionID }
            VStack(alignment: .leading, spacing: 0) {
                SectionLabel(title: "Pinned")
                    .padding(.leading, 12).padding(.top, 10).padding(.bottom, 6)
                TimelineView(.periodic(from: .now, by: 30)) { timeline in
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(pinned) { session in
                            SessionRow(session: session, isCurrent: session.id == current, now: timeline.date,
                                       inset: 10, detail: store.project(session.projectID)?.name)
                        }
                    }
                    .padding(.horizontal, 6).padding(.bottom, 6)
                }
            }
            .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
        }
    }
}
