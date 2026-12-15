import Foundation

/// Starting, continuing and stopping tasks, for every source: the Mac (`TaskViews`), the phone (`RemoteServer`),
/// schedules (`Scheduler`) and Claude Duet (`DuetTools`).
extension DuetTasks {
    struct StartOptions: Equatable {
        /// Work in a new git worktree on its own branch.
        var worktree = true
        /// The worktree's branch. Default: `task/<slug>` (`duet/<slug>` for Claude Duet).
        var branch: String?
        var ticket: String?
        var model: String?
        var effort: String?
        /// Nil: the workspace's Claude Duet level.
        var access: DuetAccess.Access?
        var scheduleID: UUID?
    }

    enum StartError: Error, Equatable {
        case invalid(String)

        var message: String {
            switch self { case .invalid(let m): m }
        }
    }

    static let efforts = ["low", "medium", "high", "xhigh", "max"]

    /// Checks the options, adds the task as queued and returns it at once; the worktree and launch follow.
    @discardableResult
    func start(project: Project, prompt rawPrompt: String, options: StartOptions, source: DuetTask.Source)
        -> Result<DuetTask, StartError> {
        guard let store, let profile = store.profile(project.profileID) else {
            return .failure(.invalid("That project has no profile."))
        }
        let prompt = rawPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return .failure(.invalid("The prompt is empty.")) }
        let ticket = options.ticket?.trimmingCharacters(in: .whitespaces).nilIfEmpty
        var branch = options.branch?.trimmingCharacters(in: .whitespaces).nilIfEmpty
        if branch != nil && !options.worktree {
            return .failure(.invalid("A branch needs a worktree: tasks never switch the project folder's own branch."))
        }
        if let b = branch, !DuetTools.isSafeBranch(b) { return .failure(.invalid("\(b) isn't a usable branch name.")) }
        let model = options.model?.trimmingCharacters(in: .whitespaces).nilIfEmpty
        if let model, !model.allSatisfy({ $0.isLetter || $0.isNumber || "-._[]".contains($0) }) {
            return .failure(.invalid("The model must be an alias or id, such as sonnet."))
        }
        if let effort = options.effort, !Self.efforts.contains(effort) {
            return .failure(.invalid("Effort must be low, medium, high, xhigh or max."))
        }

        let id = "t_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10).lowercased()
        let slug = DuetTools.slugify(ticket, prompt)
        if options.worktree, branch == nil { branch = (source == .duet ? "duet/" : "task/") + slug }
        let title = String(prompt.split(separator: "\n", omittingEmptySubsequences: true).first ?? "").prefix(100)
        var task = DuetTask(id: id, profileID: profile.id, projectID: project.id, title: String(title), ticket: ticket,
                            branch: branch, folder: project.path, inWorktree: options.worktree, state: .queued,
                            startedAt: .now, updatedAt: .now)
        task.source = source
        task.scheduleID = options.scheduleID
        task.access = options.access
        task.prompt = prompt
        task.model = model
        add(task)

        let effort = options.effort
        Task { @MainActor in
            await self.prepareAndLaunch(id, project: project, prompt: prompt, worktree: options.worktree, branch: branch,
                                        ticket: ticket, slug: slug, model: model, effort: effort)
        }
        return .success(task)
    }

    private func prepareAndLaunch(_ id: String, project: Project, prompt: String, worktree: Bool, branch: String?,
                                  ticket: String?, slug: String, model: String?, effort: String?) async {
        guard let store else { return }
        var folder = project.path
        if worktree, let branch {
            switch await Self.makeWorktree(project: project, branch: branch, ticket: ticket, slug: slug) {
            case .success(let path): folder = path
            case .failure(let message):
                update(id) { $0.state = .failed; $0.note = message }
                return
            }
        }
        let base = try? await GitWorktree.git(["-C", folder, "rev-parse", "HEAD"]).get()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let task = task(id), task.state == .queued else { return }   // stopped while the worktree was made
        guard let profile = store.profile(project.profileID) else {
            update(id) { $0.state = .failed; $0.note = "The project's profile was removed." }
            return
        }
        if task.origin == .duet, !profile.duetAccess.enabled {
            update(id) { $0.state = .failed; $0.note = "The workspace was closed to Claude Duet." }
            return
        }
        let extras = launchExtras(for: profile, taskID: id, access: task.access, model: model, effort: effort)
        guard let terminalID = store.newClaude(in: project.id, prompt: prompt + Self.summaryInstruction, mode: nil,
                                               workingDirectory: folder, extraArgs: extras.arguments,
                                               extraEnv: extras.environment) else {
            update(id) { $0.state = .failed; $0.note = "Couldn't start Claude." }
            return
        }
        store.terminals[terminalID]?.title = String(prompt.prefix(80))
        update(id) { task in
            task.terminalID = terminalID
            task.folder = folder
            task.baseCommit = base?.nilIfEmpty
            task.state = .working
            task.promptedAt = .now
        }
    }

    // MARK: Follow-ups and stopping

    /// Sends a follow-up to a done or stopped task, resuming its session if its terminal closed. Returns an error
    /// message, or nil when sent.
    func continueTask(_ id: String, prompt rawPrompt: String) -> String? {
        guard let store, let task = sync(id) else { return "No task with that id." }
        let prompt = rawPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return "The prompt is empty." }
        guard task.state == .done || task.state == .stopped else {
            return "The task is \(task.state.title.lowercased()); follow-ups go to a done or stopped task."
        }
        let text = (prompt + Self.summaryInstruction).replacingOccurrences(of: "\r", with: "")
        if let t = terminal(for: task) {
            guard t.state == .idle || t.state == .done else { return "The agent is \(t.state.duetName)." }
            store.backend?.send(text, to: t.id)
            let tid = t.id
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { store.backend?.send("\r", to: tid) }
        } else if let sid = task.sessionID {
            // The terminal is gone: resume the session; `launchExtras` gives it the task's access level again.
            guard store.resumeClaude(sid, in: task.projectID, prompt: text) != nil else {
                return "Couldn't resume the task's session."
            }
        } else {
            return "The task never got a Claude session to continue."
        }
        update(id) { t in
            t.state = .working
            t.hasRun = false
            t.promptedAt = .now
            t.note = nil
        }
        return nil
    }

    /// Interrupts the task's agent (Esc) and marks it stopped. Its worktree and branch stay.
    func stop(_ id: String, note: String) {
        guard let store, let task = task(id) else { return }
        if let t = terminal(for: task), t.state == .working || t.state == .needsYou {
            store.backend?.send("\u{1b}", to: t.id)
        }
        update(id) { $0.state = .stopped; $0.note = note }
    }

    /// Forgets finished tasks (not their worktrees or branches).
    func clearFinished(profileID: UUID) {
        removeAll { $0.profileID == profileID && !$0.state.isActive }
    }

    // MARK: Results

    struct Details: Equatable {
        var branch: String?
        var stat: WorktreeDiffStat?
        var commits: [String] = []
        /// Claude's last reply, unredacted (only for the Mac and the phone).
        var reply: String?
        /// Whether `reply` came from the transcript, not the terminal's shortened last line.
        var fromTranscript = false

        /// The `<duet-summary>` block, or nil.
        var summary: String? { reply.flatMap(DuetRedactor.summaryBlock) }
    }

    /// The task's branch, diff, commits and last reply. Reads git and the transcript off the main actor.
    func details(_ task: DuetTask) async -> Details {
        guard let store else { return Details() }
        let account = store.claudeDirectory(forProfile: task.profileID)
        let lastReply = terminal(for: task)?.lastReply
        let sessionID = task.sessionID
        async let reply: String? = Task.detached(priority: .userInitiated) {
            guard let sessionID, let url = SessionRename.transcript(sessionID: sessionID, accountDirectory: account) else { return nil }
            return ChannelReply.finishedTurns(url, after: nil).last?.text
        }.value
        var details = await Self.gitDetails(task)
        let text = await reply
        details.reply = text ?? (lastReply?.isEmpty == false ? lastReply : nil)
        details.fromTranscript = text != nil
        return details
    }

    static func gitDetails(_ task: DuetTask) async -> Details {
        let folder = task.folder
        guard FileManager.default.fileExists(atPath: folder) else { return Details() }
        var details = Details()
        if case .success(let b) = await GitWorktree.git(["-C", folder, "rev-parse", "--abbrev-ref", "HEAD"]) {
            let name = b.trimmingCharacters(in: .whitespacesAndNewlines)
            details.branch = name == "HEAD" || name.isEmpty ? nil : name
        }
        guard let base = task.baseCommit else { return details }
        if case .success(let numstat) = await GitWorktree.git(["-C", folder, "diff", "--numstat", base]),
           case .success(let untracked) = await GitWorktree.git(["-C", folder, "ls-files", "--others", "--exclude-standard"]) {
            details.stat = WorktreeDiffStat.parse(numstat: numstat, untracked: untracked, base: String(base.prefix(8)))
        }
        if case .success(let log) = await GitWorktree.git(["-C", folder, "log", "--format=%s", "-n", "20", "\(base)..HEAD"]) {
            details.commits = log.split(separator: "\n").map(String.init)
        }
        return details
    }

    // MARK: Worktrees

    private enum Outcome { case success(String), failure(String) }

    /// Creates the task's worktree: with the project's own command when it has one, else with git under
    /// `.claude/worktrees/<slug>` (where Agent Tiles lists Claude's own worktrees).
    private static func makeWorktree(project: Project, branch: String, ticket: String?, slug: String) async -> Outcome {
        if let command = project.worktreeCommand?.trimmingCharacters(in: .whitespacesAndNewlines), !command.isEmpty {
            let result = await runShell(command, in: project.path, env: [
                "AGENT_TILES_BRANCH": branch, "AGENT_TILES_TICKET": ticket ?? "", "AGENT_TILES_SLUG": slug,
            ])
            switch result {
            case .failure(let message): return .failure("The project's worktree command failed: \(message.message)")
            case .success(let out):
                let last = out.split(separator: "\n").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
                let path = last.hasPrefix("/") ? last : (project.path as NSString).appendingPathComponent(last)
                var isDir: ObjCBool = false
                guard !last.isEmpty, FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
                    return .failure("The project's worktree command didn't print a folder path as its last line.")
                }
                return .success(path)
            }
        }
        let path = (project.worktreesPath as NSString).appendingPathComponent(slug.replacingOccurrences(of: "/", with: "-"))
        switch await GitWorktree.git(["-C", project.path, "worktree", "add", "-b", branch, path, "HEAD"]) {
        case .success: return .success(path)
        case .failure(let f): return .failure("git worktree add failed: \(f.message)")
        }
    }

    private struct ShellFailure: Error { let message: String }

    private static func runShell(_ command: String, in folder: String, env: [String: String]) async -> Result<String, ShellFailure> {
        await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-lc", command]
            process.currentDirectoryURL = URL(fileURLWithPath: folder)
            var environment = ProcessInfo.processInfo.environment
            for key in environment.keys where key.hasPrefix("CLAUDE") { environment[key] = nil }
            environment.merge(env) { $1 }
            process.environment = environment
            let out = Pipe(), err = Pipe()
            process.standardOutput = out
            process.standardError = err
            do { try process.run() } catch { return .failure(ShellFailure(message: error.localizedDescription)) }
            // A hung script mustn't hold the task forever.
            let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 180, execute: timeout)
            let outData = out.fileHandleForReading.readDataToEndOfFile()
            let errData = err.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            timeout.cancel()
            guard process.terminationStatus == 0 else {
                let text = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                return .failure(ShellFailure(message: String((text.isEmpty ? "exit status \(process.terminationStatus)" : text).suffix(300))))
            }
            return .success(String(decoding: outData, as: UTF8.self))
        }.value
    }
}

extension DuetTask.State {
    var title: String {
        switch self {
        case .queued: "Queued"
        case .working: "Working"
        case .needs_you: "Needs You"
        case .done: "Done"
        case .stopped: "Stopped"
        case .failed: "Failed"
        }
    }
}

extension DuetTask.Source {
    var title: String {
        switch self {
        case .mac: "Mac"
        case .phone: "iPhone"
        case .duet: "Claude Duet"
        case .schedule: "Schedule"
        case .session: "Claude Code"
        }
    }
}
