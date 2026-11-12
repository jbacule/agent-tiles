import Foundation

/// Slash commands typed in the assistant's composer ("/stats personal", "/model opus"). Some run in the app
/// and answer right away without Claude; others expand to a prompt and are sent as the user's message.
struct BrainCommand: Identifiable {
    let name: String
    /// Shown after the name in the menu, such as "[profile]".
    let argument: String?
    let summary: String
    var id: String { name }

    static let all: [BrainCommand] = [
        .init(name: "stats", argument: "[profile]", summary: "Plan usage and tokens for the last 7 days"),
        .init(name: "profile", argument: "<name>", summary: "Open or switch to a profile"),
        .init(name: "usage", argument: nil, summary: "Plan usage meters for every account"),
        .init(name: "agents", argument: nil, summary: "Agents that are running right now"),
        .init(name: "today", argument: nil, summary: "Ask for a summary of today's work"),
        .init(name: "attention", argument: nil, summary: "Ask what needs you right now"),
        .init(name: "habits", argument: nil, summary: "Ask it to review and update your habits"),
        .init(name: "model", argument: "<name>", summary: "Model for this chat"),
        .init(name: "effort", argument: "<level>", summary: "Effort for this chat"),
        .init(name: "new", argument: nil, summary: "Start a new chat"),
        .init(name: "help", argument: nil, summary: "List the commands"),
    ]

    /// Commands matching what's typed so far, while the draft is still just "/name" (no argument yet).
    static func suggestions(for draft: String) -> [BrainCommand] {
        guard draft.hasPrefix("/"), !draft.contains(where: \.isWhitespace) else { return [] }
        let typed = draft.dropFirst().lowercased()
        return all.filter { $0.name.hasPrefix(typed) }
    }

    /// Splits "/stats personal" into a known command and its argument.
    static func parse(_ text: String) -> (command: BrainCommand, argument: String)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }
        let parts = trimmed.dropFirst().split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard let name = parts.first?.lowercased(), let command = all.first(where: { $0.name == name }) else { return nil }
        let argument = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : ""
        return (command, argument)
    }

    // MARK: Running

    /// Runs a typed command. Returns false when the text isn't a known command, so it goes to Claude as is.
    @MainActor
    static func run(_ text: String, chat: BrainChat, store: AppStore) -> Bool {
        guard let (command, argument) = parse(text) else { return false }
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch command.name {
        case "stats":
            stats(typed: typed, argument: argument, chat: chat, store: store)
        case "profile":
            profile(typed: typed, argument: argument, chat: chat, store: store)
        case "usage":
            chat.appendLocal(command: typed, reply: ui(["type": "usage"]))
        case "agents":
            chat.appendLocal(command: typed, reply: ui(["type": "agents"]))
        case "today":
            chat.send("Summarize what I worked on today" + (argument.isEmpty ? "" : ": \(argument)"))
        case "attention":
            chat.send("What needs my attention right now?")
        case "habits":
            chat.send("How do I usually work? Update my habits")
        case "model":
            pick(typed: typed, argument: argument, kind: "model", options: AssistantSettings.models,
                 current: chat.model, chat: chat, set: chat.setModel)
        case "effort":
            pick(typed: typed, argument: argument, kind: "effort", options: AssistantSettings.efforts,
                 current: chat.effort, chat: chat, set: chat.setEffort)
        case "new":
            chat.newConversation()
        default:
            chat.appendLocal(command: typed, reply: help)
        }
        return true
    }

    private static var help: String {
        let rows = all.map { c in
            "| `/\(c.name)\(c.argument.map { " \($0)" } ?? "")` | \(c.summary) |"
        }
        return (["| Command | What It Does |", "|---|---|"] + rows).joined(separator: "\n")
    }

    /// `/model opus`, `/effort high`: picks the option whose value or title starts with the argument.
    @MainActor
    private static func pick(typed: String, argument: String, kind: String,
                             options: [AssistantSettings.Option], current: String,
                             chat: BrainChat, set: (String) -> Void) {
        let list = options.map { "`\($0.title.lowercased())`" }.joined(separator: ", ")
        let needle = argument.lowercased()
        guard !needle.isEmpty else {
            let title = options.first { $0.value == current }?.title ?? current
            chat.appendLocal(command: typed, reply: "This chat's \(kind) is **\(title)**. Options: \(list).")
            return
        }
        guard !chat.isBusy else {
            chat.appendLocal(command: typed, reply: "Change the \(kind) after this reply.")
            return
        }
        guard let match = options.first(where: {
            $0.value.lowercased() == needle || $0.title.lowercased() == needle
        }) ?? options.first(where: {
            $0.value.lowercased().hasPrefix(needle) || $0.title.lowercased().hasPrefix(needle)
        }) else {
            chat.appendLocal(command: typed, reply: "No \(kind) called “\(argument)”. Options: \(list).")
            return
        }
        set(match.value)
        chat.appendLocal(command: typed, reply: "Switched this chat's \(kind) to **\(match.title)**.")
    }

    // MARK: Profiles

    /// `/profile personal`: shows that profile the way the profile switcher would (its own window if it has
    /// one, else the current window switches). Without a name, lists the profiles as buttons.
    @MainActor
    private static func profile(typed: String, argument: String, chat: BrainChat, store: AppStore) {
        guard !argument.isEmpty else {
            let buttons = store.profiles.map { p -> [String: Any] in
                ["label": p.name, "action": "show_profile", "profile_id": p.id.uuidString,
                 "style": p.id == store.lastProfileID ? "primary" : "default"]
            }
            chat.appendLocal(command: typed, reply: "Which profile?\n\n" + ui(["type": "buttons", "items": buttons]))
            return
        }
        guard let match = matchProfile(argument, in: store) else {
            chat.appendLocal(command: typed, reply: "No profile called “\(argument)”. Profiles: \(profileNames(store)).")
            return
        }
        let ownWindow = store.profilesWithOpenWindow.contains(match.id)
        let current = match.id == store.lastProfileID
        ProfileNavigation.show(match.id, store: store)
        let how = current ? "Already on **\(match.name)**."
            : ownWindow ? "Brought the **\(match.name)** window forward."
            : store.profilesWithOpenWindow.isEmpty ? "Opened **\(match.name)**."
            : "Switched the current window to **\(match.name)**."
        chat.appendLocal(command: typed, reply: how)
    }

    /// Exact name first, then a name starting with it, then one containing it (case-insensitive).
    @MainActor
    private static func matchProfile(_ argument: String, in store: AppStore) -> Profile? {
        let needle = argument.lowercased()
        let profiles = store.profiles
        if let p = profiles.first(where: { $0.name.lowercased() == needle }) { return p }
        if let p = profiles.first(where: { $0.name.lowercased().hasPrefix(needle) }) { return p }
        return profiles.first { $0.name.lowercased().contains(needle) }
    }

    @MainActor
    private static func profileNames(_ store: AppStore) -> String {
        store.profiles.map { "`\($0.name.lowercased())`" }.joined(separator: ", ")
    }

    // MARK: Stats

    /// `/stats` for every account, `/stats personal` for the account a profile runs on. Rescans the local
    /// session logs first (cheap after the first scan), then answers with a snapshot of the numbers.
    @MainActor
    private static func stats(typed: String, argument: String, chat: BrainChat, store: AppStore) {
        var profiles = store.profiles
        if !argument.isEmpty {
            guard let match = matchProfile(argument, in: store) else {
                chat.appendLocal(command: typed, reply: "No profile called “\(argument)”. Profiles: \(profileNames(store)).")
                return
            }
            profiles = [match]
        }
        let id = chat.appendLocal(command: typed, reply: "", done: false)
        Task { @MainActor in
            await AgentMonitoring.refreshLocalUsage(maxAge: 60)
            chat.finishLocal(id, reply: statsReply(profiles: profiles, store: store))
        }
    }

    @MainActor
    private static func statsReply(profiles: [Profile], store: AppStore) -> String {
        // Profiles that share a Claude account are one row, named by all of them.
        var order: [String] = []
        var names: [String: [String]] = [:]
        for p in profiles {
            let key = store.claudeDirectory(forProfile: p.id).standardizedFileURL.path
            guard names[key] == nil else { continue }
            order.append(key)
            names[key] = store.profiles
                .filter { store.claudeDirectory(forProfile: $0.id).standardizedFileURL.path == key }
                .map(\.name)
        }
        guard !order.isEmpty else { return "No profiles yet." }

        let locals = order.compactMap { store.localUsage[$0] }
        let total = locals.reduce(0) { $0 + $1.total }
        let sessions = locals.reduce(0) { $0 + $1.sessions }
        let today = locals.reduce(0) { $0 + ($1.days.last?.tokens ?? 0) }

        var blocks: [[String: Any]] = []
        var items: [[String: Any]] = [
            ["label": "Tokens", "value": shortTokens(total), "detail": "last 7 days", "tone": "accent"],
            ["label": "Today", "value": shortTokens(today), "detail": "tokens"],
            ["label": "Sessions", "value": "\(sessions)", "detail": "last 7 days"],
        ]
        if order.count == 1, case .loaded(let u)? = store.usage[order[0]] {
            items.append(["label": "5-Hour", "value": "\(Int(u.fiveHourPercent.rounded()))%",
                          "tone": tone(u.fiveHourPercent)])
            items.append(["label": "Weekly", "value": "\(Int(u.weeklyPercent.rounded()))%",
                          "tone": tone(u.weeklyPercent)])
        }
        blocks.append(["type": "stats", "items": items])

        if let days = locals.first?.days, !days.isEmpty {
            let format = Date.FormatStyle().weekday(.abbreviated)
            blocks.append([
                "type": "chart", "kind": "bar", "title": "Tokens per Day", "unit": "tokens",
                "labels": days.map { $0.date.formatted(format) },
                "series": order.compactMap { key -> [String: Any]? in
                    guard let local = store.localUsage[key] else { return nil }
                    return ["name": names[key]?.joined(separator: ", ") ?? "Account",
                            "values": local.days.map(\.tokens)]
                },
            ])
        }
        if order.count > 1 || store.usage[order[0]] == nil { blocks.append(["type": "usage"]) }

        var text = ui(blocks)
        let models = Dictionary(locals.flatMap(\.models).map { ($0.name, $0.tokens) }, uniquingKeysWith: +)
            .sorted { $0.value > $1.value }
        if !models.isEmpty {
            text += "\n\n| Model | Tokens | Share |\n|---|---|---|\n" + models.map { name, tokens in
                "| \(name) | \(shortTokens(tokens)) | \(total > 0 ? Int((Double(tokens) / Double(total) * 100).rounded()) : 0)% |"
            }.joined(separator: "\n")
        }
        if locals.isEmpty { text += "\n\nToken counts aren't loaded yet. Try again in a moment." }
        text += "\n\nTokens come from this Mac's session logs."
        return text
    }

    private static func tone(_ percent: Double) -> String {
        percent >= 90 ? "error" : percent >= 75 ? "attention" : "done"
    }

    /// "980", "12.4k", "3.1m", "4.2b" (like Claude Code's `/stats`).
    private static func shortTokens(_ n: Int) -> String {
        let v = Double(n)
        func short(_ x: Double, _ unit: String) -> String {
            (x >= 100 ? String(format: "%.0f", x) : String(format: "%.1f", x)) + unit
        }
        if v >= 1e9 { return short(v / 1e9, "b") }
        if v >= 1e6 { return short(v / 1e6, "m") }
        if v >= 1e3 { return short(v / 1e3, "k") }
        return "\(n)"
    }

    private static func ui(_ spec: Any) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: spec)) ?? Data("{}".utf8)
        return "```ui\n" + String(decoding: data, as: UTF8.self) + "\n```"
    }
}
