import Foundation
import CoreServices
import Observation

/// Scans each project's Claude transcript folder (in its profile's Claude account folder) and watches for changes.
enum SessionDiscovery {
    @MainActor private static var controller: SessionDiscoveryController?

    @MainActor static func install(on store: AppStore) {
        let c = SessionDiscoveryController(store: store)
        controller = c
        c.start()
    }

    /// `projects` folders of every Claude account folder found in the home folder.
    static var claudeProjectsRoots: [URL] {
        ClaudeAccounts.candidates().map { $0.appendingPathComponent("projects") }
    }
}

/// Keeps `store.sessions` and each project's `gitBranch` in sync with disk.
/// - Rescans a project when it is added or its path changes (observes `store.projects`).
/// - Watches `~/.claude/projects` with FSEvents and rescans only the changed project folders (debounced).
/// - Falls back to a 3s poll when the folder can't be watched; a slow poll also refreshes git branches.
@MainActor
final class SessionDiscoveryController {
    private let store: AppStore
    private var knownPaths: [UUID: String] = [:]
    private var pendingFolders: Set<String> = []
    private var pendingAll = false
    private var debounce: Task<Void, Never>?
    private var stream: FSEventStreamRef?
    private var pollTimer: Timer?
    private var inFlight: Set<UUID> = []
    private var rescanAgain: Set<UUID> = []
    private var watchedRoots: [URL] = []

    init(store: AppStore) { self.store = store }

    func start() {
        observeProjects()
        projectsChanged()
        let watching = startWatching()
        // Poll: fast when FSEvents is unavailable, otherwise a slow pass that also catches branch switches.
        pollTimer = Timer.scheduledTimer(withTimeInterval: watching ? 15 : 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleAll() }
        }
    }

    // MARK: Projects

    private func observeProjects() {
        withObservationTracking {
            _ = store.projects.map(\.path)
            _ = store.profiles.map(\.claudeConfigDir)
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.projectsChanged()
                self?.observeProjects()
            }
        }
    }

    private func projectsChanged() {
        // Key on path + account folder so switching a profile's Claude account rescans its projects.
        let current = Dictionary(uniqueKeysWithValues: store.projects.map {
            ($0.id, store.claudeSessionsDirectory(for: $0).path)
        })
        let changed = current.filter { knownPaths[$0.key] != $0.value }.map(\.key)
        knownPaths = current
        changed.forEach(rescan)
    }

    private func scheduleAll() {
        pendingAll = true
        scheduleFlush()
    }

    // MARK: Scanning

    private func rescan(_ projectID: UUID) {
        guard let project = store.project(projectID) else { return }
        if inFlight.contains(projectID) { rescanAgain.insert(projectID); return }
        inFlight.insert(projectID)

        let path = project.path
        let directory = store.claudeSessionsDirectory(for: project)
        let worktreesPath = project.worktreesPath
        Task { [weak self] in
            // Sessions started with `claude --worktree` are saved under the worktree's own path.
            let worktrees = await Task.detached(priority: .utility) { Self.worktrees(in: worktreesPath) }.value
            let accountProjects = directory.deletingLastPathComponent()
            async let scannedMain = SessionScanner.shared.scan(directory: directory)
            let branch = await Task.detached(priority: .utility) { GitBranchReader.currentBranch(at: path) }.value
            var sessions = await scannedMain.map { ($0, nil as String?) }
            for worktree in worktrees {
                let folder = accountProjects.appendingPathComponent(Project.encodedClaudePath(worktree))
                sessions += await SessionScanner.shared.scan(directory: folder).map { ($0, worktree) }
            }
            self?.apply(sessions, branch: branch, to: projectID, scannedPath: path)
        }
    }

    /// Worktree folders that still exist under `<project>/.claude/worktrees/`. A removed worktree's sessions
    /// can't be resumed, so they aren't listed.
    nonisolated private static func worktrees(in folder: String) -> [String] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder) else { return [] }
        return names.sorted().compactMap { name in
            let full = (folder as NSString).appendingPathComponent(name)
            var isDir: ObjCBool = false
            guard !name.hasPrefix("."), fm.fileExists(atPath: full, isDirectory: &isDir), isDir.boolValue else { return nil }
            return full
        }
    }

    private func apply(_ scanned: [(ScannedSession, String?)], branch: String?, to projectID: UUID, scannedPath: String) {
        inFlight.remove(projectID)
        defer {
            if rescanAgain.remove(projectID) != nil { rescan(projectID) }
        }
        guard let index = store.projects.firstIndex(where: { $0.id == projectID }),
              store.projects[index].path == scannedPath else { return }

        if store.projects[index].gitBranch != branch {
            store.projects[index].gitBranch = branch
        }

        let fresh = scanned.map { s, worktree in
            ClaudeSession(id: s.id, projectID: projectID, title: s.title, lastActivity: s.lastActivity,
                          gitBranch: s.gitBranch, isAutomated: s.isAutomated, worktreePath: worktree)
        }
        let existing = store.sessions.filter { $0.projectID == projectID }
        if Set(existing) != Set(fresh) {
            var all = store.sessions.filter { $0.projectID != projectID }
            all.append(contentsOf: fresh)
            store.sessions = all
        }
    }

    // MARK: Watching ~/.claude/projects

    private func startWatching() -> Bool {
        let roots = SessionDiscovery.claudeProjectsRoots.filter {
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: $0.path, isDirectory: &isDir) && isDir.boolValue
        }
        guard !roots.isEmpty else { return false }
        watchedRoots = roots

        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let controller = Unmanaged<SessionDiscoveryController>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            let mustRescanAll = (0..<count).contains {
                flags[$0] & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged) != 0
            }
            MainActor.assumeIsolated { controller.filesChanged(list, all: mustRescanAll) }
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
                                             | kFSEventStreamCreateFlagWatchRoot)
        guard let stream = FSEventStreamCreate(nil, callback, &context, roots.map(\.path) as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3, flags)
        else { return false }
        FSEventStreamSetDispatchQueue(stream, .main)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return false
        }
        self.stream = stream
        return true
    }

    private func filesChanged(_ paths: [String], all: Bool) {
        if all { pendingAll = true }
        let bases = watchedRoots.flatMap { [$0.resolvingSymlinksInPath().path + "/", $0.path + "/"] }
        for path in paths {
            guard let base = bases.first(where: { path.hasPrefix($0) }) else { continue }
            let rest = path.dropFirst(base.count)
            if let folder = rest.split(separator: "/").first { pendingFolders.insert(String(folder)) }
        }
        scheduleFlush()
    }

    private func scheduleFlush() {
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    private func flush() {
        let all = pendingAll
        let folders = pendingFolders
        pendingAll = false
        pendingFolders = []
        for project in store.projects where all || folders.contains(where: {
            $0 == Project.encodedClaudePath(project.path) || $0.hasPrefix(project.worktreeTranscriptPrefix)
        }) {
            rescan(project.id)
        }
    }
}
