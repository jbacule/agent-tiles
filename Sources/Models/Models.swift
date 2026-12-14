import Foundation

// MARK: - Profiles & projects

/// A profile groups its own folders (projects), tabs and agents — e.g. "Personal", "Veritrust".
struct Profile: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    /// Claude Code account folder (`CLAUDE_CONFIG_DIR`) for this profile, e.g. `~/.claude-personal`.
    /// nil follows the user's `claude` command. See `ClaudeAccounts`.
    var claudeConfigDir: String?
    /// Claude session IDs pinned to the top of the sidebar. Optional so older saved state still decodes.
    var pinnedSessionIDs: [String]?
    /// `AppTheme` raw value. A string (not the enum) so a theme removed later can't break decoding.
    var themeID: String?

    var theme: AppTheme { themeID.flatMap(AppTheme.init(rawValue:)) ?? .midnight }

    /// `ProjectSort` raw value for the sidebar's project list; nil is manual (the saved order).
    var projectSortID: String?

    var projectSort: ProjectSort { projectSortID.flatMap(ProjectSort.init(rawValue:)) ?? .manual }

    /// What Claude Duet (the remote connector) may do here; nil is off. See `DuetAccess`.
    var duet: DuetAccess?

    var initial: String { String(name.prefix(1)).uppercased() }
}

/// How a profile's projects are ordered in the sidebar.
enum ProjectSort: String, CaseIterable {
    /// The order the user dragged them into (new folders go last).
    case manual
    /// Most recent Claude session activity first.
    case recent
    /// Folder name, A to Z.
    case name

    var title: String {
        switch self {
        case .manual: "Manual"
        case .recent: "Recent Activity"
        case .name: "Name"
        }
    }

    var icon: String {
        switch self {
        case .manual: "hand.draw"
        case .recent: "clock"
        case .name: "textformat"
        }
    }
}

/// A folder the user added. Its Claude sessions live in `~/.claude/projects/<encoded path>/`.
struct Project: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var profileID: UUID
    var path: String
    var gitBranch: String?
    var isExpanded: Bool = true
    /// Shell command that creates a worktree for a remote (Claude Duet) task, for repos with their own layout.
    /// Runs in the project folder with `AGENT_TILES_BRANCH`, `AGENT_TILES_TICKET` and `AGENT_TILES_SLUG` set and
    /// prints the new worktree's path as its last line. nil uses `.claude/worktrees/<slug>`.
    var worktreeCommand: String?

    var name: String { URL(fileURLWithPath: path).lastPathComponent }
    var initial: String { String(name.prefix(1)).uppercased() }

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

    /// Where `claude --worktree` creates this project's worktrees.
    var worktreesPath: String { (path as NSString).appendingPathComponent(".claude/worktrees") }

    /// Transcript folders of this project's worktrees start with this (`<encoded path>--claude-worktrees-<name>`).
    var worktreeTranscriptPrefix: String { Project.encodedClaudePath(worktreesPath) + "-" }
}

/// A Claude Code session detected from a `<sessionId>.jsonl` transcript.
struct ClaudeSession: Identifiable, Hashable {
    /// The Claude session UUID (transcript file name without extension).
    var id: String
    var projectID: UUID
    var title: String
    var lastActivity: Date
    var gitBranch: String?
    /// A headless run (scheduled task, `claude -p`, SDK) — grouped separately in the sidebar.
    var isAutomated = false
    /// The git worktree (under `.claude/worktrees/`) the session runs in; nil for the project folder itself.
    var worktreePath: String?

    /// Folder to resume the session in: `claude --resume` only finds sessions saved for its current folder.
    func workingDirectory(in project: Project) -> String { worktreePath ?? project.path }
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
    /// Set when Claude is asking questions (`AskUserQuestion`), not asking to run a tool. These are answered in
    /// the terminal: the permission keys (1/2/3) would pick or cancel answers without the user seeing them.
    var questions: [AgentQuestion]?

    var isQuestion: Bool { questions != nil }
}

/// A note from Claude Code's built-in "you should know" plugin, e.g. "✦ Heads up · Customers on the Wi-Fi …".
struct HeadsUpNote: Hashable {
    /// The label before the dot, e.g. "Heads up".
    var tag: String
    var text: String
    var shownAt: Date
}

/// One question from Claude's `AskUserQuestion` tool.
struct AgentQuestion: Hashable {
    var header: String?
    var question: String
    var options: [String]
    var multiSelect: Bool
    /// One per option ("" when it has none).
    var descriptions: [String] = []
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
    /// What the agent is doing: the current tool or prompt (from hooks), or the last output line (heuristics).
    var lastActivity: String = ""
    /// Claude's last reply, read when a turn ends (hooks only).
    var lastReply: String = ""
    /// The last "✦ Heads up · …" note Claude Code showed. Claude closes it after ~20 s; the card keeps it.
    var headsUp: HeadsUpNote?
    var updatedAt: Date = .now
    /// When the current (or last) turn started and ended, for "working 2m" / "took 10s".
    var turnStartedAt: Date?
    var turnEndedAt: Date?
    /// Folder the PTY starts in. Follows Claude into a worktree it creates (`claude --worktree`), so a restored
    /// terminal resumes the session from the folder it was saved for.
    var workingDirectory: String
    /// The pane shows the conversation (`PaneChatView`) instead of the terminal. Claude keeps running in the
    /// terminal either way.
    var showsChat = false
    /// Executable + arguments started in the PTY (through the login shell).
    let launchCommand: [String]?
    /// Extra `claude` arguments and environment for this terminal (remote Claude Duet tasks). A restored terminal
    /// gets them from `AppStore.launchExtras` instead.
    var launchExtras: LaunchExtras?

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

/// Arguments put right after `claude` and variables added to a terminal's environment (after the inherited
/// `CLAUDE*` variables are removed).
struct LaunchExtras: Hashable {
    var arguments: [String] = []
    var environment: [String: String] = [:]
}

// MARK: - Schedules and usage

struct ScheduleItem: Identifiable, Hashable {
    var id: String
    var name: String
    var cadence: String
    var nextRun: Date?
    var lastRunFailed: Bool
    var projectPath: String?
    var prompt: String?
}

/// Usage for one Claude account, or why it couldn't be read.
enum UsageStatus: Hashable {
    case loaded(UsageSnapshot)
    case unavailable(String)
}

struct UsageSnapshot: Hashable, Codable {
    var fiveHourPercent: Double
    var fiveHourResetsAt: Date?
    var weeklyPercent: Double
    var weeklyResetsAt: Date?
    /// Weekly limits for one model or surface ("Fable", "Sonnet"), in the server's order.
    var scopedWeekly: [UsageLimit]? = nil
    /// Pay-as-you-go spend past the plan's limits, when the plan has it.
    var extraUsage: ExtraUsage? = nil
    /// Resets of the 5-hour limit the plan grants (Claude Code's `/limit-reset`), when Anthropic reports them.
    var limitResets: LimitResets? = nil
}

/// Resets of the 5-hour limit that `/limit-reset` can use. A reset counts against the weekly limit.
struct LimitResets: Hashable, Codable {
    var left: Int
    var total: Int?
    /// False while a reset can't be used yet; see `availableAt`.
    var usableNow: Bool?
    /// When the next reset can be used, while it can't be.
    var availableAt: Date?
}

struct UsageLimit: Hashable, Codable {
    var label: String
    var percent: Double
    var resetsAt: Date?
}

struct ExtraUsage: Hashable, Codable {
    var isEnabled: Bool
    /// Amounts in minor units of `currency` (cents for USD).
    var monthlyLimit: Double?
    var usedCredits: Double?
    var percent: Double?
    var currency: String?
}

/// Token use read from one Claude account's local session logs (this Mac only).
struct LocalUsage: Hashable {
    struct Day: Hashable { var date: Date; var tokens: Int }
    struct Model: Hashable { var name: String; var tokens: Int }
    /// Oldest first; the last is today.
    var days: [Day]
    var input = 0
    var output = 0
    var cacheRead = 0
    var cacheWrite = 0
    var sessions = 0
    /// Most tokens first.
    var models: [Model] = []
    /// Tokens per Claude session ID (only what falls inside the 7 days).
    var bySession: [String: Int] = [:]

    var total: Int { input + output + cacheRead + cacheWrite }
}
