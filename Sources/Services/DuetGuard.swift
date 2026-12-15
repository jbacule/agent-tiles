import Foundation
import os

private let guardLog = Logger(subsystem: "dev.jbacule.AgentTiles", category: "duet-guard")

/// The synchronous `PreToolUse` hook that blocks push, PR, deploy and cloud commands in remote (Claude Duet) tasks.
/// In workspaces with "Allow Git Commands" it lets push and `gh pr create` through (force pushes stay blocked) and
/// notes each one in the audit log.
///
/// The event hook (`HookPaths.script`) is fire-and-forget and can't block anything. This one is registered next to
/// it in each account's `settings.json` with matcher `Bash`, and does nothing unless the terminal has
/// `AGENT_TILES_DUET=1`, which only remote tasks get (see `DuetTasks.launchExtras`). For those it splits the command
/// on shell separators and quotes, checks every piece against the workspace's rules (`DuetPolicy.guardLines`, one
/// extended regex per line in the file `AGENT_TILES_DUET_RULES` names) and prints a deny decision on a match.
/// It fails closed: an unreadable command or a missing rules file is denied too.
///
/// Claude Code's own `permissions.deny` (passed with `--settings`) covers the plain cases first; the hook catches
/// wrappers such as `bash -c "git push"` or `/usr/bin/git -C repo push`.
enum DuetGuard {
    static var scriptURL: URL { HookPaths.hooksDirectory.appendingPathComponent("agent-tiles-duet-guard") }
    static var rulesDirectory: URL {
        AppPaths.supportDirectory.appendingPathComponent("duet/rules", isDirectory: true)
    }

    /// Recognises this build's guard entries in settings.json (Dev and installed each manage their own).
    static var marker: String { AppPaths.folderName + "/hooks/agent-tiles-duet-guard" }

    static var command: String {
        "'\(scriptURL.path.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    static let denyReason = "Blocked for remote tasks. Approve it on the Mac or the iPhone."

    static var script: String { #"""
    #!/bin/sh
    # Agent Tiles guard for remote (Claude Duet) tasks. Installed by Agent Tiles; edits are overwritten.
    # Only acts in terminals Agent Tiles started for a remote task (AGENT_TILES_DUET=1).
    [ "${AGENT_TILES_DUET-}" = "1" ] || exit 0
    deny() {
      printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"%s"}}\n' "$1"
      exit 0
    }
    input="$(cat)"
    tool="$(printf '%s' "$input" | /usr/bin/plutil -extract tool_name raw -o - - 2>/dev/null)"
    [ "$tool" = "Bash" ] || exit 0
    cmd="$(printf '%s' "$input" | /usr/bin/plutil -extract tool_input.command raw -o - - 2>/dev/null)" \
      || deny "Blocked for remote tasks: the command couldn't be read. Approve it on the Mac."
    rules="${AGENT_TILES_DUET_RULES-}"
    [ -n "$rules" ] && [ -r "$rules" ] || deny "Blocked for remote tasks: the guard rules are missing. Approve it on the Mac."
    segments="$(printf '%s\n' "$cmd" | tr ";&|()\$\`\"{}'" '\n')"
    while IFS= read -r re || [ -n "$re" ]; do
      [ -n "$re" ] || continue
      if printf '%s\n' "$segments" | grep -Eiq -- "$re"; then
        deny "\#(denyReason)"
      fi
    done < "$rules"
    # Workspaces that allow git: note each push and PR in the audit log (the command itself stays on the Mac).
    audit="${AGENT_TILES_DUET_AUDIT-}"
    if [ -n "$audit" ]; then
      task="$(printf '%s' "${AGENT_TILES_DUET_TASK-}" | tr -cd 'A-Za-z0-9-')"
      note() {
        printf '{"decision":"allowed","redactions":0,"task_id":"%s","time":"%s","tool":"%s"}\n' \
          "$task" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" >> "$audit" 2>/dev/null
      }
      printf '%s\n' "$segments" | grep -Eiq '(^|[[:space:]/])git([[:space:]]+[^[:space:]]+)*[[:space:]]+push([[:space:]]|$)' \
        && note "bash: git push"
      printf '%s\n' "$segments" | grep -Eiq '(^|[[:space:]/])gh[[:space:]]+pr[[:space:]]+create([[:space:]]|$)' \
        && note "bash: gh pr create"
    fi
    exit 0
    """# }

    static func writeScript() {
        let fm = FileManager.default
        try? fm.createDirectory(at: HookPaths.hooksDirectory, withIntermediateDirectories: true)
        let data = Data((script + "\n").utf8)
        if (try? Data(contentsOf: scriptURL)) != data { try? data.write(to: scriptURL, options: .atomic) }
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
    }

    /// Writes a profile's rules file and returns its path (for `AGENT_TILES_DUET_RULES`).
    @discardableResult
    static func writeRules(for profileID: UUID, access: DuetAccess) -> URL {
        let fm = FileManager.default
        try? fm.createDirectory(at: rulesDirectory, withIntermediateDirectories: true)
        let url = rulesDirectory.appendingPathComponent(profileID.uuidString + ".txt")
        let data = Data((DuetPolicy.guardLines(for: access).joined(separator: "\n") + "\n").utf8)
        if (try? Data(contentsOf: url)) != data { try? data.write(to: url, options: .atomic) }
        return url
    }

    // MARK: settings.json

    static func isOurs(_ handler: Any) -> Bool {
        ((handler as? [String: Any])?["command"] as? String)?.contains(marker) == true
    }

    static func isInstalled(in settings: [String: Any]) -> Bool {
        ((settings["hooks"] as? [String: Any])?["PreToolUse"] as? [Any])?.contains { group in
            ((group as? [String: Any])?["hooks"] as? [Any])?.contains(where: isOurs) == true
        } == true
    }

    /// Adds the guard as its own `PreToolUse` group (matcher `Bash`), leaving everything else as is.
    static func installing(into settings: [String: Any]) -> [String: Any] {
        guard !isInstalled(in: settings) else { return settings }
        var settings = settings
        var hooks = settings["hooks"] as? [String: Any] ?? [:]
        var groups = hooks["PreToolUse"] as? [Any] ?? []
        groups.append(["matcher": "Bash",
                       "hooks": [["type": "command", "command": command, "timeout": 10] as [String: Any]]] as [String: Any])
        hooks["PreToolUse"] = groups
        settings["hooks"] = hooks
        return settings
    }

    /// Installs the guard in the settings.json of every account a Duet-enabled profile uses, when missing. Runs
    /// at launch, when a profile's Duet access changes and before each remote task starts.
    @MainActor
    static func installAll(_ store: AppStore) {
        writeScript()
        let enabled = store.profiles.filter { $0.duetAccess.enabled }
        for dir in Set(enabled.map { store.claudeDirectory(forProfile: $0.id) }) {
            let url = dir.appendingPathComponent("settings.json")
            guard let current = try? HookSettings.read(url.resolvingSymlinksInPath()), !isInstalled(in: current) else { continue }
            do { try HookSettings.modify(url) { installing(into: $0) } } catch {
                guardLog.error("guard hook for \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
