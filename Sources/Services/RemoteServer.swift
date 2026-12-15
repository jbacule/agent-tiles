import Foundation
import Network

/// Lets the Agent Tiles iPhone app watch agents, answer permission prompts, send prompts and start or stop sessions.
///
/// Off by default (Settings → Mobile). Listens on a fixed TCP port (`RemoteProtocol.port`, Dev uses its own) with
/// TLS-PSK, and advertises itself over Bonjour. The key is made on first use, kept in `<support folder>/remote/key`
/// (0600), and travels to the phone only in the pairing code. Reset Pairing makes a new key, which disconnects every
/// phone. Messages are described in `Shared/RemoteProtocol.swift`.
///
/// The phone sees status, session titles, each working agent's activity line and the permission request it's asked to
/// answer. For the one agent it has open, it also gets the conversation from Claude's transcript (`watch`: prompts,
/// replies, tool calls with an output preview, diffs, to-dos) or a live mirror of its terminal (`watchTerminal`).
/// It's the user's own paired device.
@MainActor
@Observable
final class RemoteServer {
    static let shared = RemoteServer()

    private static let enabledKey = "remote.enabled"

    var isEnabled = UserDefaults.standard.bool(forKey: RemoteServer.enabledKey) {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            isEnabled ? start() : stop()
        }
    }
    /// Listening and advertised.
    private(set) var isListening = false
    /// Why the server couldn't start, if it couldn't.
    private(set) var problem: String?
    /// The phones connected now.
    private(set) var connectedDevices: [ConnectedDevice] = []
    /// Every paired phone, newest first, each with its own key (`<support folder>/remote/devices.json`, 0600).
    private(set) var pairedDevices: [PairedDevice] = RemoteServer.loadPairedDevices()

    struct ConnectedDevice: Identifiable, Equatable {
        let id: ObjectIdentifier
        /// Nil while a phone is still on the pairing code's key (it's given its own right after `register`).
        var deviceID: String?
        var name: String
        var via: String
        var since: Date
    }

    struct PairedDevice: Codable, Identifiable, Equatable {
        var id: String
        var name: String
        /// Its own key (base64url). Forgetting the phone deletes it, which locks the phone out.
        var key: String
        var pairedAt: Date
        var lastSeen: Date
        var via: String
    }

    private static var devicesURL: URL { AppPaths.supportDirectory.appendingPathComponent("remote/devices.json") }

    private static func loadPairedDevices() -> [PairedDevice] {
        guard let data = try? Data(contentsOf: devicesURL),
              let list = try? JSONDecoder().decode([PairedDevice].self, from: data) else { return [] }
        return list
    }

    private func savePairedDevices() {
        guard let data = try? JSONEncoder().encode(pairedDevices) else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.devicesURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        fm.createFile(atPath: Self.devicesURL.path, contents: data, attributes: [.posixPermissions: 0o600])
    }

    /// Forgets a phone: deletes its key and restarts the listener without it, which disconnects it if it's connected.
    /// It can't connect again until it scans a new code. Other phones reconnect on their own within seconds.
    func forgetDevice(_ id: String) {
        pairedDevices.removeAll { $0.id == id }
        savePairedDevices()
        restart()
    }

    /// Updates a paired phone's name, last-seen time and connection.
    private func remember(_ client: Client) {
        guard let id = client.deviceID, let i = pairedDevices.firstIndex(where: { $0.id == id }) else { return }
        if let name = client.device { pairedDevices[i].name = name }
        pairedDevices[i].lastSeen = .now
        pairedDevices[i].via = client.via
        savePairedDevices()
    }

    /// A phone that connected with the pairing code's key gets its own: saved here, sent to the phone, then the
    /// pairing code moves to a fresh one-time key (so a code that was shared can't pair another phone) and the
    /// listener restarts with the new key list. The phone reconnects with its key.
    private func enroll(_ client: Client) {
        let device = PairedDevice(id: UUID().uuidString.lowercased(), name: client.device ?? "Phone",
                                  key: RemoteTLS.newKey(), pairedAt: .now, lastSeen: .now, via: client.via)
        pairedDevices.insert(device, at: 0)
        savePairedDevices()
        client.deviceID = device.id
        updateDevices()
        send(.enrolled(deviceID: device.id, key: device.key), to: client)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            Self.writeNewKey()
            self?.restart()
        }
    }

    /// Stops and starts listening with the current keys (connected phones drop and reconnect).
    private func restart() {
        guard isEnabled else { return }
        stop()
        // A beat for the old listener to let go of the port.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.isEnabled else { return }
            self.start()
        }
    }
    private(set) var pairing: RemotePairing?

    @ObservationIgnored private weak var store: AppStore?
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var clients: [ObjectIdentifier: Client] = [:]
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastSnapshot: Data?

    static func install(on store: AppStore) {
        shared.store = store
        store.outputObservers.append { id, text in
            MainActor.assumeIsolated { RemoteServer.shared.terminalOutput(id, text) }
        }
        if shared.isEnabled { shared.start() }
    }

    static var port: UInt16 { AppPaths.isDev ? RemoteProtocol.devPort : RemoteProtocol.port }

    static var serviceName: String {
        let name = Host.current().localizedName ?? "Mac"
        return AppPaths.isDev ? "\(name) (Dev)" : name
    }

    // MARK: Key and pairing

    private static var keyURL: URL { AppPaths.supportDirectory.appendingPathComponent("remote/key") }

    private static func loadOrMakeKey() -> String {
        if let key = try? String(contentsOf: keyURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           Data(base64URL: key)?.count == 32 {
            return key
        }
        return writeNewKey()
    }

    @discardableResult
    private static func writeNewKey() -> String {
        let key = RemoteTLS.newKey()
        let fm = FileManager.default
        try? fm.createDirectory(at: keyURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        fm.createFile(atPath: keyURL.path, contents: Data(key.utf8), attributes: [.posixPermissions: 0o600])
        return key
    }

    /// Refreshes the pairing code (addresses change when Wi-Fi or Tailscale does).
    func refreshPairing() {
        pairing = RemotePairing(macName: Host.current().localizedName ?? "Mac", service: Self.serviceName,
                                hosts: Self.addresses(), port: Self.port, key: Self.loadOrMakeKey())
    }

    /// Forgets every phone and makes a new pairing code: all are disconnected and must scan the new code.
    func resetPairing() {
        Self.writeNewKey()
        pairedDevices = []
        savePairedDevices()
        let wasOn = isEnabled
        stop()
        refreshPairing()
        if wasOn { start() }
    }

    /// IPv4 addresses a phone can reach: Wi-Fi/Ethernet and Tailscale (100.64.0.0/10). Tailscale goes last.
    static func addresses() -> [String] {
        var lan: [String] = [], tailnet: [String] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  ifa.ifa_flags & UInt32(IFF_UP) != 0, ifa.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0,
                              NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            let parts = ip.split(separator: ".").compactMap { Int($0) }
            guard parts.count == 4, !(parts[0] == 169 && parts[1] == 254) else { continue }
            if parts[0] == 100, (64...127).contains(parts[1]) { tailnet.append(ip) } else { lan.append(ip) }
        }
        return Array(NSOrderedSet(array: lan + tailnet)) as? [String] ?? lan + tailnet
    }

    @ObservationIgnored private var addressCache: (addresses: [String], at: Date)?

    /// `addresses()`, looked up at most every 15 seconds (snapshots are built twice a second).
    private func currentAddresses() -> [String] {
        if let cache = addressCache, Date.now.timeIntervalSince(cache.at) < 15 { return cache.addresses }
        let addresses = Self.addresses()
        addressCache = (addresses, .now)
        return addresses
    }

    // MARK: Listening

    private func start() {
        guard listener == nil else { return }
        refreshPairing()
        guard let pairing, let port = NWEndpoint.Port(rawValue: pairing.port) else { return }
        let listener: NWListener
        do {
            listener = try NWListener(using: RemoteTLS.serverParameters(
                pairingKey: pairing.key, devices: pairedDevices.map { ($0.id, $0.key) }), on: port)
        } catch {
            problem = "Couldn't listen on port \(pairing.port): \(error.localizedDescription)"
            return
        }
        listener.service = NWListener.Service(name: pairing.service, type: RemoteProtocol.serviceType)
        listener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in self?.listenerChanged(state) }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in self?.accept(connection) }
        }
        listener.start(queue: .main)
        self.listener = listener
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            Task { @MainActor in
                RemoteServer.shared.pushIfChanged()
                RemoteServer.shared.pushTranscripts()
                RemoteServer.shared.pushChannels()
                RemoteServer.shared.checkMirrors()
            }
        }
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        listener?.cancel()
        listener = nil
        clients.values.forEach { $0.connection.cancel() }
        clients.removeAll()
        connectedDevices = []
        isListening = false
        lastSnapshot = nil
    }

    private func listenerChanged(_ state: NWListener.State) {
        switch state {
        case .ready:
            isListening = true
            problem = nil
        case .failed(let error):
            isListening = false
            if case .posix(let code) = error, code == .EADDRINUSE {
                problem = "Port \(Self.port) is in use by another app."
            } else {
                problem = error.localizedDescription
            }
            listener?.cancel()
            listener = nil
        case .cancelled:
            isListening = false
        default:
            break
        }
    }

    private func accept(_ connection: NWConnection) {
        let client = Client(connection: connection)
        let id = ObjectIdentifier(client)
        clients[id] = client
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                Task { @MainActor in self?.drop(id) }
            default:
                break
            }
        }
        connection.start(queue: .main)
        receive(on: client, id: id)
    }

    private func drop(_ id: ObjectIdentifier) {
        if let client = clients[id] { remember(client) }
        clients[id]?.connection.cancel()
        clients[id] = nil
        updateDevices()
    }

    private func updateDevices() {
        connectedDevices = clients.values.compactMap { c in
            c.device.map { ConnectedDevice(id: ObjectIdentifier(c), deviceID: c.deviceID, name: $0, via: c.via,
                                           since: c.connectedAt) }
        }
        .sorted { $0.since < $1.since }
    }

    private func receive(on client: Client, id: ObjectIdentifier) {
        client.connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self else { return }
                if let data, !data.isEmpty {
                    guard let lines = client.buffer.append(data) else { self.drop(id); return }
                    for line in lines { self.handle(line, from: client) }
                }
                if isComplete || error != nil { self.drop(id); return }
                self.receive(on: client, id: id)
            }
        }
    }

    // MARK: Messages

    private func handle(_ line: Data, from client: Client) {
        guard let request = try? RemoteCoding.decoder.decode(RemoteRequest.self, from: line) else {
            send(.reply(id: -1, error: "Agent Tiles on this Mac doesn't understand that request. Update both apps."), to: client)
            return
        }
        let error = perform(request.action, client: client)
        send(.reply(id: request.id, error: error), to: client)
        if case .hello = request.action, let snapshot = makeSnapshot() {
            send(.snapshot(snapshot), to: client)
        } else {
            pushIfChanged()
        }
    }

    /// Runs an action; returns an error message, or nil when it worked.
    private func perform(_ action: RemoteAction, client: Client) -> String? {
        guard let store else { return "Agent Tiles isn't ready." }
        func tool(_ name: String, _ args: [String: Any]) -> String? {
            if case .failure(let f) = ControlTools.call(name, args, store: store) { return f.message }
            return nil
        }
        switch action {
        case .hello(let device, _):
            client.device = device
            updateDevices()
            return nil
        case .register(let deviceID):
            guard let deviceID else {
                // Connected with the pairing code's key: give it its own.
                enroll(client)
                return nil
            }
            guard pairedDevices.contains(where: { $0.id == deviceID }) else {
                // A forgotten phone. Never re-pair it here: it has to scan a new code.
                let id = ObjectIdentifier(client)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.drop(id) }
                return RemoteProtocol.forgottenError
            }
            client.deviceID = deviceID
            remember(client)
            updateDevices()
            return nil
        case .answer(let agentID, let decision):
            guard let t = store.terminals[agentID], t.isAgent else { return "That agent has stopped." }
            guard t.state == .needsYou, let pending = t.pendingPermission else {
                return "The agent isn't waiting on a permission prompt anymore."
            }
            guard !pending.isQuestion else { return "Pick your answers to Claude's questions instead." }
            switch decision {
            case .allow: store.answer(t.id, .yes)
            case .allowAlways: store.answer(t.id, .yesDontAskAgain)
            case .deny: store.answer(t.id, .no)
            }
            return nil
        case .answerQuestions(let agentID, let answers):
            return QuestionAnswerer.answer(answers, for: agentID, store: store)
        case .sendPrompt(let agentID, let text):
            return sendPrompt(text, to: agentID, store: store)
        case .sendFiles(let agentID, let text, let files):
            return sendFiles(files, text: text, to: agentID, store: store)
        case .queuePrompt(let agentID, let text):
            guard let t = store.terminals[agentID], t.isAgent else { return "That agent has stopped." }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "The prompt is empty." }
            PromptQueue.shared.add(text, to: t.id)
            pushIfChanged()
            return nil
        case .sendWaitingNow(let agentID, let index):
            guard store.terminals[agentID]?.isAgent == true else { return "That agent has stopped." }
            PromptQueue.shared.sendNow(index, of: agentID)
            pushIfChanged()
            return nil
        case .dropWaiting(let agentID, let index):
            PromptQueue.shared.remove(index, of: agentID)
            pushIfChanged()
            return nil
        case .interrupt(let agentID):
            guard let t = store.terminals[agentID], t.isAgent else { return "That agent has stopped." }
            guard t.state == .working else { return "The agent isn't working on anything." }
            store.backend?.send("\u{1b}", to: t.id)
            return nil
        case .watchTerminal(let agentID):
            client.mirroring = agentID
            client.mirrorShape = nil
            client.pendingOutput.removeAll()
            if let agentID {
                guard store.terminals[agentID] != nil else { return "That agent has stopped." }
                sendScreen(to: client)
            }
            return nil
        case .input(let agentID, let data):
            guard store.terminals[agentID] != nil else { return "That agent has stopped." }
            TerminalLayer.backend?.send(bytes: data, to: agentID)
            return nil
        case .watch(let agentID):
            client.watching = agentID
            client.tail = ConversationTail()
            client.sentEmpty = false
            client.sentSkills = -1
            if let agentID {
                store.markSeen(agentID)   // Opening a finished agent on the phone is seeing it.
                pushTranscript(to: client)
            }
            return nil
        case .stop(let agentID):
            return tool("stop_session", ["agent_id": agentID.uuidString])
        case .start(let projectID, let prompt, let worktree):
            var args: [String: Any] = ["project_id": projectID.uuidString, "worktree": worktree]
            if let prompt, !prompt.isEmpty { args["prompt"] = prompt }
            return tool("start_session", args)
        case .watchChannel(let channelID):
            client.watchingChannel = channelID
            client.channelSent = nil
            client.channelNeedsReset = true
            if channelID != nil { pushChannel(to: client) }
            return nil
        case .channelSend(let channelID, let text, let targets):
            let error = ChannelHub.shared.send(text, to: channelID, targets: targets)
            pushChannels()
            return error
        case .channelSave(let channelID, let name, let projectIDs, let agentsCanMessage):
            let valid = projectIDs.filter { store.project($0) != nil }
            if let channelID {
                guard ChannelHub.shared.channel(channelID) != nil else { return "That channel was deleted." }
                ChannelHub.shared.update(channelID, name: name, projectIDs: valid, agentsCanMessage: agentsCanMessage)
            } else {
                guard let profileID = valid.first.flatMap({ store.project($0)?.profileID }) else { return "Pick a project." }
                guard valid.allSatisfy({ store.project($0)?.profileID == profileID }) else {
                    return "A channel's projects must all be in one profile."
                }
                ChannelHub.shared.create(name: name, profileID: profileID, projectIDs: valid, agentsCanMessage: agentsCanMessage)
            }
            pushChannels()
            return nil
        case .channelDelete(let channelID):
            ChannelHub.shared.delete(channelID)
            return nil
        case .channelSetGroup(let channelID, let groupID):
            ChannelHub.shared.setGroup(channelID, groupID)
            return nil
        case .groupSave(let groupID, let profileID, let name):
            guard store.profile(profileID) != nil else { return "That profile was removed." }
            return ChannelHub.shared.saveGroup(groupID, name: name, profileID: profileID) == nil ? "The name is empty." : nil
        case .groupDelete(let groupID):
            ChannelHub.shared.deleteGroup(groupID)
            return nil
        case .taskStart(let projectID, let prompt, let worktree, let access, let model):
            guard let project = store.project(projectID) else { return "That project was removed." }
            let options = DuetTasks.StartOptions(worktree: worktree, model: model, access: DuetAccess.Access(access))
            if case .failure(let error) = DuetTasks.shared.start(project: project, prompt: prompt, options: options, source: .phone) {
                return error.message
            }
            return nil
        case .taskContinue(let taskID, let prompt):
            return DuetTasks.shared.continueTask(taskID, prompt: prompt)
        case .taskStop(let taskID):
            guard DuetTasks.shared.task(taskID) != nil else { return "No such task." }
            DuetTasks.shared.stop(taskID, note: "Stopped from the iPhone.")
            return nil
        case .taskClearFinished(let profileID):
            DuetTasks.shared.clearFinished(profileID: profileID)
            return nil
        case .scheduleSave(let spec):
            return Scheduler.shared.save(spec)
        case .scheduleDelete(let id):
            Scheduler.shared.delete(id)
            return nil
        case .scheduleSetEnabled(let id, let enabled):
            Scheduler.shared.setEnabled(id, enabled)
            return nil
        case .scheduleRunNow(let id):
            return Scheduler.shared.runNow(id)
        }
    }

    /// Like `ControlTools`' send_prompt, but also while working: Claude queues it for after the current turn.
    private func sendPrompt(_ raw: String, to agentID: UUID, store: AppStore) -> String? {
        guard let t = store.terminals[agentID], t.isAgent else { return "That agent has stopped." }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\r", with: "")
        guard !text.isEmpty else { return "The prompt is empty." }
        if t.state == .needsYou { return "Answer the agent's request first." }
        // Typed as one paste, then Return on its own: Return inside the same burst is taken as a new line.
        store.backend?.send(text, to: t.id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { store.backend?.send("\r", to: agentID) }
        return nil
    }

    /// Saves the files, pastes their paths (as a drop on the terminal would) and the text, then presses Return.
    private func sendFiles(_ files: [RemoteFile], text raw: String, to agentID: UUID, store: AppStore) -> String? {
        guard let t = store.terminals[agentID], t.isAgent else { return "That agent has stopped." }
        if t.state == .needsYou { return "Answer the agent's request first." }
        guard !files.isEmpty else { return sendPrompt(raw, to: agentID, store: store) }
        let urls: [URL]
        do { urls = try RemoteImages.saveUploads(files) } catch {
            return "Couldn't save the files on your Mac: \(error.localizedDescription)"
        }
        let paths = urls.map { TerminalFileDrop.escape($0.path) }.joined(separator: " ")
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\r", with: "")
        guard let backend = TerminalLayer.backend else { return "Agent Tiles isn't ready." }
        backend.paste(paths + " ", to: agentID)
        // Claude turns each image path into an attachment as it arrives; give it a moment before the text and Return.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            if !text.isEmpty { backend.paste(text, to: agentID) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { backend.send("\r", to: agentID) }
        }
        return nil
    }

    // MARK: Conversation

    private func pushTranscripts() {
        for client in clients.values where client.watching != nil { pushTranscript(to: client) }
    }

    /// Sends what's new in the watched agent's transcript. Starts over when the session changes (e.g. `/clear`).
    private func pushTranscript(to client: Client) {
        guard let store, let agentID = client.watching else { return }
        let t = store.terminals[agentID]
        let poll = client.tail.poll(sessionID: t?.claudeSessionID) { id in
            guard let project = t.flatMap({ store.project($0.projectID) }) else { return nil }
            return SessionRename.transcript(sessionID: id, accountDirectory: store.claudeDirectory(forProject: project))
        }
        switch poll {
        case .missing:
            if !client.sentEmpty {
                client.sentEmpty = true
                send(.transcript(agentID: agentID, entries: [], reset: true), to: client)
            }
        case .unchanged:
            break
        case .entries(let entries, let reset):
            client.sentEmpty = true
            send(.transcript(agentID: agentID, entries: entries, reset: reset), to: client)
        }
        // The `/` menu: once the first read is done, and again when the session's skills change.
        if let t, let project = store.project(t.projectID), client.sentSkills != client.tail.skills.count {
            client.sentSkills = client.tail.skills.count
            let commands = SlashCommands.list(account: store.claudeDirectory(forProject: project),
                                              project: t.workingDirectory, skills: client.tail.skills)
            send(.commands(agentID: agentID, commands: commands), to: client)
        }
    }

    // MARK: Channels

    private func pushChannels() {
        for client in clients.values where client.watchingChannel != nil { pushChannel(to: client) }
    }

    /// Sends the watched channel's messages after the last one sent, or its whole history when it was just opened
    /// or the last one sent is gone (trimmed or cleared).
    private func pushChannel(to client: Client) {
        guard let id = client.watchingChannel else { return }
        let messages = ChannelHub.shared.channel(id)?.messages ?? []
        if !client.channelNeedsReset, let sent = client.channelSent,
           let i = messages.lastIndex(where: { $0.id == sent }) {
            let new = Array(messages[(i + 1)...])
            guard !new.isEmpty else { return }
            client.channelSent = new.last?.id
            send(.channel(channelID: id, messages: new, reset: false), to: client)
        } else if client.channelNeedsReset || client.channelSent != messages.last?.id {
            client.channelNeedsReset = false
            client.channelSent = messages.last?.id
            send(.channel(channelID: id, messages: messages, reset: true), to: client)
        }
    }

    // MARK: Terminal mirror

    /// Redraws the mirrored terminal on the phone from scratch.
    private func sendScreen(to client: Client) {
        guard let id = client.mirroring, let terminal = TerminalLayer.backend?.emulator(id) else { return }
        client.pendingOutput.removeAll()
        client.mirrorShape = MirrorShape(cols: terminal.cols, rows: terminal.rows,
                                         alternate: terminal.isCurrentBufferAlternate)
        send(.screen(agentID: id, cols: terminal.cols, rows: terminal.rows, data: TerminalMirror.snapshot(terminal)),
             to: client)
    }

    /// Output goes out in small batches (about 30 per second) rather than one message per chunk.
    private func terminalOutput(_ id: UUID, _ text: String) {
        for client in clients.values where client.mirroring == id && client.mirrorShape != nil {
            client.pendingOutput.append(contentsOf: text.utf8)
            guard !client.flushScheduled else { continue }
            client.flushScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.033) { [weak self, weak client] in
                guard let self, let client else { return }
                client.flushScheduled = false
                guard let id = client.mirroring, !client.pendingOutput.isEmpty else { return }
                let data = client.pendingOutput
                client.pendingOutput.removeAll()
                self.send(.output(agentID: id, data: data), to: client)
            }
        }
    }

    /// A resize or a switch between the main and alternate screen can't be replayed from output alone: redraw.
    private func checkMirrors() {
        for client in clients.values {
            guard let id = client.mirroring, let shape = client.mirrorShape,
                  let terminal = TerminalLayer.backend?.emulator(id) else { continue }
            let now = MirrorShape(cols: terminal.cols, rows: terminal.rows, alternate: terminal.isCurrentBufferAlternate)
            if now != shape { sendScreen(to: client) }
        }
    }

    private func send(_ message: RemoteMessage, to client: Client) {
        guard let data = RemoteCoding.line(message) else { return }
        client.connection.send(content: data, completion: .contentProcessed { _ in })
    }

    private func pushIfChanged() {
        let ready = clients.values.filter { $0.device != nil }
        guard !ready.isEmpty, let snapshot = makeSnapshot(),
              let data = try? RemoteCoding.encoder.encode(snapshot), data != lastSnapshot else { return }
        lastSnapshot = data
        ready.forEach { send(.snapshot(snapshot), to: $0) }
    }

    private func makeSnapshot() -> RemoteSnapshot? {
        guard let store else { return nil }
        let profiles = store.profiles.map { p -> RemoteProfile in
            let dir = store.claudeDirectory(forProfile: p.id)
            var usage: RemoteUsage?, note: String?
            switch store.usage[dir.standardizedFileURL.path] {
            case .loaded(let u)?:
                let resets = u.limitResets
                usage = RemoteUsage(fiveHourPercent: u.fiveHourPercent, fiveHourResetsAt: u.fiveHourResetsAt,
                                    weeklyPercent: u.weeklyPercent, weeklyResetsAt: u.weeklyResetsAt,
                                    resetsLeft: resets?.left,
                                    resetAvailableAt: resets?.usableNow == false ? resets?.availableAt : nil)
            case .unavailable(let why)?: note = why
            case nil: note = "Not loaded yet."
            }
            return RemoteProfile(id: p.id, name: p.name, theme: p.themeID ?? AppTheme.midnight.rawValue,
                                 usage: usage, usageNote: note)
        }
        let projects = store.projects.map {
            RemoteProject(id: $0.id, profileID: $0.profileID, name: $0.name, branch: $0.gitBranch)
        }
        let agents = store.agents(in: nil).compactMap { t -> RemoteAgent? in
            let state: RemoteAgentState
            switch t.state {
            case .shell: return nil
            case .idle: state = .idle
            case .working: state = .working
            case .needsYou: state = .needsYou
            case .done: state = .done
            }
            let project = store.project(t.projectID)
            let session = t.claudeSessionID.flatMap { id in store.sessions.first { $0.id == id } }
            let inWorktree = session?.worktreePath != nil
                || (project.map { t.workingDirectory.hasPrefix($0.worktreesPath + "/") } ?? false)
            var request: RemoteAgent.Request?
            if t.state == .needsYou, let p = t.pendingPermission {
                request = .init(isQuestion: p.isQuestion,
                                summary: p.questions?.first?.question ?? p.summary, message: p.message,
                                questions: p.questions.flatMap { qs in
                                    qs.isEmpty ? nil : qs.map {
                                        RemoteQuestion(header: $0.header, question: $0.question, options: $0.options,
                                                       descriptions: $0.descriptions, multiSelect: $0.multiSelect)
                                    }
                                })
            }
            return RemoteAgent(id: t.id, profileID: t.profileID, projectID: t.projectID, project: project?.name ?? "",
                               title: t.title, branch: session?.gitBranch ?? project?.gitBranch,
                               inWorktree: inWorktree, state: state, request: request,
                               inBackground: store.isBackground(t.id), updatedAt: t.updatedAt,
                               turnStartedAt: t.turnStartedAt, turnEndedAt: t.turnEndedAt,
                               activity: Self.activity(t),
                               suggestion: t.state == .done || t.state == .idle
                                   ? TerminalLayer.backend?.emulator(t.id).flatMap(PromptSuggestion.read) : nil,
                               waiting: Self.waiting(t.id))
        }
        return RemoteSnapshot(macName: Host.current().localizedName ?? "Mac", profiles: profiles,
                              projects: projects, agents: agents, addresses: currentAddresses(),
                              defaultAgentView: AgentViewSettings.phone, channels: ChannelHub.shared.remoteChannels(),
                              channelGroups: ChannelHub.shared.remoteGroups(),
                              tasks: Self.remoteTasks(store), schedules: Scheduler.shared.remoteSchedules)
    }

    /// The 60 newest tasks, for `RemoteSnapshot.tasks`.
    private static func remoteTasks(_ store: AppStore) -> [RemoteTask] {
        DuetTasks.shared.tasks.prefix(60).compactMap { t in
            guard let project = store.project(t.projectID) else { return nil }
            return RemoteTask(
                id: t.id, profileID: t.profileID, projectID: t.projectID, project: project.name, title: t.title,
                state: RemoteTask.State(rawValue: t.state.rawValue) ?? .working, source: t.origin.rawValue,
                schedule: t.scheduleID.flatMap { Scheduler.shared.schedule($0)?.name }, branch: t.branch,
                access: t.access?.shared, startedAt: t.startedAt, updatedAt: t.updatedAt, note: t.note,
                agentID: DuetTasks.shared.terminal(for: t)?.id, summary: t.summary)
        }
    }

    /// The working agent's last output line, minus the echo of a prompt it was just sent ("> …").
    private static func waiting(_ id: UUID) -> [String]? {
        let list = PromptQueue.shared.waiting(id).map(\.text)
        return list.isEmpty ? nil : list
    }

    private static func activity(_ t: TerminalSession) -> String? {
        guard t.state == .working, !t.lastActivity.isEmpty, !t.lastActivity.hasPrefix(">") else { return nil }
        return t.lastActivity
    }

    struct MirrorShape: Equatable {
        var cols: Int
        var rows: Int
        var alternate: Bool
    }

    /// Touched only on the main queue (connections run on `.main`).
    private final class Client: @unchecked Sendable {
        let connection: NWConnection
        var buffer = LineBuffer()
        /// Set by `hello`; snapshots go only to clients that said hello.
        var device: String?
        /// Set by `register`: which paired phone this is.
        var deviceID: String?
        /// The agent whose conversation this phone has open.
        var watching: UUID?
        var tail = ConversationTail()
        /// An empty reset was sent while the agent had no transcript yet.
        var sentEmpty = false
        /// How many skills the last `/` menu sent had (-1: none sent yet).
        var sentSkills = -1
        /// The channel this phone has open, the last of its messages sent, and whether its whole history is due.
        var watchingChannel: UUID?
        var channelSent: UUID?
        var channelNeedsReset = false
        /// The agent whose terminal this phone mirrors, the size it was drawn at, and output not sent yet.
        var mirroring: UUID?
        var mirrorShape: MirrorShape?
        var pendingOutput = Data()
        var flushScheduled = false

        let connectedAt = Date.now
        /// How the phone reached this Mac: "Tailscale", "Wi-Fi" or "This Mac" (the Simulator).
        let via: String

        init(connection: NWConnection) {
            self.connection = connection
            via = Self.via(connection.endpoint)
        }

        private static func via(_ endpoint: NWEndpoint) -> String {
            guard case .hostPort(let host, _) = endpoint else { return "Wi-Fi" }
            var address = "\(host)"
            if let percent = address.firstIndex(of: "%") { address = String(address[..<percent]) }
            if address.hasPrefix("::ffff:") { address = String(address.dropFirst(7)) }
            if address == "127.0.0.1" || address == "::1" { return "This Mac" }
            let parts = address.split(separator: ".").compactMap { Int($0) }
            if parts.count == 4, parts[0] == 100, (64...127).contains(parts[1]) { return "Tailscale" }
            if address.lowercased().hasPrefix("fd7a:115c:a1e0") { return "Tailscale" }
            return "Wi-Fi"
        }
    }
}
