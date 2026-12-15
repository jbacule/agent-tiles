import Foundation

/// What Claude Duet (the remote MCP connector, see `DuetTools`) may do with one profile ("workspace" remotely).
/// Stored on `Profile.duet`; nil is `DuetAccess.disabled`.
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

    /// Which permission prompts `answer_task_permission` may allow remotely. Denying is always allowed.
    enum Approvals: String, Codable, CaseIterable {
        /// None: approve on the Mac or the iPhone.
        case none
        /// Reads, searches and file edits inside the task's folder. Never Bash, web or MCP tools.
        case safeOnly

        var title: String {
            switch self {
            case .none: "None"
            case .safeOnly: "Reads and Edits in the Task Folder"
            }
        }
    }

    var enabled = false
    var results: Results = .summary
    var approvals: Approvals = .none
    /// Extra command prefixes refused for remote tasks, e.g. `npm run deploy`, `psql`.
    var blockedPatterns: [String] = []
    /// Claude Code `--permission-mode` for remote tasks (`acceptEdits` or `plan`); nil asks for each edit, as
    /// Claude Code does by default. `auto`, `dontAsk` and `bypassPermissions` are never used remotely.
    var permissionMode: String?
    /// Stricter redaction: every number of 6+ digits and every URL with a query string.
    var strictRedaction = false
    /// Remote tasks run everyday git (and `gh pr create`) without asking, push included. Force pushes, deleting
    /// remote branches and merging PRs stay blocked. Optional so profiles saved before it still decode.
    var allowGit: Bool?

    var allowsGit: Bool { allowGit == true }

    static let disabled = DuetAccess()
    static let permissionModes = ["acceptEdits", "plan"]

    /// The permission mode to pass, if it's one remote tasks may use.
    var launchPermissionMode: String? { permissionMode.flatMap { Self.permissionModes.contains($0) ? $0 : nil } }
}

extension Profile {
    var duetAccess: DuetAccess { duet ?? .disabled }
}

/// The commands remote tasks may never run, and the checks that use them. One list feeds Claude Code's own
/// `permissions.deny` rules (passed with `--settings`), the synchronous guard hook (`DuetGuard`) and
/// `answer_task_permission`, so a request the hook would block can't be allowed from Duet either.
enum DuetPolicy {
    /// A refused command: its prefix as typed (`git push`), and an extended regex the guard hook matches against
    /// each segment of a Bash command (split on `; & | ( ) $ \` " '` and newlines, so `bash -c "git push"` is caught).
    struct Rule: Hashable {
        let prefix: String
        let regex: String

        /// `(^|space or /)word1<space>word2(space or end)`, so `/usr/bin/aws s3` and `sudo aws` both match.
        /// `deploy scripts` is a named rule; an MCP tool or server (`mcp__…`) is refused by name, not by the hook.
        init(prefix: String) {
            self.prefix = prefix
            if prefix == DuetPolicy.deployScripts { regex = DuetPolicy.deployScriptsRegex; return }
            if prefix.hasPrefix("mcp__") { regex = ""; return }
            let words = prefix.split(whereSeparator: \.isWhitespace).map { NSRegularExpression.escapedPattern(for: String($0)) }
            regex = "(^|[[:space:]/])" + words.joined(separator: "[[:space:]]+") + "([[:space:]]|$)"
        }

        init(prefix: String, regex: String) {
            self.prefix = prefix
            self.regex = regex
        }
    }

    /// Always refused remotely. A person approves these on the Mac or the iPhone.
    static let builtIn: [Rule] = [
        // `git -C dir push`, `git --no-pager push` too: any `push` word after `git` in the same segment.
        Rule(prefix: "git push", regex: "(^|[[:space:]/])git([[:space:]]+[^[:space:]]+)*[[:space:]]+push([[:space:]]|$)"),
        Rule(prefix: "gh pr create"),
        Rule(prefix: "gh pr merge"),
        Rule(prefix: "gh pr close"),
        Rule(prefix: "gh release"),
        Rule(prefix: "gh repo delete"),
        Rule(prefix: "gh workflow run"),
        Rule(prefix: "gh api"),
        Rule(prefix: "aws"),
        Rule(prefix: "sam"),
        Rule(prefix: "terraform"),
        Rule(prefix: "cdk"),
        Rule(prefix: "pulumi"),
        Rule(prefix: "kubectl"),
        Rule(prefix: "helm"),
        Rule(prefix: "wrangler"),
        Rule(prefix: "vercel"),
        Rule(prefix: "netlify"),
        Rule(prefix: "fly"),
        Rule(prefix: "flyctl"),
        Rule(prefix: "firebase deploy"),
        Rule(prefix: "eas submit"),
        Rule(prefix: "xcrun altool"),
        Rule(prefix: "fastlane"),
        Rule(prefix: "npm publish"),
        Rule(prefix: "ssh"),
        Rule(prefix: "scp"),
        Rule(prefix: "rsync"),
    ]

    /// What "Allow Git Commands" lifts from `builtIn`.
    static let gitUnblocked: Set<String> = ["git push", "gh pr create"]

    /// Still refused with "Allow Git Commands": pushes that rewrite or delete remote history (`--force`, `-f`,
    /// `--force-with-lease`, `+branch`, `--delete`, `-d`, `:branch`, `--mirror`, `--prune`).
    static let gitGuards: [Rule] = [
        Rule(prefix: "git push --force",
             regex: "(^|[[:space:]/])git([[:space:]]+[^[:space:]]+)*[[:space:]]+push([[:space:]]+[^[:space:]]+)*[[:space:]]+"
                + "(-[A-Za-z]*[fd][A-Za-z]*|--force[^[:space:]]*|--delete|--mirror|--prune|[+][^[:space:]]+|:[^[:space:]]*)([[:space:]]|$)"),
        // Claude Code's own deny rule for the short form; the regex above already covers it in the hook.
        Rule(prefix: "git push -f", regex: ""),
    ]

    /// With "Allow Git Commands", these run without a permission prompt (Claude Code `permissions.allow`).
    /// Deny rules still win over them, so a force push is refused even though `git push` is allowed.
    static let gitAllowed = [
        "git status", "git diff", "git log", "git show", "git blame", "git add", "git rm", "git mv", "git commit",
        "git restore", "git reset", "git stash", "git branch", "git checkout", "git switch", "git fetch", "git pull",
        "git push", "git merge", "git rebase", "git cherry-pick", "git revert", "git tag", "git remote",
        "git rev-parse", "git worktree", "gh pr create", "gh pr view", "gh pr list", "gh pr status", "gh pr checks",
        "gh pr diff",
    ]

    /// A workspace can add this to refuse scripts named like deploys: `./deploy.sh`, `scripts/deploy-prod`,
    /// `npm run deploy:prod`, `make deploy`, `sh deploy.sh`. Only where the segment starts, so a commit message
    /// or `grep deploy` still runs.
    static let deployScripts = "deploy scripts"
    static let deployScriptsRegex = "^[[:space:]]*(sudo[[:space:]]+)?((npm|pnpm|yarn|bun)[[:space:]]+(run[[:space:]]+)?|make[[:space:]]+|just[[:space:]]+|(ba|z)?sh[[:space:]]+)?([^[:space:]]*/)?[^[:space:]/]*deploy[^[:space:]]*([[:space:]]|$)"

    /// Every rule for a workspace: the built-in list (less push and PR creation where git is allowed) plus its own
    /// prefixes.
    static func rules(for access: DuetAccess) -> [Rule] {
        let base = access.allowsGit ? builtIn.filter { !gitUnblocked.contains($0.prefix) } + gitGuards : builtIn
        let extra = access.blockedPatterns
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { Rule(prefix: $0) }
        return base + extra.filter { e in !base.contains { $0.prefix == e.prefix } }
    }

    /// Claude Code permission rules for `permissions.allow`: the everyday git commands where git is allowed, less
    /// any the workspace blocks itself.
    static func allowRules(for access: DuetAccess) -> [String] {
        guard access.allowsGit else { return [] }
        let blocked = Set(rules(for: access).map(\.prefix))
        return gitAllowed.filter { !blocked.contains($0) }.map { "Bash(\($0):*)" }
    }

    /// Claude Code permission rules for `permissions.deny`.
    static func denyRules(for access: DuetAccess) -> [String] {
        rules(for: access).compactMap { rule in
            if rule.prefix == deployScripts { return nil }
            if rule.prefix.hasPrefix("mcp__") { return rule.prefix }
            return "Bash(\(rule.prefix):*)"
        }
    }

    /// The extended regexes the guard hook checks, one per line.
    static func guardLines(for access: DuetAccess) -> [String] {
        rules(for: access).map(\.regex).filter { !$0.isEmpty }
    }

    /// Splits a shell command the way the guard hook does.
    static func segments(of command: String) -> [String] {
        let separators = CharacterSet(charactersIn: ";&|()$`\"'{}\n\r")
        return command.components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// The rule a Bash command breaks, if any. The guard script does the same with `grep -E`.
    static func blockedRule(command: String, rules: [Rule]) -> Rule? {
        let parts = segments(of: command)
        for rule in rules where !rule.regex.isEmpty {
            // POSIX classes aren't ICU syntax inside brackets: `[[:space:]/]` becomes `[\s/]`.
            let icu = rule.regex.replacingOccurrences(of: "[:space:]", with: "\\s")
            guard let re = try? NSRegularExpression(pattern: icu, options: [.caseInsensitive]) else { continue }
            for part in parts where re.firstMatch(in: part, range: NSRange(part.startIndex..., in: part)) != nil {
                return rule
            }
        }
        return nil
    }

    // MARK: Permission prompts

    enum Decision: Equatable {
        case allowed
        case refused(String)
    }

    /// Whether `answer_task_permission` may allow this prompt. `summary` is the pending request as Agent Tiles
    /// shows it, e.g. `Bash(git push origin main)` or `Edit(/path/file.swift)`.
    static func mayAllow(summary: String, access: DuetAccess, taskFolder: String) -> Decision {
        let (tool, argument) = parse(summary)
        if tool == "Bash" || tool.isEmpty {
            if let rule = blockedRule(command: argument ?? summary, rules: rules(for: access)) {
                return .refused("\(rule.prefix) is blocked for remote tasks. Approve it on the Mac or the iPhone.")
            }
        }
        switch access.approvals {
        case .none:
            return .refused("This workspace doesn't allow remote approvals. Approve it on the Mac or the iPhone.")
        case .safeOnly:
            let reads: Set<String> = ["Read", "Glob", "Grep", "LS", "NotebookRead", "TodoWrite"]
            let edits: Set<String> = ["Edit", "MultiEdit", "Write", "NotebookEdit"]
            if reads.contains(tool) { return .allowed }
            if edits.contains(tool), let path = argument, isInside(path, folder: taskFolder) { return .allowed }
            return .refused("Only reads and edits inside the task folder can be approved remotely. Approve \(tool.isEmpty ? "it" : tool) on the Mac or the iPhone.")
        }
    }

    /// `Tool(argument)` → ("Tool", "argument"); anything else → ("", nil).
    static func parse(_ summary: String) -> (tool: String, argument: String?) {
        let s = summary.trimmingCharacters(in: .whitespaces)
        guard let open = s.firstIndex(of: "("), s.hasSuffix(")") else {
            return (s.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" } ? s : "", nil)
        }
        let tool = String(s[..<open])
        let arg = String(s[s.index(after: open)..<s.index(before: s.endIndex)])
        return (tool, arg)
    }

    static func isInside(_ path: String, folder: String) -> Bool {
        let expanded = (path as NSString).expandingTildeInPath
        let absolute = expanded.hasPrefix("/") ? expanded : (folder as NSString).appendingPathComponent(expanded)
        let p = URL(fileURLWithPath: absolute).standardizedFileURL.path
        let f = URL(fileURLWithPath: folder).standardizedFileURL.path
        return p == f || p.hasPrefix(f.hasSuffix("/") ? f : f + "/")
    }
}
