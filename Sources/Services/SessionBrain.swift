import Foundation

/// A tiny local digest of every Claude session in every account folder: title, first ask, folder, branch,
/// time span, turns, files edited, commits and Claude's last words. Built from the transcripts with no AI.
///
/// Written to `<support folder>/brain/`:
/// - `index.json.gz`: every record (gzip JSON), for tools and the controller.
/// - `README.md`: accounts and projects with session counts.
/// - `<account>/<project>.md`: one readable digest per project, newest first.
///
/// Everything stays on this Mac. Transcripts are read incrementally: a per-file offset and partial digest are
/// kept in `brain-cache.json`, so a refresh only reads lines added since the last one.
enum SessionBrain {
    @MainActor private static var controller: SessionBrainController?

    /// Records from the last refresh, newest first. Read by the `search_sessions` MCP tool.
    @MainActor static private(set) var records: [BrainRecord] = []
    @MainActor static private(set) var lastUpdated: Date?

    static var folder: URL { AppPaths.supportDirectory.appendingPathComponent("brain", isDirectory: true) }

    private static let enabledKey = "brain.enabled"
    @MainActor static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: enabledKey)
            if newValue { controller?.refreshSoon() }
        }
    }

    @MainActor static func install(on store: AppStore) {
        let c = SessionBrainController(store: store)
        controller = c
        c.start()
    }

    @MainActor static func refreshNow() { controller?.refreshSoon(after: 0) }

    @MainActor fileprivate static func publish(_ records: [BrainRecord]) {
        self.records = records
        lastUpdated = .now
        NotificationCenter.default.post(name: .agentTilesBrainUpdated, object: nil)
    }
}

extension Notification.Name {
    static let agentTilesBrainUpdated = Notification.Name("agentTilesBrainUpdated")
}

/// One session, as small as it gets.
struct BrainRecord: Codable, Hashable, Sendable {
    var id: String
    var account: String
    var project: String
    var path: String?
    var title: String?
    var ask: String?
    var outcome: String?
    var branch: String?
    var start: Date?
    var end: Date?
    var turns: Int
    var files: [String]
    var commits: [String]
    var automated: Bool
}

/// Refreshes the brain at launch and every few minutes while it's on.
@MainActor
final class SessionBrainController {
    private let store: AppStore
    private var timer: Timer?
    private var pending: Task<Void, Never>?
    private var running = false

    init(store: AppStore) { self.store = store }

    func start() {
        refreshSoon(after: 8)
        timer = Timer.scheduledTimer(withTimeInterval: 5 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSoon(after: 0) }
        }
    }

    func refreshSoon(after seconds: Double = 1) {
        pending?.cancel()
        pending = Task { [weak self] in
            if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) }
            guard !Task.isCancelled else { return }
            await self?.refresh()
        }
    }

    private func refresh() async {
        guard SessionBrain.isEnabled, !running else { return }
        running = true
        defer { running = false }
        let accounts = accountNames()
        let records = await BrainBuilder.shared.refresh(accounts: accounts, into: SessionBrain.folder)
        SessionBrain.publish(records)
    }

    /// Every Claude account folder, named after the profile that uses it (else after the folder).
    private func accountNames() -> [(name: String, dir: URL)] {
        var byPath: [String: String] = [:]
        for p in store.profiles {
            let path = store.claudeDirectory(forProfile: p.id).standardizedFileURL.path
            if byPath[path] == nil { byPath[path] = p.name }
        }
        var used: Set<String> = []
        return ClaudeAccounts.candidates().map { dir in
            let path = dir.standardizedFileURL.path
            var name = byPath[path] ?? {
                let folder = dir.lastPathComponent
                return folder == ".claude" ? "default" : String(folder.dropFirst(".claude-".count))
            }()
            name = BrainBuilder.slug(name)
            while used.contains(name) { name += "-2" }
            used.insert(name)
            return (name, dir)
        }
    }
}

// MARK: - Building

actor BrainBuilder {
    static let shared = BrainBuilder()

    private struct CacheEntry: Codable {
        var size: UInt64
        var modified: Date
        var offset: UInt64
        var digest: BrainDigest
    }

    private var cache: [String: CacheEntry]?
    private var cacheURL: URL { AppPaths.supportDirectory.appendingPathComponent("brain-cache.json") }

    func refresh(accounts: [(name: String, dir: URL)], into folder: URL) -> [BrainRecord] {
        let firstRun = self.cache == nil
        var cache = self.cache ?? loadCache()
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        var records: [BrainRecord] = []
        var seen: Set<String> = []
        var changed = false

        for account in accounts {
            let projects = account.dir.appendingPathComponent("projects", isDirectory: true)
            let folders = (try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil,
                                                       options: [.skipsHiddenFiles])) ?? []
            for projectFolder in folders {
                let files = (try? fm.contentsOfDirectory(at: projectFolder, includingPropertiesForKeys: keys,
                                                         options: [.skipsHiddenFiles])) ?? []
                for file in files where file.pathExtension == "jsonl" {
                    guard let v = try? file.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
                    let size = UInt64(v.fileSize ?? 0)
                    let modified = v.contentModificationDate ?? .distantPast
                    let key = file.path
                    seen.insert(key)

                    var entry = cache[key] ?? CacheEntry(size: 0, modified: .distantPast, offset: 0, digest: BrainDigest())
                    if entry.size != size || entry.modified != modified {
                        if size < entry.offset {
                            entry = CacheEntry(size: 0, modified: .distantPast, offset: 0, digest: BrainDigest())
                        }
                        entry.offset = BrainDigest.read(file, from: entry.offset, into: &entry.digest)
                        entry.size = size
                        entry.modified = modified
                        cache[key] = entry
                        changed = true
                    }
                    guard entry.digest.turns > 0 else { continue }
                    records.append(entry.digest.record(id: file.deletingPathExtension().lastPathComponent,
                                                       account: account.name, fallbackFolder: projectFolder.lastPathComponent,
                                                       modified: modified))
                }
            }
        }

        let before = cache.count
        cache = cache.filter { seen.contains($0.key) }
        if cache.count != before { changed = true }
        self.cache = cache
        if changed { saveCache(cache) }

        records.sort { ($0.end ?? .distantPast) > ($1.end ?? .distantPast) }
        // Always once per launch, so changes to the layout or naming reach files built by an older version.
        if changed || firstRun {
            BrainWriter.write(records, accounts: accounts.map(\.name), to: folder)
        }
        return records
    }

    private func loadCache() -> [String: CacheEntry] {
        guard let data = try? Data(contentsOf: cacheURL) else { return [:] }
        return (try? Self.decoder.decode([String: CacheEntry].self, from: data)) ?? [:]
    }

    private func saveCache(_ cache: [String: CacheEntry]) {
        guard let data = try? Self.encoder.encode(cache) else { return }
        try? data.write(to: cacheURL, options: .atomic)
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    /// Lowercase letters, digits and dashes.
    nonisolated static func slug(_ s: String) -> String {
        let mapped = s.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
        let collapsed = String(mapped).split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-")
        return collapsed.isEmpty ? "untitled" : collapsed
    }
}
