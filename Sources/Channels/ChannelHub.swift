import Foundation

/// A channel saved on this Mac: its profile, its projects (all in that profile), each project's Claude session
/// for it, and the conversation.
struct Channel: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    /// The profile it belongs to. Nil only in channels saved before channels had a profile; `ChannelHub.load`
    /// fills it in from the first project.
    var profileID: UUID?
    /// The group it's filed under in the sidebar, if any (`ChannelGroup`).
    var groupID: UUID?
    /// In the order they were added.
    var projectIDs: [UUID]
    var createdAt = Date.now
    /// Each project's Claude session for this channel (project id string → session id), so it's resumed after
    /// the terminal ends or the app restarts.
    var sessions: [String: String] = [:]
    var messages: [ChannelMessage] = []
    /// Whether an agent's @mention passes its reply to another project's agent. Nil: on. Optional, like the
    /// fields below, so channels saved before it still load.
    var agentsCanMessage: Bool?
    /// The end record of the last turn posted, per Claude session (`ChannelHub.postedTurn`), so a restart
    /// neither posts a reply twice nor skips one that finished while the app was closed.
    var postedTurns: [String: String]?
}

/// A named folder of channels in one profile's sidebar.
struct ChannelGroup: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var profileID: UUID
    var name: String
    var collapsed = false
}

/// Channels: groups of projects in one profile you message together, from the Mac (`ChannelsView`) or the phone
/// (`RemoteServer`), filed into groups (`ChannelGroup`). Saved in `<support folder>/channels.json` and
/// `channel-groups.json`.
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
    private(set) var groups: [ChannelGroup] = []
    /// Running terminals: channel id → project id → terminal id. Not observed: views read it while drawing
    /// (`agent(channelID:projectID:)` adopts terminals); `revision` changes when a session starts.
    @ObservationIgnored private var live: [UUID: [UUID: UUID]] = [:]
    private(set) var revision = 0

    @ObservationIgnored private weak var store: AppStore?
    /// The end record (`turn_duration` uuid) of the last turn posted, per Claude session. Saved in each channel's
    /// `postedTurns`.
    @ObservationIgnored private var postedTurn: [String: String] = [:]

    static let messageLimit = 300
    /// How many replies agents may pass to each other after one of your messages, so two agents can't keep
    /// answering each other (and spending usage) for long. Your next message starts a new count.
    static let relayLimit = 4
    /// Relays left per channel; -1 once the limit was hit and noted.
    @ObservationIgnored private var relaysLeft: [UUID: Int] = [:]
    /// Channel messages waiting for you to finish the line you're typing in that terminal, per terminal.
    @ObservationIgnored private var held: [UUID: [String]] = [:]

    static func install(on store: AppStore) {
        shared.store = store
        shared.load()
        store.stateObservers.append { terminal, old in
            MainActor.assumeIsolated { shared.stateChanged(terminal, from: old) }
        }
        store.turnObservers.append { terminal in
            MainActor.assumeIsolated { shared.turnEnded(terminal) }
        }
        TerminalTyping.install()
    }

    // MARK: Lookups

    func channel(_ id: UUID) -> Channel? { channels.first { $0.id == id } }

    func channels(in profileID: UUID) -> [Channel] { channels.filter { $0.profileID == profileID } }

    func groups(in profileID: UUID) -> [ChannelGroup] {
        groups.filter { $0.profileID == profileID }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func group(_ id: UUID) -> ChannelGroup? { groups.first { $0.id == id } }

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

    /// Whether agents' @mentions are passed on in this channel (see `Channel.agentsCanMessage`).
    func agentsCanMessage(_ channel: Channel) -> Bool {
        channel.agentsCanMessage ?? true
    }

    /// Who a message goes to, as `send` picks them: `targets` when given, else @mentions, else every project.
    func recipients(of text: String, in channel: Channel, targets: Set<UUID>) -> [Project] {
        let members = members(of: channel)
        if !targets.isEmpty { return members.filter { targets.contains($0.id) } }
        let mentioned = ChannelNames.mentioned(in: text, members: members, name: \.name)
        return mentioned.isEmpty ? members : mentioned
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

    /// Creates a channel in `profileID`. Projects from other profiles are left out.
    @discardableResult
    func create(name: String, profileID: UUID, projectIDs: [UUID], agentsCanMessage: Bool? = nil,
                groupID: UUID? = nil) -> Channel {
        var c = Channel(name: uniqueName(ChannelNames.clean(name), in: profileID), profileID: profileID,
                        projectIDs: inProfile(unique(projectIDs), profileID))
        c.groupID = groupID.flatMap { group($0)?.profileID == profileID ? $0 : nil }
        c.agentsCanMessage = agentsCanMessage
        c.messages.append(ChannelMessage(kind: .note, text: "Channel created" + projectList(c.projectIDs, prefix: " with ")))
        if !self.agentsCanMessage(c) {
            c.messages.append(ChannelMessage(kind: .note, text: "Agents can't message each other here. Turn it on in Edit Channel."))
        }
        channels.append(c)
        save()
        return c
    }

    /// `agentsCanMessage` nil leaves the setting as it is. Projects from another profile are left out.
    func update(_ id: UUID, name: String, projectIDs: [UUID], agentsCanMessage: Bool? = nil) {
        guard let i = channels.firstIndex(where: { $0.id == id }) else { return }
        let clean = ChannelNames.clean(name)
        let ids = channels[i].profileID.map { inProfile(unique(projectIDs), $0) } ?? unique(projectIDs)
        let old = channels[i]
        if !clean.isEmpty, clean != old.name {
            channels[i].name = uniqueName(clean, in: old.profileID, except: id)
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
        let wasOn = self.agentsCanMessage(old)
        if let agentsCanMessage { channels[i].agentsCanMessage = agentsCanMessage }
        let isOn = self.agentsCanMessage(channels[i])
        if isOn != wasOn {
            note(i, isOn ? "Agents can now message each other with @name." : "Agents can no longer message each other.")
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

    // MARK: Groups

    /// Creates a group, or renames one when `id` names an existing group. Returns it.
    @discardableResult
    func saveGroup(_ id: UUID?, name raw: String, profileID: UUID) -> ChannelGroup? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        if let id, let i = groups.firstIndex(where: { $0.id == id }) {
            groups[i].name = name
            saveGroups()
            return groups[i]
        }
        let g = ChannelGroup(profileID: profileID, name: name)
        groups.append(g)
        saveGroups()
        return g
    }

    /// Deletes a group. Its channels stay, ungrouped.
    func deleteGroup(_ id: UUID) {
        groups.removeAll { $0.id == id }
        var changed = false
        for i in channels.indices where channels[i].groupID == id {
            channels[i].groupID = nil
            changed = true
        }
        saveGroups()
        if changed { save() }
    }

    func setCollapsed(_ id: UUID, _ collapsed: Bool) {
        guard let i = groups.firstIndex(where: { $0.id == id }), groups[i].collapsed != collapsed else { return }
        groups[i].collapsed = collapsed
        saveGroups()
    }

    /// Files a channel under a group of its profile, or takes it out of its group with nil.
    func setGroup(_ channelID: UUID, _ groupID: UUID?) {
        guard let i = channels.firstIndex(where: { $0.id == channelID }) else { return }
        if let groupID, group(groupID)?.profileID != channels[i].profileID { return }
        guard channels[i].groupID != groupID else { return }
        channels[i].groupID = groupID
        save()
    }

    // MARK: Sending

    /// Posts `text` and types it into each target project's session. Targets: `targets` (project ids) when given,
    /// else the projects @mentioned in the text, else every project. `from` labels a post that isn't yours, such as
    /// "Assistant". Returns an error message, or nil.
    @discardableResult
    func send(_ raw: String, to channelID: UUID, targets: [UUID]? = nil, from: String? = nil) -> String? {
        guard let store, let i = channels.firstIndex(where: { $0.id == channelID }) else { return "That channel was deleted." }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\r", with: "")
        guard !text.isEmpty else { return "The message is empty." }
        guard !members(of: channels[i]).isEmpty else { return "Add a project to this channel first." }
        let to = recipients(of: text, in: channels[i], targets: Set(targets ?? []))
        guard !to.isEmpty else { return "None of those projects are in this channel." }

        append(ChannelMessage(kind: .user, text: text, targets: to.map(\.name), from: from), at: i)
        relaysLeft[channelID] = Self.relayLimit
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
                // Typing it now would mix it into the line you're writing in that terminal, or be lost while a
                // session restored at launch is still loading (its Return arrives before Claude reads input).
                let typing = TerminalTyping.shared.hasDraft(t.id)
                if typing || !isReady(t.id) || held[t.id] != nil {
                    let first = held[t.id] == nil
                    held[t.id, default: []].append(framed)
                    if first { sendHeldWhenFree(t.id, waitedForStart: !isReady(t.id)) }
                    return typing ? "you're typing in its terminal; the message is sent once you send or clear that line." : nil
                }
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

    /// When the app launched: sessions restored then are given time to load before anything is typed into them.
    @ObservationIgnored private let launchedAt = Date.now

    /// Whether Claude in this terminal can take typed input: its session has reported in through a hook, or (for
    /// terminals without hooks) the app has been open long enough for restored sessions to load.
    private func isReady(_ terminalID: UUID) -> Bool {
        AgentMonitoring.hookTerminals.contains(terminalID) || Date.now.timeIntervalSince(launchedAt) > 20
    }

    /// Sends the messages held for a terminal once it's ready and you've sent or cleared the line you were typing
    /// there (or stopped typing for a while), checking every 2 seconds. After waiting for a session to load, it
    /// gives Claude a moment more to show its input box.
    private func sendHeldWhenFree(_ terminalID: UUID, waitedForStart: Bool) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, let list = self.held[terminalID], !list.isEmpty else { return }
            guard let t = self.store?.terminals[terminalID] else {
                self.held[terminalID] = nil
                return
            }
            if TerminalTyping.shared.hasDraft(terminalID) || !self.isReady(terminalID) {
                self.sendHeldWhenFree(terminalID, waitedForStart: waitedForStart || !self.isReady(terminalID))
                return
            }
            if waitedForStart {
                self.sendHeldWhenFree(terminalID, waitedForStart: false)
                return
            }
            self.held[terminalID] = nil
            // Spaced out: each is pasted, then Return 0.3 s later.
            for (k, text) in list.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(k) * 0.8) {
                    if t.state == .needsYou { PromptQueue.shared.add(text, to: terminalID) } else { TerminalPrompt.send(text, to: terminalID) }
                }
            }
        }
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
        if agentsCanMessage(channel), let example = members(of: channel).first(where: { $0.id != project.id }) {
            intro += " To ask another project's agent something or hand it work, write @ and its name in your reply "
                + "(for example @\(example.name)): your whole reply is passed to it, and its answer comes back to you "
                + "the same way. Mention a project only when you want it to act or answer."
        }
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
        // Terminals without hooks: the turn's end is only seen as a state change, and only the short reply is known.
        if t.state == .done, old == .working || old == .needsYou, !AgentMonitoring.hookTerminals.contains(t.id) {
            let text = t.lastReply.isEmpty ? "Finished its turn." : t.lastReply
            post(text, terminalID: t.id, channelID: channelID, projectID: projectID)
        }
    }

    /// Claude ended a turn (Stop hook): post the turns it finished that aren't posted yet.
    private func turnEnded(_ t: TerminalSession) {
        guard membership(of: t.id) != nil else { return }
        readTurns(of: t.id, attempt: 0)
    }

    /// Reads finished turns from the transcript off the main actor and posts each one's reply. Turns are told apart
    /// by their end record, so two turns ending close together (a queued message runs right after) are each posted
    /// once. Retries a little later when the transcript hasn't caught up with the Stop hook yet.
    private func readTurns(of terminalID: UUID, attempt: Int) {
        guard let store, let t = store.terminals[terminalID], let sessionID = t.claudeSessionID,
              let (channelID, projectID) = membership(of: terminalID), let project = store.project(projectID) else { return }
        let account = store.claudeDirectory(forProject: project)
        let after = postedTurn[sessionID]
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + (attempt == 0 ? 0.3 : 1.5)) {
            let turns = SessionRename.transcript(sessionID: sessionID, accountDirectory: account)
                .map { ChannelReply.finishedTurns($0, after: after) } ?? []
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let hub = ChannelHub.shared
                    guard !turns.isEmpty else {
                        if attempt < 3 { hub.readTurns(of: terminalID, attempt: attempt + 1) }
                        return
                    }
                    // Another read may have posted some of these meanwhile: keep only the turns after its last.
                    var new = turns
                    if let current = hub.postedTurn[sessionID], current != after {
                        guard let k = turns.firstIndex(where: { $0.end == current }) else { return }
                        new = Array(turns[(k + 1)...])
                    }
                    guard let last = new.last else { return }
                    hub.postedTurn[sessionID] = last.end
                    if let i = hub.channels.firstIndex(where: { $0.id == channelID }) {
                        hub.channels[i].postedTurns = (hub.channels[i].postedTurns ?? [:])
                            .filter { $0.key == sessionID || hub.channels[i].sessions.values.contains($0.key) }
                            .merging([sessionID: last.end]) { $1 }
                    }
                    for turn in new {
                        guard let text = turn.text else { continue }
                        hub.post(text, terminalID: terminalID, channelID: channelID, projectID: projectID)
                    }
                    hub.save()
                }
            }
        }
    }

    /// Posts an agent's reply and passes it to the projects it @mentions.
    private func post(_ text: String, terminalID: UUID, channelID: UUID, projectID: UUID) {
        guard let project = store?.project(projectID),
              let i = channels.firstIndex(where: { $0.id == channelID }) else { return }
        let (to, stopped) = relayTargets(text, from: projectID, at: i)
        append(ChannelMessage(kind: .agent, text: text, projectID: projectID, project: project.name,
                              targets: to.isEmpty ? nil : to.map(\.name), agentID: terminalID), at: i)
        if stopped {
            note(i, "Stopped passing replies between agents after \(Self.relayLimit). Send a message to continue.")
        }
        relay(text, from: project, to: to, at: i)
        save()
    }

    // MARK: Agent to Agent

    /// The other projects an agent's reply @mentions (outside code), within the channel's relay budget, and whether
    /// this reply is the one that ran out of budget (to note once).
    private func relayTargets(_ text: String, from projectID: UUID, at i: Int) -> ([Project], stopped: Bool) {
        guard agentsCanMessage(channels[i]) else { return ([], false) }
        let others = members(of: channels[i]).filter { $0.id != projectID }
        let to = ChannelNames.mentioned(in: ChannelNames.withoutCode(text), members: others, name: \.name)
        guard !to.isEmpty else { return ([], false) }
        let id = channels[i].id
        let left = relaysLeft[id] ?? Self.relayLimit
        guard left > 0 else {
            if left == 0 { relaysLeft[id] = -1 }
            return ([], left == 0)
        }
        relaysLeft[id] = left - 1
        return (to, false)
    }

    /// Passes an agent's reply to the projects it mentioned.
    private func relay(_ text: String, from sender: Project, to targets: [Project], at i: Int) {
        guard let store else { return }
        let message = "From @\(sender.name) (mention @\(sender.name) in your reply to answer it):\n\n\(text)"
        for project in targets {
            if let problem = deliver(message, channel: channels[i], project: project, store: store) {
                note(i, "\(project.name): \(problem)")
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
                    let who = m.kind == .agent ? (m.project ?? "") + ": " : (m.from ?? "You") + ": "
                    return who + (line.count > 120 ? String(line.prefix(119)) + "…" : line)
                },
                agentsCanMessage: agentsCanMessage(c),
                crossProfile: false,
                lastDate: last?.date,
                profileID: c.profileID,
                groupID: c.groupID)
        }
    }

    func remoteGroups() -> [RemoteChannelGroup] {
        groups.map { RemoteChannelGroup(id: $0.id, profileID: $0.profileID, name: $0.name) }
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

    private func inProfile(_ ids: [UUID], _ profileID: UUID) -> [UUID] {
        ids.filter { store?.project($0)?.profileID == profileID }
    }

    private func unique(_ ids: [UUID]) -> [UUID] {
        var seen = Set<UUID>()
        return ids.filter { seen.insert($0).inserted }
    }

    /// "General", "General 2", … so a profile's channels can be told apart by name (on the phone and in `[#name]`).
    private func uniqueName(_ name: String, in profileID: UUID?, except id: UUID? = nil) -> String {
        let base = name.isEmpty ? "general" : name
        let taken = Set(channels.filter { $0.id != id && $0.profileID == profileID }.map { $0.name.lowercased() })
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
    private var groupsURL: URL { AppPaths.supportDirectory.appendingPathComponent("channel-groups.json") }

    private func save() {
        guard !AppPaths.isRunningTests else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        if let data = try? encoder.encode(channels) { try? data.write(to: url, options: .atomic) }
    }

    private func saveGroups() {
        guard !AppPaths.isRunningTests else { return }
        if let data = try? JSONEncoder().encode(groups) { try? data.write(to: groupsURL, options: .atomic) }
    }

    private func load() {
        if let data = try? Data(contentsOf: groupsURL), let list = try? JSONDecoder().decode([ChannelGroup].self, from: data) {
            groups = list
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let data = try? Data(contentsOf: url),
              let list = try? decoder.decode([Channel].self, from: data) else { return }
        let migrated = Self.scopedToProfiles(list) { self.store?.project($0)?.profileID }
        channels = migrated
        for c in migrated { postedTurn.merge(c.postedTurns ?? [:]) { $1 } }
        if migrated != list { save() }
    }

    /// Gives channels saved before channels had a profile the profile of their first known project, and leaves out
    /// projects known to be in another profile (with a note). Nothing is deleted: a channel whose projects are all
    /// unknown keeps a nil profile, and unknown projects stay.
    nonisolated static func scopedToProfiles(_ list: [Channel], profileOf: (UUID) -> UUID?) -> [Channel] {
        list.map { c in
            var c = c
            if c.profileID == nil {
                guard let profile = c.projectIDs.lazy.compactMap(profileOf).first else { return c }
                c.profileID = profile
            }
            let kept = c.projectIDs.filter { profileOf($0).map { $0 == c.profileID } ?? true }
            let dropped = c.projectIDs.count - kept.count
            if dropped > 0 {
                for p in c.projectIDs where !kept.contains(p) { c.sessions[p.uuidString] = nil }
                c.projectIDs = kept
                c.messages.append(ChannelMessage(kind: .note, text: "Channels now belong to one profile: removed "
                    + "\(dropped) project\(dropped == 1 ? "" : "s") from another profile."))
            }
            return c
        }
    }
}

/// Reads a finished turn's reply from a Claude transcript.
enum ChannelReply {
    private static let tailSize: UInt64 = 1024 * 1024
    static let maxLength = 12_000

    /// A finished turn: its end record's id, and its reply (nil when it said nothing).
    struct Turn: Equatable {
        var end: String
        var text: String?
    }

    /// The turns finished after the one that ended with `after`. With `after` nil, or not in the transcript's last
    /// megabyte, only the latest finished turn. A turn ends with Claude Code's `system/turn_duration` record; its
    /// reply is every main-thread assistant text block since the prompt it answered, joined as paragraphs.
    static func finishedTurns(_ url: URL, after: String?) -> [Turn] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return [] }
        do { try handle.seek(toOffset: size > tailSize ? size - tailSize : 0) } catch { return [] }
        guard let data = try? handle.readToEnd() else { return [] }
        var turns: [Turn] = []
        var parts: [String] = []
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let obj = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  obj["isSidechain"] as? Bool != true else { continue }
            let message = obj["message"] as? [String: Any] ?? [:]
            switch obj["type"] as? String {
            case "user":
                if isPrompt(obj, message) { parts = [] }
            case "assistant":
                for block in message["content"] as? [[String: Any]] ?? [] where block["type"] as? String == "text" {
                    if let text = (block["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !text.isEmpty { parts.append(text) }
                }
            case "system" where obj["subtype"] as? String == "turn_duration":
                guard let end = obj["uuid"] as? String else { continue }
                let reply = parts.joined(separator: "\n\n")
                turns.append(Turn(end: end, text: reply.isEmpty ? nil
                    : reply.count > maxLength ? String(reply.prefix(maxLength - 1)) + "…" : reply))
                parts = []
            default:
                continue
            }
        }
        if let after, let i = turns.lastIndex(where: { $0.end == after }) { return Array(turns[(i + 1)...]) }
        return turns.suffix(1)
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
