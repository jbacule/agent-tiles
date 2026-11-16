import Foundation
import Observation

/// What a worktree has changed since it branched off: commits and uncommitted edits together.
struct WorktreeDiffStat: Equatable {
    var files = 0
    var added = 0
    var removed = 0
    /// New files git doesn't track yet (counted in `files`, not in the line counts).
    var untracked = 0
    /// The branch it is compared with, e.g. `main`.
    var base: String

    var isEmpty: Bool { files == 0 }

    /// `git diff --numstat` output: `<added>\t<removed>\t<path>`, `-\t-\t<path>` for binary files.
    static func parse(numstat: String, untracked: String, base: String) -> WorktreeDiffStat {
        var stat = WorktreeDiffStat(base: base)
        for line in numstat.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "\t", maxSplits: 2)
            guard parts.count == 3 else { continue }
            stat.files += 1
            stat.added += Int(parts[0]) ?? 0
            stat.removed += Int(parts[1]) ?? 0
        }
        stat.untracked = untracked.split(whereSeparator: \.isNewline).count
        stat.files += stat.untracked
        return stat
    }
}

/// Diff summaries for worktrees shown in the sidebar, refreshed at most every 20 seconds per worktree.
@MainActor
@Observable
final class WorktreeDiffs {
    static let shared = WorktreeDiffs()

    private(set) var stats: [String: WorktreeDiffStat] = [:]
    @ObservationIgnored private var checked: [String: Date] = [:]
    @ObservationIgnored private var running: Set<String> = []

    /// Starts a refresh when the last one is older than `maxAge`; the view updates when it lands.
    func refresh(_ worktree: String, project: Project, maxAge: TimeInterval = 20) {
        guard !running.contains(worktree), Date().timeIntervalSince(checked[worktree] ?? .distantPast) >= maxAge
        else { return }
        running.insert(worktree)
        let base = GitBranchReader.currentBranch(at: project.path) ?? "HEAD"
        Task {
            let stat = await Self.load(worktree, base: base)
            running.remove(worktree)
            checked[worktree] = .now
            if stats[worktree] != stat { stats[worktree] = stat }
        }
    }

    private static func load(_ worktree: String, base: String) async -> WorktreeDiffStat? {
        guard case .success(let mergeBase) = await GitWorktree.git(["-C", worktree, "merge-base", "HEAD", base])
        else { return nil }
        let commit = mergeBase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard case .success(let numstat) = await GitWorktree.git(["-C", worktree, "diff", "--numstat", commit])
        else { return nil }
        let untracked = (try? await GitWorktree.git(["-C", worktree, "ls-files", "--others", "--exclude-standard"]).get()) ?? ""
        return WorktreeDiffStat.parse(numstat: numstat, untracked: untracked, base: base)
    }
}
