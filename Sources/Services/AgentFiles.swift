import Foundation
import AppKit
import ImageIO
import Observation

/// A file an agent left outside its project: an image attached to a prompt, something Claude wrote to its
/// scratchpad, or a file sent from the phone.
struct AgentFile: Identifiable, Hashable {
    var id: String { url.path }
    let url: URL
    let size: Int64
    let modified: Date

    var name: String { url.lastPathComponent }
    var isImage: Bool { RemoteImages.imageExtensions.contains(url.pathExtension.lowercased()) }
}

/// One session's temporary folder (`/tmp/claude-<uid>/<encoded project>/<session id>/`), or one prompt's
/// uploads from the phone.
struct AgentFileFolder: Identifiable, Hashable {
    var id: String { url.path }
    let url: URL
    /// The encoded project folder name, e.g. `-Users-me-projects-app`; nil for phone uploads.
    let projectFolder: String?
    let sessionID: String?
    let files: [AgentFile]
    /// Newest change to the folder or a file in it.
    let modified: Date

    var size: Int64 { files.reduce(0) { $0 + $1.size } }
    var images: [AgentFile] { files.filter(\.isImage) }
}

enum AgentFileScanner {
    /// Where Claude Code keeps each session's attached images (`images/`) and scratchpad.
    static var claudeTempRoot: URL { URL(fileURLWithPath: "/private/tmp/claude-\(getuid())", isDirectory: true) }
    /// Where files sent from the phone and pictures pasted into a pane chat are saved (`RemoteImages.saveUploads`).
    static var uploadsRoot: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Agent Tiles Uploads", isDirectory: true)
    }

    /// Every session folder (empty ones too, so Clean Up can take them) and every phone upload, newest first.
    static func scan() -> [AgentFileFolder] {
        var folders: [AgentFileFolder] = []
        for project in subfolders(of: claudeTempRoot) where project.lastPathComponent.hasPrefix("-") {
            for session in subfolders(of: project) {
                folders.append(folder(session, projectFolder: project.lastPathComponent, sessionID: session.lastPathComponent))
            }
        }
        for upload in subfolders(of: uploadsRoot) {
            folders.append(folder(upload, projectFolder: nil, sessionID: nil))
        }
        return folders.sorted { $0.modified > $1.modified }
    }

    private static func subfolders(of url: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isDirectoryKey]
        let items = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys,
                                                                  options: [.skipsHiddenFiles])) ?? []
        return items.filter { (try? $0.resourceValues(forKeys: Set(keys)).isDirectory) == true }
    }

    private static func folder(_ url: URL, projectFolder: String?, sessionID: String?) -> AgentFileFolder {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        var files: [AgentFile] = []
        var newest = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys,
                                                    options: [.skipsHiddenFiles, .skipsPackageDescendants])
        while let item = walker?.nextObject() as? URL {
            guard let values = try? item.resourceValues(forKeys: Set(keys)) else { continue }
            let modified = values.contentModificationDate ?? .distantPast
            newest = max(newest, modified)
            // Empty files are markers Claude Code keeps for itself (`started`), not something anyone made.
            guard values.isRegularFile == true, let size = values.fileSize, size > 0 else { continue }
            files.append(AgentFile(url: item, size: Int64(size), modified: modified))
        }
        files.sort { $0.modified > $1.modified }
        return AgentFileFolder(url: url, projectFolder: projectFolder, sessionID: sessionID, files: files, modified: newest)
    }
}

/// The Files tab's list, rescanned while the tab is open and after every cleanup.
@MainActor
@Observable
final class AgentFiles {
    static let shared = AgentFiles()

    private(set) var folders: [AgentFileFolder] = []
    private(set) var loaded = false
    @ObservationIgnored private var scanning = false

    func refresh() async {
        guard !scanning else { return }
        scanning = true
        let fresh = await Task.detached(priority: .utility) { AgentFileScanner.scan() }.value
        scanning = false
        loaded = true
        if fresh != folders { folders = fresh }
    }

    /// Moves files or folders to the Trash, so a mistake can be undone from Finder. Returns what failed.
    func trash(_ urls: [URL]) async -> [String] {
        let failures = await Task.detached(priority: .userInitiated) {
            urls.compactMap { url -> String? in
                do { try FileManager.default.trashItem(at: url, resultingItemURL: nil); return nil }
                catch { return "\(url.lastPathComponent): \(error.localizedDescription)" }
            }
        }.value
        await refresh()
        return failures
    }
}

/// Small thumbnails for the Files tab, made off the main thread and kept while the app runs.
@MainActor
enum AgentFileThumbnails {
    private static let cache = NSCache<NSString, NSImage>()

    static func cached(_ file: AgentFile) -> NSImage? { cache.object(forKey: key(file)) }

    static func load(_ file: AgentFile) async -> NSImage? {
        if let image = cached(file) { return image }
        let url = file.url
        let cg = await Task.detached(priority: .utility) { () -> CGImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 240,
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }.value
        guard let cg else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        cache.setObject(image, forKey: key(file))
        return image
    }

    private static func key(_ file: AgentFile) -> NSString {
        "\(file.url.path)|\(file.modified.timeIntervalSince1970)" as NSString
    }
}

/// Rules the Files tab and the MCP tools share.
extension AgentFiles {
    /// Folders changed this recently are left out of Clean Up: their session may still be running in another app.
    static let recentWindow: TimeInterval = 3600

    func isRunning(_ folder: AgentFileFolder, store: AppStore) -> Bool {
        folder.sessionID.map { store.terminal(forClaudeSession: $0) != nil } ?? false
    }

    /// Finished folders, empty ones included: no agent running in them and nothing changed in the last hour.
    func cleanable(store: AppStore) -> [AgentFileFolder] {
        let cutoff = Date().addingTimeInterval(-Self.recentWindow)
        return folders.filter { !isRunning($0, store: store) && $0.modified < cutoff }
    }

    /// The project a session folder belongs to (worktrees count as their project), or the folder's own path.
    func projectName(_ folder: AgentFileFolder, store: AppStore) -> String {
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

    func title(_ folder: AgentFileFolder, store: AppStore) -> String {
        guard let id = folder.sessionID else { return folder.modified.formatted(date: .abbreviated, time: .shortened) }
        if let session = store.sessions.first(where: { $0.id == id }) { return session.title }
        if let terminal = store.terminal(forClaudeSession: id) { return terminal.title }
        return "Session \(id.prefix(8))"
    }

    /// The listed folder or file at `path`, so nothing outside the agents' temp folders can be trashed.
    func item(at path: String) -> (folder: AgentFileFolder, file: AgentFile?)? {
        let target = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.resolvingSymlinksInPath().path
        for folder in folders {
            if folder.url.standardizedFileURL.resolvingSymlinksInPath().path == target { return (folder, nil) }
            if let file = folder.files.first(where: { $0.url.standardizedFileURL.resolvingSymlinksInPath().path == target }) {
                return (folder, file)
            }
        }
        return nil
    }
}
