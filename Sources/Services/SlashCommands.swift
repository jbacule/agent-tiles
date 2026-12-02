import Foundation

/// The slash commands a Claude session takes, for the chat's `/` menu: Claude Code's built-in ones, custom
/// commands (`commands/**/*.md` in the account folder and the project's `.claude`), and skills (the session's own
/// list from its transcript, plus `skills/*/SKILL.md` in both places).
enum SlashCommands {
    static let builtIn: [RemoteCommand] = [
        .init(name: "add-dir", detail: "Add a working directory", takesArgument: true),
        .init(name: "agents", detail: "Manage subagent configurations"),
        .init(name: "clear", detail: "Clear the conversation and start fresh"),
        .init(name: "compact", detail: "Summarize the conversation to free up context", takesArgument: true),
        .init(name: "config", detail: "Open the settings panel"),
        .init(name: "context", detail: "Show how the context window is used"),
        .init(name: "cost", detail: "Show the session's token use and cost"),
        .init(name: "doctor", detail: "Check the Claude Code installation"),
        .init(name: "effort", detail: "Set the reasoning effort", takesArgument: true),
        .init(name: "export", detail: "Export the conversation"),
        .init(name: "help", detail: "Show help and available commands"),
        .init(name: "hooks", detail: "Manage hooks"),
        .init(name: "init", detail: "Create a CLAUDE.md for this project"),
        .init(name: "login", detail: "Sign in to an Anthropic account"),
        .init(name: "logout", detail: "Sign out"),
        .init(name: "mcp", detail: "Manage MCP servers"),
        .init(name: "memory", detail: "Edit CLAUDE.md memory files"),
        .init(name: "model", detail: "Choose the model", takesArgument: true),
        .init(name: "permissions", detail: "View and change tool permissions"),
        .init(name: "plugin", detail: "Manage plugins"),
        .init(name: "pr-comments", detail: "Get comments from a GitHub pull request"),
        .init(name: "release-notes", detail: "Show the release notes"),
        .init(name: "resume", detail: "Resume another conversation"),
        .init(name: "review", detail: "Review a pull request", takesArgument: true),
        .init(name: "rewind", detail: "Go back to an earlier point in the conversation"),
        .init(name: "security-review", detail: "Security review of the pending changes"),
        .init(name: "status", detail: "Show version, model and account"),
        .init(name: "statusline", detail: "Set up the status line"),
        .init(name: "todos", detail: "List the current to-dos"),
        .init(name: "usage", detail: "Show plan usage limits"),
        .init(name: "vim", detail: "Toggle vim editing mode"),
    ]

    /// Built-in commands first, then custom commands and skills by name. A custom one with a built-in's name
    /// replaces it, as in Claude Code.
    static func list(account: URL, project: String, skills: [(name: String, detail: String)]) -> [RemoteCommand] {
        var custom: [String: RemoteCommand] = [:]
        let projectClaude = URL(fileURLWithPath: project).appendingPathComponent(".claude", isDirectory: true)
        for root in [account, projectClaude] {
            for command in commands(in: root.appendingPathComponent("commands", isDirectory: true)) {
                custom[command.name] = command
            }
            for command in skillFiles(in: root.appendingPathComponent("skills", isDirectory: true)) {
                custom[command.name] = command
            }
        }
        for skill in skills where custom[skill.name] == nil {
            custom[skill.name] = RemoteCommand(name: skill.name, detail: skill.detail, takesArgument: true)
        }
        let builtIns = builtIn.filter { custom[$0.name] == nil }
        return builtIns + custom.values.sorted { $0.name < $1.name }
    }

    // MARK: Files

    /// `commands/frontend/test.md` → `/frontend:test`.
    private static func commands(in dir: URL) -> [RemoteCommand] {
        guard let walker = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { return [] }
        var out: [RemoteCommand] = []
        for case let url as URL in walker where url.pathExtension == "md" {
            let relative = url.path.dropFirst(dir.path.count + 1).dropLast(3)
            let name = relative.replacingOccurrences(of: "/", with: ":")
            guard !name.isEmpty else { continue }
            let info = frontMatter(url)
            out.append(RemoteCommand(name: name, detail: info.description ?? "Custom command",
                                     takesArgument: info.argumentHint != nil ? true : nil))
            if out.count > 300 { break }
        }
        return out
    }

    private static func skillFiles(in dir: URL) -> [RemoteCommand] {
        guard let folders = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        else { return [] }
        return folders.compactMap { folder in
            let file = folder.appendingPathComponent("SKILL.md")
            guard FileManager.default.fileExists(atPath: file.path) else { return nil }
            let info = frontMatter(file)
            return RemoteCommand(name: info.name ?? folder.lastPathComponent, detail: info.description ?? "Skill",
                                 takesArgument: true)
        }
    }

    /// `name`, `description` and `argument-hint` from a file's `---` header, or its first line as the description.
    private static func frontMatter(_ url: URL) -> (name: String?, description: String?, argumentHint: String?) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return (nil, nil, nil) }
        defer { try? handle.close() }
        let head = String(decoding: handle.readData(ofLength: 4096), as: UTF8.self)
        var lines = head.components(separatedBy: "\n")[...]
        var name: String?, description: String?, hint: String?
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---" {
            lines = lines.dropFirst()
            while let line = lines.first, line.trimmingCharacters(in: .whitespaces) != "---" {
                lines = lines.dropFirst()
                guard let colon = line.firstIndex(of: ":") else { continue }
                let key = line[..<colon].trimmingCharacters(in: .whitespaces)
                var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                // A YAML block (`description: >-` then indented lines).
                if [">", ">-", "|", "|-", ">+", "|+"].contains(value) {
                    var block: [String] = []
                    while let next = lines.first, next.hasPrefix(" ") || next.hasPrefix("\t") {
                        block.append(next.trimmingCharacters(in: .whitespaces))
                        lines = lines.dropFirst()
                    }
                    value = block.joined(separator: " ")
                }
                switch key {
                case "name": name = value
                case "description": description = value
                case "argument-hint": hint = value
                default: break
                }
            }
            lines = lines.dropFirst()
        }
        if description?.isEmpty ?? true {
            description = lines.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# ").union(.whitespaces)) }
                .first { !$0.isEmpty }
        }
        return (name, description.map { $0.count > 140 ? String($0.prefix(139)) + "…" : $0 }, hint)
    }
}
