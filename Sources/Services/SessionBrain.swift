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

// MARK: - Reading one transcript

/// The digest of one transcript, built line by line so a growing file can be continued.
struct BrainDigest: Codable, Sendable {
    var customTitle: String?
    var summary: String?
    var aiTitle: String?
    var ask: String?
    var outcome: String?
    var cwd: String?
    var branch: String?
    var entrypoint: String?
    var start: String?
    var end: String?
    var turns = 0
    var files: [String: Int] = [:]
    var commits: [String] = []

    private static let askLength = 160
    private static let titleLength = 80
    private static let outcomeLength = 200
    private static let maxCommits = 5

    private static let quote = UInt8(ascii: "\"")
    private static let typeUser = Data(#""type":"user""#.utf8)
    private static let typeAssistant = Data(#""type":"assistant""#.utf8)
    private static let typeCustomTitle = Data(#""type":"custom-title""#.utf8)
    private static let typeSummary = Data(#""type":"summary""#.utf8)
    private static let typeAiTitle = Data(#""type":"ai-title""#.utf8)
    private static let toolResult = Data(#""tool_result""#.utf8)
    private static let toolUse = Data(#""type":"tool_use""#.utf8)
    private static let textBlock = Data(#""type":"text""#.utf8)
    private static let sidechain = Data(#""isSidechain":true"#.utf8)
    private static let meta = Data(#""isMeta":true"#.utf8)
    private static let timestampNeedle = Data(#""timestamp":""#.utf8)
    private static let cwdNeedle = Data(#""cwd":""#.utf8)
    private static let branchNeedle = Data(#""gitBranch":""#.utf8)
    private static let entrypointNeedle = Data(#""entrypoint":""#.utf8)

    mutating func consume(_ line: Data) {
        if let ts = Self.value(after: Self.timestampNeedle, in: line) {
            if start == nil { start = ts }
            end = ts
        }
        if cwd == nil { cwd = Self.value(after: Self.cwdNeedle, in: line) }
        if let b = Self.value(after: Self.branchNeedle, in: line), !b.isEmpty { branch = b }
        if entrypoint == nil { entrypoint = Self.value(after: Self.entrypointNeedle, in: line) }

        let isUser = line.range(of: Self.typeUser) != nil
        let isAssistant = line.range(of: Self.typeAssistant) != nil
        let isTitle = line.range(of: Self.typeCustomTitle) != nil || line.range(of: Self.typeSummary) != nil
            || line.range(of: Self.typeAiTitle) != nil
        if line.range(of: Self.sidechain) != nil { return }

        // Only decode lines that can matter: real prompts, titles, and Claude's text or tool calls.
        let wantUser = isUser && line.range(of: Self.toolResult) == nil && line.range(of: Self.meta) == nil
        let wantAssistant = isAssistant && (line.range(of: Self.toolUse) != nil || line.range(of: Self.textBlock) != nil)
        guard wantUser || wantAssistant || isTitle,
              let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let type = obj["type"] as? String else { return }

        switch type {
        case "custom-title":
            if let t = Self.clean(obj["customTitle"] as? String, Self.titleLength) { customTitle = t }
        case "summary":
            if let t = Self.clean(obj["summary"] as? String, Self.titleLength) { summary = t }
        case "ai-title":
            if let t = Self.clean(obj["aiTitle"] as? String, Self.titleLength) { aiTitle = t }
        case "user" where wantUser:
            guard let text = Self.promptText(obj["message"]) else { return }
            turns += 1
            if ask == nil { ask = Self.clean(text, Self.askLength) }
        case "assistant" where wantAssistant:
            guard let items = (obj["message"] as? [String: Any])?["content"] as? [[String: Any]] else { return }
            for item in items {
                switch item["type"] as? String {
                case "text":
                    if let t = item["text"] as? String, let c = TranscriptTail.clean(t), c.count > 3 {
                        outcome = c.count > Self.outcomeLength ? String(c.prefix(Self.outcomeLength - 1)) + "…" : c
                    }
                case "tool_use":
                    let input = item["input"] as? [String: Any] ?? [:]
                    switch item["name"] as? String {
                    case "Edit", "Write", "MultiEdit", "NotebookEdit":
                        if let p = (input["file_path"] ?? input["notebook_path"]) as? String {
                            files[(p as NSString).lastPathComponent, default: 0] += 1
                        }
                    case "Bash":
                        if let cmd = input["command"] as? String, let msg = Self.commitMessage(cmd),
                           commits.count < Self.maxCommits, !commits.contains(msg) {
                            commits.append(msg)
                        }
                    default: break
                    }
                default: break
                }
            }
        default:
            break
        }
    }

    func record(id: String, account: String, fallbackFolder: String, modified: Date) -> BrainRecord {
        let (name, path) = cwd.map { Self.project(for: $0) } ?? (fallbackFolder, nil)
        return BrainRecord(
            id: id, account: account, project: name,
            path: path,
            title: customTitle ?? summary ?? aiTitle,
            ask: ask, outcome: outcome, branch: branch,
            start: start.flatMap(Self.parseDate), end: end.flatMap(Self.parseDate) ?? modified,
            turns: turns,
            files: files.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(6).map(\.key),
            commits: commits,
            automated: entrypoint?.hasPrefix("sdk-") == true)
    }

    /// Streams `url` from `offset`. Returns the offset just past the last complete line.
    static func read(_ url: URL, from offset: UInt64, into digest: inout BrainDigest) -> UInt64 {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return offset }
        defer { try? handle.close() }
        do { try handle.seek(toOffset: offset) } catch { return offset }
        var consumed = offset
        var buffer = Data()
        let newline = UInt8(ascii: "\n")
        while true {
            guard let chunk = try? handle.read(upToCount: 512 * 1024), !chunk.isEmpty else { break }
            buffer.append(chunk)
            var start = buffer.startIndex
            while let nl = buffer[start...].firstIndex(of: newline) {
                if nl > start { digest.consume(buffer[start..<nl]) }
                consumed += UInt64(nl - start + 1)
                start = buffer.index(after: nl)
            }
            buffer = Data(buffer[start...])
        }
        // A trailing partial line is left for the next read.
        return consumed
    }

    // MARK: Helpers

    private static func value(after needle: Data, in line: Data) -> String? {
        guard let r = line.range(of: needle),
              let end = line[r.upperBound...].firstIndex(of: quote) else { return nil }
        return String(data: line[r.upperBound..<end], encoding: .utf8)
    }

    /// Project name and folder for a session's working directory.
    /// - `<project>/.claude/worktrees/<name>/…` counts as `<project>`.
    /// - Claude Code scratchpads (`/private/tmp/claude-…/…/scratchpad`) are one `scratch` project.
    /// - Other temp folders drop a trailing id: `…/T/jasper-stream-<UUID>` is `jasper-stream`.
    static func project(for cwd: String) -> (name: String, path: String?) {
        var root = cwd
        if let r = root.range(of: "/.claude/worktrees/") { root = String(root[..<r.lowerBound]) }
        if root.hasSuffix("/scratchpad"), root.contains("/tmp/claude-") { return ("scratch", nil) }
        let isTemp = ["/private/var/folders/", "/var/folders/", "/private/tmp/", "/tmp/"].contains { root.hasPrefix($0) }
        let last = (root as NSString).lastPathComponent
        if isTemp {
            let trimmed = last.replacingOccurrences(of: #"[-_.]?[0-9A-Fa-f]{8}(-?[0-9A-Fa-f]{4}){3}-?[0-9A-Fa-f]{12}$"#,
                                                    with: "", options: .regularExpression)
            return (trimmed.isEmpty ? "temp" : trimmed, nil)
        }
        return (last.isEmpty ? root : last, tildePath(root))
    }

    static func tildePath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }

    private static func promptText(_ message: Any?) -> String? {
        guard let message = message as? [String: Any] else { return nil }
        var texts: [String] = []
        if let s = message["content"] as? String {
            texts = [s]
        } else if let items = message["content"] as? [[String: Any]] {
            texts = items.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
        }
        return texts.lazy
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty && !$0.hasPrefix("<") && !$0.hasPrefix("[Request interrupted") }
    }

    private static func clean(_ text: String?, _ length: Int) -> String? {
        guard let text else { return nil }
        let oneLine = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !oneLine.isEmpty else { return nil }
        return oneLine.count > length ? String(oneLine.prefix(length - 1)) + "…" : oneLine
    }

    /// The header line of a `git commit` message, from `-m "…"` or a heredoc.
    static func commitMessage(_ command: String) -> String? {
        guard let commit = command.range(of: "git commit") else { return nil }
        let rest = command[commit.upperBound...]
        if let heredoc = rest.range(of: "<<") {
            let lines = rest[heredoc.upperBound...].split(separator: "\n", omittingEmptySubsequences: false)
            if let line = lines.dropFirst().first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                return clean(String(line), 100)
            }
        }
        guard let m = rest.range(of: "-m ") else { return nil }
        var body = rest[m.upperBound...].drop { $0 == " " }
        guard let q = body.first, q == "\"" || q == "'" else { return nil }
        body = body.dropFirst()
        let msg = body.prefix { $0 != q && $0 != "\n" }
        return clean(String(msg), 100)
    }

    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let iso = ISO8601DateFormatter()

    static func parseDate(_ s: String) -> Date? { isoFractional.date(from: s) ?? iso.date(from: s) }
}

// MARK: - Writing

enum BrainWriter {
    static func write(_ records: [BrainRecord], accounts: [String], to folder: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.withoutEscapingSlashes]
        if let json = try? encoder.encode(["version": 1, "generated": Int(Date().timeIntervalSince1970)] as [String: Int]),
           let body = try? encoder.encode(records),
           let gz = Gzip.compress(Data("{\"meta\":".utf8) + json + Data(",\"sessions\":".utf8) + body + Data("}".utf8)) {
            try? gz.write(to: folder.appendingPathComponent("index.json.gz"), options: .atomic)
        }

        // One file per project in each account; same-named projects in different folders get the parent added.
        var written: Set<String> = []
        var overview: [(account: String, file: String, project: String, path: String?, count: Int, last: Date?)] = []
        let byAccount = Dictionary(grouping: records, by: \.account)
        for account in accounts {
            let dir = folder.appendingPathComponent(account, isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let groups = Dictionary(grouping: byAccount[account] ?? [], by: { $0.path ?? $0.project })
            let nameCounts = Dictionary(grouping: groups.values.compactMap(\.first), by: \.project).mapValues(\.count)
            for (_, sessions) in groups {
                guard let first = sessions.first else { continue }
                var name = first.project
                if nameCounts[name, default: 0] > 1, let path = first.path {
                    name = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent + "-" + name
                }
                let file = BrainBuilder.slug(name) + ".md"
                let url = dir.appendingPathComponent(file)
                written.insert(url.path)
                let text = markdown(project: first.project, path: first.path, account: account, sessions: sessions)
                writeIfChanged(text, to: url)
                overview.append((account, file, first.project, first.path, sessions.count, sessions.first?.end))
            }
            // Projects that no longer have sessions.
            for old in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            where old.pathExtension == "md" && !written.contains(old.path) {
                try? fm.removeItem(at: old)
            }
        }
        writeIfChanged(readme(overview, total: records.count), to: folder.appendingPathComponent("README.md"))
    }

    private static func markdown(project: String, path: String?, account: String, sessions: [BrainRecord]) -> String {
        var out = "# \(project)\n\n"
        out += [path.map { "`\($0)`" }, account, "\(sessions.count) sessions"].compactMap { $0 }.joined(separator: " · ")
        out += "\n"
        var day = ""
        for s in sessions {
            let d = s.end.map(dayFormatter.string) ?? "Unknown Date"
            if d != day { day = d; out += "\n## \(d)\n\n" }
            var head = "- **\(s.title ?? s.ask.map { String($0.prefix(60)) } ?? "Untitled")**"
            var facts: [String] = []
            if let a = s.start, let b = s.end { facts.append("\(timeFormatter.string(from: a))–\(timeFormatter.string(from: b))") }
            facts.append(s.turns == 1 ? "1 turn" : "\(s.turns) turns")
            if let b = s.branch, b != "main", b != "master", b != "HEAD" { facts.append("`\(b)`") }
            if s.automated { facts.append("automated") }
            head += " · " + facts.joined(separator: " · ") + " · `\(s.id.prefix(8))`\n"
            out += head
            if let ask = s.ask, ask != s.title { out += "  - Ask: \(ask)\n" }
            if !s.files.isEmpty { out += "  - Files: \(s.files.joined(separator: ", "))\n" }
            if !s.commits.isEmpty { out += "  - Commits: \(s.commits.joined(separator: " · "))\n" }
            if let o = s.outcome { out += "  - Last: \(o)\n" }
        }
        return out
    }

    private static func readme(_ rows: [(account: String, file: String, project: String, path: String?, count: Int, last: Date?)],
                               total: Int) -> String {
        var out = "# Session Brain\n\n\(total) sessions across \(Set(rows.map(\.account)).count) accounts. "
        out += "Updated by Agent Tiles from local Claude Code transcripts. `index.json.gz` holds every record.\n"
        for account in Set(rows.map(\.account)).sorted() {
            let list = rows.filter { $0.account == account }.sorted { ($0.last ?? .distantPast) > ($1.last ?? .distantPast) }
            out += "\n## \(account)\n\n| Project | Sessions | Last Active |\n|---|---|---|\n"
            for r in list {
                out += "| [\(r.project)](\(account)/\(r.file)) | \(r.count) | \(r.last.map(dayFormatter.string) ?? "") |\n"
            }
        }
        return out
    }

    private static func writeIfChanged(_ text: String, to url: URL) {
        let data = Data(text.utf8)
        if (try? Data(contentsOf: url)) == data { return }
        try? data.write(to: url, options: .atomic)
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd EEE"
        return f
    }()
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
}

/// Minimal gzip (RFC 1952) around Foundation's raw deflate, so `gunzip` and any language can read the index.
enum Gzip {
    static func compress(_ data: Data) -> Data? {
        guard let deflated = try? (data as NSData).compressed(using: .zlib) as Data else { return nil }
        var out = Data([0x1f, 0x8b, 0x08, 0x00, 0, 0, 0, 0, 0x00, 0x03])
        out.append(deflated)
        var crc = crc32(data).littleEndian
        var size = UInt32(truncatingIfNeeded: data.count).littleEndian
        withUnsafeBytes(of: &crc) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &size) { out.append(contentsOf: $0) }
        return out
    }

    private static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for byte in data { c = table[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }
}
