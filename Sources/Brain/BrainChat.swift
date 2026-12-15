import Foundation
import Observation

/// Agent Tiles Assistant: conversations with a Claude Code process that can see and steer every profile, project
/// and agent (through the app's own MCP tools) and search the Session Brain.
///
/// Runs `claude -p` in stream-json mode in `<support folder>/brain-chat/`. The process stays alive between messages
/// and is resumed (`--resume`) after a restart or when an older conversation is reopened. Each conversation has a
/// scope: All Profiles (runs on the account the `claude` command uses) or one profile (runs on that profile's
/// account and focuses on it). Its own notes about the user live in `brain-chat/memory/`, which it may edit;
/// everything else it may only read.
///
/// Conversations are saved one file each in `brain-chat/conversations/<id>.json`, with a small `index.json` of
/// titles and search text, so the history list stays quick however long it gets.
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

    /// A saved conversation as listed in the history.
    struct Conversation: Identifiable, Codable, Equatable {
        var id: UUID
        var title: String
        /// The user renamed it; the title no longer follows the first message.
        var renamed = false
        var scopeProfileID: UUID?
        var sessionID: String?
        /// Model and effort ("" is the account's own default); nil in chats saved before these existed.
        var model: String?
        var effort: String?
        /// Account folder the chat's Claude session lives in, fixed once it starts (a session can only be
        /// resumed on its own account).
        var accountPath: String?
        var created: Date
        var updated: Date
        /// Lowercased text of the user's messages (capped), for search.
        var searchText: String
    }

    private struct ConversationFile: Codable {
        var conversation: Conversation
        var items: [Item]
    }

    private(set) var items: [Item] = []
    private(set) var isBusy = false
    /// The open conversation's scope: nil is All Profiles; otherwise the one profile it focuses on and whose
    /// account it runs on.
    private(set) var scopeProfileID: UUID?
    /// Saved conversations, most recently used first.
    private(set) var conversations: [Conversation] = []
    private(set) var currentID = UUID()
    /// The open chat's model and effort ("" is the account's own default).
    private(set) var model = AssistantSettings.model
    private(set) var effort = AssistantSettings.effort
    @ObservationIgnored private var accountPath: String?

    @ObservationIgnored weak var store: AppStore?
    @ObservationIgnored private var sessionID: String?
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var input: FileHandle?
    @ObservationIgnored private var stderrTail = ""
    @ObservationIgnored private var streamingIndex: Int?
    @ObservationIgnored private var streamedThisMessage = false
    @ObservationIgnored private var toolItems: [String: UUID] = [:]

    static var folder: URL { AppPaths.supportDirectory.appendingPathComponent("brain-chat", isDirectory: true) }
    private static var conversationsFolder: URL { folder.appendingPathComponent("conversations", isDirectory: true) }
    private static var indexURL: URL { conversationsFolder.appendingPathComponent("index.json") }
    private static func fileURL(_ id: UUID) -> URL { conversationsFolder.appendingPathComponent("\(id.uuidString).json") }
    /// Scope for new conversations: the last one picked.
    private static let scopeKey = "brain.chat.scope"
    private static let currentKey = "brain.chat.current"
    private static let serverName = "agent-tiles"
    private static let titleLength = 60
    private static let searchLength = 4000

    private init() {
        scopeProfileID = UserDefaults.standard.string(forKey: Self.scopeKey).flatMap(UUID.init)
        conversations = Self.loadIndex()
        migrateSingleHistory()
        if let id = UserDefaults.standard.string(forKey: Self.currentKey).flatMap(UUID.init),
           conversations.contains(where: { $0.id == id }) {
            load(id)
        }
    }

    // MARK: Scope

    /// The scope's profile if it still exists; nil means All Profiles.
    func scope(in store: AppStore) -> UUID? {
        scopeProfileID.flatMap { store.profile($0) != nil ? $0 : nil }
    }

    /// A conversation belongs to one account and focus, so picking another scope starts a new conversation
    /// (the current one stays in the history).
    func selectScope(_ id: UUID?) {
        UserDefaults.standard.set(id?.uuidString, forKey: Self.scopeKey)
        let before = store.flatMap { scope(in: $0) }
        guard before != id else { return }
        if items.isEmpty {
            endProcess()
            isBusy = false
            scopeProfileID = id
            sessionID = nil
            accountPath = nil
        } else {
            newConversation()
        }
    }

    // MARK: Conversation

    func send(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isBusy else { return }
        append(Item(kind: .user, text: text))
        isBusy = true
        save()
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

    /// A slash command answered by the app itself: the typed command and its reply, kept in the history but
    /// never sent to Claude. With `done: false` the reply shows as in progress until `finishLocal`.
    @discardableResult
    func appendLocal(command: String, reply: String, done: Bool = true) -> UUID {
        append(Item(kind: .user, text: command))
        let item = Item(kind: .assistant, text: reply, done: done)
        append(item)
        save()
        return item.id
    }

    func finishLocal(_ id: UUID, reply: String) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].text = reply
        items[i].done = true
        save()
    }

    /// Stops the current reply. The conversation continues from where it was on the next message.
    func stop() {
        guard isBusy else { return }
        endProcess()
        finishTurn()
        append(Item(kind: .note, text: "Stopped"))
        save()
    }

    /// Starts an empty conversation with the last-picked scope. It's saved once it has a message.
    func newConversation() {
        leaveCurrent()
        currentID = UUID()
        items = []
        sessionID = nil
        accountPath = nil
        model = AssistantSettings.model
        effort = AssistantSettings.effort
        scopeProfileID = UserDefaults.standard.string(forKey: Self.scopeKey).flatMap(UUID.init)
        UserDefaults.standard.removeObject(forKey: Self.currentKey)
    }

    /// Reopens a saved conversation. The next message resumes its Claude session on its own account.
    func open(_ id: UUID) {
        guard id != currentID, conversations.contains(where: { $0.id == id }) else { return }
        leaveCurrent()
        load(id)
    }

    /// Changes the open chat's model or effort. The next message resumes the same session with it.
    func setModel(_ value: String) {
        guard value != model, !isBusy else { return }
        model = value
        endProcess()
        save()
    }

    func setEffort(_ value: String) {
        guard value != effort, !isBusy else { return }
        effort = value
        endProcess()
        save()
    }

    func rename(_ id: UUID, to title: String) {
        let clean = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !clean.isEmpty, let i = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[i].title = clean
        conversations[i].renamed = true
        if var file = Self.readFile(id) {
            file.conversation = conversations[i]
            Self.write(file)
        }
        saveIndex()
    }

    /// Removes a conversation from the history. Its Claude transcript stays in the account folder.
    func delete(_ id: UUID) {
        if id == currentID { newConversation() }
        conversations.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: Self.fileURL(id))
        saveIndex()
    }

    /// The account folder the open chat runs on (or will, once it starts).
    func accountDirectory(in store: AppStore) -> URL {
        accountPath.map { ClaudeAccounts.resolve($0) }
            ?? scope(in: store).map { store.claudeDirectory(forProfile: $0) }
            ?? AssistantSettings.accountDirectory
    }

    var currentTitle: String? { conversations.first { $0.id == currentID }?.title }

    private func leaveCurrent() {
        endProcess()
        if isBusy { finishTurn() }
        save()
    }

    private func load(_ id: UUID) {
        guard let file = Self.readFile(id) else { return }
        currentID = id
        items = file.items.map { var i = $0; i.done = true; return i }
        sessionID = file.conversation.sessionID
        scopeProfileID = file.conversation.scopeProfileID
        accountPath = file.conversation.accountPath
        model = file.conversation.model ?? AssistantSettings.model
        effort = file.conversation.effort ?? AssistantSettings.effort
        isBusy = false
        UserDefaults.standard.set(id.uuidString, forKey: Self.currentKey)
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
        if !model.isEmpty { args += ["--model", model] }
        if !effort.isEmpty { args += ["--effort", effort] }
        if let sessionID { args += ["--resume", sessionID] }

        let p = Process()
        p.executableURL = claude
        p.arguments = args
        p.currentDirectoryURL = Self.folder
        var env = ProcessInfo.processInfo.environment
        env["CLAUDE_CONFIG_DIR"] = nil
        env["AGENT_TILES_APP"] = nil
        env["AGENT_TILES_TERMINAL"] = nil
        // A started chat stays on its account; a new one takes its profile's account, or Settings → Assistant's.
        let dir = accountPath.map { ClaudeAccounts.resolve($0) }
            ?? scoped.map { store.claudeDirectory(forProfile: $0.id) }
            ?? AssistantSettings.accountDirectory
        accountPath = ClaudeAccounts.displayPath(dir)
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
        // Lines from a process that was since replaced (another conversation opened) are dropped.
        let reader = LineReader { [weak self, weak p] line in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let p, self.process === p else { return }
                    self.handle(line)
                }
            }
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
    }

    // MARK: Storage

    /// Writes the open conversation (once it has a message) and its index entry.
    private func save() {
        guard items.contains(where: { $0.kind == .user }) else { return }
        let now = Date()
        var conversation = conversations.first { $0.id == currentID }
            ?? Conversation(id: currentID, title: "", scopeProfileID: scopeProfileID, created: now, updated: now,
                            searchText: "")
        let userText = items.filter { $0.kind == .user }.map(\.text)
        if !conversation.renamed, let first = userText.first {
            let line = first.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            conversation.title = line.count > Self.titleLength ? String(line.prefix(Self.titleLength - 1)) + "…" : line
        }
        conversation.scopeProfileID = scopeProfileID
        conversation.sessionID = sessionID
        conversation.model = model
        conversation.effort = effort
        conversation.accountPath = accountPath
        conversation.updated = now
        conversation.searchText = String(userText.joined(separator: " ").lowercased().prefix(Self.searchLength))

        conversations.removeAll { $0.id == currentID }
        conversations.insert(conversation, at: 0)
        Self.write(ConversationFile(conversation: conversation, items: Array(items.suffix(400))))
        saveIndex()
        UserDefaults.standard.set(currentID.uuidString, forKey: Self.currentKey)
    }

    private func saveIndex() {
        try? FileManager.default.createDirectory(at: Self.conversationsFolder, withIntermediateDirectories: true)
        guard let data = try? Self.encoder.encode(conversations) else { return }
        try? data.write(to: Self.indexURL, options: .atomic)
    }

    private static func loadIndex() -> [Conversation] {
        if let data = try? Data(contentsOf: indexURL), let list = try? decoder.decode([Conversation].self, from: data) {
            return list.sorted { $0.updated > $1.updated }
        }
        // No index (first run, or it was lost): rebuild it from the conversation files.
        let files = (try? FileManager.default.contentsOfDirectory(at: conversationsFolder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" && $0.lastPathComponent != "index.json" }
            .compactMap { url in (try? Data(contentsOf: url)).flatMap { try? decoder.decode(ConversationFile.self, from: $0) } }
            .map(\.conversation)
            .sorted { $0.updated > $1.updated }
    }

    private static func readFile(_ id: UUID) -> ConversationFile? {
        (try? Data(contentsOf: fileURL(id))).flatMap { try? decoder.decode(ConversationFile.self, from: $0) }
    }

    private static func write(_ file: ConversationFile) {
        try? FileManager.default.createDirectory(at: conversationsFolder, withIntermediateDirectories: true)
        guard let data = try? encoder.encode(file) else { return }
        try? data.write(to: fileURL(file.conversation.id), options: .atomic)
    }

    /// Before history existed there was one conversation in `history.json`; it becomes the first saved one.
    private func migrateSingleHistory() {
        let old = Self.folder.appendingPathComponent("history.json")
        guard let data = try? Data(contentsOf: old),
              let saved = try? JSONDecoder().decode([Item].self, from: data) else { return }
        if !saved.isEmpty {
            currentID = UUID()
            items = saved.map { var i = $0; i.done = true; return i }
            sessionID = UserDefaults.standard.string(forKey: "brain.chat.sessionID")
            save()
        }
        try? FileManager.default.removeItem(at: old)
        UserDefaults.standard.removeObject(forKey: "brain.chat.sessionID")
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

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
        case "list_sessions": return "Listed sessions"
        case "resume_session": return "Opened a session"
        case "stop_session": return "Stopped a session"
        case "add_project": return "Added a project"
        case "create_profile": return "Created a profile"
        case "show_profile": return "Showed a profile"
        case "clear_done_agents": return "Cleared done agents"
        case "list_agent_files": return "Looked at agents' files"
        case "trash_agent_files": return "Moved files to the Trash"
        case "clean_up_agent_files":
            return (input?["dry_run"] as? Bool) == true ? "Checked what Clean Up would take" : "Cleaned up agents' files"
        case "list_worktrees": return "Checked worktrees"
        case "cleanup_recommendations": return "Analyzed disk space and what's safe to delete"
        case "remove_worktree": return "Removed a worktree"
        case "remove_worktrees":
            return (input?["dry_run"] as? Bool) == true ? "Checked which worktrees would be removed" : "Removed worktrees"
        case "list_tasks": return "Checked tasks"
        case "start_task": return "Started a task"
        case "get_task": return "Checked a task"
        case "wait_for_task": return "Followed a task"
        case "continue_task": return "Sent a follow-up to a task"
        case "stop_task": return "Stopped a task"
        case "list_channels": return "Checked channels"
        case "read_channel":
            return (input?["channel"] as? String).flatMap { UUID(uuidString: $0) == nil ? "Read #\(ChannelNames.clean($0))" : nil }
                ?? "Read a channel"
        case "create_channel":
            return (input?["name"] as? String).map { "Created #\(ChannelNames.clean($0))" } ?? "Created a channel"
        case "post_to_channel":
            return (input?["channel"] as? String).flatMap { UUID(uuidString: $0) == nil ? "Posted to #\(ChannelNames.clean($0))" : nil }
                ?? "Posted to a channel"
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
