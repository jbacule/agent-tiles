import Foundation
import Observation
import Security
import os

private let gatewayLog = Logger(subsystem: "dev.jbacule.AgentTiles", category: "gateway")

/// Connects Agent Tiles to the Claude Duet gateway (the Cloudflare Worker in `gateway/`).
///
/// The Mac dials out to `wss://<gateway>/mac` with its own secret (kept in the Keychain), so nothing listens on
/// the Mac. The gateway hands each MCP request from Duet over as `{t:"rpc", id, line}`; the reply goes back as
/// `{t:"rpc_result", id, line}` after `ControlServer.handle(line, transport: .remote)`. On connect the Mac sends
/// `{t:"hello", …}` with its tool list, which the gateway caches so Duet can add the connector while the Mac sleeps.
///
/// The first connection claims the gateway with the pairing code (the Worker's `MAC_PAIRING_CODE` secret); later
/// ones must present the same Mac secret. Pairing again with the code replaces the secret.
@MainActor
@Observable
final class GatewayClient {
    static let shared = GatewayClient()

    enum Status: Equatable {
        case off
        case connecting
        case connected(since: Date)
        case failed(String)
    }

    private(set) var status: Status = .off
    /// Calls handled since the app started.
    private(set) var callCount = 0
    private(set) var lastCallAt: Date?

    private static let urlKey = "duet.gatewayURL"
    private static let enabledKey = "duet.gatewayEnabled"

    var gatewayURL: String {
        get { UserDefaults.standard.string(forKey: Self.urlKey) ?? "" }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.urlKey) }
    }

    /// The connector address to paste into Claude Duet.
    var connectorURL: String? {
        guard let base = Self.baseURL(gatewayURL) else { return nil }
        return base.appendingPathComponent("mcp").absoluteString
    }

    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }
    var isPaired: Bool { Keychain.read() != nil }

    @ObservationIgnored private var task: URLSessionWebSocketTask?
    @ObservationIgnored private var session: URLSession?
    @ObservationIgnored private var pingTimer: Timer?
    @ObservationIgnored private var retryWork: DispatchWorkItem?
    @ObservationIgnored private var retryDelay: TimeInterval = 1
    /// Bumped on every (re)connect, so callbacks from an old socket are ignored.
    @ObservationIgnored private var generation = 0
    /// Sent once, on the next connection, to claim the gateway.
    @ObservationIgnored private var pairingCode: String?

    static func install() {
        if shared.isEnabled, shared.isPaired { shared.connect() }
    }

    // MARK: Pairing

    /// Pairs with a gateway: makes a new Mac secret and connects with the pairing code.
    func pair(url: String, code: String) {
        gatewayURL = url
        guard Self.baseURL(gatewayURL) != nil else {
            status = .failed("Enter the gateway's https address, such as https://agent-tiles-gateway.you.workers.dev.")
            return
        }
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { status = .failed("Enter the pairing code you set as MAC_PAIRING_CODE."); return }
        Keychain.write(Self.newSecret())
        pairingCode = code
        UserDefaults.standard.set(true, forKey: Self.enabledKey)
        connect()
    }

    /// Disconnects and forgets the Mac secret. The gateway keeps refusing other Macs until paired again with the code.
    func unpair() {
        UserDefaults.standard.set(false, forKey: Self.enabledKey)
        disconnect()
        Keychain.delete()
        status = .off
    }

    func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        if on { connect() } else { disconnect(); status = .off }
    }

    // MARK: Connection

    func connect() {
        disconnect()
        guard let base = Self.baseURL(gatewayURL), let secret = Keychain.read() else {
            status = .failed("Not paired.")
            return
        }
        var components = URLComponents(url: base.appendingPathComponent("mac"), resolvingAgainstBaseURL: false)
        components?.scheme = base.scheme == "http" ? "ws" : "wss"
        guard let url = components?.url else { status = .failed("Bad gateway address."); return }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        if let pairingCode { request.setValue(pairingCode, forHTTPHeaderField: "X-Pairing-Code") }
        request.timeoutInterval = 20

        generation += 1
        let gen = generation
        status = .connecting
        let session = URLSession(configuration: .default)
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = 8 * 1024 * 1024
        self.session = session
        self.task = task
        task.resume()
        sendHello(on: task, generation: gen)
        receive(on: task, generation: gen)
        pingTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.ping(generation: gen) }
        }
    }

    private func disconnect() {
        generation += 1
        retryWork?.cancel()
        retryWork = nil
        pingTimer?.invalidate()
        pingTimer = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
    }

    private func sendHello(on task: URLSessionWebSocketTask, generation gen: Int) {
        let hello: [String: Any] = [
            "t": "hello",
            "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
            "instructions": DuetTools.instructions,
            "tools": DuetTools.definitions,
        ]
        send(hello, on: task, generation: gen)
    }

    private func receive(on task: URLSessionWebSocketTask, generation gen: Int) {
        task.receive { [weak self] result in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, gen == self.generation else { return }
                    switch result {
                    case .failure(let error):
                        self.connectionFailed(task: task, error: error, generation: gen)
                    case .success(let message):
                        if case .connected = self.status {} else {
                            self.status = .connected(since: .now)
                            self.retryDelay = 1
                            self.pairingCode = nil   // claimed; later connections use the secret alone
                        }
                        self.handle(message, on: task, generation: gen)
                        self.receive(on: task, generation: gen)
                    }
                }
            }
        }
    }

    private func handle(_ message: URLSessionWebSocketTask.Message, on task: URLSessionWebSocketTask, generation gen: Int) {
        let data: Data
        switch message {
        case .string(let s): data = Data(s.utf8)
        case .data(let d): data = d
        @unknown default: return
        }
        guard let frame = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        switch frame["t"] as? String {
        case "rpc":
            guard let id = frame["id"], let line = frame["line"] as? String else { return }
            callCount += 1
            lastCallAt = .now
            Task { @MainActor in
                let reply = await ControlServer.handle(line, transport: .remote)
                self.send(["t": "rpc_result", "id": id, "line": reply ?? NSNull()], on: task, generation: gen)
            }
        case "welcome":
            status = .connected(since: .now)
        case "error":
            gatewayLog.error("gateway: \(frame["message"] as? String ?? "", privacy: .public)")
        default:
            break
        }
    }

    private func send(_ object: [String: Any], on task: URLSessionWebSocketTask, generation gen: Int) {
        guard gen == generation,
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else { return }
        task.send(.string(String(decoding: data, as: UTF8.self))) { error in
            if let error { gatewayLog.error("send failed: \(error.localizedDescription, privacy: .public)") }
        }
    }

    private func ping(generation gen: Int) {
        guard gen == generation, let task else { return }
        task.sendPing { [weak self] error in
            guard let error else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.connectionFailed(task: task, error: error, generation: gen) }
            }
        }
    }

    private func connectionFailed(task: URLSessionWebSocketTask, error: Error, generation gen: Int) {
        guard gen == generation else { return }
        let code = (task.response as? HTTPURLResponse)?.statusCode
        pingTimer?.invalidate()
        pingTimer = nil
        switch code {
        case 401, 403:
            // A wrong secret or code won't fix itself: stop retrying until the user pairs again.
            status = .failed(code == 403 && pairingCode == nil
                ? "The gateway refused this Mac's secret. Pair again with the pairing code."
                : "The gateway refused the pairing code.")
            pairingCode = nil
            return
        case 404:
            status = .failed("No gateway at that address (404). Check the URL and that it's deployed.")
        default:
            status = .failed("Disconnected: \(error.localizedDescription) Retrying…")
        }
        scheduleRetry()
    }

    private func scheduleRetry() {
        retryWork?.cancel()
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, 60)
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isEnabled else { return }
                self.connect()
            }
        }
        retryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: Helpers

    /// `https://host[/path]` without a trailing `/mcp` or `/`; http only for localhost (wrangler dev).
    static func baseURL(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix("/mcp") { s.removeLast(4) }
        guard let url = URL(string: s), let host = url.host, !host.isEmpty, url.user == nil else { return nil }
        if url.scheme == "https" { return url }
        if url.scheme == "http", host == "localhost" || host == "127.0.0.1" { return url }
        return nil
    }

    private static func newSecret() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// The Mac secret in the login Keychain. Dev and installed builds keep separate items.
    private enum Keychain {
        static var service: String { "dev.jbacule.AgentTiles.duet-gateway" + (AppPaths.isDev ? ".dev" : "") }
        static let account = "mac-secret"

        static func read() -> String? {
            let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                        kSecAttrAccount as String: account, kSecReturnData as String: true,
                                        kSecMatchLimit as String: kSecMatchLimitOne]
            var out: AnyObject?
            guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        }

        static func write(_ secret: String) {
            delete()
            let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                       kSecAttrAccount as String: account, kSecValueData as String: Data(secret.utf8),
                                       kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
            let status = SecItemAdd(item as CFDictionary, nil)
            if status != errSecSuccess { gatewayLog.error("keychain write failed: \(status)") }
        }

        static func delete() {
            let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                        kSecAttrAccount as String: account]
            SecItemDelete(query as CFDictionary)
        }
    }
}
