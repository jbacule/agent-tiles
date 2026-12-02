import Foundation

/// Turns Claude transcript lines (`<sessionId>.jsonl`) into the conversation the iPhone app shows, with what the
/// terminal shows too: prompts, replies, tool calls with their output (a preview), edits as diffs, to-do lists, and
/// the model and context size. System reminders and subagent lines are left out. Keeps which tool call each result
/// belongs to, so one parser follows one transcript.
struct RemoteTranscript {
    private static let maxText = 8000
    private static let maxToolText = 240
    private static let maxResultLines = 40
    private static let maxResultText = 4000
    private static let maxDiffLines = 80

    /// Tool-use id → (entry id, tool name), for attaching results.
    private var tools: [String: (entry: String, name: String)] = [:]
    /// A subagent's own transcript is all sidechain lines; the main one skips them.
    var includeSidechain = false

    /// The entry of the tool call `useID`, e.g. the `Agent` call a subagent belongs to.
    func toolEntryID(_ useID: String) -> String? { tools[useID]?.entry }

    /// Skills the session can run as slash commands (name, description), from its latest `skill_listing`.
    private(set) var skills: [(name: String, detail: String)] = []
    /// Messages waiting in Claude Code's queue: entry id and text, oldest first.
    private var pending: [(id: String, text: String)] = []
    private var pendingCount = 0

    mutating func entries(from line: Data) -> [RemoteEntry] {
        guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let type = obj["type"] as? String else { return [] }
        switch type {
        case "user", "assistant": return messageEntries(obj, type: type)
        case "attachment": return attachmentEntries(obj)
        case "queue-operation": return queueEntries(obj)
        case "system": return systemEntries(obj)
        default: return []
        }
    }

    // MARK: Queue, turns and skills

    private static func date(_ obj: [String: Any]) -> Date? {
        (obj["timestamp"] as? String).flatMap { try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse($0) }
    }

    /// A message you typed while Claude worked, once Claude read it; and the session's skills.
    private mutating func attachmentEntries(_ obj: [String: Any]) -> [RemoteEntry] {
        guard includeSidechain || obj["isSidechain"] as? Bool != true,
              let attachment = obj["attachment"] as? [String: Any] else { return [] }
        switch attachment["type"] as? String {
        case "queued_command":
            guard (attachment["origin"] as? [String: Any])?["kind"] as? String == "human",
                  let prompt = attachment["prompt"] as? String,
                  var entry = Self.userEntry(prompt, id: obj["uuid"] as? String ?? UUID().uuidString, date: Self.date(obj))
            else { return [] }
            entry.queued = true
            return dropPending(prompt) + [entry]
        case "skill_listing":
            if let content = attachment["content"] as? String { skills = Self.parseSkills(content) }
            return []
        default:
            return []
        }
    }

    /// Claude Code's queue: a message typed while Claude works waits there until Claude reads it.
    private mutating func queueEntries(_ obj: [String: Any]) -> [RemoteEntry] {
        guard !includeSidechain else { return [] }
        let text = (obj["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        switch obj["operation"] as? String {
        case "enqueue":
            // Only your messages: subagent reports and task notifications arrive tagged.
            guard let text, !text.isEmpty, !text.hasPrefix("<") else { return [] }
            pendingCount += 1
            let id = "pending-\(pendingCount)"
            pending.append((id, text))
            var entry = RemoteEntry(id: id, kind: .user, text: Self.clip(text, Self.maxText), date: Self.date(obj))
            entry.queued = true
            entry.pending = true
            return [entry]
        case "remove", "dequeue":
            if let text { return dropPending(text) }
            guard !pending.isEmpty else { return [] }
            return [Self.hidden(pending.removeFirst().id)]
        default:
            return []
        }
    }

    private mutating func dropPending(_ raw: String) -> [RemoteEntry] {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let i = pending.firstIndex(where: { $0.text == text }) else { return [] }
        return [Self.hidden(pending.remove(at: i).id)]
    }

    /// Replaces a pending entry: shown nowhere.
    private static func hidden(_ id: String) -> RemoteEntry {
        RemoteEntry(id: id, kind: .note, text: "")
    }

    /// "Worked for 2m 4s" at the end of each turn (the terminal's "Cooked for 2m 4s · done 9:30 AM"); the
    /// entry's date is when it ended.
    private func systemEntries(_ obj: [String: Any]) -> [RemoteEntry] {
        guard !includeSidechain, obj["subtype"] as? String == "turn_duration",
              let ms = (obj["durationMs"] as? NSNumber)?.doubleValue else { return [] }
        return [RemoteEntry(id: obj["uuid"] as? String ?? UUID().uuidString, kind: .note,
                            text: "Worked for " + Self.duration(ms / 1000), tool: "turn", date: Self.date(obj))]
    }

    /// "8s", "2m 4s", "1h 4m".
    static func duration(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return s % 60 == 0 ? "\(s / 60)m" : "\(s / 60)m \(s % 60)s" }
        return "\(s / 3600)h \(s % 3600 / 60)m"
    }

    /// `- name: description` lines (descriptions can run on); a name may be `plugin:skill`.
    private static func parseSkills(_ content: String) -> [(name: String, detail: String)] {
        content.split(separator: "\n").compactMap { line in
            guard line.hasPrefix("- "), let colon = line.firstIndex(of: ":") else { return nil }
            let name = line[line.index(line.startIndex, offsetBy: 2)..<colon].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !name.contains(" ") else { return nil }
            var detail = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if let end = detail.range(of: ". ") { detail = String(detail[..<end.lowerBound]) + "." }
            return (name, clip(detail, 140))
        }
    }

    // MARK: Messages

    private mutating func messageEntries(_ obj: [String: Any], type: String) -> [RemoteEntry] {
        guard
              includeSidechain || obj["isSidechain"] as? Bool != true,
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
        var userImages: [Data] = []
        for (i, block) in blocks.enumerated() {
            let id = "\(uuid)-\(i)"
            switch (type, block["type"] as? String) {
            case ("user", "text"):
                guard obj["isMeta"] as? Bool != true, let text = block["text"] as? String,
                      let entry = Self.userEntry(text, id: id, date: date) else { continue }
                // A queued message Claude takes at the end of a turn arrives as a plain prompt.
                out += dropPending(text)
                out.append(entry)
            case ("user", "image"):
                if let data = Self.imageData(block) { userImages.append(data) }
            case ("user", "tool_result"):
                if let entry = result(block, id: id, date: date) { out.append(entry) }
            case ("assistant", "text"):
                guard let text = (block["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !text.isEmpty else { continue }
                var entry = RemoteEntry(id: id, kind: .assistant, text: Self.clip(text, Self.maxText), date: date)
                // Raw file data here; `RemoteServer` scales pictures down before sending.
                let files = RemoteImages.paths(in: text).compactMap { FileManager.default.contents(atPath: $0) }
                if !files.isEmpty { entry.images = files }
                out.append(entry)
            case ("assistant", "tool_use"):
                let name = block["name"] as? String ?? "Tool"
                let input = block["input"] as? [String: Any] ?? [:]
                if let useID = block["id"] as? String { tools[useID] = (id, name) }
                // A subagent answers Claude through SubagentHandback: its message is the subagent's reply.
                if name == "SubagentHandback" {
                    if let message = (input["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !message.isEmpty {
                        out.append(RemoteEntry(id: id, kind: .assistant, text: Self.clip(message, Self.maxText), date: date))
                    }
                    continue
                }
                var entry = RemoteEntry(id: id, kind: .tool, text: Self.toolSummary(input), tool: name, date: date)
                (entry.detail, entry.detailKind) = Self.toolDetail(name, input)
                out.append(entry)
            default:
                continue
            }
        }
        if !userImages.isEmpty {
            if let i = out.firstIndex(where: { $0.kind == .user }) {
                out[i].images = userImages
            } else {
                out.insert(RemoteEntry(id: "\(uuid)-images", kind: .user, text: "", date: date, images: userImages), at: 0)
            }
        }
        if type == "assistant", !out.isEmpty {
            out[0].model = (message["model"] as? String).flatMap(Self.modelName)
            if let usage = message["usage"] as? [String: Any] {
                let keys = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"]
                out[0].contextTokens = keys.reduce(0) { $0 + ((usage[$1] as? NSNumber)?.intValue ?? 0) }
            }
        }
        return out
    }

    // MARK: Results

    private func result(_ block: [String: Any], id: String, date: Date?) -> RemoteEntry? {
        guard let useID = block["tool_use_id"] as? String, let tool = tools[useID] else { return nil }
        let isError = block["is_error"] as? Bool ?? false
        var text = ""
        var images: [Data] = []
        if let s = block["content"] as? String {
            text = s
        } else if let items = block["content"] as? [[String: Any]] {
            text = items.compactMap { item in
                if item["type"] as? String == "image" {
                    if let data = Self.imageData(item) { images.append(data) }
                    return nil
                }
                return item["text"] as? String
            }.joined(separator: "\n")
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !images.isEmpty {
            // A screenshot or an image Claude read: the picture is the output.
            return RemoteEntry(id: id, kind: .result, text: text.isEmpty ? "" : Self.preview(text), date: date,
                               parentID: tool.entry, isError: isError, images: images)
        }
        if !isError {
            switch tool.name {
            case "Read":
                let lines = text.split(separator: "\n", omittingEmptySubsequences: false).count
                text = "Read \(lines) line\(lines == 1 ? "" : "s")"
            case "Edit", "MultiEdit", "Write", "NotebookEdit", "TodoWrite", "SubagentHandback":
                return nil   // the diff or list on the call says it
            default:
                break
            }
        }
        return RemoteEntry(id: id, kind: .result, text: Self.preview(text), date: date, parentID: tool.entry,
                           isError: isError)
    }

    /// The bytes of an image block (`{"type":"image","source":{"type":"base64","data":…}}`).
    private static func imageData(_ block: [String: Any]) -> Data? {
        guard let source = block["source"] as? [String: Any], source["type"] as? String == "base64",
              let base64 = source["data"] as? String else { return nil }
        return Data(base64Encoded: base64)
    }

    /// The first lines of an output, with a count of the rest.
    private static func preview(_ text: String) -> String {
        guard !text.isEmpty else { return "(No output)" }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var shown = lines.prefix(maxResultLines).joined(separator: "\n")
        if shown.count > maxResultText { shown = String(shown.prefix(maxResultText)) + "…" }
        let rest = lines.count - min(lines.count, maxResultLines)
        return rest > 0 ? shown + "\n… +\(rest) more lines" : shown
    }

    // MARK: Tool details

    private static func toolDetail(_ name: String, _ input: [String: Any]) -> (String?, RemoteEntry.DetailKind?) {
        switch name {
        case "Edit":
            return (diff([(input["old_string"] as? String ?? "", input["new_string"] as? String ?? "")]), .diff)
        case "MultiEdit":
            let edits = (input["edits"] as? [[String: Any]] ?? []).map {
                ($0["old_string"] as? String ?? "", $0["new_string"] as? String ?? "")
            }
            return (diff(edits), .diff)
        case "Write":
            return (diff([("", input["content"] as? String ?? "")]), .diff)
        case "TodoWrite":
            let todos = (input["todos"] as? [[String: Any]] ?? []).map { todo -> String in
                let mark = switch todo["status"] as? String {
                case "completed": "[x] "
                case "in_progress": "[~] "
                default: "[ ] "
                }
                return mark + (todo["content"] as? String ?? "")
            }
            return todos.isEmpty ? (nil, nil) : (todos.joined(separator: "\n"), .todos)
        default:
            return (nil, nil)
        }
    }

    private static func diff(_ edits: [(old: String, new: String)]) -> String? {
        var lines: [String] = []
        for raw in edits {
            // A file's final newline isn't a line of its own.
            let edit = (old: raw.old.trimmingCharacters(in: .newlines), new: raw.new.trimmingCharacters(in: .newlines))
            if !edit.old.isEmpty { lines += edit.old.split(separator: "\n", omittingEmptySubsequences: false).map { "- " + $0 } }
            if !edit.new.isEmpty { lines += edit.new.split(separator: "\n", omittingEmptySubsequences: false).map { "+ " + $0 } }
        }
        guard !lines.isEmpty else { return nil }
        if lines.count > maxDiffLines {
            let rest = lines.count - maxDiffLines
            lines = Array(lines.prefix(maxDiffLines)) + ["… +\(rest) more lines"]
        }
        return lines.joined(separator: "\n")
    }

    /// `claude-opus-5-5` → `Opus 5.5`.
    private static func modelName(_ id: String) -> String? {
        guard id.hasPrefix("claude-") else { return nil }
        let parts = id.dropFirst("claude-".count).split(separator: "-")
        guard let family = parts.first else { return nil }
        let version = parts.dropFirst().prefix { $0.allSatisfy(\.isNumber) && $0.count <= 2 }
        return family.prefix(1).uppercased() + family.dropFirst() + (version.isEmpty ? "" : " " + version.joined(separator: "."))
    }

    // MARK: Prompts

    private static func userEntry(_ raw: String, id: String, date: Date?) -> RemoteEntry? {
        let text = forwardedMessage(spacingImageLabels(raw)).trimmingCharacters(in: .whitespacesAndNewlines)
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

    /// A message Claude passed on to a subagent arrives wrapped ("The coordinator sent a message while you were
    /// working: … Address this before completing your current task."); keep just the message.
    private static func forwardedMessage(_ text: String) -> String {
        let prefix = "The coordinator sent a message while you were working:"
        guard let start = text.range(of: prefix) else { return text }
        var body = String(text[start.upperBound...])
        if let end = body.range(of: "Address this before completing your current task.", options: .backwards) {
            body = String(body[..<end.lowerBound])
        }
        return body
    }

    /// Keeps Claude Code's `[Image #2]` labels (the phone shows them as chips, as the terminal prompt does) but
    /// puts a space after each one: Claude stores `[Image #2]Here's…`.
    private static func spacingImageLabels(_ text: String) -> String {
        var out = text
        var from = out.startIndex
        while let open = out.range(of: "[Image #", range: from..<out.endIndex),
              let close = out.range(of: "]", range: open.upperBound..<out.endIndex) {
            from = close.upperBound
            guard out[open.upperBound..<close.lowerBound].allSatisfy(\.isNumber) else { continue }
            if close.upperBound < out.endIndex, !out[close.upperBound].isWhitespace {
                out.insert(" ", at: close.upperBound)
                from = out.index(after: close.upperBound)
            }
        }
        return out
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
