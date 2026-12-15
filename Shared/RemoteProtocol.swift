import Foundation
import Network
import CryptoKit

// Shared by the Mac app (`RemoteServer`) and the iPhone app (`RemoteClient`).
//
// Transport: TCP + TLS 1.2 with a pre-shared key, so only a phone that scanned the Mac's pairing code can connect,
// and nothing travels in the clear. One JSON message per line in each direction.
//
// What crosses: profiles (name, theme, plan usage), projects (name, branch), and each agent's state, timing, session
// title, current activity and the permission request it's waiting on. The conversation itself (prompts, replies and
// tool calls, read from Claude's transcript) is sent only for the agent the phone has open (`watch`).

enum RemoteProtocol {
    static let version = 1
    /// The `register` error for a phone the Mac has forgotten. The phone stops reconnecting and asks to pair again.
    static let forgottenError = "This phone was forgotten on this Mac. Pair it again from Settings."
    static let serviceType = "_agenttiles._tcp"
    /// Fixed ports so a Tailscale address works without Bonjour. Agent Tiles Dev uses its own.
    static let port: UInt16 = 47820
    static let devPort: UInt16 = 47821
    static let pskIdentity = "agent-tiles-remote"
}

/// Claude Code commands both apps start sessions with.
enum ClaudeCommand {
    /// Refills the 5-hour limit with one of the plan's resets, after Claude asks.
    static let limitReset = "/limit-reset"
}

// MARK: - Snapshot (Mac → iPhone)

struct RemoteSnapshot: Codable, Equatable, Sendable {
    var macName: String
    var profiles: [RemoteProfile]
    var projects: [RemoteProject]
    var agents: [RemoteAgent]
    /// The Mac's addresses now (Wi-Fi, then Tailscale). The phone saves them into its pairing, so a new Wi-Fi or
    /// a Tailscale address set up after pairing works without scanning the code again.
    var addresses: [String]?
    /// Which view an agent opens in on the phone (Settings → Mobile on the Mac). Nil from older Macs.
    var defaultAgentView: AgentViewMode?
    /// Channels (`Shared/ChannelProtocol.swift`). Nil from older Macs.
    var channels: [RemoteChannel]?
    /// Channel groups, per profile. Nil from older Macs.
    var channelGroups: [RemoteChannelGroup]?
    /// Background tasks, newest first. Nil from older Macs.
    var tasks: [RemoteTask]?
    /// Schedules Agent Tiles runs (`Shared/ScheduleModel.swift`). Nil from older Macs.
    var schedules: [ScheduleSpec]?
}

/// A background task (a Claude session started from the Mac, the phone, a schedule or Claude Duet).
struct RemoteTask: Codable, Equatable, Identifiable, Sendable {
    enum State: String, Codable, Sendable {
        case queued, working, needs_you, done, stopped, failed

        var title: String {
            switch self {
            case .queued: "Queued"
            case .working: "Working"
            case .needs_you: "Needs You"
            case .done: "Done"
            case .stopped: "Stopped"
            case .failed: "Failed"
            }
        }

        var isActive: Bool { self == .queued || self == .working || self == .needs_you }
    }

    var id: String
    var profileID: UUID
    var projectID: UUID
    var project: String
    var title: String
    var state: State
    /// "mac", "phone", "duet" or "schedule".
    var source: String
    var schedule: String?
    var branch: String?
    var access: TaskAccess?
    var startedAt: Date
    var updatedAt: Date
    /// Why it stopped or failed.
    var note: String?
    /// The terminal it runs in, while open (`RemoteSnapshot.agents`), for opening it and answering prompts.
    var agentID: UUID?
    /// The `<duet-summary>` block of its last reply, when done.
    var summary: String?
}

/// A sidebar folder of channels in one profile.
struct RemoteChannelGroup: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var profileID: UUID
    var name: String
}

/// How an agent is shown: its terminal, or its conversation as a chat.
enum AgentViewMode: String, Codable, Sendable, CaseIterable {
    case terminal, chat

    var title: String {
        switch self {
        case .terminal: "Terminal"
        case .chat: "Chat"
        }
    }
}

struct RemoteProfile: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    /// `AppTheme` raw value.
    var theme: String
    var usage: RemoteUsage?
    /// Why usage isn't shown, when it isn't.
    var usageNote: String?
}

struct RemoteUsage: Codable, Equatable, Sendable {
    var fiveHourPercent: Double
    var fiveHourResetsAt: Date?
    var weeklyPercent: Double
    var weeklyResetsAt: Date?
    /// 5-hour limit resets left for `/limit-reset`. Nil from older Macs, or when Anthropic doesn't say.
    var resetsLeft: Int? = nil
    /// When the next reset can be used, while it can't be yet.
    var resetAvailableAt: Date? = nil
}

struct RemoteProject: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var profileID: UUID
    var name: String
    var branch: String?
}

enum RemoteAgentState: String, Codable, Sendable, CaseIterable {
    case needsYou, working, done, idle

    var label: String {
        switch self {
        case .needsYou: "Needs You"
        case .working: "Working"
        case .done: "Completed"
        case .idle: "Waiting"
        }
    }
}

struct RemoteAgent: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var profileID: UUID
    var projectID: UUID
    var project: String
    var title: String
    var branch: String?
    var inWorktree: Bool
    var state: RemoteAgentState
    /// Set while `state` is `.needsYou`.
    var request: Request?
    var inBackground: Bool
    var updatedAt: Date
    var turnStartedAt: Date?
    var turnEndedAt: Date?
    /// While working: the last line of terminal output, e.g. "Reading Sources/App.swift".
    var activity: String?
    /// Claude Code's suggested next prompt, greyed out in its empty prompt box after a turn.
    var suggestion: String?
    /// Messages held on the Mac until the current turn ends (`queuePrompt`), oldest first.
    var waiting: [String]?

    struct Request: Codable, Equatable, Sendable {
        /// Claude is asking questions (`AskUserQuestion`), not asking to run a tool.
        var isQuestion: Bool
        /// e.g. `Bash(git push origin main)`, or the first question.
        var summary: String
        var message: String?
        /// The questions, when the Mac knows them: answered with `RemoteAction.answerQuestions`. Nil from older
        /// Macs, or when only the terminal shows them (answer there).
        var questions: [RemoteQuestion]? = nil
    }
}

/// One question from Claude's `AskUserQuestion` tool.
struct RemoteQuestion: Codable, Equatable, Sendable {
    var header: String?
    var question: String
    var options: [String]
    /// One per option ("" when it has none).
    var descriptions: [String]?
    var multiSelect: Bool
}

/// The answer to one `RemoteQuestion`: the chosen options (indexes) and/or your own text ("Type something").
/// A single-select question takes one option, or text alone.
struct RemoteQuestionAnswer: Codable, Equatable, Sendable {
    var options: [Int]
    var text: String?
}

/// One item of an agent's conversation.
struct RemoteEntry: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// A prompt the user sent (or a slash command).
        case user
        /// Claude's reply text (Markdown).
        case assistant
        /// A tool call: `tool` is its name, `text` a one-line summary of its input.
        case tool
        /// Something that happened, e.g. "Interrupted".
        case note
        /// A tool call's result: belongs to the `.tool` entry `parentID`; `text` is a preview of its output.
        case result
    }

    enum DetailKind: String, Codable, Sendable {
        /// Lines starting with "- " (removed) and "+ " (added).
        case diff
        /// Lines starting with "[x] ", "[~] " (in progress) or "[ ] ".
        case todos
    }

    var id: String
    var kind: Kind
    var text: String
    var tool: String?
    var date: Date?
    /// For tools: an edit's diff or a to-do list.
    var detail: String?
    var detailKind: DetailKind?
    /// For results.
    var parentID: String?
    var isError: Bool?
    /// On the first entry of each Claude reply: the model and how many tokens of context it used.
    var model: String?
    var contextTokens: Int?
    /// Pictures in this item (JPEG, at most 1600px): ones you attached, ones a tool returned (a screenshot, an image
    /// it read), and image files Claude's reply names.
    var images: [Data]?
    /// Set on a subagent's own steps: the id of the `Agent`/`Task` tool entry that started it. The phone nests them
    /// in that card. An entry `<agent>-status` (kind `.note`, `finished` set, agent id in `tool`) says whether the
    /// subagent is done. Its `.user` entries are its task, then messages passed on to it.
    var subagent: String?
    var finished: Bool?
    /// A `.user` message sent while Claude was working. With `pending` it's still in Claude Code's queue, not read
    /// yet; once Claude reads it, the same id comes again as an empty `.note` (hide it) and the message itself
    /// follows as a plain `.user` entry with `queued` set.
    var queued: Bool?
    var pending: Bool?

    init(id: String, kind: Kind, text: String, tool: String? = nil, date: Date? = nil, detail: String? = nil,
         detailKind: DetailKind? = nil, parentID: String? = nil, isError: Bool? = nil, model: String? = nil,
         contextTokens: Int? = nil, images: [Data]? = nil, subagent: String? = nil, finished: Bool? = nil) {
        self.id = id
        self.kind = kind
        self.text = text
        self.tool = tool
        self.date = date
        self.detail = detail
        self.detailKind = detailKind
        self.parentID = parentID
        self.isError = isError
        self.model = model
        self.contextTokens = contextTokens
        self.images = images
        self.subagent = subagent
        self.finished = finished
    }
}

// MARK: - Requests (iPhone → Mac) and replies

enum RemoteAction: Codable, Sendable {
    case hello(device: String, version: Int)
    /// Right after `hello`: which paired phone this is (nil when it connected with the pairing code's one-time key).
    /// The Mac answers an unknown phone with `RemoteMessage.enrolled` and its own key.
    case register(deviceID: String?)
    case answer(agentID: UUID, decision: RemoteDecision)
    /// Answers every question of the agent's `AskUserQuestion` (one answer per question, in order) and submits them.
    /// The Mac picks the choices in the terminal, as you would with the keyboard.
    case answerQuestions(agentID: UUID, answers: [RemoteQuestionAnswer])
    /// Typed into the agent's terminal. While it's working Claude queues it for after the current turn.
    case sendPrompt(agentID: UUID, text: String)
    /// A prompt with files from the phone: the Mac saves them and types their paths before the text, like dropping
    /// files on the terminal (Claude takes an image path as an attached image).
    case sendFiles(agentID: UUID, text: String, files: [RemoteFile])
    /// Esc: stops the current turn, like pressing Esc in the terminal.
    case interrupt(agentID: UUID)
    /// Held on the Mac and sent when the current turn ends (`RemoteAgent.waiting`), instead of right away.
    case queuePrompt(agentID: UUID, text: String)
    /// A held message (`waiting` index): sent right away, or dropped.
    case sendWaitingNow(agentID: UUID, index: Int)
    case dropWaiting(agentID: UUID, index: Int)
    /// Streams this agent's conversation (`RemoteMessage.transcript`); nil stops.
    case watch(agentID: UUID?)
    /// Mirrors this agent's terminal (`RemoteMessage.screen`, then `output`); nil stops.
    case watchTerminal(agentID: UUID?)
    /// Keys typed into the mirrored terminal, as the bytes a terminal sends (UTF-8 text, Esc, arrows, Tab…).
    case input(agentID: UUID, data: Data)
    case stop(agentID: UUID)
    case start(projectID: UUID, prompt: String?, worktree: Bool)
    /// Streams this channel's messages (`RemoteMessage.channel`); nil stops.
    case watchChannel(channelID: UUID?)
    /// Posts to a channel: to `targets` (project ids), or else to the projects @mentioned, or else to all of them.
    case channelSend(channelID: UUID, text: String, targets: [UUID]?)
    /// Creates (nil id) or changes a channel. `agentsCanMessage` nil keeps the setting (or the default).
    case channelSave(channelID: UUID?, name: String, projectIDs: [UUID], agentsCanMessage: Bool?)
    /// Deletes a channel. Its sessions keep running on the Mac.
    case channelDelete(channelID: UUID)
    /// Files a channel under a group, or takes it out of its group (nil).
    case channelSetGroup(channelID: UUID, groupID: UUID?)
    /// Creates a group in a profile (nil id) or renames one.
    case groupSave(groupID: UUID?, profileID: UUID, name: String)
    /// Deletes a group; its channels stay, ungrouped.
    case groupDelete(groupID: UUID)
    /// Starts a background task in a project. Its id comes back in the next snapshot.
    case taskStart(projectID: UUID, prompt: String, worktree: Bool, access: TaskAccess, model: String?)
    /// A follow-up to a done or stopped task.
    case taskContinue(taskID: String, prompt: String)
    case taskStop(taskID: String)
    /// Forgets the profile's finished tasks (their worktrees and branches stay).
    case taskClearFinished(profileID: UUID)
    /// Creates or replaces a schedule.
    case scheduleSave(ScheduleSpec)
    case scheduleDelete(scheduleID: UUID)
    case scheduleSetEnabled(scheduleID: UUID, enabled: Bool)
    case scheduleRunNow(scheduleID: UUID)
}

struct RemoteFile: Codable, Sendable {
    var name: String
    var data: Data
}

enum RemoteDecision: String, Codable, Sendable {
    case allow, allowAlways, deny
}

struct RemoteRequest: Codable, Sendable {
    var id: Int
    var action: RemoteAction
}

enum RemoteMessage: Codable, Sendable {
    case snapshot(RemoteSnapshot)
    /// The answer to request `id`; `error` is nil when it worked.
    case reply(id: Int, error: String?)
    /// Conversation of the watched agent: with `reset` the whole (recent) conversation, otherwise new entries.
    case transcript(agentID: UUID, entries: [RemoteEntry], reset: Bool)
    /// The mirrored terminal from scratch: its size, then escape sequences that redraw its scrollback and screen.
    /// Sent when mirroring starts and whenever the Mac terminal is resized or switches screens.
    case screen(agentID: UUID, cols: Int, rows: Int, data: Data)
    /// New output of the mirrored terminal, exactly as the program wrote it.
    case output(agentID: UUID, data: Data)
    /// This phone's own id and key, replacing the pairing code's one-time key. The phone saves them and reconnects;
    /// Forget on the Mac deletes the key, so only that phone is cut off.
    case enrolled(deviceID: String, key: String)
    /// The slash commands the watched agent takes (built in, custom and skills), sent after `watch`.
    case commands(agentID: UUID, commands: [RemoteCommand])
    /// Messages of the watched channel: with `reset` its recent history, otherwise new ones.
    case channel(channelID: UUID, messages: [ChannelMessage], reset: Bool)
}

/// A slash command: `name` without the slash, and what it does.
struct RemoteCommand: Codable, Equatable, Hashable, Sendable {
    var name: String
    var detail: String
    /// Takes text after the name, e.g. `/compact [instructions]`.
    var takesArgument: Bool?

    /// The `/` menu's matches for what's typed (`/com` → compact, …): names that start with it, then ones that
    /// contain it.
    static func matches(_ draft: String, in commands: [RemoteCommand], limit: Int = 60) -> [RemoteCommand] {
        guard draft.hasPrefix("/"), !draft.contains(" "), !draft.contains("\n") else { return [] }
        let query = draft.dropFirst().lowercased()
        if query.isEmpty { return Array(commands.prefix(limit)) }
        let starts = commands.filter { $0.name.lowercased().hasPrefix(query) }
        let contains = commands.filter {
            !$0.name.lowercased().hasPrefix(query) && $0.name.lowercased().contains(query)
        }
        return Array((starts + contains).prefix(limit))
    }
}

enum RemoteCoding {
    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        // Stable output, so the Mac can tell when a snapshot really changed by comparing bytes.
        e.outputFormatting = .sortedKeys
        return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }()

    /// One line of JSON plus `\n`. JSON escapes newlines inside strings, so a line is always one message.
    static func line<T: Encodable>(_ value: T) -> Data? {
        guard var data = try? encoder.encode(value) else { return nil }
        data.append(0x0A)
        return data
    }
}

/// Splits a byte stream into lines.
struct LineBuffer {
    private var buffer = Data()

    /// Appends bytes and returns the complete lines. Returns nil when a line grows past `limit` (a broken peer).
    /// The default fits a few attached photos or a conversation with pictures.
    mutating func append(_ data: Data, limit: Int = 64_000_000) -> [Data]? {
        buffer.append(data)
        var lines: [Data] = []
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            if !line.isEmpty { lines.append(Data(line)) }
            buffer.removeSubrange(buffer.startIndex...nl)
        }
        return buffer.count > limit ? nil : lines
    }
}

// MARK: - Pairing

/// What the Mac's pairing code carries: `agenttiles://pair?…`.
struct RemotePairing: Codable, Equatable, Sendable {
    var macName: String
    /// Bonjour service name, tried first.
    var service: String
    /// LAN and Tailscale addresses, tried after Bonjour.
    var hosts: [String]
    var port: UInt16
    /// 32 random bytes, base64url: the pairing code's one-time key, then (after `enrolled`) this phone's own.
    var key: String
    /// Set once the Mac has given this phone its own key.
    var deviceID: String?

    /// The TLS-PSK identity that tells the Mac which key to expect.
    var identity: String { RemoteTLS.identity(deviceID: deviceID) }

    var url: URL {
        var c = URLComponents()
        c.scheme = "agenttiles"
        c.host = "pair"
        c.queryItems = [
            URLQueryItem(name: "v", value: String(RemoteProtocol.version)),
            URLQueryItem(name: "name", value: macName),
            URLQueryItem(name: "service", value: service),
            URLQueryItem(name: "hosts", value: hosts.joined(separator: ",")),
            URLQueryItem(name: "port", value: String(port)),
            URLQueryItem(name: "key", value: key),
        ]
        return c.url!
    }

    init(macName: String, service: String, hosts: [String], port: UInt16, key: String) {
        self.macName = macName
        self.service = service
        self.hosts = hosts
        self.port = port
        self.key = key
    }

    init?(url: URL) {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.scheme == "agenttiles", c.host == "pair" else { return nil }
        func value(_ name: String) -> String? { c.queryItems?.first { $0.name == name }?.value }
        guard let key = value("key"), Data(base64URL: key)?.count == 32,
              let service = value("service"), !service.isEmpty,
              let port = value("port").flatMap(UInt16.init) else { return nil }
        self.init(macName: value("name") ?? "Mac", service: service,
                  hosts: (value("hosts") ?? "").split(separator: ",").map(String.init).filter { !$0.isEmpty },
                  port: port, key: key)
    }

    init?(string: String) {
        guard let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        self.init(url: url)
    }
}

enum RemoteTLS {
    /// `agent-tiles-remote` for the pairing code's key, `agent-tiles-remote/<id>` for a paired phone's own key.
    static func identity(deviceID: String?) -> String {
        deviceID.map { RemoteProtocol.pskIdentity + "/" + $0 } ?? RemoteProtocol.pskIdentity
    }

    /// The phone's side: its one key.
    static func parameters(key: String, identity: String = RemoteProtocol.pskIdentity) -> NWParameters {
        parameters(keys: [(key, identity)])
    }

    /// The Mac's side: the pairing code's key and every paired phone's key, each under its identity.
    static func serverParameters(pairingKey: String, devices: [(id: String, key: String)]) -> NWParameters {
        parameters(keys: [(pairingKey, identity(deviceID: nil))] + devices.map { ($0.key, identity(deviceID: $0.id)) })
    }

    /// TCP + TLS-PSK. Each PSK is derived from its key.
    private static func parameters(keys: [(key: String, identity: String)]) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        for (key, identity) in keys {
            let secret = Data(base64URL: key) ?? Data()
            let psk = HMAC<SHA256>.authenticationCode(for: Data("Agent Tiles Remote v1".utf8),
                                                      using: SymmetricKey(data: secret))
            let pskData = Data(psk).withUnsafeBytes { DispatchData(bytes: $0) }
            let idData = Data(identity.utf8).withUnsafeBytes { DispatchData(bytes: $0) }
            sec_protocol_options_add_pre_shared_key(options, pskData as __DispatchData, idData as __DispatchData)
        }
        // Every connection proves its key: a resumed session would let a forgotten phone back in on its old one.
        sec_protocol_options_set_tls_resumption_enabled(options, false)
        sec_protocol_options_set_tls_tickets_enabled(options, false)
        sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)

        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 15
        tcp.connectionTimeout = 6
        let params = NWParameters(tls: tls, tcp: tcp)
        params.includePeerToPeer = true
        return params
    }

    static func newKey() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64URLEncodedString()
    }
}

extension Data {
    init?(base64URL: String) {
        var s = base64URL.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        self.init(base64Encoded: s)
    }

    func base64URLEncodedString() -> String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
