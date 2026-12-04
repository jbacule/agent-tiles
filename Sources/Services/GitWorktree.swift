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

    /// `git worktree unlock`, for a lock whose holder is gone.
    static func unlock(_ worktree: String, repo: String) async -> Result<Void, Failure> {
        await git(["-C", repo, "worktree", "unlock", worktree]).map { _ in () }
    }

    /// Every locked worktree of the repo, by its resolved path (`git worktree list --porcelain`).
    /// Claude Code locks each `--worktree` session's folder ("claude session <name> (pid N …)"),
    /// and git refuses to remove a locked worktree.
    static func locks(repo: String) async -> [String: WorktreeLock] {
        guard case .success(let out) = await git(["-C", repo, "worktree", "list", "--porcelain"]) else { return [:] }
        var result: [String: WorktreeLock] = [:]
        var path: String?
        for line in out.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("worktree ") {
                path = resolved(String(line.dropFirst("worktree ".count)))
            } else if line == "locked" || line.hasPrefix("locked "), let path {
                result[path] = WorktreeLock(reason: line.dropFirst("locked".count).trimmingCharacters(in: .whitespaces))
            }
        }
        return result
    }

    static func lock(of worktree: String, repo: String) async -> WorktreeLock? {
        await locks(repo: repo)[resolved(worktree)]
    }

    static func resolved(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    static func git(_ args: [String]) async -> Result<String, Failure> {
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

/// A `git worktree lock` on a worktree, usually Claude Code's own while its session runs.
struct WorktreeLock: Hashable {
    let reason: String

    /// The process named in the reason ("… (pid 123 …)"), as Claude Code writes it.
    var pid: Int32? {
        guard let range = reason.range(of: #"pid \d+"#, options: .regularExpression) else { return nil }
        return Int32(reason[range].dropFirst(4))
    }

    var isClaudeSession: Bool { reason.hasPrefix("claude session") }

    /// Still held: its process is running, or it names no process (a lock someone set by hand).
    var isHeld: Bool {
        guard let pid else { return true }
        return Darwin.kill(pid, 0) == 0 || errno == EPERM
    }

    /// Why it stops a removal, in words.
    var message: String {
        if isClaudeSession, let pid {
            return "A Claude session (pid \(pid)) is still running in it outside Agent Tiles. Quit it, then try again."
        }
        return "It is locked\(reason.isEmpty ? "" : " (\(reason))"). Run `git worktree unlock` on it, then try again."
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
    /// A lock Claude Code left behind is lifted first: when its process has quit, or once closing this
    /// worktree's own terminals ends it. A lock still held by something else (Claude running in another
    /// app, or a lock set by hand) stops the removal.
    func removeWorktree(_ removal: WorktreeRemoval) async -> Result<Void, GitWorktree.Failure> {
        guard let project = project(removal.projectID) else { return .failure(.init(message: "The project was removed.")) }
        if let lock = await GitWorktree.lock(of: removal.path, repo: project.path) {
            if lock.isHeld {
                let own = terminals(inWorktree: removal.path)
                guard lock.isClaudeSession, let pid = lock.pid, !own.isEmpty else {
                    return .failure(.init(message: lock.message))
                }
                // One of our terminals is likely running it: close them and give Claude a moment to exit.
                own.forEach { kill($0.id) }
                for _ in 0..<50 where lock.isHeld { try? await Task.sleep(for: .milliseconds(100)) }
                guard !lock.isHeld else {
                    return .failure(.init(message: "Claude (pid \(pid)) is still running in it after its terminals closed. Quit it, then try again."))
                }
            }
            if case .failure(let f) = await GitWorktree.unlock(removal.path, repo: project.path) { return .failure(f) }
        }
        let result = await GitWorktree.remove(removal.path, repo: project.path, force: removal.hasChanges)
        if case .success = result {
            // Only after git succeeds, so a refused removal leaves the agents running.
            terminals(inWorktree: removal.path).forEach { kill($0.id) }
            sessions.removeAll { $0.worktreePath == removal.path }
        }
        return result
    }
}

/// Whether a worktree's commits have reached the project's main branch.
enum WorktreeMergeStatus: Hashable {
    /// Its commits are on the main branch: merged, fast-forwarded, or squash-merged.
    case merged(into: String)
    /// Commits the main branch doesn't have yet.
    case ahead(Int, of: String)
    /// It never committed anything of its own.
    case noCommits
    /// git couldn't tell (no main branch found, or an error).
    case unknown
}

extension GitWorktree {
    /// Results by "HEAD commit|base commits", so the squash check (which writes a throwaway commit object)
    /// runs once per state, not on every refresh.
    @MainActor private static var mergeCache: [String: WorktreeMergeStatus] = [:]

    /// Compares the worktree with the repo's default branch, locally and as last fetched (`origin/<name>`).
    /// Nothing is fetched, so a pull request merged on GitHub shows once main has been pulled or fetched.
    @MainActor
    static func mergeStatus(of worktree: String, branch: String?, repo: String) async -> WorktreeMergeStatus {
        guard let base = await defaultBranch(repo: repo) else { return .unknown }
        var refs: [(name: String, sha: String)] = []
        for name in [base, "origin/\(base)"] {
            if case .success(let sha) = await git(["-C", repo, "rev-parse", "--verify", "--quiet", name + "^{commit}"]) {
                refs.append((name, sha.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
        }
        guard !refs.isEmpty, case .success(let headOut) = await git(["-C", worktree, "rev-parse", "HEAD"]) else { return .unknown }
        let head = headOut.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = ([head] + refs.map(\.sha)).joined(separator: "|") + "|" + (branch ?? "")
        if let cached = mergeCache[key] { return cached }

        var status = WorktreeMergeStatus.unknown
        var fewest: (count: Int, ref: String)?
        for ref in refs {
            guard case .success(let out) = await git(["-C", worktree, "rev-list", "--count", "\(ref.sha)..HEAD"]),
                  let count = Int(out.trimmingCharacters(in: .whitespacesAndNewlines)) else { continue }
            if fewest == nil || count < fewest!.count { fewest = (count, ref.name) }
        }
        if let fewest {
            if fewest.count == 0 {
                // Nothing ahead: merged if the branch ever had a commit (its reflog has more than "Created from").
                status = await hadCommits(branch: branch, worktree: worktree) ? .merged(into: base) : .noCommits
            } else {
                status = .ahead(fewest.count, of: fewest.ref)
                for ref in refs where await isSquashMerged(worktree: worktree, into: ref.sha) {
                    status = .merged(into: base)
                    break
                }
            }
        }
        mergeCache[key] = status
        return status
    }

    /// `origin/HEAD`'s branch, else `main` or `master`, else the main checkout's current branch.
    private static func defaultBranch(repo: String) async -> String? {
        if case .success(let out) = await git(["-C", repo, "symbolic-ref", "--short", "refs/remotes/origin/HEAD"]) {
            let name = out.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.hasPrefix("origin/") { return String(name.dropFirst("origin/".count)) }
        }
        for name in ["main", "master"] {
            if case .success = await git(["-C", repo, "rev-parse", "--verify", "--quiet", "refs/heads/\(name)"]) { return name }
        }
        return GitBranchReader.currentBranch(at: repo)
    }

    private static func hadCommits(branch: String?, worktree: String) async -> Bool {
        guard let branch,
              case .success(let out) = await git(["-C", worktree, "reflog", "show", "--format=%H", "refs/heads/\(branch)"])
        else { return false }
        return out.split(whereSeparator: \.isNewline).count > 1
    }

    /// A squash merge leaves no shared commits, so squash the branch into one commit (its tree on top of the merge
    /// base) and ask `git cherry` whether the base already has that change.
    private static func isSquashMerged(worktree: String, into base: String) async -> Bool {
        guard case .success(let mb) = await git(["-C", worktree, "merge-base", base, "HEAD"]),
              case .success(let tree) = await git(["-C", worktree, "rev-parse", "HEAD^{tree}"]),
              case .success(let squashed) = await git(["-C", worktree, "commit-tree",
                                                       tree.trimmingCharacters(in: .whitespacesAndNewlines),
                                                       "-p", mb.trimmingCharacters(in: .whitespacesAndNewlines),
                                                       "-m", "agent-tiles squash check"]),
              case .success(let cherry) = await git(["-C", worktree, "cherry", base,
                                                     squashed.trimmingCharacters(in: .whitespacesAndNewlines)])
        else { return false }
        return cherry.hasPrefix("-")
    }
}
