import Foundation

/// Turns Claude transcript lines (`<sessionId>.jsonl`) into the conversation the iPhone app shows: prompts,
/// reply text and one-line tool calls. Thinking, tool output, system reminders and subagent lines are left out.
enum RemoteTranscript {
    private static let maxText = 8000
    private static let maxToolText = 240

    static func entries(from line: Data) -> [RemoteEntry] {
        guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let type = obj["type"] as? String, type == "user" || type == "assistant",
              obj["isSidechain"] as? Bool != true,
              let message = obj["message"] as? [String: Any] else { return [] }
        let uuid = obj["uuid"] as? String ?? UUID().uuidString
        let date = (obj["timestamp"] as? String).flatMap { try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse($0) }

        var blocks: [[String: Any]] = []
        if let text = message["content"] as? String {
            blocks = [["type": "text", "text": text]]
        } else if let items = message["content"] as? [[String: Any]] {
            blocks = items
        }

        var out: [RemoteEntry] = []
        for (i, block) in blocks.enumerated() {
            let id = "\(uuid)-\(i)"
            switch (type, block["type"] as? String) {
            case ("user", "text"):
                guard obj["isMeta"] as? Bool != true, let text = block["text"] as? String,
                      let entry = userEntry(text, id: id, date: date) else { continue }
                out.append(entry)
            case ("assistant", "text"):
                guard let text = (block["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !text.isEmpty else { continue }
                out.append(RemoteEntry(id: id, kind: .assistant, text: clip(text, maxText), date: date))
            case ("assistant", "tool_use"):
                let name = block["name"] as? String ?? "Tool"
                let input = block["input"] as? [String: Any] ?? [:]
                out.append(RemoteEntry(id: id, kind: .tool, text: toolSummary(input), tool: name, date: date))
            default:
                continue
            }
        }
        return out
    }

    private static func userEntry(_ raw: String, id: String, date: Date?) -> RemoteEntry? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("[Request interrupted") {
            return RemoteEntry(id: id, kind: .note, text: "Interrupted", date: date)
        }
        if text.hasPrefix("<") {
            // Slash commands are wrapped in tags; other tagged text (system reminders, command output) is hidden.
            guard let name = tag("command-name", in: text), !name.isEmpty else { return nil }
            let args = tag("command-args", in: text) ?? ""
            return RemoteEntry(id: id, kind: .user, text: args.isEmpty ? String(name) : "\(name) \(args)", date: date)
        }
        return RemoteEntry(id: id, kind: .user, text: clip(text, maxText), date: date)
    }

    /// The trimmed text between `<name>` and `</name>`.
    private static func tag(_ name: String, in text: String) -> String? {
        guard let open = text.range(of: "<\(name)>"),
              let close = text.range(of: "</\(name)>", range: open.upperBound..<text.endIndex) else { return nil }
        return text[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The most telling input field: the command, path, pattern, URL or description.
    private static func toolSummary(_ input: [String: Any]) -> String {
        for key in ["command", "file_path", "path", "pattern", "url", "query", "description", "prompt", "skill"] {
            if let value = input[key] as? String, !value.isEmpty {
                let oneLine = value.split(whereSeparator: \.isNewline).first.map(String.init) ?? value
                return clip(oneLine, maxToolText)
            }
        }
        return ""
    }

    private static func clip(_ text: String, _ limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit - 1)) + "…" : text
    }
}

/// Follows one growing transcript file: each `read()` returns the complete lines added since the last one.
struct RemoteTranscriptFollower {
    let url: URL
    let sessionID: String
    private(set) var offset: UInt64 = 0
    /// Only the last part of a long transcript is read the first time.
    private static let firstReadLimit: UInt64 = 6 * 1024 * 1024

    init(url: URL, sessionID: String) {
        self.url = url
        self.sessionID = sessionID
    }

    /// New complete lines, or nil when the file shrank or vanished (start over).
    mutating func read() -> [Data]? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        if size < offset { return nil }
        if size == offset { return [] }
        var start = offset
        var skipFirstLine = false
        if offset == 0, size > Self.firstReadLimit {
            start = size - Self.firstReadLimit
            skipFirstLine = true
        }
        guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.readToEnd() else { return [] }
        guard let lastNewline = data.lastIndex(of: 0x0A) else { return [] }
        offset = start + UInt64(lastNewline - data.startIndex + 1)
        var lines = data[data.startIndex..<lastNewline].split(separator: 0x0A, omittingEmptySubsequences: true)
        if skipFirstLine, !lines.isEmpty { lines.removeFirst() }
        return lines.map { Data($0) }
    }
}
