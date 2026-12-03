import Foundation

/// MCP tools for channels (`ChannelHub`). Like the agent tools they share metadata only: channel and project names,
/// each project's session state and message counts, never what was said in the channel. Posts go *in*; replies stay
/// in the channel, on the Mac and the phone.
extension ControlTools {
    static var channelDefinitions: [[String: Any]] {
        [
            tool("list_channels",
                 "Channels: groups of projects (from any profile) messaged together. Each with its projects, each project's "
                    + "channel session (agent id and state, or none before its first message), how many messages it has and "
                    + "when it was last active. Doesn't include what was said.",
                 [:], readOnly: true),
            tool("create_channel",
                 "Create a channel from projects (any profiles). Each project gets its own Claude session for it with the "
                    + "first message to that project, on its profile's account.",
                 ["name": string("Channel name, such as client-x."),
                  "project_ids": ["type": "array", "items": ["type": "string"], "description": "Projects (from list_projects)."]],
                 required: ["name", "project_ids"]),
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
        case "list_channels": return .success(["channels": ChannelHub.shared.channels.map { channelInfo($0, store) }])
        case "create_channel": return createChannel(args, store)
        case "post_to_channel": return postToChannel(args, store)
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
        guard !ids.isEmpty else { return .failure(Failure(message: "project_ids is empty.")) }
        let channel = ChannelHub.shared.create(name: name, projectIDs: ids)
        return .success(["channel": channelInfo(channel, store)])
    }

    private static func postToChannel(_ args: [String: Any], _ store: AppStore) -> Result {
        let hub = ChannelHub.shared
        let key = (args["channel"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let channel = UUID(uuidString: key).flatMap(hub.channel)
            ?? hub.channels.first { $0.name.lowercased() == ChannelNames.clean(key).lowercased() }
        guard let channel else {
            return .failure(Failure(message: "No channel \(key). Use a channel id or name from list_channels."))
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
        return .success(["posted": true, "channel": channelInfo(hub.channel(channel.id) ?? channel, store),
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
                        "profile": store.profile(p.profileID)?.name ?? "",
                        "agent_id": agent?.id.uuidString ?? NSNull(),
                        "state": agent.map { channelStateName($0.state) } ?? "no_session"]
            },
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
