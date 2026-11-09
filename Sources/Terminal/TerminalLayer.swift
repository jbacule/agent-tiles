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
    }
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

        let env = Self.environment(for: terminal.id)
        let shell = Self.loginShell(env)
        let shellName = (shell as NSString).lastPathComponent
        var args: [String] = ["-l"]
        if let command = terminal.launchCommand, !command.isEmpty {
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
    }

    func send(_ text: String, to terminalID: UUID) {
        views[terminalID]?.send(txt: text)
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

    private static func environment(for id: UUID) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["AGENT_TILES_TERMINAL_ID"] = id.uuidString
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
