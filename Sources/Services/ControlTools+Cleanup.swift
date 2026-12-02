import Foundation

/// `cleanup_recommendations`: how full the disk is, and which worktrees and agent files are safe to delete, worth
/// a look, or best kept, largest first, with the reasons. Read-only; removing goes through the panel tools.
extension ControlTools {
    static var cleanupDefinition: [String: Any] {
        tool("cleanup_recommendations",
             "Analyze disk space and recommend what to delete, for every profile. Returns the disk's free space (low "
                + "when under 10% or 20 GB), then worktrees largest first, each with a verdict: safe (nothing would be lost: "
                + "merged into main or never committed, no uncommitted changes, no open terminal, idle for a day), review "
                + "(unmerged commits, which the kept branch still holds, uncommitted changes, or recent activity) or keep "
                + "(an agent is open in it), the reasons, and its largest folders (build output often dominates). Then agent "
                + "files: what Clean Up would free and the largest files. Ends with suggested actions and how much each frees.",
             [:], readOnly: true)
    }

    static func cleanupRecommendations(_ store: AppStore) async -> Result {
        let worktrees = WorktreeList.shared
        let files = AgentFiles.shared
        await worktrees.refresh(projectPaths: store.projects.map(\.path))
        await files.refresh()

        // Worktrees
        var rows: [(bytes: Int64, info: [String: Any])] = []
        var safeBytes: Int64 = 0, reviewBytes: Int64 = 0
        for w in worktrees.worktrees {
            let bytes = worktrees.sizes[w.path] ?? 0
            let assessment = worktrees.assess(w, store: store)
            let verdict = assessment.verdict.rawValue, reasons = assessment.reasons, lastActive = assessment.lastActive
            if verdict == "safe" { safeBytes += bytes } else if verdict == "review" { reviewBytes += bytes }

            var info: [String: Any] = [
                "path": w.path, "name": w.name, "project": URL(fileURLWithPath: w.projectPath).lastPathComponent,
                "bytes": bytes, "size": size(bytes), "verdict": verdict, "reasons": reasons,
                "last_active": ISO8601DateFormatter().string(from: lastActive),
            ]
            if let branch = w.branch { info["branch"] = branch }
            rows.append((bytes, info))
        }
        rows.sort { $0.bytes > $1.bytes }
        // What fills the big ones: build folders, node_modules and the like can also be deleted on their own.
        for i in rows.indices where rows[i].bytes >= 100_000_000 {
            if let path = rows[i].info["path"] as? String {
                rows[i].info["largest_folders"] = await largestFolders(in: path).map { ["name": $0.0, "size": size($0.1)] }
            }
        }

        // Agent files
        let cleanable = files.cleanable(store: store)
        let cleanBytes = cleanable.reduce(0) { $0 + $1.size }
        let keptBytes = files.folders.reduce(0) { $0 + $1.size } - cleanBytes
        let largest = files.folders.flatMap { folder in folder.files.map { (folder, $0) } }
            .sorted { $0.1.size > $1.1.size }.prefix(10)
            .map { folder, file in
                ["path": file.url.path, "size": size(file.size), "project": files.projectName(folder, store: store),
                 "running": files.isRunning(folder, store: store)] as [String: Any]
            }

        // Suggested actions, biggest win first
        var actions: [(Int64, [String: Any])] = []
        let merged = worktrees.candidates(.merged, store: store)
        let mergedBytes = merged.reduce(0) { $0 + (worktrees.sizes[$1.path] ?? 0) }
        let mergedPaths = Set(merged.map(\.path))
        let recentMerged = rows.filter { mergedPaths.contains($0.info["path"] as? String ?? "") && ($0.info["verdict"] as? String) != "safe" }.count
        if !merged.isEmpty {
            actions.append((mergedBytes, ["call": "remove_worktrees", "args": ["which": "merged"], "frees": size(mergedBytes),
                                          "what": "\(merged.count) clean worktrees already merged into main"
                                            + (recentMerged > 0 ? " (\(recentMerged) active in the last day)" : "")]))
        }
        let safeOthers = rows.filter { row in
            (row.info["verdict"] as? String) == "safe" && !mergedPaths.contains(row.info["path"] as? String ?? "")
        }
        if !safeOthers.isEmpty {
            let bytes = safeOthers.reduce(0) { $0 + $1.bytes }
            actions.append((bytes, ["call": "remove_worktree", "paths": safeOthers.compactMap { $0.info["path"] }, "frees": size(bytes),
                                    "what": "\(safeOthers.count) worktrees that never committed anything"]))
        }
        if !cleanable.isEmpty {
            actions.append((cleanBytes, ["call": "clean_up_agent_files", "frees": size(cleanBytes),
                                         "what": "\(cleanable.count) finished sessions' images and scratchpads"]))
        }
        actions.sort { $0.0 > $1.0 }

        return .success([
            "disk": diskInfo(),
            "worktrees": rows.map(\.info),
            "worktree_totals": ["safe": size(safeBytes), "review": size(reviewBytes),
                                "all": size(rows.reduce(0) { $0 + $1.bytes })],
            "agent_files": ["clean_up_frees": size(cleanBytes), "clean_up_folders": cleanable.count,
                            "kept_running_or_recent": size(keptBytes), "largest_files": Array(largest)],
            "suggested_actions": actions.map(\.1),
            "note": "Worktree sizes are disk usage (du). Removing a worktree keeps its branch and commits.",
        ])
    }

    /// Free and total space on the volume holding the home folder.
    private static func diskInfo() -> [String: Any] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let values = try? home.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        guard let total = values?.volumeTotalCapacity.map(Int64.init),
              let free = values?.volumeAvailableCapacityForImportantUsage, total > 0 else { return ["available": "unknown"] }
        let percentFree = Double(free) / Double(total) * 100
        return ["total": size(total), "available": size(free), "percent_free": (percentFree * 10).rounded() / 10,
                "low": percentFree < 10 || free < 20_000_000_000]
    }

    /// The biggest top-level folders inside `path` (`du -k -d 1`), top five.
    private static func largestFolders(in path: String) async -> [(String, Int64)] {
        await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/du")
            process.arguments = ["-k", "-d", "1", path]
            let out = Pipe()
            process.standardOutput = out
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return [] }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let rows: [(String, Int64)] = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { line in
                let parts = line.split(separator: "\t", maxSplits: 1)
                guard parts.count == 2, let kb = Int64(parts[0]), String(parts[1]) != path else { return nil }
                return ((String(parts[1]) as NSString).lastPathComponent, kb * 1024)
            }
            return Array(rows.sorted { $0.1 > $1.1 }.prefix(5))
        }.value
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// How safe a worktree is to remove. Shared by `cleanup_recommendations` and the assistant's worktrees block.
struct WorktreeAssessment {
    enum Verdict: String { case safe, review, keep }
    var verdict: Verdict = .safe
    var reasons: [String] = []
    var lastActive: Date = .distantPast
}

extension WorktreeList {
    /// Safe: nothing would be lost (merged or never committed, no uncommitted changes, no open terminal, idle a
    /// day). Review: unmerged commits, uncommitted changes, unknown status or recent work. Keep: an agent is open in it.
    func assess(_ w: WorktreeInfo, store: AppStore) -> WorktreeAssessment {
        var a = WorktreeAssessment()
        func lower(to level: WorktreeAssessment.Verdict) {
            if level == .keep || (level == .review && a.verdict == .safe) { a.verdict = level }
        }
        let sessions = store.sessions.filter { $0.worktreePath == w.path }
        a.lastActive = max(w.modified, sessions.map(\.lastActivity).max() ?? .distantPast)
        let terminals = store.terminals(inWorktree: w.path).count
        if terminals > 0 {
            lower(to: .keep)
            a.reasons.append(terminals == 1 ? "an agent is open in it" : "\(terminals) agents are open in it")
        }
        if w.hasChanges {
            lower(to: .review)
            a.reasons.append("uncommitted changes would be lost")
        }
        switch w.merge {
        case .merged(let base): a.reasons.append("its commits are on \(base)")
        case .noCommits: a.reasons.append("it never committed anything")
        case .ahead(let n, let base):
            lower(to: .review)
            a.reasons.append("\(n) \(n == 1 ? "commit" : "commits") not on \(base) (the branch is kept, so they survive)")
        case .unknown:
            lower(to: .review)
            a.reasons.append("merge status unknown")
        }
        if a.lastActive > Date().addingTimeInterval(-86_400) {
            lower(to: .review)
            a.reasons.append("active \(RelativeTime.short(a.lastActive)) ago")
        } else {
            a.reasons.append("idle for \(RelativeTime.short(a.lastActive))")
        }
        if !sessions.isEmpty {
            a.reasons.append(sessions.count == 1 ? "its session would leave the list" : "its \(sessions.count) sessions would leave the list")
        }
        return a
    }
}
