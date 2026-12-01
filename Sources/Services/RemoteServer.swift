import Foundation
import Network

/// Lets the Agent Tiles iPhone app watch agents, answer permission prompts, send prompts and start or stop sessions.
///
/// Off by default (Settings → iPhone). Listens on a fixed TCP port (`RemoteProtocol.port`, Dev uses its own) with
/// TLS-PSK, and advertises itself over Bonjour. The key is made on first use, kept in `<support folder>/remote/key`
/// (0600), and travels to the phone only in the pairing code. Reset Pairing makes a new key, which disconnects every
/// phone. Messages are described in `Shared/RemoteProtocol.swift`.
///
/// The phone sees status, session titles and the permission request it's asked to answer; no prompts, replies or
/// terminal output (unlike MCP's `ControlTools`, which share no titles: the phone is the user's own paired device).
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
    /// Names of the phones connected now.
    private(set) var connectedDevices: [String] = []
    private(set) var pairing: RemotePairing?

    @ObservationIgnored private weak var store: AppStore?
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var clients: [ObjectIdentifier: Client] = [:]
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastSnapshot: Data?

    static func install(on store: AppStore) {
        shared.store = store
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

    /// New key: every paired phone is disconnected and must scan the new code.
    func resetPairing() {
        Self.writeNewKey()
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

    // MARK: Listening

    private func start() {
        guard listener == nil else { return }
        refreshPairing()
        guard let pairing, let port = NWEndpoint.Port(rawValue: pairing.port) else { return }
        let listener: NWListener
        do {
            listener = try NWListener(using: RemoteTLS.parameters(key: pairing.key), on: port)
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
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            Task { @MainActor in RemoteServer.shared.pushIfChanged() }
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
        clients[id]?.connection.cancel()
        clients[id] = nil
        updateDevices()
    }

    private func updateDevices() {
        connectedDevices = clients.values.compactMap(\.device).sorted()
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
        case .answer(let agentID, let decision):
            guard let t = store.terminals[agentID], t.isAgent else { return "That agent has stopped." }
            guard t.state == .needsYou, let pending = t.pendingPermission else {
                return "The agent isn't waiting on a permission prompt anymore."
            }
            guard !pending.isQuestion else { return "Questions are answered on the Mac." }
            switch decision {
            case .allow: store.answer(t.id, .yes)
            case .allowAlways: store.answer(t.id, .yesDontAskAgain)
            case .deny: store.answer(t.id, .no)
            }
            return nil
        case .sendPrompt(let agentID, let text):
            return tool("send_prompt", ["agent_id": agentID.uuidString, "text": text])
        case .stop(let agentID):
            return tool("stop_session", ["agent_id": agentID.uuidString])
        case .start(let projectID, let prompt, let worktree):
            var args: [String: Any] = ["project_id": projectID.uuidString, "worktree": worktree]
            if let prompt, !prompt.isEmpty { args["prompt"] = prompt }
            return tool("start_session", args)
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
                usage = RemoteUsage(fiveHourPercent: u.fiveHourPercent, fiveHourResetsAt: u.fiveHourResetsAt,
                                    weeklyPercent: u.weeklyPercent, weeklyResetsAt: u.weeklyResetsAt)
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
                                summary: p.questions?.first?.question ?? p.summary, message: p.message)
            }
            return RemoteAgent(id: t.id, profileID: t.profileID, projectID: t.projectID, project: project?.name ?? "",
                               title: t.title, branch: session?.gitBranch ?? project?.gitBranch,
                               inWorktree: inWorktree, state: state, request: request,
                               inBackground: store.isBackground(t.id), updatedAt: t.updatedAt,
                               turnStartedAt: t.turnStartedAt, turnEndedAt: t.turnEndedAt)
        }
        return RemoteSnapshot(macName: Host.current().localizedName ?? "Mac", profiles: profiles,
                              projects: projects, agents: agents)
    }

    /// Touched only on the main queue (connections run on `.main`).
    private final class Client: @unchecked Sendable {
        let connection: NWConnection
        var buffer = LineBuffer()
        /// Set by `hello`; snapshots go only to clients that said hello.
        var device: String?

        init(connection: NWConnection) { self.connection = connection }
    }
}
