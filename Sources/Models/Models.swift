import Foundation

// MARK: - Profiles & projects

/// A profile groups its own folders (projects), tabs and agents — e.g. "Personal", "Veritrust".
struct Profile: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    /// Claude Code account folder (`CLAUDE_CONFIG_DIR`) for this profile, e.g. `~/.claude-personal`.
    /// nil follows the user's `claude` command. See `ClaudeAccounts`.
    var claudeConfigDir: String?

    var initial: String { String(name.prefix(1)).uppercased() }
}

/// A folder the user added. Its Claude sessions live in `~/.claude/projects/<encoded path>/`.
struct Project: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var profileID: UUID
    var path: String
    var gitBranch: String?
    var isExpanded: Bool = true

    var name: String { URL(fileURLWithPath: path).lastPathComponent }

    /// Display path with the home directory collapsed to `~`.
    var displayPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }

    /// Claude Code encodes a project path by replacing every non-alphanumeric character with `-`.
    static func encodedClaudePath(_ path: String) -> String {
        String(path.map { $0.isLetter || $0.isNumber ? $0 : "-" })
    }

    /// Transcript folder for this project inside a Claude account folder.
    func claudeSessionsDirectory(in accountDirectory: URL) -> URL {
        accountDirectory.appendingPathComponent("projects").appendingPathComponent(Project.encodedClaudePath(path))
    }
}

/// A Claude Code session detected from a `<sessionId>.jsonl` transcript.
struct ClaudeSession: Identifiable, Hashable {
    /// The Claude session UUID (transcript file name without extension).
    var id: String
    var projectID: UUID
    var title: String
    var lastActivity: Date
    var gitBranch: String?
}

// MARK: - Agent state

enum AgentState: String, Codable, Hashable {
    /// A plain shell, not running Claude.
    case shell
    /// Claude is open and waiting for a prompt.
    case idle
    /// Claude is working.
    case working
    /// Claude is blocked on a permission prompt or question.
    case needsYou
    /// Claude finished its turn.
    case done

    var label: String {
        switch self {
        case .shell: "zsh"
        case .idle: "waiting"
        case .working: "working"
        case .needsYou: "needs you"
        case .done: "completed"
        }
    }
}

struct PermissionRequest: Hashable {
    /// e.g. `Bash(git push origin main)`
    var summary: String
    /// Optional free-form text from the hook / prompt.
    var message: String?
}

/// How Claude answers a permission prompt. Raw values are the keys sent to the PTY.
enum PermissionAnswer: String {
    case yes = "1"
    case yesDontAskAgain = "2"
    case no = "3"
}

// MARK: - Terminals

/// A live PTY. It belongs to a profile and project, and keeps running whether or not it is shown in a pane.
@Observable
final class TerminalSession: Identifiable {
    let id: UUID
    let profileID: UUID
    let projectID: UUID
    /// The Claude session this terminal is running, if any.
    var claudeSessionID: String?
    var title: String
    var state: AgentState
    var pendingPermission: PermissionRequest?
    /// Last meaningful line of output, shown in the inspector.
    var lastActivity: String = ""
    var updatedAt: Date = .now
    let workingDirectory: String
    /// Executable + arguments started in the PTY (through the login shell).
    let launchCommand: [String]?

    init(id: UUID = UUID(), profileID: UUID, projectID: UUID, claudeSessionID: String? = nil,
         title: String, state: AgentState, workingDirectory: String, launchCommand: [String]?) {
        self.id = id
        self.profileID = profileID
        self.projectID = projectID
        self.claudeSessionID = claudeSessionID
        self.title = title
        self.state = state
        self.workingDirectory = workingDirectory
        self.launchCommand = launchCommand
    }

    var isAgent: Bool { state != .shell }
}

// MARK: - Sidebar extras (Artifacts / Schedules) and usage

struct ArtifactItem: Identifiable, Hashable {
    var id: String
    var title: String
    var kind: String
    var updatedAt: Date
    var url: URL?
}

struct ScheduleItem: Identifiable, Hashable {
    var id: String
    var name: String
    var cadence: String
    var nextRun: Date?
    var lastRunFailed: Bool
    var projectPath: String?
    var prompt: String?
}

/// Artifacts for one Claude account, or why they couldn't be read.
enum ArtifactsStatus: Hashable {
    case loaded([ArtifactItem])
    case unavailable(String)
}

/// Usage for one Claude account, or why it couldn't be read.
enum UsageStatus: Hashable {
    case loaded(UsageSnapshot)
    case unavailable(String)
}

struct UsageSnapshot: Hashable {
    var fiveHourPercent: Double
    var fiveHourResetsAt: Date?
    var weeklyPercent: Double
    var weeklyResetsAt: Date?
}
