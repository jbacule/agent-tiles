import Foundation

/// Adds up the last 7 days of token use from one Claude account's session logs
/// (`<account>/projects/**/*.jsonl`), the same records `/stats` counts. Only this Mac's sessions are in them.
///
/// The logs are large (a busy week is over a gigabyte) but only ever appended to, so each file is read once
/// and later scans read just the bytes added since. Runs off the main thread.
actor LocalUsageScanner {
    static let shared = LocalUsageScanner()
    static let dayCount = 7

    private struct Entry {
        var day: Date
        var model: String
        var session: String
        var input = 0, output = 0, cacheRead = 0, cacheWrite = 0
        var tokens: Int { input + output + cacheRead + cacheWrite }
    }

    /// What has been read from one log: where reading stopped, and its requests by message ID (the CLI writes
    /// one line per content block, each repeating the message's usage).
    private struct FileState {
        var offset: UInt64 = 0
        var entries: [String: Entry] = [:]
    }

    private var files: [String: FileState] = [:]
    private let timestamp: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    func scan(accountDirectory: URL, now: Date = .now) -> LocalUsage {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -(Self.dayCount - 1), to: today) ?? today
        let root = accountDirectory.appendingPathComponent("projects", isDirectory: true)
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]

        var merged: [String: Entry] = [:]
        var seen: Set<String> = []
        let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                    options: [.skipsHiddenFiles])
        while let url = walker?.nextObject() as? URL {
            guard url.pathExtension == "jsonl",
                  let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  let modified = values.contentModificationDate, modified >= start else { continue }
            let path = url.path
            seen.insert(path)
            var state = files[path] ?? FileState()
            let size = UInt64(values.fileSize ?? 0)
            if size < state.offset { state = FileState() }   // Rewritten rather than appended to.
            if size > state.offset { read(url, into: &state) }
            state.entries = state.entries.filter { $0.value.day >= start }
            files[path] = state
            merged.merge(state.entries) { first, _ in first }
        }
        // Forget logs of this account that are gone or too old, but keep other accounts' progress: dropping
        // it made every scan of one account re-read every other account's logs from the start.
        let prefix = root.path + "/"
        files = files.filter { !$0.key.hasPrefix(prefix) || seen.contains($0.key) }

        var usage = LocalUsage(days: (0..<Self.dayCount).compactMap { offset in
            calendar.date(byAdding: .day, value: offset, to: start).map { LocalUsage.Day(date: $0, tokens: 0) }
        })
        var byModel: [String: Int] = [:]
        var sessions: Set<String> = []
        for entry in merged.values {
            usage.input += entry.input
            usage.output += entry.output
            usage.cacheRead += entry.cacheRead
            usage.cacheWrite += entry.cacheWrite
            byModel[entry.model, default: 0] += entry.tokens
            sessions.insert(entry.session)
            usage.bySession[entry.session, default: 0] += entry.tokens
            if let i = usage.days.firstIndex(where: { $0.date == entry.day }) { usage.days[i].tokens += entry.tokens }
        }
        usage.sessions = sessions.count
        usage.models = byModel.map { LocalUsage.Model(name: Self.displayName($0.key), tokens: $0.value) }
            .sorted { $0.tokens > $1.tokens }
        return usage
    }

    /// Reads whole lines added since `state.offset`, 1 MB at a time, so a first scan of a week of logs never
    /// holds a whole log in memory; a half-written last line waits for the next scan.
    private func read(_ url: URL, into state: inout FileState) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: state.offset)) != nil else { return }
        var buffer = Data()
        while true {
            let more: Bool = autoreleasepool {
                guard let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty else { return false }
                buffer.append(chunk)
                // Look for the newline in the new chunk only: a multi-megabyte line (a pasted image) would
                // otherwise be searched again for every chunk it spans.
                guard let lastNewline = buffer[(buffer.endIndex - chunk.count)...].lastIndex(of: 0x0A)
                else { return true }
                let complete = buffer[buffer.startIndex...lastNewline]
                state.offset += UInt64(complete.count)
                for line in complete.split(separator: 0x0A) { consume(line, into: &state) }
                buffer = Data(buffer[buffer.index(after: lastNewline)...])
                return true
            }
            if !more { break }
        }
    }

    private static let usageMarker = Data(#""usage""#.utf8)

    private func consume(_ line: Data, into state: inout FileState) {
        guard line.range(of: Self.usageMarker) != nil,
              let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              json["type"] as? String == "assistant",
              let message = json["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any],
              let model = message["model"] as? String, !model.hasPrefix("<"),
              let id = (message["id"] as? String) ?? (json["requestId"] as? String),
              let time = (json["timestamp"] as? String).flatMap(timestamp.date(from:)) else { return }
        func count(_ key: String) -> Int { (usage[key] as? NSNumber)?.intValue ?? 0 }
        state.entries[id] = Entry(day: Calendar.current.startOfDay(for: time), model: model,
                                  session: json["sessionId"] as? String ?? "",
                                  input: count("input_tokens"), output: count("output_tokens"),
                                  cacheRead: count("cache_read_input_tokens"),
                                  cacheWrite: count("cache_creation_input_tokens"))
    }

    /// "claude-opus-5-5" → "Opus 5.5", "claude-haiku-4-5-20251001" → "Haiku 4.5".
    static func displayName(_ model: String) -> String {
        let base = model.split(separator: "[").first.map(String.init) ?? model
        let parts = base.split(separator: "-").map(String.init).filter { $0 != "claude" }
        let words = parts.filter { Int($0) == nil }.map(\.capitalized)
        let version = parts.filter { Int($0) != nil && $0.count < 8 }   // Drop date stamps.
        let name = (words + [version.joined(separator: ".")]).filter { !$0.isEmpty }.joined(separator: " ")
        return name.isEmpty ? model : name
    }
}
