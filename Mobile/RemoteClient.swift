import Foundation
import Network
import Security
import UIKit

/// The connection to Agent Tiles on the paired Mac (`RemoteServer` there). Tries the Mac's Bonjour name first,
/// then each address from the pairing code (LAN, then Tailscale). Reconnects while the app is in the foreground.
@MainActor
@Observable
final class RemoteClient {
    enum Status: Equatable {
        case unpaired
        case connecting
        case connected
        case offline(String)
    }

    private(set) var status: Status = .unpaired
    private(set) var pairing: RemotePairing?
    /// The last snapshot. Kept while offline so the list doesn't go blank; `isStale` says so.
    private(set) var snapshot: RemoteSnapshot?
    var isStale: Bool { status != .connected }
    /// Conversations received for watched agents, by agent. Nil until the Mac has sent one.
    private(set) var transcripts: [UUID: [RemoteEntry]] = [:]
    /// The slash commands each watched agent takes, for the `/` menu.
    private(set) var commands: [UUID: [RemoteCommand]] = [:]
    /// The agent whose conversation is open.
    private(set) var watching: UUID?
    /// The agent whose terminal is mirrored.
    private(set) var mirroring: UUID?
    /// Messages received for watched channels, by channel. Nil until the Mac has sent them.
    private(set) var channelMessages: [UUID: [ChannelMessage]] = [:]
    /// The channel that's open.
    private(set) var watchingChannel: UUID?
    /// Gets the mirrored terminal's `screen` and `output` messages (the mirror view feeds them to its emulator).
    @ObservationIgnored var terminalSink: ((RemoteMessage) -> Void)?

    @ObservationIgnored private var connection: NWConnection?
    @ObservationIgnored private var buffer = LineBuffer()
    @ObservationIgnored private var nextID = 1
    @ObservationIgnored private var pending: [Int: CheckedContinuation<Void, Error>] = [:]
    @ObservationIgnored private var connectTask: Task<Void, Never>?
    @ObservationIgnored private var wantsConnection = false

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    init() {
        #if DEBUG
        // Simulator testing: `SIMCTL_CHILD_AGENT_TILES_PAIR=<pairing link> xcrun simctl launch …` pairs at launch.
        if let link = ProcessInfo.processInfo.environment["AGENT_TILES_PAIR"], let p = RemotePairing(string: link) {
            PairingStore.save(p)
        }
        #endif
        pairing = PairingStore.load()
        status = pairing == nil ? .unpaired : .offline("Not connected yet.")
    }

    // MARK: Pairing

    func pair(with pairing: RemotePairing) {
        PairingStore.save(pairing)
        self.pairing = pairing
        snapshot = nil
        disconnect()
        connect()
    }

    func forget() {
        disconnect()
        PairingStore.clear()
        pairing = nil
        snapshot = nil
        status = .unpaired
    }

    // MARK: Connecting

    /// Starts connecting (and keeps retrying) until `disconnect()`.
    func connect() {
        guard pairing != nil else { return }
        wantsConnection = true
        guard connection == nil, connectTask == nil else { return }
        connectTask = Task { [weak self] in
            await self?.connectLoop()
        }
    }

    func disconnect() {
        wantsConnection = false
        connectTask?.cancel()
        connectTask = nil
        dropConnection(reason: "Disconnected.")
    }

    private func connectLoop() async {
        defer { connectTask = nil }
        var delay: UInt64 = 2
        while wantsConnection, connection == nil, let pairing, !Task.isCancelled {
            status = .connecting
            if let c = await openFirstReachable(pairing) {
                attach(c)
                return
            }
            guard wantsConnection, !Task.isCancelled else { return }
            status = .offline("Can't reach \(pairing.macName). Check that Agent Tiles is open there with "
                              + "Settings ▸ Mobile on, and that this phone is on the same Wi-Fi or on Tailscale. If this phone was "
                              + "forgotten there, pair it again from Settings.")
            try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
            delay = min(delay * 2, 15)
        }
    }

    private func openFirstReachable(_ pairing: RemotePairing) async -> NWConnection? {
        var endpoints: [NWEndpoint] = [.service(name: pairing.service, type: RemoteProtocol.serviceType,
                                                domain: "local.", interface: nil)]
        if let port = NWEndpoint.Port(rawValue: pairing.port) {
            endpoints += pairing.hosts.map { .hostPort(host: NWEndpoint.Host($0), port: port) }
        }
        for endpoint in endpoints {
            if Task.isCancelled { return nil }
            if let c = await open(endpoint, pairing: pairing) { return c }
        }
        return nil
    }

    /// One attempt; nil when it fails, waits (unreachable) or takes over 5 s.
    private func open(_ endpoint: NWEndpoint, pairing: RemotePairing) async -> NWConnection? {
        let c = NWConnection(to: endpoint, using: RemoteTLS.parameters(key: pairing.key, identity: pairing.identity))
        let once = Once()
        return await withCheckedContinuation { (cont: CheckedContinuation<NWConnection?, Never>) in
            let finish: @Sendable (Bool) -> Void = { ok in
                guard once.claim() else { return }
                if !ok { c.cancel() }
                cont.resume(returning: ok ? c : nil)
            }
            c.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                case .failed, .waiting, .cancelled: finish(false)
                default: break
                }
            }
            c.start(queue: .main)
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { finish(false) }
        }
    }

    private func attach(_ c: NWConnection) {
        connection = c
        buffer = LineBuffer()
        c.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled, .waiting:
                Task { @MainActor in self?.connectionLost(c) }
            default: break
            }
        }
        receive(on: c)
        Task {
            do {
                try await perform(.hello(device: UIDevice.current.name, version: RemoteProtocol.version))
                do {
                    try await perform(.register(deviceID: pairing?.deviceID))
                } catch let failure as Failure where failure.message == RemoteProtocol.forgottenError {
                    // The Mac forgot this phone: stop retrying until it's paired again.
                    wantsConnection = false
                    dropConnection(reason: failure.message)
                    return
                }
                if connection === c { status = .connected }
                if let watching { try? await perform(.watch(agentID: watching)) }
                if let mirroring { try? await perform(.watchTerminal(agentID: mirroring)) }
                if let watchingChannel { try? await perform(.watchChannel(channelID: watchingChannel)) }
            } catch {
                connectionLost(c)
            }
        }
    }

    private func connectionLost(_ c: NWConnection) {
        guard connection === c else { return }
        dropConnection(reason: "Connection lost. Reconnecting…")
        if wantsConnection { connect() }
    }

    private func dropConnection(reason: String) {
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        for (_, cont) in pending { cont.resume(throwing: Failure(message: "Not connected to your Mac.")) }
        pending.removeAll()
        if pairing != nil { status = .offline(reason) }
    }

    private func receive(on c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self, self.connection === c else { return }
                if let data, !data.isEmpty {
                    guard let lines = self.buffer.append(data) else { self.connectionLost(c); return }
                    lines.forEach(self.handle)
                }
                if isComplete || error != nil { self.connectionLost(c); return }
                self.receive(on: c)
            }
        }
    }

    private func handle(_ line: Data) {
        guard let message = try? RemoteCoding.decoder.decode(RemoteMessage.self, from: line) else { return }
        switch message {
        case .snapshot(let s):
            snapshot = s
            learnAddresses(s)
        case .enrolled(let deviceID, let key):
            // This phone's own key: save it, then reconnect with it (the Mac restarts its listener with it).
            guard var p = pairing else { return }
            p.deviceID = deviceID
            p.key = key
            pairing = p
            PairingStore.save(p)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, self.wantsConnection else { return }
                self.dropConnection(reason: "Switching to this phone's own key…")
                self.connect()
            }
        case .transcript(let agentID, let entries, let reset):
            if reset || transcripts[agentID] == nil {
                transcripts[agentID] = entries
            } else {
                var list = transcripts[agentID] ?? []
                // A repeated id updates the entry (a subagent's status going from running to done).
                var index = Dictionary(list.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { _, last in last })
                for entry in entries {
                    if let i = index[entry.id] {
                        list[i] = entry
                    } else {
                        index[entry.id] = list.count
                        list.append(entry)
                    }
                }
                if list.count > 600 { list.removeFirst(list.count - 600) }
                transcripts[agentID] = list
            }
        case .commands(let agentID, let list):
            commands[agentID] = list
        case .channel(let channelID, let messages, let reset):
            if reset || channelMessages[channelID] == nil {
                channelMessages[channelID] = messages
            } else {
                var list = channelMessages[channelID] ?? []
                let known = Set(list.map(\.id))
                list += messages.filter { !known.contains($0.id) }
                if list.count > 300 { list.removeFirst(list.count - 300) }
                channelMessages[channelID] = list
            }
        case .screen(let agentID, _, _, _), .output(let agentID, _):
            if agentID == mirroring { terminalSink?(message) }
        case .reply(let id, let error):
            guard let cont = pending.removeValue(forKey: id) else { return }
            if let error { cont.resume(throwing: Failure(message: error)) } else { cont.resume() }
        }
    }

    /// Keeps the saved pairing's addresses (and Mac name) current, so the next connection can use an address the
    /// Mac got after pairing, like Tailscale's. The key and Bonjour name stay as scanned.
    private func learnAddresses(_ s: RemoteSnapshot) {
        guard var p = pairing, let addresses = s.addresses, !addresses.isEmpty else { return }
        guard addresses != p.hosts || s.macName != p.macName else { return }
        p.hosts = addresses
        p.macName = s.macName
        pairing = p
        PairingStore.save(p)
    }

    // MARK: Actions

    /// Sends an action and waits for the Mac's answer. Throws its error message.
    func perform(_ action: RemoteAction) async throws {
        guard let connection, let data = RemoteCoding.line(RemoteRequest(id: nextID, action: action)) else {
            throw Failure(message: "Not connected to your Mac.")
        }
        let id = nextID
        nextID += 1
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            pending[id] = cont
            connection.send(content: data, completion: .contentProcessed { _ in })
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                self?.pending.removeValue(forKey: id)?.resume(throwing: Failure(message: "Your Mac didn't answer."))
            }
        }
    }

    /// Opens (or, with nil, closes) an agent's live conversation.
    func watch(_ agentID: UUID?) {
        guard watching != agentID else { return }
        watching = agentID
        guard status == .connected else { return }
        Task { try? await perform(.watch(agentID: agentID)) }
    }

    /// Starts (or, with nil, stops) mirroring an agent's terminal.
    func mirror(_ agentID: UUID?) {
        guard mirroring != agentID else { return }
        mirroring = agentID
        guard status == .connected else { return }
        Task { try? await perform(.watchTerminal(agentID: agentID)) }
    }

    /// Opens (or, with nil, closes) a channel's messages.
    func watchChannel(_ channelID: UUID?) {
        guard watchingChannel != channelID else { return }
        watchingChannel = channelID
        guard status == .connected else { return }
        Task { try? await perform(.watchChannel(channelID: channelID)) }
    }

    /// Keys typed in the mirror. Sent right away and in order, without waiting for the Mac's reply.
    func sendInput(_ data: Data, to agentID: UUID) {
        guard let connection, let line = RemoteCoding.line(RemoteRequest(id: nextID, action: .input(agentID: agentID, data: data)))
        else { return }
        nextID += 1
        connection.send(content: line, completion: .contentProcessed { _ in })
    }

    // MARK: Lookups

    func agent(_ id: UUID) -> RemoteAgent? { snapshot?.agents.first { $0.id == id } }
    func profile(_ id: UUID) -> RemoteProfile? { snapshot?.profiles.first { $0.id == id } }
    func channel(_ id: UUID) -> RemoteChannel? { snapshot?.channels?.first { $0.id == id } }
}

/// Resumes a continuation at most once.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

/// The pairing (with its key) lives in the Keychain, this device only.
enum PairingStore {
    private static let service = "dev.jbacule.AgentTiles.pairing"
    private static let account = "mac"

    static func load() -> RemotePairing? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecReturnData as String: true]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(RemotePairing.self, from: data)
    }

    static func save(_ pairing: RemotePairing) {
        clear()
        guard let data = try? JSONEncoder().encode(pairing) else { return }
        let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: account, kSecValueData as String: data,
                                   kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        SecItemAdd(item as CFDictionary, nil)
    }

    static func clear() {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        SecItemDelete(query as CFDictionary)
    }
}
