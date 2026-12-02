import Foundation

/// Follows one agent's conversation: its `<sessionId>.jsonl` and its subagents' transcripts, turned into
/// `RemoteEntry`s. Used by the iPhone link (`RemoteServer`) and the pane chat view (`PaneChatModel`). Starts over
/// when the session changes (e.g. `/clear`). Not thread-safe: keep each tail on one queue.
struct ConversationTail {
    /// The first read sends at most this many entries (the end of the conversation).
    static let firstReadLimit = 400

    enum Poll {
        /// No transcript yet (a session that hasn't written anything, or no session).
        case missing
        /// Nothing new.
        case unchanged
        /// New entries; `reset` replaces everything shown so far. A repeated id updates that entry.
        case entries([RemoteEntry], reset: Bool)
    }

    /// The session's skills, from its transcript (for the `/` menu).
    var skills: [(name: String, detail: String)] { parser.skills }

    private var follower: RemoteTranscriptFollower?
    private var parser = RemoteTranscript()
    private var subagents: [String: SubagentFollower] = [:]
    private var needsReset = true

    /// What's new for `sessionID`. `locate` finds its transcript file when the session is new to this tail.
    /// Pictures are scaled down (`RemoteImages.thumbnail`), only for the entries returned.
    mutating func poll(sessionID: String?, locate: (String) -> URL?) -> Poll {
        guard let sessionID else { return .missing }
        if follower?.sessionID != sessionID {
            guard let url = locate(sessionID) else { return .missing }
            follower = RemoteTranscriptFollower(url: url, sessionID: sessionID)
            needsReset = true
        }
        guard var tail = follower else { return .unchanged }
        guard let lines = tail.read() else {
            // The file shrank or vanished: find it again next time.
            follower = nil
            return .unchanged
        }
        follower = tail
        let reset = needsReset
        let subagentsChanged = !reset && Self.hasSubagents(tail.url)
        guard reset || !lines.isEmpty || subagentsChanged else { return .unchanged }
        if reset {
            parser = RemoteTranscript()
            subagents.removeAll()
        }
        var entries = lines.flatMap { parser.entries(from: $0) }
        if reset, entries.count > Self.firstReadLimit { entries = Array(entries.suffix(Self.firstReadLimit)) }
        entries += subagentEntries(transcript: tail.url)
        // Only the entries actually returned get their pictures scaled down (it's the slow part of a first load).
        for i in entries.indices where entries[i].images != nil {
            let scaled = entries[i].images!.compactMap(RemoteImages.thumbnail)
            entries[i].images = scaled.isEmpty ? nil : scaled
        }
        needsReset = false
        guard reset || !entries.isEmpty else { return .unchanged }
        return .entries(entries, reset: reset)
    }

    /// Merges a poll's entries into a shown list: a repeated id updates that entry (a subagent's status going from
    /// running to done), and the list keeps at most `limit` entries.
    static func merge(_ new: [RemoteEntry], into list: inout [RemoteEntry], limit: Int = 600) {
        var index = Dictionary(list.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { _, last in last })
        for entry in new {
            if let i = index[entry.id] {
                list[i] = entry
            } else {
                index[entry.id] = list.count
                list.append(entry)
            }
        }
        if list.count > limit { list.removeFirst(list.count - limit) }
    }

    // MARK: Subagents

    /// `<project folder>/<sessionId>/subagents`, where Claude keeps each subagent's transcript and info.
    private static func subagentsFolder(_ transcript: URL) -> URL {
        transcript.deletingPathExtension().appendingPathComponent("subagents", isDirectory: true)
    }

    private static func hasSubagents(_ transcript: URL) -> Bool {
        FileManager.default.fileExists(atPath: subagentsFolder(transcript).path)
    }

    /// New steps of each subagent, tagged with the `Agent` call that started it, plus a status entry (its agent id in
    /// `tool`) when it starts or finishes. Its user entries are its task and messages passed on to it later.
    private mutating func subagentEntries(transcript: URL) -> [RemoteEntry] {
        let dir = Self.subagentsFolder(transcript)
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        var out: [RemoteEntry] = []
        for name in files.sorted() where name.hasPrefix("agent-") && name.hasSuffix(".meta.json") {
            let agentID = String(name.dropFirst("agent-".count).dropLast(".meta.json".count))
            guard let data = FileManager.default.contents(atPath: dir.appendingPathComponent(name).path),
                  let meta = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            var sub = subagents[agentID]
            if sub == nil {
                guard let useID = meta["toolUseId"] as? String, let parent = parser.toolEntryID(useID) else { continue }
                var parser = RemoteTranscript()
                parser.includeSidechain = true
                let file = dir.appendingPathComponent("agent-\(agentID).jsonl")
                sub = SubagentFollower(follower: RemoteTranscriptFollower(url: file, sessionID: agentID), parser: parser,
                                       parent: parent)
            }
            guard var s = sub else { continue }
            let finished = meta["finished"] as? Bool ?? false
            if s.finished != finished {
                s.finished = finished
                out.append(RemoteEntry(id: "\(agentID)-status", kind: .note, text: meta["agentType"] as? String ?? "",
                                       tool: agentID, subagent: s.parent, finished: finished))
            }
            for line in s.follower.read() ?? [] {
                for var entry in s.parser.entries(from: line) {
                    entry.id = agentID + "-" + entry.id
                    entry.parentID = entry.parentID.map { agentID + "-" + $0 }
                    entry.subagent = s.parent
                    out.append(entry)
                }
            }
            subagents[agentID] = s
        }
        return out
    }

    private struct SubagentFollower {
        var follower: RemoteTranscriptFollower
        var parser: RemoteTranscript
        /// The `Agent` tool entry in the main conversation.
        let parent: String
        var finished: Bool?
    }
}
