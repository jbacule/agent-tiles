import Foundation
import CryptoKit

/// Claude Code account folders (`CLAUDE_CONFIG_DIR`). Each profile picks one; `nil` means
/// "whatever the user's `claude` command uses" (read from a `CLAUDE_CONFIG_DIR=` alias in the shell rc
/// file, else `~/.claude`).
enum ClaudeAccounts {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let defaultDirectory = home.appendingPathComponent(".claude", isDirectory: true)

    /// The folder the user's `claude` command uses.
    static let commandDirectory: URL = aliasDirectory() ?? defaultDirectory

    /// Account folders found in the home folder: `~/.claude`, `~/.claude-personal`, … (backups skipped).
    static func candidates() -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []
        return names
            .filter { $0.hasPrefix(".claude") && !$0.contains(".bak") && !$0.hasSuffix(".json") && !$0.contains("backup") }
            .map { home.appendingPathComponent($0, isDirectory: true) }
            .filter { url in
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return false }
                let fm = FileManager.default
                return fm.fileExists(atPath: url.appendingPathComponent("settings.json").path)
                    || fm.fileExists(atPath: url.appendingPathComponent("projects").path)
            }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func resolve(_ stored: String?) -> URL {
        guard let stored, !stored.isEmpty else { return commandDirectory }
        return URL(fileURLWithPath: (stored as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
    }

    static func isDefault(_ dir: URL) -> Bool {
        dir.standardizedFileURL.path == defaultDirectory.standardizedFileURL.path
    }

    static func displayPath(_ dir: URL) -> String {
        let p = dir.standardizedFileURL.path
        return p.hasPrefix(home.path) ? "~" + p.dropFirst(home.path.count) : p
    }

    /// Value for `CLAUDE_CONFIG_DIR` in terminals, or nil for the default folder (the CLI treats an unset
    /// variable and an explicit `~/.claude` differently when naming its keychain item).
    static func environmentValue(for dir: URL) -> String? {
        isDefault(dir) ? nil : dir.standardizedFileURL.path
    }

    /// Keychain item where the Claude Code CLI keeps this account's sign-in:
    /// `Claude Code-credentials` for the default folder, else suffixed with the first 8 hex chars of
    /// sha256(folder path), matching the CLI.
    static func keychainService(for dir: URL) -> String {
        guard let env = environmentValue(for: dir) else { return "Claude Code-credentials" }
        let digest = SHA256.hash(data: Data(env.precomposedStringWithCanonicalMapping.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "Claude Code-credentials-\(hex.prefix(8))"
    }

    /// Reads `alias claude='CLAUDE_CONFIG_DIR=… command claude'` from the user's shell rc files.
    private static func aliasDirectory() -> URL? {
        for rc in [".zshrc", ".zprofile", ".bashrc", ".bash_profile"] {
            guard let text = try? String(contentsOf: home.appendingPathComponent(rc), encoding: .utf8) else { continue }
            for line in text.split(separator: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard trimmed.hasPrefix("alias claude="),
                      let range = trimmed.range(of: "CLAUDE_CONFIG_DIR=") else { continue }
                var value = trimmed[range.upperBound...].prefix { !$0.isWhitespace && $0 != "'" && $0 != "\"" }
                if value.hasPrefix("\"") || value.hasPrefix("'") { value = value.dropFirst() }
                guard !value.isEmpty else { continue }
                return resolve(String(value))
            }
        }
        return nil
    }
}

extension AppStore {
    /// The Claude account folder a profile uses.
    func claudeDirectory(forProfile profileID: UUID) -> URL {
        ClaudeAccounts.resolve(profile(profileID)?.claudeConfigDir)
    }

    func claudeDirectory(forProject project: Project) -> URL {
        claudeDirectory(forProfile: project.profileID)
    }

    func claudeSessionsDirectory(for project: Project) -> URL {
        project.claudeSessionsDirectory(in: claudeDirectory(forProject: project))
    }

    func setClaudeDirectory(_ path: String?, forProfile profileID: UUID) {
        guard let i = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        profiles[i].claudeConfigDir = path
        save()
        ClaudeHooksConnection.connectAll(self)
    }
}
