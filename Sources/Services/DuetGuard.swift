import Foundation
import os

private let guardLog = Logger(subsystem: "dev.jbacule.AgentTiles", category: "duet-guard")

/// Removes the remote-task guard hook older builds installed. Remote tasks now run at the workspace's access level
/// (`DuetAccess.Access`) with no command blocklist, so the hook and its rules files have nothing left to do.
enum DuetGuard {
    static var scriptURL: URL { HookPaths.hooksDirectory.appendingPathComponent("agent-tiles-duet-guard") }
    static var rulesDirectory: URL { AppPaths.supportDirectory.appendingPathComponent("duet/rules", isDirectory: true) }

    /// Recognises this build's guard entries in settings.json (Dev and installed each manage their own).
    static var marker: String { AppPaths.folderName + "/hooks/agent-tiles-duet-guard" }

    static func isOurs(_ handler: Any) -> Bool {
        ((handler as? [String: Any])?["command"] as? String)?.contains(marker) == true
    }

    static func isInstalled(in settings: [String: Any]) -> Bool {
        ((settings["hooks"] as? [String: Any])?["PreToolUse"] as? [Any])?.contains { group in
            ((group as? [String: Any])?["hooks"] as? [Any])?.contains(where: isOurs) == true
        } == true
    }

    /// Drops the guard's handlers, and its `PreToolUse` group when nothing else is left in it.
    static func removing(from settings: [String: Any]) -> [String: Any] {
        guard var hooks = settings["hooks"] as? [String: Any], let groups = hooks["PreToolUse"] as? [Any] else { return settings }
        let kept: [Any] = groups.compactMap { group in
            guard var g = group as? [String: Any], let handlers = g["hooks"] as? [Any] else { return group }
            let rest = handlers.filter { !isOurs($0) }
            if rest.count == handlers.count { return group }
            if rest.isEmpty { return nil }
            g["hooks"] = rest
            return g
        }
        var settings = settings
        hooks["PreToolUse"] = kept.isEmpty ? nil : kept
        settings["hooks"] = hooks.isEmpty ? nil : hooks
        return settings
    }

    /// Takes the guard out of every profile's account settings.json and deletes its script and rules. Runs at launch.
    @MainActor
    static func removeAll(_ store: AppStore) {
        for dir in Set(store.profiles.map { store.claudeDirectory(forProfile: $0.id) }) {
            let url = dir.appendingPathComponent("settings.json")
            guard let current = try? HookSettings.read(url.resolvingSymlinksInPath()), isInstalled(in: current) else { continue }
            do { try HookSettings.modify(url) { removing(from: $0) } } catch {
                guardLog.error("removing guard hook from \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        try? FileManager.default.removeItem(at: scriptURL)
        try? FileManager.default.removeItem(at: rulesDirectory)
    }
}
