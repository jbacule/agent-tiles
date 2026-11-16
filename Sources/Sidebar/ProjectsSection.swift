import SwiftUI
import AppKit

/// "PROJECTS" header plus the window profile's folders and their Claude sessions.
struct ProjectsSection: View {
    var onAddFolder: () -> Void

    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context

    var body: some View {
        let projects = store.projects(in: context.profileID)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                SectionLabel(title: "Projects")
                Spacer(minLength: 0)
                if projects.count > 1 {
                    let current = store.profile(context.profileID)?.projectSort ?? .manual
                    ThemedMenu(alignment: .trailing, items: { sortItems(current: current) }) {
                        IconMenuLabel(systemImage: "arrow.up.arrow.down",
                                      help: "Sort projects (\(current.title.lowercased()))")
                    }
                }
                SidebarIconButton(systemImage: "folder.badge.plus", help: "Add folder", action: onAddFolder)
            }
            .padding(.leading, 12).padding(.trailing, 10).padding(.top, 10).padding(.bottom, 6)

            if projects.isEmpty {
                Text("No folders in this profile yet. Add one to pull in its Claude sessions.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14).padding(.vertical, 8)
            } else {
                // Refresh relative times every 30s.
                TimelineView(.periodic(from: .now, by: 30)) { timeline in
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(projects) { project in
                            ProjectRow(project: project, now: timeline.date)
                        }
                    }
                    .padding(.horizontal, 6).padding(.bottom, 6)
                    .animation(.easeOut(duration: 0.15), value: projects.map(\.id))
                }
            }
        }
    }

    private func sortItems(current: ProjectSort) -> [ThemedMenuItem] {
        ProjectSort.allCases.map { sort in
            .button(sort.title, icon: sort.icon, checked: sort == current) {
                store.setProjectSort(sort, for: context.profileID)
            }
        }
    }
}

/// In-app drag of a project header to reorder the sidebar. Uses the workspace's private pasteboard type so
/// terminals ignore it; tab and pane drop targets see no workspace item and refuse it.
@MainActor
enum ProjectDrag {
    private(set) static var current: (projectID: UUID, profileID: UUID)?

    static func begin(_ projectID: UUID, profileID: UUID) -> NSItemProvider {
        current = (projectID, profileID)
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: WorkspaceDrag.type.identifier,
                                            visibility: .ownProcess) { done in
            done(Data(), nil)
            return nil
        }
        return provider
    }

    static func project(_ info: DropInfo, profileID: UUID) -> UUID? {
        guard info.hasItemsConforming(to: [WorkspaceDrag.type]), let current, current.profileID == profileID
        else { return nil }
        return current.projectID
    }

    static func end() { current = nil }
}

/// Drop on a project: the dragged one moves above it (top half) or below it (bottom half).
private struct ProjectDropDelegate: DropDelegate {
    let store: AppStore
    let projectID: UUID
    let profileID: UUID
    let height: CGFloat
    @Binding var dropAfter: Bool?

    private func dragged(_ info: DropInfo) -> UUID? {
        ProjectDrag.project(info, profileID: profileID).flatMap { $0 == projectID ? nil : $0 }
    }

    func validateDrop(info: DropInfo) -> Bool { dragged(info) != nil }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard dragged(info) != nil else {
            dropAfter = nil
            return DropProposal(operation: .forbidden)
        }
        dropAfter = info.location.y > height / 2
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) { dropAfter = nil }

    func performDrop(info: DropInfo) -> Bool {
        defer { dropAfter = nil; ProjectDrag.end() }
        guard let id = dragged(info) else { return false }
        let after = info.location.y > height / 2
        withAnimation(.easeOut(duration: 0.15)) {
            store.moveProject(id, relativeTo: projectID, after: after, in: profileID)
        }
        return true
    }
}

private struct ProjectRow: View {
    let project: Project
    let now: Date

    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context
    @State private var hovering = false
    @State private var showAllSessions = false
    @State private var showAutomated = false
    @State private var showAllAutomated = false
    @State private var height: CGFloat = 0
    /// Drop indicator while another project is dragged over this one: false above, true below.
    @State private var dropAfter: Bool?

    var body: some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .overlay(alignment: dropAfter == true ? .bottom : .top) {
                if dropAfter != nil {
                    Theme.accent.frame(height: 2).clipShape(Capsule())
                        .offset(y: dropAfter == true ? 1 : -1)
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: [WorkspaceDrag.type],
                    delegate: ProjectDropDelegate(store: store, projectID: project.id, profileID: context.profileID,
                                                  height: height, dropAfter: $dropAfter))
    }

    @ViewBuilder private var content: some View {
        let sessions = store.sessions(in: project.id)
        VStack(alignment: .leading, spacing: 0) {
            header(count: sessions.count)
            if project.isExpanded {
                Text(pathLine)
                    .font(Theme.monoSmall)
                    .foregroundStyle(Theme.faint)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(project.path)
                    .padding(.leading, SidebarMetrics.nestedInset).padding(.trailing, 8).padding(.bottom, 4)
                let current = store.activeClaudeSessionID(in: context.profileID)
                let manual = sessions.filter { !$0.isAutomated }
                let automated = sessions.filter(\.isAutomated)
                ForEach(visible(manual, showAll: showAllSessions, current: current)) { session in
                    SessionRow(session: session, isCurrent: session.id == current, now: now)
                }
                if manual.count > Self.recentLimit {
                    MoreRow(hidden: manual.count - Self.recentLimit, expanded: showAllSessions,
                            inset: SidebarMetrics.nestedInset) { showAllSessions.toggle() }
                }
                if !automated.isEmpty {
                    AutomatedGroupHeader(count: automated.count, latest: automated[0].lastActivity, now: now,
                                         expanded: showAutomated) {
                        withAnimation(.easeOut(duration: 0.15)) { showAutomated.toggle() }
                    }
                    if showAutomated {
                        ForEach(visible(automated, showAll: showAllAutomated, current: current)) { session in
                            SessionRow(session: session, isCurrent: session.id == current, now: now,
                                       inset: SidebarMetrics.nestedInset + 14)
                        }
                        if automated.count > Self.recentLimit {
                            MoreRow(hidden: automated.count - Self.recentLimit, expanded: showAllAutomated,
                                    inset: SidebarMetrics.nestedInset + 14) { showAllAutomated.toggle() }
                        }
                    }
                }
            }
        }
    }

    /// Long lists show only the most recent sessions per project.
    static let recentLimit = 10

    /// The `recentLimit` most recent sessions (already sorted newest first), plus any older one that is
    /// focused or has a running terminal, so it never disappears from the list.
    private func visible(_ sessions: [ClaudeSession], showAll: Bool, current: String?) -> [ClaudeSession] {
        guard !showAll, sessions.count > Self.recentLimit else { return sessions }
        return sessions.enumerated().filter { i, s in
            i < Self.recentLimit || s.id == current || store.terminal(forClaudeSession: s.id) != nil
        }.map(\.element)
    }

    private var pathLine: String {
        [project.displayPath, project.gitBranch].compactMap { $0 }.joined(separator: " · ")
    }

    /// "New …" rows, shared by the header's + menu and its right-click menu.
    private var newItems: [ThemedMenuItem] {
        [
            .button("New Claude Session", icon: "sparkle", shortcut: .newClaudeSession) {
                store.newClaude(in: project.id, mode: .newTab)
            },
            .button("New Claude Session in Worktree", icon: "arrow.triangle.branch", shortcut: .newClaudeWorktreeSession) {
                store.newClaude(in: project.id, inWorktree: true, mode: .newTab)
            },
            .button("New Terminal", icon: "apple.terminal", shortcut: .newTerminalTab) {
                store.newShell(in: project.id, mode: .newTab)
            },
        ]
    }

    private func header(count: Int) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Theme.faint)
                .frame(width: 14)
                .rotationEffect(.degrees(project.isExpanded ? 0 : -90))
            Text(project.name)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.fg)
                .lineLimit(1)
            Spacer(minLength: 4)
            Group {
                SidebarIconButton(systemImage: "folder", help: "Open \(project.name) in Finder", hoverFill: Theme.panel) {
                    NSWorkspace.shared.open(URL(fileURLWithPath: project.path, isDirectory: true))
                }
                ThemedMenu(alignment: .leading, items: { newItems }) {
                    IconMenuLabel(help: "New session in \(project.name)")
                }
            }
            .opacity(hovering ? 1 : 0)
            .allowsHitTesting(hovering)
            Text("\(count)")
                .font(Theme.monoSmall)
                .foregroundStyle(Theme.faint)
                .frame(minWidth: 12, alignment: .trailing)
        }
        .padding(.horizontal, 6)
        .frame(height: SidebarMetrics.rowHeight)
        .hoverRow(hovering)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture {
            withAnimation(.easeOut(duration: 0.15)) { store.toggleExpanded(project.id) }
        }
        .onDrag { ProjectDrag.begin(project.id, profileID: context.profileID) }
        .themedContextMenu {
            newItems + [
                .divider,
                .button("Open in Finder", icon: "folder") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: project.path, isDirectory: true))
                },
                .button("Reveal in Finder", icon: "magnifyingglass", shortcut: .revealInFinder) {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: project.path)])
                },
                .divider,
                .button("Remove from Profile", icon: "minus.circle", destructive: true) {
                    store.removeProject(project.id)
                },
            ]
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(project.name), \(count) sessions")
        .accessibilityValue(project.isExpanded ? "expanded" : "collapsed")
        .accessibilityAddTraits(.isButton)
    }
}

/// A menu's icon button, styled like `SidebarIconButton`: the project header's + ("New …") and the sort menu.
private struct IconMenuLabel: View {
    var systemImage = "plus"
    let help: String
    @State private var hovering = false

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(hovering ? Theme.fg : Theme.muted)
            .frame(width: 22, height: 22)
            .background(RoundedRectangle(cornerRadius: 5).fill(hovering ? Theme.panel : ThemeColor.clear))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .help(help)
            .accessibilityLabel(help)
    }
}

/// "Show 24 more" / "Show less" under a capped session list.
private struct MoreRow: View {
    let hidden: Int
    let expanded: Bool
    let inset: CGFloat
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Text(expanded ? "Show less" : "Show \(hidden) more")
            .font(.system(size: 12))
            .foregroundStyle(hovering ? Theme.fg : Theme.faint)
            .padding(.leading, inset).padding(.trailing, 6)
            .frame(maxWidth: .infinity, minHeight: SidebarMetrics.rowHeight - 4, alignment: .leading)
            .hoverRow(hovering)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture(perform: action)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(expanded ? "Show fewer sessions" : "Show \(hidden) more sessions")
            .accessibilityAddTraits(.isButton)
    }
}

/// Collapsible "Automated runs" row grouping headless sessions (scheduled tasks, `claude -p`, SDK).
private struct AutomatedGroupHeader: View {
    let count: Int
    let latest: Date
    let now: Date
    let expanded: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(Theme.faint)
                .frame(width: 10)
                .rotationEffect(.degrees(expanded ? 0 : -90))
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 11))
                .foregroundStyle(Theme.faint)
            Text("Automated runs")
                .font(.system(size: 13))
                .foregroundStyle(Theme.muted)
                .lineLimit(1)
            Text("\(count)")
                .font(Theme.monoSmall)
                .foregroundStyle(Theme.faint)
            Spacer(minLength: 4)
            Text(RelativeTime.short(latest, now: now))
                .font(Theme.monoSmall)
                .foregroundStyle(Theme.faint)
        }
        .padding(.leading, SidebarMetrics.nestedInset - 14).padding(.trailing, 6)
        .frame(height: SidebarMetrics.rowHeight)
        .hoverRow(hovering)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: action)
        .help("Scheduled and headless Claude runs")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Automated runs, \(count)")
        .accessibilityValue(expanded ? "expanded" : "collapsed")
        .accessibilityAddTraits(.isButton)
    }
}

struct SessionRow: View {
    let session: ClaudeSession
    let isCurrent: Bool
    let now: Date
    var inset: CGFloat = SidebarMetrics.nestedInset
    /// Shown after the title in faint text (the project name in the Pinned section).
    var detail: String? = nil

    @Environment(AppStore.self) private var store
    @State private var hovering = false
    @State private var removal: WorktreeRemoval?
    @State private var removalError: String?
    @State private var renaming = false

    var body: some View {
        let terminal = store.terminal(forClaudeSession: session.id)
        HStack(spacing: 8) {
            StateDot(state: terminal?.state, size: 7)
                .id(terminal?.state)
            Text(session.title)
                .font(.system(size: 13))
                .foregroundStyle(terminal != nil ? Theme.fg : Theme.muted)
                .lineLimit(1)
                .truncationMode(.tail)
            if let detail {
                Text(detail).font(.system(size: 11)).foregroundStyle(Theme.faint).lineLimit(1)
            }
            if let worktree = session.worktreePath {
                BranchGlyph(size: 11)
                    .help("Worktree: \(URL(fileURLWithPath: worktree).lastPathComponent)")
                    .accessibilityLabel("In worktree")
                if !hovering, let project = store.project(session.projectID) {
                    WorktreeDiffBadge(worktree: worktree, project: project, now: now)
                }
            }
            Spacer(minLength: 4)
            if hovering {
                HStack(spacing: 2) {
                    let pinned = store.isPinned(session)
                    SidebarIconButton(systemImage: pinned ? "pin.slash" : "pin", help: pinned ? "Unpin" : "Pin",
                                      hoverFill: Theme.panel) {
                        store.togglePin(session)
                    }
                    SidebarIconButton(systemImage: "rectangle.split.2x1", help: "Open in split", hoverFill: Theme.panel) {
                        store.open(session, mode: .splitRight)
                    }
                    SidebarIconButton(systemImage: "plus.rectangle.on.rectangle", help: "Open in new tab", hoverFill: Theme.panel) {
                        store.open(session, mode: .newTab)
                    }
                }
            } else {
                Text(RelativeTime.short(session.lastActivity, now: now))
                    .font(Theme.monoSmall)
                    .foregroundStyle(Theme.faint)
            }
        }
        .padding(.leading, inset).padding(.trailing, 6)
        .frame(height: SidebarMetrics.rowHeight)
        .hoverRow(hovering, selected: isCurrent)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { store.open(session, mode: .newTab) }
        .help(session.title)
        .themedContextMenu {
            [
                .button("Open in New Tab", icon: "plus.rectangle") { store.open(session, mode: .newTab) },
                .button("Open in Split Right", icon: "rectangle.split.2x1") { store.open(session, mode: .splitRight) },
                .button("Open in Split Down", icon: "rectangle.split.1x2") { store.open(session, mode: .splitDown) },
                .divider,
                .button(store.isPinned(session) ? "Unpin" : "Pin", icon: store.isPinned(session) ? "pin.slash" : "pin") {
                    store.togglePin(session)
                },
                .button("Rename…", icon: "pencil") { renaming = true },
                .button("Copy Session ID", icon: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(session.id, forType: .string)
                },
            ] + worktreeItems
        }
        .sheet(isPresented: $renaming) { RenameSessionSheet(session: session) }
        .confirmationDialog(removal.map { "Remove worktree “\($0.name)”?" } ?? "",
                            isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
                            presenting: removal) { r in
            Button(r.hasChanges ? "Discard Changes and Remove" : "Remove Worktree", role: .destructive) {
                Task {
                    if case .failure(let f) = await store.removeWorktree(r) { removalError = f.message }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { r in
            Text(removalMessage(r))
        }
        .alert("Couldn’t remove the worktree",
               isPresented: Binding(get: { removalError != nil }, set: { if !$0 { removalError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(removalError ?? "")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(session.title)
        .accessibilityAddTraits(.isButton)
    }

    /// Worktree actions for a session in a worktree. "Remove Worktree…" is destructive, so last, after a divider.
    private var worktreeItems: [ThemedMenuItem] {
        guard let path = session.worktreePath else { return [] }
        return [
            .divider,
            .button("Reveal Worktree in Finder", icon: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            },
            .divider,
            .button("Remove Worktree…", icon: "trash", destructive: true) {
                Task { removal = await store.prepareWorktreeRemoval(path, projectID: session.projectID) }
            },
        ]
    }

    private func removalMessage(_ r: WorktreeRemoval) -> String {
        var parts = ["Deletes \(r.path.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~"))."]
        if r.hasChanges { parts.append("It has uncommitted changes, which will be lost.") }
        if let branch = r.branch { parts.append("The branch “\(branch)” and its commits are kept.") }
        if r.sessionCount > 0 {
            parts.append(r.sessionCount == 1 ? "Its session leaves the list." : "Its \(r.sessionCount) sessions leave the list.")
        }
        if r.openTerminals > 0 {
            parts.append(r.openTerminals == 1 ? "Its open terminal will be closed." : "Its \(r.openTerminals) open terminals will be closed.")
        }
        return parts.joined(separator: " ")
    }
}
