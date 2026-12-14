import AppKit
import SwiftTerm

/// Creates the PTY backend and sets `store.backend`.
enum TerminalLayer {
    /// Strong reference; `AppStore.backend` is weak.
    @MainActor private(set) static var backend: PTYBackend?

    @MainActor static func install(on store: AppStore) {
        let backend = PTYBackend(store: store)
        Self.backend = backend
        store.backend = backend
        let scroll = TerminalScrollMonitor()
        scroll.start()
        Self.scrollMonitor = scroll
        TerminalFontSize.installKeyMonitor()
    }

    @MainActor private static var scrollMonitor: TerminalScrollMonitor?
}

/// Runs one SwiftTerm `LocalProcessTerminalView` per terminal. Views stay in the registry (and keep their
/// process and scrollback) whether or not a pane shows them.
@MainActor
final class PTYBackend: NSObject, TerminalBackend {
    private weak var store: AppStore?
    private var views: [UUID: AgentTerminalView] = [:]
    /// Terminals we are ending on purpose; their exit is not reported back to the store.
    private var terminating: Set<UUID> = []

    init(store: AppStore) {
        self.store = store
    }

    /// The registry view for a terminal, starting it if the backend has not seen it yet.
    func view(for terminalID: UUID) -> AgentTerminalView? {
        if let v = views[terminalID] { return v }
        guard let t = store?.terminals[terminalID] else { return nil }
        start(t)
        return views[terminalID]
    }

    /// A terminal takes its profile's theme, never the theme of the window hosting it: while a window
    /// switches profiles, the old profile's panes briefly see the new profile's theme.
    func palette(for terminalID: UUID) -> ThemePalette {
        guard let store, let terminal = store.terminals[terminalID] else { return .midnight }
        return store.profile(terminal.profileID)?.theme.palette ?? .midnight
    }

    func themeDidChange(forProfile profileID: UUID) {
        for (id, view) in views where store?.terminals[id]?.profileID == profileID {
            view.palette = palette(for: id)
        }
    }

    func screenText(_ terminalID: UUID) -> String? {
        // The bottom rows of the buffer, not the rows in view: the user may have scrolled back.
        guard let terminal = views[terminalID]?.getTerminal() else { return nil }
        let lines = String(decoding: terminal.getBufferAsData(), as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: false)
        return lines.suffix(terminal.rows + 1).joined(separator: "\n")
    }

    func fontSizeDidChange() {
        let font = TerminalFontSize.font
        for view in views.values { view.font = font }
    }

    // MARK: TerminalBackend

    func start(_ terminal: TerminalSession) {
        guard views[terminal.id] == nil else { return }
        let view = AgentTerminalView(terminalID: terminal.id)
        view.processDelegate = self
        view.onOutput = { [weak self] id, text in self?.store?.terminalDidOutput(id, text: text) }
        view.onFocus = { [weak self] id in
            // Defer: focus changes can happen during a SwiftUI update.
            DispatchQueue.main.async { self?.store?.activateTerminalIfNeeded(id) }
        }
        views[terminal.id] = view
        view.palette = palette(for: terminal.id)

        let claudeDir = store.map { $0.claudeDirectory(forProfile: terminal.profileID) } ?? ClaudeAccounts.commandDirectory
        var env = Self.environment(for: terminal.id, claudeDirectory: claudeDir)
        // A restored remote task gets its guard rails back from the store (its own extras weren't saved).
        let restored = terminal.launchExtras == nil ? store?.launchExtras?(terminal) : nil
        if let extras = terminal.launchExtras ?? restored { env.merge(extras.environment) { $1 } }
        let shell = Self.loginShell(env)
        let shellName = (shell as NSString).lastPathComponent
        var args: [String] = ["-l"]
        if var command = terminal.launchCommand, !command.isEmpty {
            if let restored, command.first == "claude" { command.insert(contentsOf: restored.arguments, at: 1) }
            // `command claude` skips a `claude` shell alias (which may pin another CLAUDE_CONFIG_DIR),
            // so the profile's Claude account from the environment wins.
            if command.first == "claude" { command.insert("command", at: 0) }
            let script = command.map(Self.shellQuote).joined(separator: " ")
                + "; exec " + Self.shellQuote(shell) + " -l -i"
            args = ["-l", "-i", "-c", script]
        }
        var isDir: ObjCBool = false
        let cwd = FileManager.default.fileExists(atPath: terminal.workingDirectory, isDirectory: &isDir) && isDir.boolValue
            ? terminal.workingDirectory
            : FileManager.default.homeDirectoryForCurrentUser.path

        view.startProcess(executable: shell, args: args,
                          environment: env.map { "\($0.key)=\($0.value)" },
                          execName: "-" + shellName, currentDirectory: cwd)
        view.watchExit()
    }

    func send(_ text: String, to terminalID: UUID) {
        views[terminalID]?.send(txt: text)
    }

    /// Text as a paste (bracketed when the program asked), as a file drop types it.
    func paste(_ text: String, to terminalID: UUID) {
        views[terminalID]?.pasteText(text)
    }

    /// Raw bytes to the program, e.g. keys typed in the iPhone's mirror of this terminal.
    func send(bytes: Data, to terminalID: UUID) {
        views[terminalID]?.send(data: ArraySlice(bytes))
    }

    /// The emulator state of a running terminal (screen, scrollback, size).
    func emulator(_ terminalID: UUID) -> Terminal? {
        views[terminalID]?.getTerminal()
    }

    func terminate(_ terminalID: UUID) {
        guard let view = views.removeValue(forKey: terminalID) else { return }
        terminating.insert(terminalID)
        view.removeFromSuperview()
        view.terminate()
    }

    // MARK: Helpers

    private static func loginShell(_ env: [String: String]) -> String {
        if let s = env["SHELL"], !s.isEmpty, FileManager.default.isExecutableFile(atPath: s) { return s }
        return "/bin/zsh"
    }

    private static func environment(for id: UUID, claudeDirectory: URL) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        // If Agent Tiles was launched from inside a Claude Code session it inherits that session's
        // variables (CLAUDECODE, CLAUDE_CODE_*, tokens…). Passed on, they make `claude` in our terminals
        // think it is a child session. Terminals start clean; the login shell re-reads the user's rc files.
        for key in env.keys where key.hasPrefix("CLAUDE") || key == "ANTHROPIC_BASE_URL" {
            env[key] = nil
        }
        // The profile's Claude account. Unset for the default ~/.claude, as the CLI expects.
        env["CLAUDE_CONFIG_DIR"] = ClaudeAccounts.environmentValue(for: claudeDirectory)
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["AGENT_TILES_TERMINAL_ID"] = id.uuidString
        env["AGENT_TILES_APP"] = AppPaths.folderName   // which app's hook script forwards this terminal's events
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        if env["HOME"] == nil { env["HOME"] = FileManager.default.homeDirectoryForCurrentUser.path }
        return env
    }

    /// POSIX single-quote quoting.
    static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

extension PTYBackend: LocalProcessTerminalViewDelegate {
    nonisolated func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    nonisolated func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    nonisolated func processTerminated(source: TerminalView, exitCode: Int32?) {
        guard let view = source as? AgentTerminalView else { return }
        let id = view.terminalID
        MainActor.assumeIsolated {
            if terminating.remove(id) != nil { return }
            views[id]?.removeFromSuperview()
            views[id] = nil
            store?.terminalDidExit(id)
        }
    }
}
