import Foundation

/// MCP tools for the agents panel's tabs: clearing Done (Agents), the files agents leave behind (Files), and
/// worktrees (Worktrees). They follow the panel's own rules, so the assistant can't trash or remove anything the
/// panel wouldn't: files only inside the agents' temp folders, never a running agent's folder, and worktrees
/// with uncommitted changes only when asked to discard them.
extension ControlTools {
    static var panelDefinitions: [[String: Any]] {
        [
            cleanupDefinition,
            tool("clear_done_agents",
                 "Mark every done agent as seen, moving it to idle (the panel's Clear on Done).",
                 ["profile_id": string("Only this profile's agents.")]),
            tool("list_agent_files",
                 "Files agents left outside their projects, newest first, for every profile: images attached to prompts and "
                    + "scratchpad files (in Claude Code's temp folder, one folder per session), plus files sent from the phone or "
                    + "pasted into a pane chat (project \"Attachments\"). Each folder has its project, session id and title, "
                    + "whether its agent is running, whether Clean Up would take it, its size and its files.",
                 ["images_only": ["type": "boolean", "description": "Only image files (default false)."],
                  "project": string("Only folders of this project name.")],
                 readOnly: true),
            tool("trash_agent_files",
                 "Move files or whole session folders listed by list_agent_files to the Trash (recoverable from Finder). "
                    + "Only those paths are accepted; a running agent's folder is refused. Confirm with the user first.",
                 ["paths": ["type": "array", "items": ["type": "string"], "description": "Paths from list_agent_files."]],
                 required: ["paths"], destructive: true),
            tool("clean_up_agent_files",
                 "Move every finished session folder (and old upload) to the Trash: skips running agents and folders changed "
                    + "in the last hour. Use dry_run first to show what it would take, then confirm with the user.",
                 ["dry_run": ["type": "boolean", "description": "Only list what would be trashed (default false)."]],
                 destructive: true),
            tool("list_worktrees",
                 "Git worktrees under every project's .claude/worktrees, for every profile: branch, uncommitted changes, "
                    + "merge status against the main branch (merged, ahead with a commit count, no_commits, unknown), disk size, "
                    + "sessions, open terminals, and which bulk removals would take it.",
                 ["project": string("Only this project name.")],
                 readOnly: true),
            tool("remove_worktree",
                 "Remove one worktree (git worktree remove). Its branch and commits are kept; its open terminals are closed "
                    + "and its sessions leave the list. A worktree with uncommitted changes is refused unless discard_changes is "
                    + "true. Confirm with the user first, naming the worktree and what is lost.",
                 ["path": string("Worktree path (from list_worktrees)."),
                  "discard_changes": ["type": "boolean", "description": "Remove even with uncommitted changes, which are lost."]],
                 required: ["path"], destructive: true),
            tool("remove_worktrees",
                 "Bulk removal, as the panel's buttons: merged (clean and its commits are on main) or clean (no uncommitted "
                    + "changes, merged or not). Both skip worktrees with open terminals and keep branches. Use dry_run first, "
                    + "then confirm with the user.",
                 ["which": ["type": "string", "enum": ["merged", "clean"], "description": "Which worktrees to remove."],
                  "dry_run": ["type": "boolean", "description": "Only list what would be removed (default false)."]],
                 required: ["which"], destructive: true),
        ]
    }

    /// `call`, plus the panel tools, which wait on git and the file system.
    static func callAsync(_ name: String, _ args: [String: Any], store: AppStore) async -> Result {
        if let result = await callTaskTool(name, args, store: store) { return result }
        switch name {
        case "clear_done_agents": return clearDone(args, store)
        case "list_agent_files": return await listAgentFiles(args, store)
        case "trash_agent_files": return await trashAgentFiles(args, store)
        case "clean_up_agent_files": return await cleanUpAgentFiles(args, store)
        case "list_worktrees": return await listWorktrees(args, store)
        case "cleanup_recommendations": return await cleanupRecommendations(store)
        case "remove_worktree": return await removeWorktree(args, store)
        case "remove_worktrees": return await removeWorktrees(args, store)
        default: return call(name, args, store: store)
        }
    }

    // MARK: Agents

    private static func clearDone(_ args: [String: Any], _ store: AppStore) -> Result {
        let profile: UUID?
        switch optionalProfile(args) {
        case .success(let id): profile = id
        case .failure(let f): return .failure(f)
        }
        let done = store.agents(in: profile).filter { $0.state == .done }
        done.forEach { store.markSeen($0.id) }
        return .success(["cleared": done.count])
    }

    // MARK: Files

    private static func listAgentFiles(_ args: [String: Any], _ store: AppStore) async -> Result {
        let model = AgentFiles.shared
        await model.refresh()
        let imagesOnly = args["images_only"] as? Bool ?? false
        let project = (args["project"] as? String)?.lowercased()
        let cleanable = Set(model.cleanable(store: store).map(\.id))
        var totalFiles = 0, totalBytes: Int64 = 0
        let folders: [[String: Any]] = model.folders.compactMap { folder in
            let files = imagesOnly ? folder.images : folder.files
            let name = model.projectName(folder, store: store)
            guard !files.isEmpty, project == nil || name.lowercased() == project else { return nil }
            totalFiles += files.count
            totalBytes += files.reduce(0) { $0 + $1.size }
            var info: [String: Any] = [
                "path": folder.url.path, "project": name, "title": model.title(folder, store: store),
                "running": model.isRunning(folder, store: store), "clean_up_takes": cleanable.contains(folder.id),
                "modified": iso(folder.modified), "bytes": folder.size,
                "files": files.map { ["path": $0.url.path, "bytes": $0.size, "image": $0.isImage, "modified": iso($0.modified)] },
            ]
            if let id = folder.sessionID { info["session_id"] = id }
            return info
        }
        return .success(["folders": folders, "file_count": totalFiles, "bytes": totalBytes,
                         "size": ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)])
    }

    private static func trashAgentFiles(_ args: [String: Any], _ store: AppStore) async -> Result {
        guard let paths = args["paths"] as? [String], !paths.isEmpty else { return .failure(Failure(message: "paths is required.")) }
        let model = AgentFiles.shared
        await model.refresh()
        var urls: [URL] = [], refused: [String] = []
        for path in paths {
            guard let found = model.item(at: path) else {
                refused.append("\(path): not a file or folder from list_agent_files.")
                continue
            }
            if found.file == nil, model.isRunning(found.folder, store: store) {
                refused.append("\(path): its agent is still running.")
                continue
            }
            urls.append(found.file?.url ?? found.folder.url)
        }
        let failures = urls.isEmpty ? [] : await model.trash(urls)
        return .success(["trashed": urls.count - failures.count, "refused": refused, "failed": failures])
    }

    private static func cleanUpAgentFiles(_ args: [String: Any], _ store: AppStore) async -> Result {
        let model = AgentFiles.shared
        await model.refresh()
        let folders = model.cleanable(store: store)
        let bytes = folders.reduce(0) { $0 + $1.size }
        var result: [String: Any] = [
            "folders": folders.map { ["path": $0.url.path, "project": model.projectName($0, store: store),
                                      "title": model.title($0, store: store), "bytes": $0.size] },
            "bytes": bytes, "size": ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file),
        ]
        if args["dry_run"] as? Bool ?? false {
            result["dry_run"] = true
            return .success(result)
        }
        let failures = folders.isEmpty ? [] : await model.trash(folders.map(\.url))
        result["trashed"] = folders.count - failures.count
        result["failed"] = failures
        return .success(result)
    }

    // MARK: Worktrees

    private static func listWorktrees(_ args: [String: Any], _ store: AppStore) async -> Result {
        let model = WorktreeList.shared
        await model.refresh(projectPaths: store.projects.map(\.path))
        let project = (args["project"] as? String)?.lowercased()
        let merged = Set(model.candidates(.merged, store: store).map(\.id))
        let clean = Set(model.candidates(.clean, store: store).map(\.id))
        let items: [[String: Any]] = model.worktrees.compactMap { w in
            let name = URL(fileURLWithPath: w.projectPath).lastPathComponent
            guard project == nil || name.lowercased() == project else { return nil }
            let profiles = store.projects.filter { $0.path == w.projectPath }.compactMap { store.profile($0.profileID)?.name }
            var info: [String: Any] = [
                "path": w.path, "name": w.name, "project": name, "profiles": profiles,
                "uncommitted_changes": w.hasChanges, "modified": iso(w.modified),
                "sessions": store.sessions.filter { $0.worktreePath == w.path }.count,
                "open_terminals": store.terminals(inWorktree: w.path).count,
                "removed_by": [merged.contains(w.id) ? "merged" : nil, clean.contains(w.id) ? "clean" : nil].compactMap { $0 },
            ]
            if let branch = w.branch { info["branch"] = branch }
            if let size = model.sizes[w.path] { info["bytes"] = size }
            switch w.merge {
            case .merged(let base): info["merge"] = "merged"; info["base"] = base
            case .ahead(let n, let base): info["merge"] = "ahead"; info["commits_ahead"] = n; info["base"] = base
            case .noCommits: info["merge"] = "no_commits"
            case .unknown: info["merge"] = "unknown"
            }
            return info
        }
        let total = model.totalSize.bytes
        return .success(["worktrees": items, "bytes": total,
                         "size": ByteCountFormatter.string(fromByteCount: total, countStyle: .file)])
    }

    private static func removeWorktree(_ args: [String: Any], _ store: AppStore) async -> Result {
        guard let raw = args["path"] as? String, !raw.isEmpty else { return .failure(Failure(message: "path is required.")) }
        let path = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL.path
        let model = WorktreeList.shared
        await model.refresh(projectPaths: store.projects.map(\.path))
        guard let w = model.worktrees.first(where: { $0.path == path }),
              let project = store.projects.first(where: { $0.path == w.projectPath }) else {
            return .failure(Failure(message: "No worktree at \(raw). Use a path from list_worktrees."))
        }
        let removal = await store.prepareWorktreeRemoval(w.path, projectID: project.id)
        if removal.hasChanges, !(args["discard_changes"] as? Bool ?? false) {
            return .failure(Failure(message: "\(w.name) has uncommitted changes. Pass discard_changes: true to remove it anyway (they are lost)."))
        }
        switch await store.removeWorktree(removal) {
        case .success:
            await model.refresh(projectPaths: store.projects.map(\.path))
            return .success(["removed": w.path, "branch_kept": removal.branch.map { $0 as Any } ?? NSNull(),
                             "closed_terminals": removal.openTerminals, "discarded_changes": removal.hasChanges])
        case .failure(let f):
            return .failure(Failure(message: f.message))
        }
    }

    private static func removeWorktrees(_ args: [String: Any], _ store: AppStore) async -> Result {
        // Not `all`: that one discards uncommitted changes, so it stays a button a person confirms.
        guard let which = (args["which"] as? String).flatMap(WorktreeList.Bulk.init), which != .all else {
            return .failure(Failure(message: "which must be merged or clean."))
        }
        let model = WorktreeList.shared
        await model.refresh(projectPaths: store.projects.map(\.path))
        let items = model.candidates(which, store: store)
        let bytes = items.reduce(0) { $0 + (model.sizes[$1.path] ?? 0) }
        var result: [String: Any] = ["worktrees": items.map(\.path), "bytes": bytes,
                                     "size": ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)]
        if args["dry_run"] as? Bool ?? false {
            result["dry_run"] = true
            return .success(result)
        }
        let outcome = await model.remove(items, store: store)
        result["removed"] = outcome.removed
        result["failed"] = outcome.errors
        return .success(result)
    }

    // MARK: Helpers

    private static func optionalProfile(_ args: [String: Any]) -> Swift.Result<UUID?, Failure> {
        guard let raw = args["profile_id"] as? String, !raw.isEmpty else { return .success(nil) }
        guard let id = UUID(uuidString: raw) else { return .failure(Failure(message: "Unknown profile_id \(raw).")) }
        return .success(id)
    }

    private static func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
}
