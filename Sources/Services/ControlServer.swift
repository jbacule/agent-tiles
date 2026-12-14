import Foundation

/// Where an MCP request came from. `.remote` is Claude Duet through the gateway (`GatewayClient`): it sees only
/// `DuetTools`, never the local tools.
enum ControlTransport {
    case local, remote
}

/// A local MCP server so an outside controller (Jasper, or any Claude Code session) can see and steer agents.
///
/// Transport: a Unix socket (`<support folder>/mcp.sock`, mode 0600) speaking MCP's stdio framing, one JSON-RPC
/// message per line. Claude Code starts `<support folder>/mcp/agent-tiles-mcp`, which pipes stdin/stdout to the
/// socket with `nc -U`, so no separate helper binary is needed. Dev and installed builds each have their own.
///
/// Off by default (Settings → General). Tools are in `ControlTools`; they expose metadata only (see there).
@MainActor
enum ControlServer {
    private static let enabledKey = "mcp.enabled"
    private static weak var store: AppStore?
    private static var listener: SocketListener?

    static var socketURL: URL { AppPaths.supportDirectory.appendingPathComponent("mcp.sock") }
    static var bridgeURL: URL { AppPaths.supportDirectory.appendingPathComponent("mcp/agent-tiles-mcp") }
    static var serverName: String { AppPaths.isDev ? "agent-tiles-dev" : "agent-tiles" }

    /// Command to register the server with Claude Code (user scope, so every project sees it).
    static var addCommand: String {
        "claude mcp add --scope user \(serverName) -- \"\(bridgeURL.path)\""
    }

    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: enabledKey)
            if newValue { start() } else if !chatInUse { stop() }
        }
    }

    /// The Brain chat talks to the app through this server too, so it runs while the chat is used even when
    /// the setting (for outside controllers) is off.
    private static var chatInUse = false

    static func keepRunningForChat() {
        chatInUse = true
        start()
    }

    static var isRunning: Bool { listener != nil }

    static func install(on store: AppStore) {
        self.store = store
        if isEnabled { start() }
    }

    private static func start() {
        guard listener == nil else { return }
        writeBridge()
        listener = SocketListener(path: socketURL.path) { line in
            await handle(line)
        }
        if listener == nil { NSLog("Agent Tiles: couldn't open the MCP socket at \(socketURL.path)") }
    }

    private static func stop() {
        listener?.close()
        listener = nil
    }

    private static func writeBridge() {
        let script = """
        #!/bin/sh
        # Agent Tiles MCP bridge: Claude Code talks MCP over stdio; this pipes it to the running app's socket.
        # Written by Agent Tiles; edits are overwritten.
        sock="\(socketURL.path)"
        if [ ! -S "$sock" ]; then
          echo "Agent Tiles isn't running, or Settings > General > Control via MCP is off." >&2
          exit 1
        fi
        exec /usr/bin/nc -U "$sock"

        """
        let fm = FileManager.default
        try? fm.createDirectory(at: bridgeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = Data(script.utf8)
        if (try? Data(contentsOf: bridgeURL)) != data { try? data.write(to: bridgeURL, options: .atomic) }
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bridgeURL.path)
    }

    // MARK: JSON-RPC

    /// Handles one incoming line; returns the reply line, or nil for notifications.
    static func handle(_ line: String, transport: ControlTransport = .local) async -> String? {
        guard let data = line.data(using: .utf8),
              let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        guard let id = message["id"] else { return nil }   // notifications (e.g. notifications/initialized)
        let method = message["method"] as? String ?? ""
        let params = message["params"] as? [String: Any] ?? [:]

        func reply(_ result: Any) -> String? { encode(["jsonrpc": "2.0", "id": id, "result": result]) }
        func failure(_ code: Int, _ text: String) -> String? {
            encode(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": text]])
        }

        if transport == .remote {
            return await handleRemote(method: method, params: params, reply: reply, failure: failure)
        }

        switch method {
        case "initialize":
            return reply([
                "protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": serverName, "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"],
                "instructions": ControlTools.instructions,
            ])
        case "ping":
            return reply([String: Any]())
        case "tools/list":
            return reply(["tools": ControlTools.definitions])
        case "tools/call":
            guard let store else { return failure(-32603, "Agent Tiles isn't ready.") }
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            let result = await ControlTools.callAsync(name, args, store: store)
            let text: String
            switch result {
            case .success(let value):
                let data = (try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
                text = String(decoding: data, as: UTF8.self)
            case .failure(let error):
                text = error.message
            }
            var body: [String: Any] = ["content": [["type": "text", "text": text]]]
            if case .failure = result { body["isError"] = true }
            return reply(body)
        default:
            return failure(-32601, "Method not found: \(method)")
        }
    }

    /// Claude Duet's side: `DuetTools` only, every call written to the audit log.
    private static func handleRemote(method: String, params: [String: Any], reply: (Any) -> String?,
                                     failure: (Int, String) -> String?) async -> String? {
        switch method {
        case "initialize":
            return reply([
                "protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "agent-tiles", "title": "Agent Tiles",
                               "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"],
                "instructions": DuetTools.instructions,
            ])
        case "ping":
            return reply([String: Any]())
        case "tools/list":
            return reply(["tools": DuetTools.definitions])
        case "tools/call":
            guard let store else { return failure(-32603, "Agent Tiles isn't ready.") }
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            let result = await DuetTools.call(name, args, store: store)
            DuetAudit.append(result.audit)
            var text = result.text
            var body: [String: Any] = [:]
            if let json = result.json,
               let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
                text += "\n\n" + String(decoding: data, as: UTF8.self)
                body["structuredContent"] = json
            }
            body["content"] = [["type": "text", "text": text]]
            if result.isError { body["isError"] = true }
            return reply(body)
        default:
            return failure(-32601, "Method not found: \(method)")
        }
    }

    private static func encode(_ object: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

/// A listening Unix socket. Each connection reads newline-delimited messages and writes back replies.
/// I/O runs on a private queue; `handler` is awaited for each line in order.
final class SocketListener: @unchecked Sendable {
    typealias Handler = @Sendable (String) async -> String?

    private let fd: Int32
    private let path: String
    private let queue = DispatchQueue(label: "agent-tiles.mcp")
    private let source: DispatchSourceRead
    private var connections: [Int32: Connection] = [:]

    init?(path: String, handler: @escaping Handler) {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else { Darwin.close(fd); return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in bytes.enumerated() { buf[i] = b }
        }
        unlink(path)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 8) == 0 else {
            Darwin.close(fd); unlink(path); return nil
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        self.fd = fd
        self.path = path
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.accept(handler) }
        source.resume()
    }

    private func accept(_ handler: @escaping Handler) {
        while true {
            let client = Darwin.accept(fd, nil, nil)
            guard client >= 0 else { return }
            // Accepted sockets inherit O_NONBLOCK on macOS; replies are written blocking.
            _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
            var on: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            let connection = Connection(fd: client, queue: queue, handler: handler) { [weak self] in
                self?.connections[client] = nil
            }
            connections[client] = connection
        }
    }

    func close() {
        queue.sync {
            source.cancel()
            connections.values.forEach { $0.close() }
            connections.removeAll()
            Darwin.close(fd)
            unlink(path)
        }
    }

    private final class Connection: @unchecked Sendable {
        private let fd: Int32
        private let queue: DispatchQueue
        private let source: DispatchSourceRead
        private var buffer = Data()
        private var pending: [String] = []
        private var busy = false
        private var closed = false
        private let handler: Handler
        private let onClose: () -> Void

        init(fd: Int32, queue: DispatchQueue, handler: @escaping Handler, onClose: @escaping () -> Void) {
            self.fd = fd
            self.queue = queue
            self.handler = handler
            self.onClose = onClose
            source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in self?.read() }
            source.resume()
        }

        private func read() {
            var chunk = [UInt8](repeating: 0, count: 65536)
            let n = Darwin.read(fd, &chunk, chunk.count)
            guard n > 0 else { close(); return }
            buffer.append(contentsOf: chunk[0..<n])
            while let nl = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex...nl)
                if !line.trimmingCharacters(in: .whitespaces).isEmpty { pending.append(line) }
            }
            if buffer.count > 4_000_000 { close(); return }   // a runaway line
            drain()
        }

        /// Handles queued lines one at a time, so replies keep the order requests came in.
        private func drain() {
            guard !busy, !closed, !pending.isEmpty else { return }
            busy = true
            let line = pending.removeFirst()
            let handler = handler
            Task {
                let reply = await handler(line)
                self.queue.async {
                    if let reply { self.write(reply + "\n") }
                    self.busy = false
                    self.drain()
                }
            }
        }

        private func write(_ text: String) {
            guard !closed else { return }
            let bytes = Array(text.utf8)
            var offset = 0
            while offset < bytes.count {
                let n = bytes[offset...].withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
                if n < 0 { if errno == EINTR || errno == EAGAIN { continue }; close(); return }
                offset += n
            }
        }

        func close() {
            guard !closed else { return }
            closed = true
            source.cancel()
            Darwin.close(fd)
            onClose()
        }
    }
}
