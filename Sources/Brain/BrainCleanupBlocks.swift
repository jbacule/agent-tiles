import SwiftUI
import AppKit

// Assistant blocks for cleanup: live worktree and agent-file rows with their own Remove / Trash buttons.
// They use the panel's models and rules, and every removal is confirmed in a dialog first.

/// `{"type":"worktrees","paths":["<worktree path>", …]}` (omit paths for every worktree, largest first).
/// Each row shows size, safe / review / keep and why, with Show and Remove; the footer removes the listed
/// worktrees that are safe to remove in one go.
struct BrainWorktrees: View {
    let paths: [String]?
    @Environment(AppStore.self) private var store
    @State private var removal: WorktreeRemoval?
    @State private var confirmingAll = false
    @State private var errors: String?
    private let model = WorktreeList.shared

    var body: some View {
        let items = listed
        let removable = items.filter { model.assess($0, store: store).verdict == .safe }
        VStack(spacing: 0) {
            if items.isEmpty {
                Text(model.loaded ? (paths == nil ? "No worktrees" : "These worktrees are gone") : "Checking worktrees…")
                    .font(.system(size: 12)).foregroundStyle(Theme.faint)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            ForEach(Array(items.enumerated()), id: \.element.id) { index, w in
                if index > 0 { Theme.line.frame(height: 1) }
                row(w)
            }
            if removable.count > 1 {
                Theme.line.frame(height: 1)
                HStack {
                    Text("\(removable.count) safe to remove · \(bytes(removable))")
                        .font(.system(size: 11)).foregroundStyle(Theme.faint)
                    Spacer()
                    Button("Remove \(removable.count) Safe") { confirmingAll = true }
                        .buttonStyle(SidebarButtonStyle(primary: true, compact: true))
                }
                .padding(.vertical, 8).padding(.horizontal, 10)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
        .task { await model.refresh(projectPaths: store.projects.map(\.path)) }
        .worktreeRemovalDialog($removal)
        .confirmationDialog("Remove \(removable.count) worktrees?", isPresented: $confirmingAll) {
            Button("Remove Worktrees", role: .destructive) {
                Task {
                    let result = await model.remove(removable, store: store)
                    if !result.errors.isEmpty { errors = result.errors.joined(separator: "\n") }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(removable.map(\.name).prefix(8).joined(separator: ", ") + (removable.count > 8 ? "…" : "")
                 + ". Frees about \(bytes(removable)). Nothing committed is lost, none has uncommitted changes or an "
                 + "open terminal, and their branches are kept.")
        }
        .alert("Some worktrees weren’t removed",
               isPresented: Binding(get: { errors != nil }, set: { if !$0 { errors = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errors ?? "")
        }
    }

    /// The asked-for worktrees that still exist, in the given order, or all of them largest first.
    private var listed: [WorktreeInfo] {
        if let paths {
            let wanted = paths.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL.path }
            return wanted.compactMap { p in model.worktrees.first { $0.path == p } }
        }
        return model.worktrees.sorted { (model.sizes[$0.path] ?? 0) > (model.sizes[$1.path] ?? 0) }
    }

    private func row(_ w: WorktreeInfo) -> some View {
        let a = model.assess(w, store: store)
        let project = store.projects.first { $0.path == w.projectPath }
        return HStack(alignment: .center, spacing: 10) {
            Circle().fill(color(a.verdict)).frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 2) {
                Text(w.name)
                    .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.fg)
                    .lineLimit(1).truncationMode(.middle)
                Text([URL(fileURLWithPath: w.projectPath).lastPathComponent,
                      model.sizes[w.path].map(FilesTab.bytes) ?? "measuring…", a.verdict.rawValue.capitalized]
                        .joined(separator: " · "))
                    .font(.system(size: 11)).foregroundStyle(Theme.faint).lineLimit(1)
                Text(a.reasons.joined(separator: "; "))
                    .font(.system(size: 11.5)).foregroundStyle(Theme.muted).lineLimit(2)
            }
            Spacer(minLength: 6)
            Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: w.path)]) }
                .buttonStyle(SidebarButtonStyle(compact: true))
            Button("Remove") {
                guard let project else { return }
                Task { removal = await store.prepareWorktreeRemoval(w.path, projectID: project.id) }
            }
            .buttonStyle(SidebarButtonStyle(compact: true))
            .disabled(project == nil)
        }
        .padding(.vertical, 8).padding(.horizontal, 10)
        .help(w.path)
    }

    private func color(_ verdict: WorktreeAssessment.Verdict) -> ThemeColor {
        switch verdict {
        case .safe: Theme.done
        case .review: Theme.attention
        case .keep: Theme.working
        }
    }

    private func bytes(_ items: [WorktreeInfo]) -> String {
        FilesTab.bytes(items.reduce(0) { $0 + (model.sizes[$1.path] ?? 0) })
    }
}

/// `{"type":"files","paths":["<folder or file path>", …]}` (from list_agent_files). Omit paths for what Clean Up
/// would take; `"images_only":true` shows only images. Rows have thumbnails, Show and Trash; the footer moves
/// every listed item that isn't in use to the Trash.
struct BrainFiles: View {
    let paths: [String]?
    let imagesOnly: Bool
    @Environment(AppStore.self) private var store
    @State private var confirmingAll = false
    @State private var errors: String?
    private let model = AgentFiles.shared

    private struct Item: Identifiable {
        let folder: AgentFileFolder
        let file: AgentFile?
        var id: String { file?.id ?? folder.id }
        var url: URL { file?.url ?? folder.url }
    }

    var body: some View {
        let items = listed
        let trashable = items.filter { $0.file != nil || !model.isRunning($0.folder, store: store) }
        VStack(spacing: 0) {
            if items.isEmpty {
                Text(model.loaded ? (paths == nil ? "Nothing to clean up" : "These files are gone") : "Checking files…")
                    .font(.system(size: 12)).foregroundStyle(Theme.faint)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if index > 0 { Theme.line.frame(height: 1) }
                row(item)
            }
            if trashable.count > 1 {
                Theme.line.frame(height: 1)
                HStack {
                    Text("\(trashable.count) items · \(FilesTab.bytes(size(trashable)))")
                        .font(.system(size: 11)).foregroundStyle(Theme.faint)
                    Spacer()
                    Button("Move \(trashable.count) to Trash") { confirmingAll = true }
                        .buttonStyle(SidebarButtonStyle(primary: true, compact: true))
                }
                .padding(.vertical, 8).padding(.horizontal, 10)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
        .task { await model.refresh() }
        .confirmationDialog("Move \(trashable.count) items to the Trash?", isPresented: $confirmingAll) {
            Button("Move to Trash", role: .destructive) { trash(trashable.flatMap(targets)) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(FilesTab.bytes(size(trashable))) of agents’ images, scratchpads and uploads. You can put them back from the Trash.")
        }
        .alert("Couldn’t move to the Trash",
               isPresented: Binding(get: { errors != nil }, set: { if !$0 { errors = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errors ?? "")
        }
    }

    private var listed: [Item] {
        if let paths {
            var seen: Set<String> = []
            return paths.compactMap { model.item(at: $0) }.map { Item(folder: $0.folder, file: $0.file) }
                .filter { seen.insert($0.id).inserted }
        }
        return model.cleanable(store: store)
            .filter { !(imagesOnly ? $0.images : $0.files).isEmpty }
            .sorted { $0.size > $1.size }
            .map { Item(folder: $0, file: nil) }
    }

    private func row(_ item: Item) -> some View {
        let running = item.file == nil && model.isRunning(item.folder, store: store)
        let images = item.file.map { $0.isImage ? [$0] : [] } ?? item.folder.images
        let title = item.file?.name ?? model.title(item.folder, store: store)
        var meta = [model.projectName(item.folder, store: store), FilesTab.bytes(size([item]))]
        if item.file == nil {
            let count = imagesOnly ? item.folder.images.count : item.folder.files.count
            meta.append("\(count) \(imagesOnly ? (count == 1 ? "image" : "images") : (count == 1 ? "file" : "files"))")
        }
        if running { meta.append("running") }
        return HStack(alignment: .center, spacing: 10) {
            if images.isEmpty {
                Image(systemName: item.file == nil ? "folder" : "doc")
                    .font(.system(size: 13)).foregroundStyle(Theme.faint).frame(width: 34, height: 34)
            } else {
                HStack(spacing: -14) {
                    ForEach(images.prefix(3)) { BrainThumb(file: $0) }
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.fg)
                    .lineLimit(1).truncationMode(.middle)
                Text(meta.joined(separator: " · "))
                    .font(.system(size: 11)).foregroundStyle(Theme.faint).lineLimit(1)
            }
            Spacer(minLength: 6)
            Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                .buttonStyle(SidebarButtonStyle(compact: true))
            Button("Trash") { trash(targets(item)) }
                .buttonStyle(SidebarButtonStyle(compact: true))
                .disabled(running)
                .help(running ? "The agent is still running" : "Move to the Trash")
        }
        .padding(.vertical, 8).padding(.horizontal, 10)
        .help(item.url.path)
    }

    /// What Trash takes: the file, the whole folder, or with images_only just the folder's images.
    private func targets(_ item: Item) -> [URL] {
        if let file = item.file { return [file.url] }
        return imagesOnly ? item.folder.images.map(\.url) : [item.folder.url]
    }

    private func size(_ items: [Item]) -> Int64 {
        items.reduce(0) { $0 + ($1.file?.size ?? (imagesOnly ? $1.folder.images.reduce(0) { $0 + $1.size } : $1.folder.size)) }
    }

    private func trash(_ urls: [URL]) {
        Task {
            let failures = await model.trash(urls)
            if !failures.isEmpty { errors = failures.joined(separator: "\n") }
        }
    }
}

private struct BrainThumb: View {
    let file: AgentFile
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Theme.raise
            }
        }
        .frame(width: 34, height: 34)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.pane, lineWidth: 1.5))
        .onTapGesture { NSWorkspace.shared.open(file.url) }
        .task(id: file) { image = await AgentFileThumbnails.load(file) }
    }
}
