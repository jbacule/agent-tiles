import SwiftUI
import AppKit
import Observation

/// A worktree under a project's `.claude/worktrees/`, as the Worktrees tab lists it.
struct WorktreeInfo: Identifiable, Hashable {
    var id: String { path }
    let path: String
    let projectPath: String
    let branch: String?
    /// Uncommitted or untracked files (a failing `git status` counts as changes).
    let hasChanges: Bool
    let merge: WorktreeMergeStatus
    let modified: Date
    /// Claude Code locks a worktree while its session runs; git won't remove it until that lock is lifted.
    let lock: WorktreeLock?

    var name: String { URL(fileURLWithPath: path).lastPathComponent }
}

/// Every project's worktrees, rescanned while the tab is open and after each removal.
@MainActor
@Observable
final class WorktreeList {
    static let shared = WorktreeList()

    private(set) var worktrees: [WorktreeInfo] = []
    private(set) var loaded = false
    /// Disk space each worktree takes (`du`), measured at most once a minute; missing while it's being measured.
    private(set) var sizes: [String: Int64] = [:]
    /// A scan is running (git status and merge checks for every worktree).
    private(set) var scanning = false
    /// A bulk removal's progress, while it runs.
    private(set) var removing: (done: Int, total: Int)?
    @ObservationIgnored private var sizedAt: [String: Date] = [:]
    @ObservationIgnored private var sizing = false

    /// The sum of every measured worktree, and whether some are still being measured.
    var totalSize: (bytes: Int64, complete: Bool) {
        (worktrees.reduce(0) { $0 + (sizes[$1.path] ?? 0) }, worktrees.allSatisfy { sizes[$0.path] != nil })
    }

    func refresh(projectPaths: [String]) async {
        guard !scanning else { return }
        scanning = true
        defer { scanning = false }
        var fresh: [WorktreeInfo] = []
        for projectPath in Set(projectPaths).sorted() {
            let folder = (projectPath as NSString).appendingPathComponent(".claude/worktrees")
            let found = await Task.detached(priority: .utility) { Self.folders(in: folder) }.value
            let locks = found.isEmpty ? [:] : await GitWorktree.locks(repo: projectPath)
            for (path, modified) in found {
                let dirty = await GitWorktree.hasChanges(at: path)
                let branch = GitBranchReader.currentBranch(at: path)
                let merge = await GitWorktree.mergeStatus(of: path, branch: branch, repo: projectPath)
                fresh.append(WorktreeInfo(path: path, projectPath: projectPath, branch: branch,
                                          hasChanges: dirty, merge: merge, modified: modified,
                                          lock: locks[GitWorktree.resolved(path)]))
            }
        }
        loaded = true
        if fresh != worktrees { worktrees = fresh }
        await measureSizes()
    }

    private func measureSizes() async {
        guard !sizing else { return }
        sizing = true
        defer { sizing = false }
        let live = Set(worktrees.map(\.path))
        sizes = sizes.filter { live.contains($0.key) }
        let due = worktrees.map(\.path).filter { Date().timeIntervalSince(sizedAt[$0] ?? .distantPast) >= 60 }
        await withTaskGroup(of: (String, Int64?).self) { group in
            for path in due {
                group.addTask { (path, await Self.diskSize(path)) }
            }
            for await (path, size) in group {
                sizedAt[path] = .now
                if let size, sizes[path] != size { sizes[path] = size }
            }
        }
    }

    /// Space on disk, as `du -sk` counts it (build folders and node_modules included; hard links once).
    nonisolated private static func diskSize(_ path: String) async -> Int64? {
        await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/du")
            process.arguments = ["-sk", path]
            let out = Pipe()
            process.standardOutput = out
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return nil }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            // du exits 1 when it can't read some files but still prints a total.
            let kb = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isWhitespace).first.flatMap { Int64($0) }
            return kb.map { $0 * 1024 }
        }.value
    }

    /// Which worktrees a bulk removal takes. None takes one that Claude is running in outside Agent Tiles.
    enum Bulk: String, CaseIterable {
        /// No uncommitted changes and no open terminal.
        case clean
        /// Clean, and its commits are already on the main branch.
        case merged
        /// Every one: uncommitted changes are discarded and open terminals closed.
        case all
    }

    /// A worktree something outside Agent Tiles still holds: Claude running in another app, or a hand-set lock.
    func isHeldElsewhere(_ w: WorktreeInfo, store: AppStore) -> Bool {
        guard let lock = w.lock, lock.isHeld else { return false }
        return !lock.isClaudeSession || store.terminals(inWorktree: w.path).isEmpty
    }

    /// The worktrees `bulk` takes, in one project or (with nil) in all of them.
    func candidates(_ bulk: Bulk, store: AppStore, project: String? = nil) -> [WorktreeInfo] {
        worktrees.filter { w in
            guard project == nil || w.projectPath == project,
                  store.projects.contains(where: { $0.path == w.projectPath }),
                  !isHeldElsewhere(w, store: store) else { return false }
            if bulk == .all { return true }
            guard !w.hasChanges, store.terminals(inWorktree: w.path).isEmpty else { return false }
            if bulk == .merged, case .merged = w.merge { return true }
            return bulk == .clean
        }
    }

    /// Removes each one. Unless `discardingChanges`, it checks again that each is still clean first.
    /// Returns a line per worktree that wasn't removed.
    func remove(_ items: [WorktreeInfo], discardingChanges: Bool = false,
                store: AppStore) async -> (removed: [String], errors: [String]) {
        var removed: [String] = [], errors: [String] = []
        removing = (0, items.count)
        defer { removing = nil }
        for (i, w) in items.enumerated() {
            defer { removing = (i + 1, items.count) }
            guard let project = store.projects.first(where: { $0.path == w.projectPath }) else {
                errors.append("\(w.name): its project was removed.")
                continue
            }
            let r = await store.prepareWorktreeRemoval(w.path, projectID: project.id)
            guard discardingChanges || (!r.hasChanges && r.openTerminals == 0) else {
                errors.append("\(w.name): changed since the list was made.")
                continue
            }
            switch await store.removeWorktree(r) {
            case .success: removed.append(w.path)
            case .failure(let f): errors.append("\(w.name): \(f.message)")
            }
        }
        // Drop them now: a scan already under way would skip the refresh below.
        worktrees.removeAll { removed.contains($0.path) }
        await refresh(projectPaths: store.projects.map(\.path))
        return (removed, errors)
    }

    nonisolated private static func folders(in folder: String) -> [(String, Date)] {
        let url = URL(fileURLWithPath: folder, isDirectory: true)
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .contentModificationDateKey]
        let items = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys),
                                                                  options: [.skipsHiddenFiles])) ?? []
        return items.compactMap { item in
            guard let values = try? item.resourceValues(forKeys: keys), values.isDirectory == true else { return nil }
            return (item.path, values.contentModificationDate ?? .distantPast)
        }
        .sorted { $0.1 > $1.1 }
    }
}

/// Agents panel → Worktrees: every worktree of every profile's projects, with a way to remove them.
struct WorktreesTab: View {
    /// A bulk removal waiting for confirmation: in one project, or in all of them.
    private struct BulkRequest: Equatable {
        let bulk: WorktreeList.Bulk
        let project: String?
    }

    @Environment(AppStore.self) private var store
    @State private var removal: WorktreeRemoval?
    @State private var confirmingBulk: BulkRequest?
    @State private var bulkErrors: String?
    @State private var now = Date()
    private let model = WorktreeList.shared

    var body: some View {
        let groups = Dictionary(grouping: model.worktrees, by: \.projectPath)
            .map { ($0.key, $0.value) }
            .sorted { projectName($0.0).localizedCaseInsensitiveCompare(projectName($1.0)) == .orderedAscending }
        let clean = model.candidates(.clean, store: store)
        let merged = model.candidates(.merged, store: store)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(model.loaded
                     ? "\(model.worktrees.count) \(model.worktrees.count == 1 ? "worktree" : "worktrees") · \(totalText)"
                     : "Scanning worktrees…")
                    .font(Theme.monoSmall).foregroundStyle(Theme.muted)
                Spacer()
                if let removing = model.removing {
                    WorkingSpinner(size: 10)
                    Text("Removing \(min(removing.done + 1, removing.total)) of \(removing.total)…")
                        .font(Theme.monoSmall).foregroundStyle(Theme.faint)
                } else if model.scanning {
                    WorkingSpinner(size: 10)
                        .help("Checking each worktree for changes and merges")
                    if model.loaded {
                        Text("Scanning…").font(Theme.monoSmall).foregroundStyle(Theme.faint)
                    }
                }
            }
            .frame(height: 16)
            .padding(.horizontal, 12).padding(.bottom, 6)
            HStack(spacing: 6) {
                bulkButton(.merged, "Remove Merged", count: merged.count,
                           help: merged.isEmpty ? "No clean worktree is merged into main yet"
                                                : "Remove worktrees whose commits are on main (no uncommitted changes, no open terminals)")
                bulkButton(.clean, "Remove Clean", count: clean.count,
                           help: clean.isEmpty ? "No worktree is free of changes and open terminals"
                                               : "Remove worktrees with no uncommitted changes and no open terminals, merged or not")
                Spacer()
            }
            .disabled(model.removing != nil)
            .padding(.horizontal, 12).padding(.bottom, 10)
            Rectangle().fill(Theme.line).frame(height: 1)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if groups.isEmpty {
                        Group {
                            if model.loaded {
                                Text("No worktrees. Sessions started with `claude --worktree` show up here.")
                            } else {
                                HStack(spacing: 8) {
                                    WorkingSpinner(size: 12)
                                    Text("Looking for worktrees in your projects…")
                                }
                            }
                        }
                        .font(.system(size: 12)).foregroundStyle(Theme.faint)
                        .padding(.horizontal, 4).padding(.top, 12)
                    }
                    ForEach(groups, id: \.0) { projectPath, items in
                        GroupHeader(title: projectName(projectPath), count: items.count,
                                    trailing: sizeText(items),
                                    menu: { projectMenu(projectPath) })
                        ForEach(items) { w in
                            WorktreeRow(worktree: w, project: project(projectPath), now: now,
                                        sessions: store.sessions.filter { $0.worktreePath == w.path }.count,
                                        terminals: store.terminals(inWorktree: w.path).count,
                                        heldElsewhere: model.isHeldElsewhere(w, store: store),
                                        profiles: profileNames(projectPath),
                                        size: model.sizes[w.path],
                                        remove: { prepareRemoval(w) })
                                .padding(.bottom, 6)
                        }
                    }
                }
                .padding(.horizontal, 8).padding(.bottom, 12)
            }
        }
        .task {
            while !Task.isCancelled {
                now = .now
                await refresh()
                try? await Task.sleep(for: .seconds(15))
            }
        }
        .worktreeRemovalDialog($removal) { Task { await refresh() } }
        .confirmationDialog(confirmingBulk.map(bulkTitle) ?? "",
                            isPresented: Binding(get: { confirmingBulk != nil }, set: { if !$0 { confirmingBulk = nil } }),
                            presenting: confirmingBulk) { request in
            let items = items(for: request)
            Button(request.bulk == .all && items.contains(where: \.hasChanges)
                   ? "Discard Changes and Remove"
                   : "Remove \(items.count == 1 ? "Worktree" : "Worktrees")", role: .destructive) {
                removeAll(items, discardingChanges: request.bulk == .all)
            }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            Text(bulkMessage(request))
        }
        .alert("Some worktrees weren’t removed",
               isPresented: Binding(get: { bulkErrors != nil }, set: { if !$0 { bulkErrors = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(bulkErrors ?? "")
        }
    }

    private var totalText: String {
        let total = model.totalSize
        if model.worktrees.isEmpty { return "all profiles" }
        if total.bytes == 0, !total.complete { return "measuring…" }
        return FilesTab.bytes(total.bytes) + (total.complete ? "" : "…")
    }

    private func sizeText(_ worktrees: [WorktreeInfo]) -> String {
        FilesTab.bytes(worktrees.reduce(0) { $0 + (model.sizes[$1.path] ?? 0) })
    }

    private func bulkButton(_ bulk: WorktreeList.Bulk, _ title: String, count: Int, help: String) -> some View {
        Button(count > 0 ? "\(title) (\(count))" : title) { confirmingBulk = BulkRequest(bulk: bulk, project: nil) }
            .buttonStyle(TileButtonStyle())
            .disabled(count == 0)
            .opacity(count == 0 ? 0.5 : 1)
            .help(help)
    }

    /// The `…` menu on a project's header: the same bulk removals, for that project only.
    private func projectMenu(_ projectPath: String) -> [ThemedMenuItem] {
        let busy = model.removing != nil
        func row(_ bulk: WorktreeList.Bulk, _ title: String, icon: String, destructive: Bool = false) -> ThemedMenuItem {
            let count = model.candidates(bulk, store: store, project: projectPath).count
            return .button(count > 0 ? "\(title) (\(count))" : title, icon: icon, destructive: destructive,
                           disabled: busy || count == 0) {
                confirmingBulk = BulkRequest(bulk: bulk, project: projectPath)
            }
        }
        return [
            row(.merged, "Remove Merged", icon: "checkmark.circle"),
            row(.clean, "Remove Clean", icon: "sparkles"),
            .divider,
            row(.all, "Remove All", icon: "trash", destructive: true),
        ]
    }

    private func items(for request: BulkRequest) -> [WorktreeInfo] {
        model.candidates(request.bulk, store: store, project: request.project)
    }

    private func bulkTitle(_ request: BulkRequest) -> String {
        let n = items(for: request).count
        let noun = n == 1 ? "worktree" : "worktrees"
        let scope = request.project.map { " in \(projectName($0))" } ?? ""
        switch request.bulk {
        case .merged: return "Remove \(n) merged \(noun)\(scope)?"
        case .clean: return "Remove \(n) clean \(noun)\(scope)?"
        case .all: return "Remove all \(n) \(noun)\(scope)?"
        }
    }

    private func bulkMessage(_ request: BulkRequest) -> String {
        let items = items(for: request)
        var text = (items.map(\.name).prefix(8).joined(separator: ", ") + (items.count > 8 ? "…" : ""))
            + ". Frees about \(sizeText(items)). "
        switch request.bulk {
        case .merged:
            text += "None has uncommitted changes or an open terminal. Their commits are already on main, and their branches are kept."
        case .clean:
            text += "None has uncommitted changes or an open terminal. Their branches and commits are kept, merged or not."
        case .all:
            let dirty = items.filter(\.hasChanges).count
            let open = items.reduce(0) { $0 + store.terminals(inWorktree: $1.path).count }
            if dirty > 0 { text += "\(dirty) \(dirty == 1 ? "has" : "have") uncommitted changes, which will be lost. " }
            if open > 0 { text += "\(open) open \(open == 1 ? "terminal" : "terminals") will be closed. " }
            text += "Branches and their commits are kept."
            let skipped = model.worktrees.filter { w in
                (request.project == nil || w.projectPath == request.project) && model.isHeldElsewhere(w, store: store)
            }.count
            if skipped > 0 {
                text += " \(skipped) in use outside Agent Tiles \(skipped == 1 ? "is" : "are") skipped."
            }
        }
        return text
    }

    private func refresh() async {
        await model.refresh(projectPaths: store.projects.map(\.path))
    }

    private func project(_ path: String) -> Project? { store.projects.first { $0.path == path } }

    private func projectName(_ path: String) -> String { URL(fileURLWithPath: path).lastPathComponent }

    /// Profiles that have the project in their sidebar.
    private func profileNames(_ path: String) -> String {
        let ids = store.projects.filter { $0.path == path }.map(\.profileID)
        return store.profiles.filter { ids.contains($0.id) }.map(\.name).joined(separator: ", ")
    }

    private func prepareRemoval(_ w: WorktreeInfo) {
        guard let project = project(w.projectPath) else { return }
        Task { removal = await store.prepareWorktreeRemoval(w.path, projectID: project.id) }
    }

    private func removeAll(_ worktrees: [WorktreeInfo], discardingChanges: Bool) {
        Task {
            let result = await model.remove(worktrees, discardingChanges: discardingChanges, store: store)
            if !result.errors.isEmpty { bulkErrors = result.errors.joined(separator: "\n") }
        }
    }
}


private struct WorktreeRow: View {
    let worktree: WorktreeInfo
    let project: Project?
    let now: Date
    let sessions: Int
    let terminals: Int
    /// Claude is running in it outside Agent Tiles (or it was locked by hand), so it can't be removed yet.
    let heldElsewhere: Bool
    let profiles: String
    let size: Int64?
    let remove: () -> Void
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                BranchGlyph(size: 11)
                Text(worktree.name)
                    .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.fg)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                MergeBadge(status: worktree.merge)
                if let project {
                    WorktreeDiffBadge(worktree: worktree.path, project: project, now: now)
                }
                SidebarIconButton(systemImage: "folder", help: "Show in Finder", size: 20) {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: worktree.path)])
                }
                SidebarIconButton(systemImage: "trash", help: "Remove Worktree…", size: 20, action: remove)
                    .disabled(project == nil)
            }
            Text(meta)
                .font(Theme.monoSmall).foregroundStyle(Theme.faint)
                .lineLimit(1).truncationMode(.tail)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8).fill(hovering ? Theme.raise : Theme.pane))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(worktree.path)
        .themedContextMenu {
            [
                .button("Show in Finder", icon: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: worktree.path)])
                },
                .button("Copy Path", icon: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(worktree.path, forType: .string)
                },
                .divider,
                .button("Remove Worktree…", icon: "trash", destructive: true, disabled: project == nil, action: remove),
            ]
        }
    }

    private var meta: String {
        var parts: [String] = []
        parts.append(size.map(FilesTab.bytes) ?? "measuring…")
        if let branch = worktree.branch { parts.append(branch) }
        if worktree.hasChanges { parts.append("uncommitted") }
        if terminals > 0 { parts.append("\(terminals) open") }
        if heldElsewhere { parts.append("in use outside Agent Tiles") }
        parts.append("\(sessions) \(sessions == 1 ? "session" : "sessions")")
        parts.append(RelativeTime.short(worktree.modified, now: now))
        if !profiles.isEmpty { parts.append(profiles) }
        return parts.joined(separator: " · ")
    }
}

/// Merged / ahead / no commits, as a small pill on the worktree's row.
private struct MergeBadge: View {
    let status: WorktreeMergeStatus

    var body: some View {
        if let (text, color, help) = look {
            Text(text)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(color)
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 5).padding(.vertical, 1.5)
                .background(RoundedRectangle(cornerRadius: 4).fill(color.opacity(0.14)))
                .help(help)
                .accessibilityLabel(help)
        }
    }

    private var look: (String, ThemeColor, String)? {
        switch status {
        case .merged(let base):
            ("Merged", Theme.done, "Its commits are on \(base), so removing it loses nothing committed")
        case .ahead(let n, let base):
            ("\(n) Unmerged", Theme.attention, "\(n) \(n == 1 ? "commit" : "commits") not on \(base) yet")
        case .noCommits:
            ("No Commits", Theme.faint, "It never committed anything of its own")
        case .unknown:
            nil
        }
    }
}
