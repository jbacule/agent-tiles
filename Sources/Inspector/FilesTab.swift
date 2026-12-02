import SwiftUI
import AppKit

/// Agents panel → Files: images attached to prompts, what Claude left in its scratchpads, and files sent from
/// the phone or pasted into a pane chat, for every profile, grouped by project. Everything goes to the Trash, so cleanup can be undone.
struct FilesTab: View {
    @Environment(AppStore.self) private var store
    @AppStorage("inspector.filesShowAll") private var showAll = false
    @State private var confirmingCleanUp = false
    @State private var trashError: String?
    private let model = AgentFiles.shared

    /// Folders changed this recently are left out of Clean Up: their session may still be running in another app.
    private static let recentWindow: TimeInterval = 3600

    var body: some View {
        let folders = model.folders.filter { !visibleFiles(in: $0).isEmpty }
        let groups = Dictionary(grouping: folders, by: groupTitle)
            .map { ($0.key, $0.value) }
            .sorted { ($0.1.first?.modified ?? .distantPast) > ($1.1.first?.modified ?? .distantPast) }
        let cleanable = cleanableFolders
        VStack(alignment: .leading, spacing: 0) {
            InspectorSegments(options: [(false, "Images"), (true, "All Files")], selection: $showAll)
                .accessibilityLabel("Files shown")
            summary(folders: folders, cleanable: cleanable)
            Rectangle().fill(Theme.line).frame(height: 1)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if groups.isEmpty, model.loaded {
                        Text(showAll ? "Agents haven’t left any files." : "No images from agents.")
                            .font(.system(size: 12)).foregroundStyle(Theme.faint)
                            .padding(.horizontal, 4).padding(.top, 12)
                    }
                    ForEach(groups, id: \.0) { title, items in
                        GroupHeader(title: title, count: items.reduce(0) { $0 + visibleFiles(in: $1).count })
                        ForEach(items) { folder in
                            FolderCard(folder: folder, title: folderTitle(folder), files: visibleFiles(in: folder),
                                       isRunning: isRunning(folder), trash: trash)
                                .padding(.bottom, 6)
                        }
                    }
                }
                .padding(.horizontal, 8).padding(.bottom, 12)
            }
        }
        .task {
            while !Task.isCancelled {
                await model.refresh()
                try? await Task.sleep(for: .seconds(5))
            }
        }
        .confirmationDialog("Move old agent files to the Trash?", isPresented: $confirmingCleanUp) {
            Button("Move \(cleanable.count) \(cleanable.count == 1 ? "Folder" : "Folders") to Trash", role: .destructive) {
                trash(cleanable.map(\.url))
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(Self.bytes(cleanable.reduce(0) { $0 + $1.size })) in \(cleanable.count) session and upload folders, images and scratchpads included. Folders of running agents, and folders changed in the last hour, are kept.")
        }
        .alert("Couldn’t move to the Trash",
               isPresented: Binding(get: { trashError != nil }, set: { if !$0 { trashError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(trashError ?? "")
        }
    }

    private func summary(folders: [AgentFileFolder], cleanable: [AgentFileFolder]) -> some View {
        let files = folders.flatMap(visibleFiles)
        return HStack(spacing: 8) {
            Text("\(files.count) \(showAll ? (files.count == 1 ? "file" : "files") : (files.count == 1 ? "image" : "images")) · \(Self.bytes(files.reduce(0) { $0 + $1.size }))")
                .font(Theme.monoSmall).foregroundStyle(Theme.muted)
            Spacer()
            SidebarIconButton(systemImage: "folder", help: "Show Claude’s temporary folder in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([AgentFileScanner.claudeTempRoot])
            }
            Button("Clean Up") { confirmingCleanUp = true }
                .buttonStyle(TileButtonStyle())
                .disabled(cleanable.isEmpty)
                .opacity(cleanable.isEmpty ? 0.5 : 1)
                .help(cleanable.isEmpty ? "Nothing old enough to clean up" : "Move finished sessions’ files to the Trash")
        }
        .padding(.horizontal, 12).padding(.bottom, 10)
    }

    // MARK: Helpers

    private func visibleFiles(in folder: AgentFileFolder) -> [AgentFile] {
        showAll ? folder.files : folder.images
    }

    /// Finished folders, empty ones included: no agent running in them and nothing changed in the last hour.
    private var cleanableFolders: [AgentFileFolder] {
        let cutoff = Date().addingTimeInterval(-Self.recentWindow)
        return model.folders.filter { !isRunning($0) && $0.modified < cutoff }
    }

    private func isRunning(_ folder: AgentFileFolder) -> Bool {
        folder.sessionID.map { store.terminal(forClaudeSession: $0) != nil } ?? false
    }

    /// The project a session folder belongs to (worktrees count as their project), or the folder's own path.
    private func groupTitle(_ folder: AgentFileFolder) -> String {
        guard let encoded = folder.projectFolder else { return "Attachments" }
        if let project = store.projects.first(where: {
            encoded == Project.encodedClaudePath($0.path) || encoded.hasPrefix($0.worktreeTranscriptPrefix)
        }) {
            return project.name
        }
        let home = Project.encodedClaudePath(FileManager.default.homeDirectoryForCurrentUser.path)
        if encoded == home { return "~" }
        return encoded.hasPrefix(home + "-") ? String(encoded.dropFirst(home.count + 1)) : encoded
    }

    private func folderTitle(_ folder: AgentFileFolder) -> String {
        guard let id = folder.sessionID else {
            return folder.modified.formatted(date: .abbreviated, time: .shortened)
        }
        if let session = store.sessions.first(where: { $0.id == id }) { return session.title }
        if let terminal = store.terminal(forClaudeSession: id) { return terminal.title }
        return "Session \(id.prefix(8))"
    }

    private func trash(_ urls: [URL]) {
        Task {
            let failures = await model.trash(urls)
            if !failures.isEmpty { trashError = failures.joined(separator: "\n") }
        }
    }

    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }
}

// MARK: - Pieces

/// One session's (or phone upload's) files: thumbnails for images, rows for everything else.
private struct FolderCard: View {
    let folder: AgentFileFolder
    let title: String
    let files: [AgentFile]
    let isRunning: Bool
    let trash: ([URL]) -> Void

    var body: some View {
        let images = files.filter(\.isImage)
        let others = files.filter { !$0.isImage }
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.fg)
                        .lineLimit(1).truncationMode(.tail)
                    Text(meta)
                        .font(Theme.monoSmall).foregroundStyle(Theme.faint).lineLimit(1)
                }
                Spacer(minLength: 4)
                SidebarIconButton(systemImage: "folder", help: "Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([folder.url])
                }
                SidebarIconButton(systemImage: "trash",
                                  help: isRunning ? "The agent is still running" : "Move this folder to the Trash") {
                    trash([folder.url])
                }
                .disabled(isRunning)
                .opacity(isRunning ? 0.4 : 1)
            }
            .help(title)
            if !images.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 72, maximum: 120), spacing: 6)], spacing: 6) {
                    ForEach(images) { file in
                        ImageThumb(file: file, trash: trash)
                    }
                }
            }
            if !others.isEmpty {
                VStack(spacing: 0) {
                    ForEach(others) { file in
                        FileRow(file: file, trash: trash)
                    }
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
    }

    private var meta: String {
        var parts = [RelativeTime.short(folder.modified) + (RelativeTime.short(folder.modified) == "now" ? "" : " ago"),
                     FilesTab.bytes(files.reduce(0) { $0 + $1.size })]
        if isRunning { parts.insert("running", at: 0) }
        return parts.joined(separator: " · ")
    }
}

/// Right-click actions shared by thumbnails and rows. Move to Trash is destructive, so last.
private func fileMenu(_ file: AgentFile, trash: @escaping ([URL]) -> Void) -> [ThemedMenuItem] {
    [
        .button("Open", icon: "arrow.up.forward.app") { NSWorkspace.shared.open(file.url) },
        .button("Show in Finder", icon: "folder") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) },
        .button("Copy Path", icon: "doc.on.doc") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(file.url.path, forType: .string)
        },
        .divider,
        .button("Move to Trash", icon: "trash", destructive: true) { trash([file.url]) },
    ]
}

private struct ImageThumb: View {
    let file: AgentFile
    let trash: ([URL]) -> Void
    @State private var image: NSImage?
    @State private var hovering = false

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "photo").font(.system(size: 16)).foregroundStyle(Theme.faint)
                }
            }
            .background(Theme.raise)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(hovering ? Theme.line2 : Theme.line))
            .overlay(alignment: .topTrailing) {
                if hovering {
                    SidebarIconButton(systemImage: "trash", help: "Move to Trash", size: 20, hoverFill: Theme.panel) {
                        trash([file.url])
                    }
                    .background(RoundedRectangle(cornerRadius: 5).fill(Theme.panel.opacity(0.85)))
                    .padding(3)
                }
            }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture { NSWorkspace.shared.open(file.url) }
            .onDrag { NSItemProvider(contentsOf: file.url) ?? NSItemProvider() }
            .help("\(file.name) · \(FilesTab.bytes(file.size))")
            .themedContextMenu { fileMenu(file, trash: trash) }
            .task(id: file) { image = await AgentFileThumbnails.load(file) }
            .accessibilityLabel(file.name)
            .accessibilityAddTraits(.isButton)
    }
}

private struct FileRow: View {
    let file: AgentFile
    let trash: ([URL]) -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: file.url.path))
                .resizable().frame(width: 14, height: 14)
            Text(file.name)
                .font(.system(size: 12)).foregroundStyle(Theme.fg)
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            if hovering {
                SidebarIconButton(systemImage: "trash", help: "Move to Trash", size: 18, hoverFill: Theme.panel) {
                    trash([file.url])
                }
            } else {
                Text(FilesTab.bytes(file.size)).font(Theme.monoSmall).foregroundStyle(Theme.faint)
            }
        }
        .padding(.horizontal, 6).frame(height: 24)
        .hoverRow(hovering)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { NSWorkspace.shared.open(file.url) }
        .onDrag { NSItemProvider(contentsOf: file.url) ?? NSItemProvider() }
        .help(file.url.path)
        .themedContextMenu { fileMenu(file, trash: trash) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}
