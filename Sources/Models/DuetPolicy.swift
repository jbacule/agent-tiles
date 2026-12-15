import Foundation

/// What Claude Duet (the remote MCP connector, see `DuetTools`) may do with one profile ("workspace" remotely).
/// Stored on `Profile.duet`; nil is `DuetAccess.disabled`. Settings saved by older builds (approvals, permission
/// mode, blocked commands, allow git) are ignored when decoding.
struct DuetAccess: Codable, Hashable {
    /// How much of a task's result leaves the Mac.
    enum Results: String, Codable, CaseIterable {
        /// Claude's whole last reply (redacted).
        case full
        /// Only the `<duet-summary>` block Claude is asked to end with (redacted, code blocks dropped).
        case summary
        /// State, timing, branch and diff size; no text from Claude.
        case statusOnly

        var title: String {
            switch self {
            case .full: "Full Reply"
            case .summary: "Summary Only"
            case .statusOnly: "Status Only"
            }
        }
    }

    /// How remote tasks run. Whatever the level, Claude Duet may answer any permission prompt a task shows.
    enum Access: String, Codable, CaseIterable {
        /// Claude Code's default: it asks before edits and commands.
        case ask
        /// Claude Code's auto mode: it decides what's safe to run and asks about the rest.
        case auto
        /// No permission prompts at all (`bypassPermissions`).
        case full

        var title: String {
            switch self {
            case .ask: "Ask for Approval"
            case .auto: "Auto"
            case .full: "Full Access"
            }
        }

        /// Claude Code `--permission-mode`. Ask passes `default` explicitly, or Claude would use the account's own
        /// default mode, which may be auto.
        var permissionMode: String? {
            switch self {
            case .ask: "default"
            case .auto: "auto"
            case .full: "bypassPermissions"
            }
        }

        /// Claude Code settings that skip the one-time warning a mode shows, which no one is at the Mac to answer.
        var settings: [String: Any] {
            switch self {
            case .ask: [:]
            case .auto: ["skipAutoPermissionPrompt": true]
            case .full: ["skipDangerousModePermissionPrompt": true]
            }
        }
    }

    var enabled = false
    var results: Results = .summary
    /// Optional so profiles saved before it decode; nil is `.ask`.
    var access: Access?
    /// Stricter redaction: every number of 6+ digits and every URL with a query string.
    var strictRedaction = false

    var level: Access { access ?? .ask }

    static let disabled = DuetAccess()
}

extension Profile {
    var duetAccess: DuetAccess { duet ?? .disabled }
}
