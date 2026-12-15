import Foundation

/// MCP tools for channels (`ChannelHub`). `list_channels` shares metadata only (projects, session states, counts);
/// `read_channel` is the one tool that returns what was said, so the Assistant can summarize a channel. It reads only
/// the channel's own log (messages typed or posted there and the agents' replies), never a session's transcript.
extension ControlTools {
    static var channelDefinitions: [[String: Any]] {
        [
            tool("list_channels",
                 "Channels: groups of one profile's projects messaged together, filed into groups. Each with its profile, "
                    + "group, projects, each project's channel session (agent id and state, or none before its first message), "
                    + "how many messages it has and when it was last active. Doesn't include what was said.",
                 ["profile_id": string("Only this profile's channels (from list_profiles).")], readOnly: true),
            tool("create_channel",
                 "Create a channel from projects of one profile. Each project gets its own Claude session for it with the "
                    + "first message to that project, on the profile's account.",
                 ["name": string("Channel name, such as client-x."),
                  "project_ids": ["type": "array", "items": ["type": "string"],
                                  "description": "Projects (from list_projects), all in the same profile."],
                  "agents_can_message": ["type": "boolean",
                                         "description": "Whether an agent's @mention passes its reply to another project's agent. "
                                            + "Default: on."]],
                 required: ["name", "project_ids"]),
            tool("read_channel",
                 "Read a channel's messages, oldest first: what was posted (by the user or the Assistant), each agent's "
                    + "reply with its project, who it was passed to, and notes. Use it to summarize a channel or check "
                    + "what agents answered after post_to_channel.",
                 ["channel": string("Channel id or name (from list_channels)."),
                  "limit": ["type": "integer", "description": "The most recent messages to return (default 30, max 100)."],
                  "since": string("Only messages after this ISO 8601 time, such as a post's posted_at.")],
                 required: ["channel"], readOnly: true),
            tool("post_to_channel",
                 "Post a message to a channel, labeled as from the Assistant. It goes to the projects given, else to the "
                    + "ones @mentioned in the text, else to every project in the channel. Each is typed into that project's "
                    + "channel session, which is started or resumed in the background if it isn't running. Agents' replies "
                    + "are posted in the channel (and passed between agents that @mention each other), not returned here.",
                 ["channel": string("Channel id or name (from list_channels)."),
                  "text": string("The message."),
                  "projects": ["type": "array", "items": ["type": "string"],
                               "description": "Only these projects of the channel: ids or names."]],
                 required: ["channel", "text"]),
        ]
    }

    /// Nil when `name` isn't a channel tool.
    static func callChannelTool(_ name: String, _ args: [String: Any], store: AppStore) -> Result? {
        switch name {
        case "list_channels":
            let profile = (args["profile_id"] as? String).flatMap(UUID.init(uuidString:))
            let list = profile.map(ChannelHub.shared.channels(in:)) ?? ChannelHub.shared.channels
            return .success(["channels": list.map { channelInfo($0, store) }])
        case "create_channel": return createChannel(args, store)
        case "post_to_channel": return postToChannel(args, store)
        case "read_channel": return readChannel(args, store)
        default: return nil
        }
    }

    private static func createChannel(_ args: [String: Any], _ store: AppStore) -> Result {
        let name = ChannelNames.clean(args["name"] as? String ?? "")
        guard !name.isEmpty else { return .failure(Failure(message: "name is empty.")) }
        let raw = args["project_ids"] as? [String] ?? []
        var ids: [UUID] = []
        for value in raw {
            guard let id = UUID(uuidString: value), store.project(id) != nil else {
                return .failure(Failure(message: "\(value) isn't a project id from list_projects."))
            }
            ids.append(id)
        }
        guard let first = ids.first, let profileID = store.project(first)?.profileID else {
            return .failure(Failure(message: "project_ids is empty."))
        }
        guard ids.allSatisfy({ store.project($0)?.profileID == profileID }) else {
            return .failure(Failure(message: "A channel's projects must all be in one profile."))
        }
        let channel = ChannelHub.shared.create(name: name, profileID: profileID, projectIDs: ids,
                                               agentsCanMessage: args["agents_can_message"] as? Bool)
        return .success(["channel": channelInfo(channel, store)])
    }

    /// The channel named by `args["channel"]` (id or name, `#` optional).
    private static func findChannel(_ args: [String: Any]) -> Swift.Result<Channel, Failure> {
        let hub = ChannelHub.shared
        let key = (args["channel"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let channel = UUID(uuidString: key).flatMap(hub.channel)
            ?? hub.channels.first { $0.name.lowercased() == ChannelNames.clean(key).lowercased() }
        guard let channel else {
            return .failure(Failure(message: "No channel \(key). Use a channel id or name from list_channels."))
        }
        return .success(channel)
    }

    private static func readChannel(_ args: [String: Any], _ store: AppStore) -> Result {
        let channel: Channel
        switch findChannel(args) {
        case .success(let c): channel = c
        case .failure(let f): return .failure(f)
        }
        let limit = min(max((args["limit"] as? Int) ?? 30, 1), 100)
        var messages = channel.messages
        if let raw = args["since"] as? String {
            guard let since = parseDate(raw) else {
                return .failure(Failure(message: "since isn't an ISO 8601 time, such as 2026-12-04T09:30:00Z."))
            }
            messages = messages.filter { $0.date > since }
        }
        let shown = messages.suffix(limit)
        let iso = ISO8601DateFormatter()
        let rows = shown.map { m -> [String: Any] in
            var row: [String: Any] = ["at": iso.string(from: m.date), "kind": m.kind.rawValue]
            switch m.kind {
            case .user: row["from"] = m.from ?? "you"
            case .agent: row["from"] = m.project ?? "agent"
            case .note: break
            }
            if let to = m.targets, !to.isEmpty { row["to"] = to }
            // Long replies are cut so a few of them can't fill the Assistant's context.
            row["text"] = m.text.count > 6000 ? String(m.text.prefix(6000)) + "\n… (cut, \(m.text.count) characters)" : m.text
            return row
        }
        return .success(["channel": channelInfo(channel, store), "messages": rows,
                         "more_before": messages.count > shown.count])
    }

    private static func parseDate(_ raw: String) -> Date? {
        let f = ISO8601DateFormatter()
        if let d = f.date(from: raw) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: raw)
    }

    private static func postToChannel(_ args: [String: Any], _ store: AppStore) -> Result {
        let hub = ChannelHub.shared
        let channel: Channel
        switch findChannel(args) {
        case .success(let c): channel = c
        case .failure(let f): return .failure(f)
        }
        guard let text = (args["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return .failure(Failure(message: "text is empty."))
        }
        let members = hub.members(of: channel)
        var targets: [UUID]?
        if let wanted = args["projects"] as? [String], !wanted.isEmpty {
            var ids: [UUID] = []
            for value in wanted {
                let clean = value.trimmingCharacters(in: CharacterSet(charactersIn: "@ "))
                guard let p = members.first(where: { $0.id.uuidString == clean.uppercased()
                    || $0.name.lowercased() == clean.lowercased() }) else {
                    return .failure(Failure(message: "\(value) isn't a project in #\(channel.name): "
                                            + members.map(\.name).joined(separator: ", ") + "."))
                }
                ids.append(p.id)
            }
            targets = ids
        }
        if let error = hub.send(text, to: channel.id, targets: targets, from: "Assistant") {
            return .failure(Failure(message: error))
        }
        // The names it went to, from the message just posted (notes may follow it).
        let posted = hub.channel(channel.id)?.messages.last { $0.kind == .user }
        return .success(["posted": true, "posted_at": posted.map { ISO8601DateFormatter().string(from: $0.date) as Any } ?? NSNull(),
                         "channel": channelInfo(hub.channel(channel.id) ?? channel, store),
                         "sent_to": posted?.targets ?? []])
    }

    private static func channelInfo(_ c: Channel, _ store: AppStore) -> [String: Any] {
        let hub = ChannelHub.shared
        return [
            "id": c.id.uuidString,
            "name": c.name,
            "projects": hub.members(of: c).map { p -> [String: Any] in
                let agent = hub.agent(channelID: c.id, projectID: p.id)
                return ["project_id": p.id.uuidString, "name": p.name,
                        "agent_id": agent?.id.uuidString ?? NSNull(),
                        "state": agent.map { channelStateName($0.state) } ?? "no_session"]
            },
            "profile": c.profileID.flatMap { store.profile($0)?.name } ?? NSNull(),
            "group": c.groupID.flatMap { hub.group($0)?.name } ?? NSNull(),
            "agents_can_message": hub.agentsCanMessage(c),
            "messages": c.messages.filter { $0.kind != .note }.count,
            "last_activity": c.messages.last.map { ISO8601DateFormatter().string(from: $0.date) } ?? NSNull(),
        ]
    }

    private static func channelStateName(_ s: AgentState) -> String {
        switch s {
        case .shell: "shell"
        case .idle: "idle"
        case .working: "working"
        case .needsYou: "needs_you"
        case .done: "done"
        }
    }
}
