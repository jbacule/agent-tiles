import Foundation
import Observation

/// The Brain chat: one conversation with a Claude Code process that can see and steer every profile, project and
/// agent (through the app's own MCP tools) and search the Session Brain.
///
/// Runs `claude -p` in stream-json mode in `<support folder>/brain-chat/`, on the Claude account of the profile
/// picked in the chat header. The process stays alive between messages and is resumed (`--resume`) after the app
/// restarts. The header's scope is All Profiles (the default: runs on the account the `claude` command uses) or
/// one profile (runs on that profile's account and focuses on it). Its own notes about the user live in `brain-chat/memory/`, which it may edit; everything else it may
/// only read. Messages are kept in `brain-chat/history.json`.
@MainActor
@Observable
final class BrainChat {
    static let shared = BrainChat()

    struct Item: Identifiable, Codable, Equatable {
        enum Kind: String, Codable { case user, assistant, tool, error, note }
        var id = UUID()
        var kind: Kind
        var text: String
        var done = true
        var failed = false
    }

    private(set) var items: [Item] = []
    private(set) var isBusy = false
    /// nil is All Profiles; otherwise the one profile the chat focuses on and whose account it runs on.
    private(set) var scopeProfileID: UUID?

    @ObservationIgnored weak var store: AppStore?
    @ObservationIgnored private var sessionID: String?
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var input: FileHandle?
    @ObservationIgnored private var stderrTail = ""
    @ObservationIgnored private var streamingIndex: Int?
    @ObservationIgnored private var streamedThisMessage = false
    @ObservationIgnored private var toolItems: [String: UUID] = [:]

    static var folder: URL { AppPaths.supportDirectory.appendingPathComponent("brain-chat", isDirectory: true) }
    private static var historyURL: URL { folder.appendingPathComponent("history.json") }
    private static let scopeKey = "brain.chat.scope"
    private static let sessionKey = "brain.chat.sessionID"
    private static let serverName = "agent-tiles"

    private init() {
        scopeProfileID = UserDefaults.standard.string(forKey: Self.scopeKey).flatMap(UUID.init)
        sessionID = UserDefaults.standard.string(forKey: Self.sessionKey)
        if let data = try? Data(contentsOf: Self.historyURL),
           let saved = try? JSONDecoder().decode([Item].self, from: data) {
            items = saved.map { var i = $0; i.done = true; return i }
        }
    }

    // MARK: Account

    /// The scope's profile if it still exists; nil means All Profiles.
    func scope(in store: AppStore) -> UUID? {
        scopeProfileID.flatMap { store.profile($0) != nil ? $0 : nil }
    }

    func selectScope(_ id: UUID?) {
        let before = store.flatMap { scope(in: $0) }
        scopeProfileID = id
        UserDefaults.standard.set(id?.uuidString, forKey: Self.scopeKey)
        guard before != id else { return }
        // A conversation belongs to one account and focus, so switching starts a new one.
        endProcess()
        setSession(nil)
        if !items.isEmpty {
            let name = id.flatMap { store?.profile($0)?.name }
            append(Item(kind: .note, text: name.map { "New conversation focused on \($0)" } ?? "New conversation across all profiles"))
            save()
        }
    }

    // MARK: Conversation

    func send(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isBusy else { return }
        append(Item(kind: .user, text: text))
        isBusy = true
        guard ensureProcess() else {
            isBusy = false
            save()
            return
        }
        let line: [String: Any] = ["type": "user", "message": ["role": "user", "content": text]]
        guard var data = try? JSONSerialization.data(withJSONObject: line) else { return }
        data.append(UInt8(ascii: "\n"))
        do { try input?.write(contentsOf: data) } catch {
            fail("Couldn't reach Claude: \(error.localizedDescription)")
        }
    }

    /// Stops the current reply. The conversation continues from where it was on the next message.
    func stop() {
        guard isBusy else { return }
        endProcess()
        finishTurn()
        append(Item(kind: .note, text: "Stopped"))
        save()
    }

    func newConversation() {
        endProcess()
        setSession(nil)
        items = []
        isBusy = false
        save()
    }

    // MARK: Process

    private func ensureProcess() -> Bool {
        if let process, process.isRunning { return true }
        guard let store else { return false }
        let scoped = scope(in: store).flatMap(store.profile)
        guard let claude = Self.claudeExecutable() else {
            fail("Couldn't find the claude command. Install Claude Code, then try again.")
            return false
        }
        Self.prepareFolder()
        ControlServer.keepRunningForChat()

        let mcp: [String: Any] = ["mcpServers": [Self.serverName: ["command": ControlServer.bridgeURL.path]]]
        let mcpJSON = (try? JSONSerialization.data(withJSONObject: mcp)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        var args = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                    "--include-partial-messages",
                    "--strict-mcp-config", "--mcp-config", mcpJSON,
                    "--add-dir", SessionBrain.folder.path,
                    "--allowedTools", "mcp__\(Self.serverName)", "Read", "Glob", "Grep",
                    "Edit(./memory/**)", "Write(./memory/**)",
                    "--disallowedTools", "Bash"]
        if let scoped {
            args += ["--append-system-prompt",
                     "Focus: the \"\(scoped.name)\" profile (profile_id \(scoped.id.uuidString)). Pass this profile_id to "
                        + "tools that take one, and in history tools use its account. Look at other profiles only when asked."]
        }
        if let sessionID { args += ["--resume", sessionID] }

        let p = Process()
        p.executableURL = claude
        p.arguments = args
        p.currentDirectoryURL = Self.folder
        var env = ProcessInfo.processInfo.environment
        env["CLAUDE_CONFIG_DIR"] = nil
        env["AGENT_TILES_APP"] = nil
        env["AGENT_TILES_TERMINAL"] = nil
        let dir = scoped.map { store.claudeDirectory(forProfile: $0.id) } ?? ClaudeAccounts.commandDirectory
        if let value = ClaudeAccounts.environmentValue(for: dir) { env["CLAUDE_CONFIG_DIR"] = value }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        env["PATH"] = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", env["PATH"] ?? "/usr/bin:/bin"]
            .joined(separator: ":")
        p.environment = env

        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        p.standardInput = stdin
        p.standardOutput = stdout
        p.standardError = stderr

        // Main queue, not a Task per line: events must be handled in order.
        let reader = LineReader { [weak self] line in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(line) } }
        }
        stdout.fileHandleForReading.readabilityHandler = { h in reader.feed(h.availableData) }
        stderr.fileHandleForReading.readabilityHandler = { [weak self] h in
            let text = String(decoding: h.availableData, as: UTF8.self)
            Task { @MainActor in
                guard let self else { return }
                self.stderrTail = String((self.stderrTail + text).suffix(600))
            }
        }
        p.terminationHandler = { [weak self] ended in
            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.processEnded(ended) } }
        }
        stderrTail = ""
        do { try p.run() } catch {
            fail("Couldn't start Claude: \(error.localizedDescription)")
            return false
        }
        process = p
        input = stdin.fileHandleForWriting
        return true
    }

    private func endProcess() {
        guard let p = process else { return }
        process = nil
        input = nil
        if p.isRunning { p.terminate() }
    }

    private func processEnded(_ p: Process) {
        // A process replaced or stopped on purpose has already been forgotten.
        guard p === process else { return }
        process = nil
        input = nil
        if isBusy {
            let why = stderrTail.trimmingCharacters(in: .whitespacesAndNewlines)
            fail(why.isEmpty ? "Claude stopped unexpectedly." : "Claude stopped: \(why)")
            // A session that can't be resumed would fail every time.
            if why.localizedCaseInsensitiveContains("session") { setSession(nil) }
        }
    }

    // MARK: Events

    private func handle(_ line: Data) {
        guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let type = obj["type"] as? String else { return }
        // Subagent traffic is left out; its tool call shows as one row.
        if let parent = obj["parent_tool_use_id"] as? String, !parent.isEmpty { return }
        let isInit = type == "system" && obj["subtype"] as? String == "init"
        if isInit || type == "result", let id = obj["session_id"] as? String, !id.isEmpty, id != sessionID {
            setSession(id)
        }

        switch type {
        case "stream_event":
            guard let event = obj["event"] as? [String: Any] else { return }
            streamEvent(event)
        case "assistant":
            guard let content = (obj["message"] as? [String: Any])?["content"] as? [[String: Any]] else { return }
            for block in content {
                switch block["type"] as? String {
                case "text" where !streamedThisMessage:
                    if let t = block["text"] as? String, !t.isEmpty { append(Item(kind: .assistant, text: t)) }
                case "tool_use":
                    guard let id = block["id"] as? String, !Self.hiddenTools.contains(block["name"] as? String ?? "") else { continue }
                    let label = Self.toolLabel(block["name"] as? String ?? "", input: block["input"] as? [String: Any])
                    if let itemID = toolItems[id], let i = items.firstIndex(where: { $0.id == itemID }) {
                        items[i].text = label
                    } else {
                        let item = Item(kind: .tool, text: label, done: false)
                        toolItems[id] = item.id
                        append(item)
                    }
                default: break
                }
            }
            streamedThisMessage = false
        case "user":
            guard let content = (obj["message"] as? [String: Any])?["content"] as? [[String: Any]] else { return }
            for block in content where block["type"] as? String == "tool_result" {
                guard let id = block["tool_use_id"] as? String, let itemID = toolItems[id],
                      let i = items.firstIndex(where: { $0.id == itemID }) else { continue }
                items[i].done = true
                items[i].failed = block["is_error"] as? Bool == true
            }
        case "result":
            if obj["is_error"] as? Bool == true || (obj["subtype"] as? String).map({ $0 != "success" }) == true {
                let message = (obj["result"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    ?? (obj["errors"] as? [String])?.joined(separator: " ")
                    ?? "Something went wrong."
                append(Item(kind: .error, text: message))
            }
            finishTurn()
            save()
        default:
            break
        }
    }

    private func streamEvent(_ event: [String: Any]) {
        switch event["type"] as? String {
        case "message_start":
            streamedThisMessage = false
            streamingIndex = nil
        case "content_block_start":
            guard let block = event["content_block"] as? [String: Any] else { return }
            switch block["type"] as? String {
            case "text":
                streamedThisMessage = true
                append(Item(kind: .assistant, text: block["text"] as? String ?? "", done: false))
                streamingIndex = items.count - 1
            case "tool_use":
                guard let id = block["id"] as? String, !Self.hiddenTools.contains(block["name"] as? String ?? "") else {
                    streamingIndex = nil
                    return
                }
                let item = Item(kind: .tool, text: Self.toolLabel(block["name"] as? String ?? "", input: nil), done: false)
                toolItems[id] = item.id
                append(item)
                streamingIndex = nil
            default:
                streamingIndex = nil
            }
        case "content_block_delta":
            guard let i = streamingIndex, i < items.count,
                  let delta = event["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
                  let t = delta["text"] as? String else { return }
            items[i].text += t
        case "content_block_stop":
            if let i = streamingIndex, i < items.count { items[i].done = true }
            streamingIndex = nil
        default:
            break
        }
    }

    // MARK: Helpers

    private func append(_ item: Item) { items.append(item) }

    private func fail(_ message: String) {
        append(Item(kind: .error, text: message))
        finishTurn()
        save()
    }

    private func finishTurn() {
        isBusy = false
        streamingIndex = nil
        streamedThisMessage = false
        for i in items.indices where !items[i].done { items[i].done = true }
        // Empty text blocks (a reply that was only tool calls) aren't worth a row.
        items.removeAll { $0.kind == .assistant && $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        toolItems = [:]
    }

    private func setSession(_ id: String?) {
        sessionID = id
        UserDefaults.standard.set(id, forKey: Self.sessionKey)
    }

    private func save() {
        let recent = Array(items.suffix(400))
        guard let data = try? JSONEncoder().encode(recent) else { return }
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        try? data.write(to: Self.historyURL, options: .atomic)
    }

    /// Housekeeping steps that aren't worth a row.
    private static let hiddenTools: Set<String> = ["ToolSearch", "TodoWrite"]

    /// Short past-tense line for a tool row.
    static func toolLabel(_ name: String, input: [String: Any]?) -> String {
        let tool = name.hasPrefix("mcp__") ? String(name.split(separator: "__").last ?? "") : name
        let file = (input?["file_path"] as? String).map { ($0 as NSString).lastPathComponent }
        switch tool {
        case "list_profiles": return "Checked profiles and usage"
        case "list_projects": return "Listed projects"
        case "list_agents": return "Checked agents"
        case "start_session": return "Started a session"
        case "send_prompt": return "Sent a prompt to an agent"
        case "answer_permission":
            return (input?["decision"] as? String) == "deny" ? "Denied a permission prompt" : "Allowed a permission prompt"
        case "show_agent": return "Showed an agent"
        case "show_profile": return "Showed a profile"
        case "session_overview": return "Looked over session history"
        case "search_sessions":
            if let q = input?["query"] as? String, !q.isEmpty { return "Searched sessions for “\(q)”" }
            return "Searched sessions"
        case "Read": return "Read " + (file ?? "a file")
        case "Edit", "Write", "MultiEdit": return "Updated " + (file ?? "memory")
        case "Grep", "Glob": return "Searched files"
        case "Task", "Agent": return "Ran a helper agent"
        default: return tool
        }
    }

    // MARK: Folder and executable

    /// `brain-chat/CLAUDE.md` (rewritten each start) and the starting memory files (kept once written).
    private static func prepareFolder() {
        let fm = FileManager.default
        let memory = folder.appendingPathComponent("memory", isDirectory: true)
        try? fm.createDirectory(at: memory, withIntermediateDirectories: true)
        let instructions = Data(BrainInstructions.claudeMD(brainFolder: SessionBrain.folder.path).utf8)
        let md = folder.appendingPathComponent("CLAUDE.md")
        if (try? Data(contentsOf: md)) != instructions { try? instructions.write(to: md, options: .atomic) }
        for (name, body) in BrainInstructions.memoryFiles {
            let url = memory.appendingPathComponent(name)
            if !fm.fileExists(atPath: url.path) { try? Data(body.utf8).write(to: url) }
        }
    }

    private static var cachedExecutable: URL?

    static func claudeExecutable() -> URL? {
        if let cachedExecutable { return cachedExecutable }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = ["\(home)/.local/bin/claude", "\(home)/.claude/local/claude",
                          "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        var found = candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
        if found == nil {
            // Ask a login shell, for installs elsewhere on PATH.
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/zsh")
            p.arguments = ["-lc", "command -v claude"]
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            if (try? p.run()) != nil {
                p.waitUntilExit()
                let path = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path) { found = path }
            }
        }
        cachedExecutable = found.map { URL(fileURLWithPath: $0) }
        return cachedExecutable
    }
}

/// Splits a byte stream into lines. Called from the pipe's reader queue.
private final class LineReader: @unchecked Sendable {
    private var buffer = Data()
    private let lock = NSLock()
    private let onLine: (Data) -> Void

    init(onLine: @escaping (Data) -> Void) { self.onLine = onLine }

    func feed(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        buffer.append(data)
        var lines: [Data] = []
        while let nl = buffer.firstIndex(of: UInt8(ascii: "\n")) {
            let line = buffer[buffer.startIndex..<nl]
            if !line.isEmpty { lines.append(Data(line)) }
            buffer.removeSubrange(buffer.startIndex...nl)
        }
        lock.unlock()
        lines.forEach(onLine)
    }
}
