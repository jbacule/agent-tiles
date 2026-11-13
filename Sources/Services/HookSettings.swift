import Foundation
import Observation
import AppKit
import os

private let hooksLog = Logger(subsystem: "dev.jbacule.AgentTiles", category: "hooks")

/// Adds and removes Agent Tiles hook entries in a Claude account's `settings.json` (e.g. `~/.claude-personal/settings.json`).
///
/// Connected automatically for each profile's account (see `ClaudeHooksConnection.connectAll`).
/// Every existing key and hook is preserved; we only add (or remove) handlers whose command contains `HookPaths.marker`.
enum HookSettings {
    /// Hook events Agent Tiles listens to. Tool events get matcher `*`; the matcher is optional elsewhere.
    static let events = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse",
                         "PermissionRequest", "Notification", "Stop", "SessionEnd"]
    private static let toolEvents: Set<String> = ["PreToolUse", "PostToolUse", "PermissionRequest"]

    static var defaultSettingsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
    }

    enum Failure: LocalizedError {
        case unreadable(String)
        case notAnObject
        var errorDescription: String? {
            switch self {
            case .unreadable(let why): "Couldn't read settings.json: \(why)"
            case .notAnObject: "settings.json isn't a JSON object, so it was left unchanged."
            }
        }
    }

    // MARK: Pure merge logic

    static func isOurs(_ handler: Any) -> Bool {
        ((handler as? [String: Any])?["command"] as? String)?.contains(HookPaths.marker) == true
    }

    /// True when every event has our handler.
    static func isInstalled(in settings: [String: Any]) -> Bool {
        guard let hooks = settings["hooks"] as? [String: Any] else { return false }
        return events.allSatisfy { event in
            (hooks[event] as? [Any])?.contains { group in
                ((group as? [String: Any])?["hooks"] as? [Any])?.contains(where: isOurs) == true
            } == true
        }
    }

    /// Adds our handler for each event that doesn't already have it. Everything else is left as is.
    static func installing(into settings: [String: Any], command: String) -> [String: Any] {
        var settings = settings
        var hooks = settings["hooks"] as? [String: Any] ?? [:]
        for event in events {
            var groups = hooks[event] as? [Any] ?? []
            let present = groups.contains { group in
                ((group as? [String: Any])?["hooks"] as? [Any])?.contains(where: isOurs) == true
            }
            if present { continue }
            var group: [String: Any] = ["hooks": [["type": "command", "command": command, "timeout": 5] as [String: Any]]]
            if toolEvents.contains(event) { group["matcher"] = "*" }
            groups.append(group)
            hooks[event] = groups
        }
        settings["hooks"] = hooks
        return settings
    }

    /// Removes only our handlers; drops groups/events that become empty because of that.
    static func removing(from settings: [String: Any]) -> [String: Any] {
        guard var hooks = settings["hooks"] as? [String: Any] else { return settings }
        var settings = settings
        for (event, value) in hooks {
            guard let groups = value as? [Any] else { continue }
            var changed = false
            let kept: [Any] = groups.compactMap { group in
                guard var g = group as? [String: Any], let handlers = g["hooks"] as? [Any] else { return group }
                let rest = handlers.filter { !isOurs($0) }
                guard rest.count != handlers.count else { return group }
                changed = true
                if rest.isEmpty { return nil }
                g["hooks"] = rest
                return g
            }
            guard changed else { continue }
            if kept.isEmpty { hooks[event] = nil } else { hooks[event] = kept }
        }
        settings["hooks"] = hooks.isEmpty ? nil : hooks
        return settings
    }

    // MARK: File operations

    static func read(_ url: URL) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        let data: Data
        do { data = try Data(contentsOf: url) } catch { throw Failure.unreadable(error.localizedDescription) }
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0a || $0 == 0x0d || $0 == 0x09 }) { return [:] }
        let obj: Any
        do { obj = try JSONSerialization.jsonObject(with: data) } catch { throw Failure.unreadable("invalid JSON") }
        guard let dict = obj as? [String: Any] else { throw Failure.notAnObject }
        return dict
    }

    /// Backs up the file to `settings.json.agent-tiles-backup`, applies `transform`, writes atomically.
    static func modify(_ url: URL, _ transform: ([String: Any]) -> [String: Any]) throws {
        let target = url.resolvingSymlinksInPath()
        let fm = FileManager.default
        let current = try read(target)
        let updated = transform(current)
        if fm.fileExists(atPath: target.path) {
            let backup = target.deletingLastPathComponent().appendingPathComponent(target.lastPathComponent + ".agent-tiles-backup")
            try? fm.removeItem(at: backup)
            try fm.copyItem(at: target, to: backup)
        } else {
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        let data = try JSONSerialization.data(withJSONObject: updated,
                                              options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: target, options: .atomic)
    }

    static func connect(settingsURL: URL = defaultSettingsURL) throws {
        HookPaths.writeScript()
        try modify(settingsURL) { installing(into: $0, command: HookPaths.hookCommand) }
    }

    static func disconnect(settingsURL: URL = defaultSettingsURL) throws {
        try modify(settingsURL) { removing(from: $0) }
    }
}

/// UI-facing connection state for the "Connect Claude Code" banner.
@MainActor
@Observable
final class ClaudeHooksConnection {
    private static var byAccount: [String: ClaudeHooksConnection] = [:]

    /// Connection state for one Claude account folder (hooks live in `<folder>/settings.json`).
    static func forAccount(_ accountDirectory: URL) -> ClaudeHooksConnection {
        let key = accountDirectory.standardizedFileURL.path
        if let existing = byAccount[key] { return existing }
        let c = ClaudeHooksConnection(settingsURL: accountDirectory.appendingPathComponent("settings.json"))
        byAccount[key] = c
        return c
    }

    /// Connects the hooks for every Claude account a profile uses, at launch and whenever a profile's account
    /// changes, so agent states work without a setup step. Accounts already connected are left untouched.
    static func connectAll(_ store: AppStore) {
        for dir in Set(store.profiles.map { store.claudeDirectory(forProfile: $0.id) }) {
            let connection = forAccount(dir)
            connection.refresh()
            guard !connection.isConnected else { continue }
            connection.connect()
            if let error = connection.lastError {
                hooksLog.error("hooks for \(connection.displayPath, privacy: .public): \(error, privacy: .public)")
            }
        }
    }

    /// Connects now, and again whenever the app becomes active (in case something rewrote settings.json).
    static func install(on store: AppStore) {
        connectAll(store)
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak store] _ in
            MainActor.assumeIsolated { if let store { connectAll(store) } }
        }
    }

    private static var activeObserver: NSObjectProtocol?

    var displayPath: String { ClaudeAccounts.displayPath(settingsURL) }

    private(set) var isConnected = false
    var lastError: String?
    let settingsURL: URL

    init(settingsURL: URL = HookSettings.defaultSettingsURL) {
        self.settingsURL = settingsURL
        refresh()
    }

    func refresh() {
        isConnected = (try? HookSettings.read(settingsURL.resolvingSymlinksInPath())).map(HookSettings.isInstalled) ?? false
    }

    func connect() {
        do { try HookSettings.connect(settingsURL: settingsURL); lastError = nil } catch { lastError = error.localizedDescription }
        refresh()
    }
}
