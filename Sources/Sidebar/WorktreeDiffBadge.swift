import SwiftUI

/// `+120 −8` after a worktree session's title: what the worktree changed since it branched off the project's
/// branch, commits and uncommitted edits together.
struct WorktreeDiffBadge: View {
    let worktree: String
    let project: Project
    /// Changes every 30 s (the sidebar's clock), which triggers a refresh.
    let now: Date
    private let diffs = WorktreeDiffs.shared

    var body: some View {
        Group {
            if let stat = diffs.stats[worktree], !stat.isEmpty {
                HStack(spacing: 3) {
                    if stat.added > 0 { Text("+\(stat.added)").foregroundStyle(Theme.done) }
                    if stat.removed > 0 { Text("−\(stat.removed)").foregroundStyle(Theme.error) }
                    if stat.added == 0, stat.removed == 0 {
                        Text("\(stat.files) new").foregroundStyle(Theme.faint)
                    }
                }
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .lineLimit(1)
                .fixedSize()
                .help(Self.summary(stat))
                .accessibilityLabel(Self.summary(stat))
            }
        }
        .task(id: now) { diffs.refresh(worktree, project: project) }
    }

    static func summary(_ stat: WorktreeDiffStat) -> String {
        var text = "\(stat.files) \(stat.files == 1 ? "file" : "files") changed since branching off \(stat.base)"
        text += ": \(stat.added) lines added, \(stat.removed) removed"
        if stat.untracked > 0 { text += ", \(stat.untracked) untracked" }
        return text
    }
}
