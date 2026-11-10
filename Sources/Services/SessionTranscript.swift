import Foundation

/// What the sidebar needs from one `<sessionId>.jsonl` transcript. Built up line by line so a growing
/// transcript can be continued from where the last read stopped.
struct TranscriptAccumulator: Sendable {
    var customTitle: String?
    var summary: String?
    var aiTitle: String?
    var firstPrompt: String?
    var gitBranch: String?
    /// How the session was started: `cli`, `claude-desktop`, or `sdk-cli` / `sdk-py` for headless runs.
    var entrypoint: String?
    var sawUser = false
    /// How many `user` lines were decoded looking for a first prompt (capped to keep big files cheap).
    var userLinesDecoded = 0

    /// Title priority: custom title, summary, AI title, first real prompt.
    var title: String {
        for candidate in [customTitle, summary, aiTitle, firstPrompt] {
            if let candidate, !candidate.isEmpty { return candidate }
        }
        return "Untitled session"
    }

    /// Headless runs (`claude -p`, scheduled tasks, SDK scripts) rather than a session someone typed into.
    var isAutomated: Bool { entrypoint?.hasPrefix("sdk-") == true }

    /// A transcript worth listing: it has a prompt or a title the user set.
    var hasContent: Bool { sawUser || customTitle != nil }

    private static let maxUserLinesDecoded = 40
    private static let titleLength = 60

    private static let gitBranchNeedle = Data(#""gitBranch":""#.utf8)
    private static let entrypointNeedle = Data(#""entrypoint":""#.utf8)
    private static let customTitleNeedle = Data(#""type":"custom-title""#.utf8)
    private static let summaryNeedle = Data(#""type":"summary""#.utf8)
    private static let aiTitleNeedle = Data(#""type":"ai-title""#.utf8)
    private static let userNeedle = Data(#""type":"user""#.utf8)
    private static let quote = UInt8(ascii: "\"")

    mutating func consume(_ line: Data) {
        if let r = line.range(of: Self.gitBranchNeedle),
           let end = line[r.upperBound...].firstIndex(of: Self.quote), end > r.upperBound,
           let branch = String(data: line[r.upperBound..<end], encoding: .utf8) {
            gitBranch = branch
        }
        if entrypoint == nil, let r = line.range(of: Self.entrypointNeedle),
           let end = line[r.upperBound...].firstIndex(of: Self.quote), end > r.upperBound {
            entrypoint = String(data: line[r.upperBound..<end], encoding: .utf8)
        }

        let isUser = line.range(of: Self.userNeedle) != nil
        if isUser { sawUser = true }
        let wantsPrompt = isUser && firstPrompt == nil && userLinesDecoded < Self.maxUserLinesDecoded
        guard wantsPrompt
                || line.range(of: Self.customTitleNeedle) != nil
                || line.range(of: Self.summaryNeedle) != nil
                || line.range(of: Self.aiTitleNeedle) != nil
        else { return }

        // Substrings can also match inside tool output, so the decoded top-level `type` decides.
        guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let type = obj["type"] as? String else { return }
        switch type {
        case "custom-title":
            if let t = Self.clean(obj["customTitle"] as? String) { customTitle = t }
        case "summary":
            if let t = Self.clean(obj["summary"] as? String) { summary = t }
        case "ai-title":
            if let t = Self.clean(obj["aiTitle"] as? String) { aiTitle = t }
        case "user" where wantsPrompt:
            userLinesDecoded += 1
            if obj["isMeta"] as? Bool == true { return }
            if let text = Self.promptText(obj["message"]) { firstPrompt = Self.clean(text) }
        default:
            break
        }
    }

    /// First text block of a user message that is a real prompt (not a system reminder or command wrapper).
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

    /// One line, collapsed whitespace, truncated.
    private static func clean(_ text: String?) -> String? {
        guard let text else { return nil }
        let oneLine = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !oneLine.isEmpty else { return nil }
        return oneLine.count > titleLength ? String(oneLine.prefix(titleLength - 1)) + "…" : oneLine
    }
}

enum SessionTranscriptReader {
    private static let chunkSize = 256 * 1024
    private static let newline = UInt8(ascii: "\n")

    /// Streams `url` from `offset`, feeding complete lines to `acc`. Returns the offset just past the last
    /// newline, so a later call can continue an append-only transcript. A trailing line without a newline is
    /// consumed too but not counted in the offset (re-reading it is harmless: fields are first- or last-wins).
    static func read(_ url: URL, from offset: UInt64, into acc: inout TranscriptAccumulator) -> UInt64 {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return offset }
        defer { try? handle.close() }
        do { try handle.seek(toOffset: offset) } catch { return offset }

        var consumed = offset
        var buffer = Data()
        while true {
            guard let chunk = try? handle.read(upToCount: chunkSize), !chunk.isEmpty else { break }
            buffer.append(chunk)
            var start = buffer.startIndex
            while let nl = buffer[start...].firstIndex(of: newline) {
                if nl > start { acc.consume(buffer[start..<nl]) }
                consumed += UInt64(nl - start + 1)
                start = buffer.index(after: nl)
            }
            buffer = Data(buffer[start...])
        }
        if !buffer.isEmpty { acc.consume(buffer) }
        return consumed
    }
}

/// A session found in a transcript folder, before it is tied to a project.
struct ScannedSession: Sendable, Hashable {
    var id: String
    var title: String
    var lastActivity: Date
    var gitBranch: String?
    var isAutomated: Bool
}

/// Scans transcript folders off the main actor. Caches per file and continues growing files from their
/// last read offset, so rescans of a busy session only read the new lines.
actor SessionScanner {
    static let shared = SessionScanner()

    private struct Entry {
        var size: UInt64
        var modified: Date
        var offset: UInt64
        var acc: TranscriptAccumulator
    }

    private var cache: [String: Entry] = [:]

    func scan(directory: URL) -> [ScannedSession] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys,
                                                      options: [.skipsHiddenFiles]) else {
            dropCache(under: directory, keeping: [])
            return []
        }

        var results: [ScannedSession] = []
        var seen: Set<String> = []
        for file in files where file.pathExtension == "jsonl" {
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            let size = UInt64(values.fileSize ?? 0)
            let modified = values.contentModificationDate ?? .distantPast
            let key = file.path
            seen.insert(key)

            var entry = cache[key] ?? Entry(size: 0, modified: .distantPast, offset: 0, acc: TranscriptAccumulator())
            if entry.size != size || entry.modified != modified {
                if size < entry.offset { entry = Entry(size: 0, modified: .distantPast, offset: 0, acc: TranscriptAccumulator()) }
                entry.offset = SessionTranscriptReader.read(file, from: entry.offset, into: &entry.acc)
                entry.size = size
                entry.modified = modified
                cache[key] = entry
            }
            guard entry.acc.hasContent else { continue }
            results.append(ScannedSession(id: file.deletingPathExtension().lastPathComponent,
                                          title: entry.acc.title,
                                          lastActivity: modified,
                                          gitBranch: entry.acc.gitBranch,
                                          isAutomated: entry.acc.isAutomated))
        }
        dropCache(under: directory, keeping: seen)
        return results.sorted { $0.lastActivity > $1.lastActivity }
    }

    private func dropCache(under directory: URL, keeping: Set<String>) {
        let prefix = directory.path + "/"
        for key in cache.keys where key.hasPrefix(prefix) && !keeping.contains(key) {
            cache[key] = nil
        }
    }
}

/// Reads the end of a transcript for the last thing Claude said.
enum TranscriptTail {
    private static let tailSize: UInt64 = 256 * 1024
    private static let assistantNeedle = Data(#""type":"assistant""#.utf8)
    static let replyLength = 240

    /// Text of the last main-thread assistant message within the transcript's last 256 KB.
    static func lastAssistantText(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        do { try handle.seek(toOffset: size > tailSize ? size - tailSize : 0) } catch { return nil }
        guard let data = try? handle.readToEnd() else { return nil }
        for line in data.split(separator: UInt8(ascii: "\n")).reversed() {
            guard line.range(of: assistantNeedle) != nil,
                  let obj = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  obj["type"] as? String == "assistant", obj["isSidechain"] as? Bool != true,
                  let message = obj["message"] as? [String: Any],
                  let items = message["content"] as? [[String: Any]] else { continue }
            let text = items.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                .joined(separator: " ")
            if let reply = clean(text) { return reply }
        }
        return nil
    }

    /// One line without the most common Markdown marks, truncated.
    static func clean(_ text: String) -> String? {
        var s = text
        for mark in ["**", "__", "`"] { s = s.replacingOccurrences(of: mark, with: "") }
        let words = s.split(whereSeparator: { $0.isWhitespace })
            .filter { !$0.allSatisfy { "#>-*".contains($0) } }
        let oneLine = words.joined(separator: " ")
        guard !oneLine.isEmpty else { return nil }
        return oneLine.count > replyLength ? String(oneLine.prefix(replyLength - 1)) + "…" : oneLine
    }
}
