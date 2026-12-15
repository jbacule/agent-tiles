import Foundation

// Channels: a named group of one profile's projects you talk to together, on the Mac and the phone, filed into
// groups in the sidebar.
// Each project in a channel has its own Claude session for it. A message goes to every project, or to the ones
// picked or @mentioned, and each agent's final reply of a turn is posted back to the channel.
// The Mac keeps channels in `<support folder>/channels.json` (`ChannelHub`).

/// One line of a channel's conversation.
struct ChannelMessage: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// What you sent; `targets` names the projects it went to.
        case user
        /// A project agent's reply (Markdown); `project` says which.
        case agent
        /// Something that happened, e.g. "Added web".
        case note
    }

    var id = UUID()
    var kind: Kind
    var date = Date.now
    var text: String
    /// For `.agent`: the project that replied, and its name then.
    var projectID: UUID?
    var project: String?
    /// The names of the projects it went to: for `.user`, who you sent it to; for `.agent`, the other projects its
    /// reply @mentioned, which it was passed on to.
    var targets: [String]?
    /// For `.agent`: the terminal that replied.
    var agentID: UUID?
    /// For `.user`: who posted it when it wasn't you typing, e.g. "Assistant" (through the MCP tools).
    var from: String?
}

/// A channel as the phone sees it, in `RemoteSnapshot.channels`. Live state comes from `RemoteSnapshot.agents`
/// through each member's `agentID`.
struct RemoteChannel: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var members: [Member]
    var lastMessage: String?
    /// Whether agents' @mentions are passed between them here (nil from older Macs: on).
    var agentsCanMessage: Bool?
    /// Whether the projects are in more than one profile (Macs from before channels belonged to one profile).
    var crossProfile: Bool?
    var lastDate: Date?
    /// The profile it belongs to, and its group there (`RemoteChannelGroup`). Nil from older Macs.
    var profileID: UUID?
    var groupID: UUID?

    struct Member: Codable, Equatable, Sendable, Identifiable {
        var projectID: UUID
        var name: String
        /// The project's session for this channel while it runs.
        var agentID: UUID?

        var id: UUID { projectID }
    }
}

enum ChannelNames {
    /// "#Client Work " → "Client Work".
    static func clean(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix("#") { s.removeFirst() }
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// The text without fenced code blocks and `inline code`, so an @name in code isn't taken as a mention.
    static func withoutCode(_ text: String) -> String {
        text.components(separatedBy: "```").enumerated().filter { $0.offset % 2 == 0 }.map { part in
            part.element.components(separatedBy: "`").enumerated().filter { $0.offset % 2 == 0 }
                .map(\.element).joined(separator: " ")
        }.joined(separator: "\n")
    }

    /// Members named with `@name` in the text (any case). The longest names are matched first, so `@web-admin`
    /// doesn't also count as `@web`.
    static func mentioned<M>(in text: String, members: [M], name: (M) -> String) -> [M] {
        var rest = text.lowercased()
        var hits = Set<Int>()
        for i in members.indices.sorted(by: { name(members[$0]).count > name(members[$1]).count }) {
            let tag = "@" + name(members[i]).lowercased()
            while let r = rest.range(of: tag) {
                // The @ starts a word: `me@web.com` isn't a mention.
                let before = r.lowerBound > rest.startIndex ? rest[rest.index(before: r.lowerBound)] : " "
                var after = rest[r.upperBound...].prefix(2)
                // A sentence's full stop ends a name; a dot inside a word (`@web.com`) doesn't.
                if after.first == "." { after = after.dropFirst() }
                let next = after.first ?? " "
                let startsWord = !(before.isLetter || before.isNumber || before == "_")
                if startsWord, !(next.isLetter || next.isNumber || next == "-" || next == "_" || next == ".") {
                    hits.insert(i)
                }
                // Blank it out so a shorter name inside it doesn't match too.
                rest.replaceSubrange(r, with: String(repeating: " ", count: tag.count))
            }
        }
        return members.indices.filter(hits.contains).map { members[$0] }
    }
}
