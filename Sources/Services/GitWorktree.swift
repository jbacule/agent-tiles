import Foundation

/// Runs `git worktree` commands for worktrees under a project's `.claude/worktrees/`.
enum GitWorktree {
    struct Failure: Error { let message: String }

    /// True when the worktree has uncommitted or untracked files (`git status --porcelain` prints anything).
    /// A failing `git status` counts as dirty, so removal still asks before forcing.
    static func hasChanges(at worktree: String) async -> Bool {
        switch await git(["-C", worktree, "status", "--porcelain"]) {
        case .success(let out): !out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .failure: true
        }
    }

    /// `git worktree remove`, run from the main checkout. Without `force`, git refuses a worktree with changes.
    /// The worktree's branch is kept, so its commits stay reachable.
    static func remove(_ worktree: String, repo: String, force: Bool) async -> Result<Void, Failure> {
        var args = ["-C", repo, "worktree", "remove"]
        if force { args.append("--force") }
        args.append(worktree)
        return await git(args).map { _ in () }
    }

    private static func git(_ args: [String]) async -> Result<String, Failure> {
        await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = args
            let out = Pipe(), err = Pipe()
            process.standardOutput = out
            process.standardError = err
            do { try process.run() } catch { return .failure(Failure(message: error.localizedDescription)) }
            let outData = out.fileHandleForReading.readDataToEndOfFile()
            let errData = err.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                let text = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                return .failure(Failure(message: text.isEmpty ? "git exited with status \(process.terminationStatus)." : text))
            }
            return .success(String(decoding: outData, as: UTF8.self))
        }.value
    }
}

/// What "Remove Worktree…" is about to remove, shown in its confirmation.
struct WorktreeRemoval: Identifiable {
    var id: String { path }
    let path: String
    let projectID: UUID
    let branch: String?
    let hasChanges: Bool
    let sessionCount: Int
    let openTerminals: Int

    var name: String { URL(fileURLWithPath: path).lastPathComponent }
}

extension AppStore {
    /// Terminals running in a worktree: started there, or resuming one of its sessions.
    func terminals(inWorktree path: String) -> [TerminalSession] {
        let ids = Set(sessions.filter { $0.worktreePath == path }.map(\.id))
        return terminals.values.filter {
            $0.workingDirectory == path || $0.workingDirectory.hasPrefix(path + "/")
                || ($0.claudeSessionID.map(ids.contains) ?? false)
        }
    }

    /// Gathers what the confirmation needs (checks the worktree for changes).
    func prepareWorktreeRemoval(_ path: String, projectID: UUID) async -> WorktreeRemoval {
        let dirty = await GitWorktree.hasChanges(at: path)
        return WorktreeRemoval(path: path, projectID: projectID, branch: GitBranchReader.currentBranch(at: path),
                               hasChanges: dirty, sessionCount: sessions.filter { $0.worktreePath == path }.count,
                               openTerminals: terminals(inWorktree: path).count)
    }

    /// Closes the worktree's terminals, removes it, and drops its sessions from the list.
    func removeWorktree(_ removal: WorktreeRemoval) async -> Result<Void, GitWorktree.Failure> {
        guard let project = project(removal.projectID) else { return .failure(.init(message: "The project was removed.")) }
        let result = await GitWorktree.remove(removal.path, repo: project.path, force: removal.hasChanges)
        if case .success = result {
            // Only after git succeeds, so a refused removal leaves the agents running.
            terminals(inWorktree: removal.path).forEach { kill($0.id) }
            sessions.removeAll { $0.worktreePath == removal.path }
        }
        return result
    }
}
