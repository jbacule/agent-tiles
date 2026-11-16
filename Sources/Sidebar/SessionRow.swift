import SwiftUI
import AppKit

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
