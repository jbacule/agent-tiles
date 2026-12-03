import Foundation

/// A channel saved on this Mac: its projects, each project's Claude session for it, and the conversation.
struct Channel: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    /// In the order they were added.
    var projectIDs: [UUID]
    var createdAt = Date.now
    /// Each project's Claude session for this channel (project id string → session id), so it's resumed after
    /// the terminal ends or the app restarts.
    var sessions: [String: String] = [:]
    var messages: [ChannelMessage] = []
}

/// Channels: groups of projects you message together, from the Mac (`ChannelsView`) or the phone
/// (`RemoteServer`). Saved in `<support folder>/channels.json`.
///
/// Each project gets its own Claude session per channel, running in the background on the project's profile
/// account. Sending finds that session's terminal (or resumes the session, or starts one) and types the message
/// into it, framed with the channel's name. When the agent ends a turn, its reply (every text block since the
/// last prompt, read from the transcript) is posted back to the channel.
@MainActor
@Observable
final class ChannelHub {
    static let shared = ChannelHub()

    private(set) var channels: [Channel] = []
    /// Running terminals: channel id → project id → terminal id. Not observed: views read it while drawing
    /// (`agent(channelID:projectID:)` adopts terminals); `revision` changes when a session starts.
    @ObservationIgnored private var live: [UUID: [UUID: UUID]] = [:]
    private(set) var revision = 0

    @ObservationIgnored private weak var store: AppStore?
    /// The last reply posted per terminal, so one turn isn't posted twice.
    @ObservationIgnored private var lastPosted: [UUID: String] = [:]

    static let messageLimit = 300

    static func install(on store: AppStore) {
        shared.store = store
        shared.load()
        store.stateObservers.append { terminal, old in
            MainActor.assumeIsolated { shared.stateChanged(terminal, from: old) }
        }
    }

    // MARK: Lookups

    func channel(_ id: UUID) -> Channel? { channels.first { $0.id == id } }

    /// The channel's projects that still exist.
    func members(of channel: Channel) -> [Project] {
        guard let store else { return [] }
        return channel.projectIDs.compactMap(store.project)
    }

    /// The project's running session for this channel, if any. Adopts a terminal that runs the channel's saved
    /// session (one restored at launch, or opened from the sidebar).
    func agent(channelID: UUID, projectID: UUID) -> TerminalSession? {
        guard let store else { return nil }
        if let id = live[channelID]?[projectID], let t = store.terminals[id], t.isAgent { return t }
        guard let sid = channel(channelID)?.sessions[projectID.uuidString],
              let t = store.terminal(forClaudeSession: sid), t.isAgent else { return nil }
        live[channelID, default: [:]][projectID] = t.id
        return t
    }

    /// The channel and project a terminal is working for.
    func membership(of terminalID: UUID) -> (channel: UUID, project: UUID)? {
        for (channelID, projects) in live {
            if let project = projects.first(where: { $0.value == terminalID })?.key { return (channelID, project) }
        }
        // A terminal restored at launch that runs a channel's session.
        guard let sid = store?.terminals[terminalID]?.claudeSessionID else { return nil }
        for c in channels {
            if let key = c.sessions.first(where: { $0.value == sid })?.key, let project = UUID(uuidString: key) {
                live[c.id, default: [:]][project] = terminalID
                return (c.id, project)
            }
        }
        return nil
    }

    // MARK: Editing

    @discardableResult
    func create(name: String, projectIDs: [UUID]) -> Channel {
        var c = Channel(name: uniqueName(ChannelNames.clean(name)), projectIDs: unique(projectIDs))
        c.messages.append(ChannelMessage(kind: .note, text: "Channel created" + projectList(c.projectIDs, prefix: " with ")))
        channels.append(c)
        save()
        return c
    }

    func update(_ id: UUID, name: String, projectIDs: [UUID]) {
        guard let i = channels.firstIndex(where: { $0.id == id }) else { return }
        let clean = ChannelNames.clean(name)
        let ids = unique(projectIDs)
        let old = channels[i]
        if !clean.isEmpty, clean != old.name {
            channels[i].name = uniqueName(clean, except: id)
            note(i, "Renamed to #\(channels[i].name)")
        }
        let added = ids.filter { !old.projectIDs.contains($0) }
        let removed = old.projectIDs.filter { !ids.contains($0) }
        channels[i].projectIDs = ids
        if !added.isEmpty { note(i, "Added" + projectList(added, prefix: " ")) }
        if !removed.isEmpty {
            note(i, "Removed" + projectList(removed, prefix: " "))
            // Their sessions keep running; they just aren't this channel's anymore.
            for p in removed {
                channels[i].sessions[p.uuidString] = nil
                live[id]?[p] = nil
            }
        }
        save()
    }

    /// Deletes the channel. Its sessions keep running and stay in their projects' session lists.
    func delete(_ id: UUID) {
        channels.removeAll { $0.id == id }
        live[id] = nil
        save()
    }

    func clearMessages(_ id: UUID) {
        guard let i = channels.firstIndex(where: { $0.id == id }) else { return }
        channels[i].messages = []
        save()
    }

    // MARK: Sending

    /// Posts `text` and types it into each target project's session. Targets: `targets` (project ids) when given,
    /// else the projects @mentioned in the text, else every project. Returns an error message, or nil.
    @discardableResult
    func send(_ raw: String, to channelID: UUID, targets: [UUID]? = nil) -> String? {
        guard let store, let i = channels.firstIndex(where: { $0.id == channelID }) else { return "That channel was deleted." }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\r", with: "")
        guard !text.isEmpty else { return "The message is empty." }
        let members = members(of: channels[i])
        guard !members.isEmpty else { return "Add a project to this channel first." }
        var to = members
        if let targets, !targets.isEmpty {
            to = members.filter { targets.contains($0.id) }
        } else {
            let mentioned = ChannelNames.mentioned(in: text, members: members, name: \.name)
            if !mentioned.isEmpty { to = mentioned }
        }
        guard !to.isEmpty else { return "None of those projects are in this channel." }

        append(ChannelMessage(kind: .user, text: text, targets: to.map(\.name)), at: i)
        for project in to {
            if let problem = deliver(text, channel: channels[i], project: project, store: store) {
                note(i, "\(project.name): \(problem)")
            }
        }
        save()
        return nil
    }

    /// Types the message into the project's channel session, resuming or starting it when it isn't running.
    private func deliver(_ text: String, channel: Channel, project: Project, store: AppStore) -> String? {
        if let t = agent(channelID: channel.id, projectID: project.id) {
            let framed = frame(text, channel: channel, project: project, first: false)
            switch t.state {
            case .needsYou:
                // Sent when the turn it's asking about ends.
                PromptQueue.shared.add(framed, to: t.id)
                return "waiting on your answer; the message is sent after this turn."
            default:
                // While it works, Claude Code queues the message and reads it at its next step.
                TerminalPrompt.send(framed, to: t.id)
                return nil
            }
        }
        let saved = channel.sessions[project.id.uuidString]
        let resumable = saved.map { sid in store.sessions.contains { $0.id == sid } } ?? false
        let framed = frame(text, channel: channel, project: project, first: !resumable)
        let id = resumable
            ? store.resumeClaude(saved!, in: project.id, prompt: framed)
            : store.newClaude(in: project.id, prompt: framed, mode: nil)
        guard let id, let t = store.terminals[id] else { return "couldn't start a session." }
        t.title = "#" + channel.name
        live[channel.id, default: [:]][project.id] = id
        revision += 1
        return nil
    }

    /// `[#name] message`. A new session first learns what the channel is and who else is in it.
    private func frame(_ text: String, channel: Channel, project: Project, first: Bool) -> String {
        let tag = "[#\(channel.name)]"
        guard first else { return "\(tag) \(text)" }
        let others = members(of: channel).filter { $0.id != project.id }
            .map { "\($0.name) (\($0.displayPath))" }
        var intro = "You're the \(project.name) agent in the Agent Tiles channel #\(channel.name)."
        if !others.isEmpty { intro += " The other projects in it, each with its own agent: \(others.joined(separator: ", "))." }
        intro += " Messages from the channel start with \(tag). Your final reply each turn is posted back to the channel, so end with a short summary."
        return intro + "\n\n\(tag) \(text)"
    }

    // MARK: Replies

    private func stateChanged(_ t: TerminalSession, from old: AgentState) {
        guard let (channelID, projectID) = membership(of: t.id),
              let i = channels.firstIndex(where: { $0.id == channelID }) else { return }
        if let sid = t.claudeSessionID, channels[i].sessions[projectID.uuidString] != sid {
            channels[i].sessions[projectID.uuidString] = sid
            save()
        }
        if t.state == .done, old == .working || old == .needsYou {
            postReply(of: t, channelID: channelID, projectID: projectID)
        }
    }

    /// Reads the turn's reply from the transcript (a moment after the turn ends, so it's written) and posts it.
    private func postReply(of t: TerminalSession, channelID: UUID, projectID: UUID) {
        guard let store, let project = store.project(projectID) else { return }
        let sessionID = t.claudeSessionID
        let account = store.claudeDirectory(forProject: project)
        let terminalID = t.id
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.6) {
            let reply = sessionID
                .flatMap { SessionRename.transcript(sessionID: $0, accountDirectory: account) }
                .flatMap(ChannelReply.lastTurn)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let hub = ChannelHub.shared
                    let fallback = store.terminals[terminalID]?.lastReply ?? ""
                    let text = reply ?? (fallback.isEmpty ? "Finished its turn." : fallback)
                    guard hub.lastPosted[terminalID] != text,
                          let i = hub.channels.firstIndex(where: { $0.id == channelID }) else { return }
                    hub.lastPosted[terminalID] = text
                    hub.append(ChannelMessage(kind: .agent, text: text, projectID: projectID, project: project.name,
                                              agentID: terminalID), at: i)
                    hub.save()
                }
            }
        }
    }

    // MARK: Phone

    /// Channels for `RemoteSnapshot`.
    func remoteChannels() -> [RemoteChannel] {
        channels.map { c in
            let last = c.messages.last { $0.kind != .note }
            return RemoteChannel(
                id: c.id, name: c.name,
                members: members(of: c).map {
                    .init(projectID: $0.id, name: $0.name, agentID: agent(channelID: c.id, projectID: $0.id)?.id)
                },
                lastMessage: last.map { m in
                    let line = m.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
                    let who = m.kind == .agent ? (m.project ?? "") + ": " : "You: "
                    return who + (line.count > 120 ? String(line.prefix(119)) + "…" : line)
                },
                lastDate: last?.date)
        }
    }

    // MARK: Helpers

    private func append(_ message: ChannelMessage, at i: Int) {
        channels[i].messages.append(message)
        if channels[i].messages.count > Self.messageLimit {
            channels[i].messages.removeFirst(channels[i].messages.count - Self.messageLimit)
        }
    }

    private func note(_ i: Int, _ text: String) {
        append(ChannelMessage(kind: .note, text: text), at: i)
    }

    private func projectList(_ ids: [UUID], prefix: String) -> String {
        let names = ids.compactMap { store?.project($0)?.name }
        return names.isEmpty ? "" : prefix + names.joined(separator: ", ")
    }

    private func unique(_ ids: [UUID]) -> [UUID] {
        var seen = Set<UUID>()
        return ids.filter { seen.insert($0).inserted }
    }

    /// "General", "General 2", … so channels can be told apart by name (on the phone and in `[#name]`).
    private func uniqueName(_ name: String, except id: UUID? = nil) -> String {
        let base = name.isEmpty ? "general" : name
        let taken = Set(channels.filter { $0.id != id }.map { $0.name.lowercased() })
        var candidate = base
        var n = 2
        while taken.contains(candidate.lowercased()) {
            candidate = "\(base) \(n)"
            n += 1
        }
        return candidate
    }

    // MARK: Persistence

    private var url: URL { AppPaths.supportDirectory.appendingPathComponent("channels.json") }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        if let data = try? encoder.encode(channels) { try? data.write(to: url, options: .atomic) }
    }

    private func load() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let data = try? Data(contentsOf: url),
              let list = try? decoder.decode([Channel].self, from: data) else { return }
        channels = list
    }
}

/// Reads a finished turn's reply from a Claude transcript.
enum ChannelReply {
    private static let tailSize: UInt64 = 1024 * 1024
    static let maxLength = 12_000

    /// Every main-thread assistant text block after the last prompt, joined as paragraphs.
    static func lastTurn(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        do { try handle.seek(toOffset: size > tailSize ? size - tailSize : 0) } catch { return nil }
        guard let data = try? handle.readToEnd() else { return nil }
        var parts: [String] = []
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let obj = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  obj["isSidechain"] as? Bool != true,
                  let message = obj["message"] as? [String: Any] else { continue }
            switch obj["type"] as? String {
            case "user":
                if isPrompt(obj, message) { parts = [] }
            case "assistant":
                for block in message["content"] as? [[String: Any]] ?? [] where block["type"] as? String == "text" {
                    if let text = (block["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !text.isEmpty { parts.append(text) }
                }
            default:
                continue
            }
        }
        let reply = parts.joined(separator: "\n\n")
        guard !reply.isEmpty else { return nil }
        return reply.count > maxLength ? String(reply.prefix(maxLength - 1)) + "…" : reply
    }

    /// A prompt you (or the channel) sent, not a tool result or a note Claude Code added.
    private static func isPrompt(_ obj: [String: Any], _ message: [String: Any]) -> Bool {
        guard obj["isMeta"] as? Bool != true else { return false }
        if message["content"] is String { return true }
        let blocks = message["content"] as? [[String: Any]] ?? []
        return blocks.contains { $0["type"] as? String == "text" }
            && !blocks.contains { $0["type"] as? String == "tool_result" }
    }
}
