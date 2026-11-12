import SwiftUI
import Charts

/// Rich content in Brain chat replies.
///
/// Plain Markdown blocks (headings, lists, tables, code) plus fenced ```ui blocks holding JSON: `buttons`,
/// `chart`, `stats`, `sessions`, `agents`, `usage` and `callout`. `agents` and `usage` render live app state;
/// buttons act directly in the app or send a message back to the chat. The format is described to Claude in
/// `BrainInstructions.uiGuide`.
enum BrainBlock {
    case heading(level: Int, text: String)
    case paragraph(String)
    case list(items: [String], ordered: Bool)
    case table(header: [String], rows: [[String]])
    case code(language: String, text: String)
    case ui([String: Any])
    /// A ```ui block still streaming in.
    case pending

    static func parse(_ text: String, done: Bool) -> [BrainBlock] {
        var blocks: [BrainBlock] = []
        var paragraph: [String] = []
        var listItems: [String] = []
        var listOrdered = false
        let lines = text.components(separatedBy: "\n")
        var i = 0

        func flushParagraph() {
            let joined = paragraph.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty { blocks.append(.paragraph(joined)) }
            paragraph = []
        }
        func flushList() {
            if !listItems.isEmpty { blocks.append(.list(items: listItems, ordered: listOrdered)) }
            listItems = []
        }
        func flush() { flushParagraph(); flushList() }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Fenced code, including ```ui.
            if trimmed.hasPrefix("```") {
                flush()
                let language = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces).lowercased()
                var body: [String] = []
                i += 1
                var closed = false
                while i < lines.count {
                    if lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") { closed = true; break }
                    body.append(lines[i])
                    i += 1
                }
                let code = body.joined(separator: "\n")
                if language == "ui" {
                    if let parsed = uiBlocks(code) {
                        blocks += parsed.map { .ui($0) }
                    } else if !closed && !done {
                        blocks.append(.pending)
                    } else {
                        blocks.append(.code(language: "json", text: code))
                    }
                } else {
                    blocks.append(.code(language: language, text: code))
                }
                i += 1
                continue
            }

            // Table: a | row followed by a |---| separator.
            if trimmed.hasPrefix("|"), i + 1 < lines.count, isTableSeparator(lines[i + 1]) {
                flush()
                let header = cells(trimmed)
                var rows: [[String]] = []
                i += 2
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    rows.append(cells(lines[i].trimmingCharacters(in: .whitespaces)))
                    i += 1
                }
                blocks.append(.table(header: header, rows: rows))
                continue
            }

            if let level = headingLevel(trimmed) {
                flush()
                blocks.append(.heading(level: level, text: String(trimmed.drop { $0 == "#" }).trimmingCharacters(in: .whitespaces)))
            } else if let item = listItem(trimmed) {
                flushParagraph()
                if listItems.isEmpty { listOrdered = item.ordered }
                listItems.append(item.text)
            } else if trimmed.isEmpty {
                flush()
            } else if !listItems.isEmpty && (line.hasPrefix("  ") || line.hasPrefix("\t")) {
                // Continuation of a list item.
                listItems[listItems.count - 1] += "\n" + trimmed
            } else {
                flushList()
                paragraph.append(line)
            }
            i += 1
        }
        flush()
        return blocks
    }

    private static func uiBlocks(_ json: String) -> [[String: Any]]? {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) else { return nil }
        if let one = obj as? [String: Any] { return [one] }
        if let many = obj as? [[String: Any]] { return many }
        return nil
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.hasPrefix("|") && t.contains("-") && t.allSatisfy { "|-: ".contains($0) }
    }

    private static func cells(_ row: String) -> [String] {
        var r = Substring(row)
        if r.hasPrefix("|") { r = r.dropFirst() }
        if r.hasSuffix("|") { r = r.dropLast() }
        return r.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func headingLevel(_ line: String) -> Int? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...4).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return hashes
    }

    private static func listItem(_ line: String) -> (text: String, ordered: Bool)? {
        if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") {
            return (String(line.dropFirst(2)), false)
        }
        let digits = line.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count <= 3, line.dropFirst(digits.count).hasPrefix(". ") {
            return (String(line.dropFirst(digits.count + 2)), true)
        }
        return nil
    }

    /// Inline Markdown (bold, italics, code, links).
    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

// MARK: - Message

/// One assistant reply, rendered block by block.
struct BrainMessageView: View {
    let text: String
    let done: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(BrainBlock.parse(text, done: done).enumerated()), id: \.offset) { _, block in
                BrainBlockView(block: block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct BrainBlockView: View {
    let block: BrainBlock

    var body: some View {
        switch block {
        case .heading(let level, let text):
            Text(BrainBlock.inline(text))
                .font(.system(size: level <= 1 ? 15 : level == 2 ? 14 : 13, weight: .semibold))
                .foregroundStyle(Theme.fg)
                .padding(.top, 2)
        case .paragraph(let text):
            Text(BrainBlock.inline(text))
                .font(.system(size: 13)).foregroundStyle(Theme.fg)
                .tint(Theme.accent)
                .lineSpacing(2)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case .list(let items, let ordered):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text(ordered ? "\(index + 1)." : "•")
                            .font(.system(size: 13, design: ordered ? .monospaced : .default))
                            .foregroundStyle(Theme.faint)
                        Text(BrainBlock.inline(item))
                            .font(.system(size: 13)).foregroundStyle(Theme.fg)
                            .tint(Theme.accent)
                            .lineSpacing(2)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        case .table(let header, let rows):
            BrainTable(header: header, rows: rows)
        case .code(_, let text):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(text)
                    .font(Theme.monoSmall).foregroundStyle(Theme.fg)
                    .textSelection(.enabled)
                    .padding(10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
        case .ui(let spec):
            BrainUIBlock(spec: spec)
        case .pending:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini).frame(width: 11, height: 11)
                Text("Building…").font(.system(size: 11.5)).foregroundStyle(Theme.faint)
            }
        }
    }
}

// MARK: - Table

private struct BrainTable: View {
    let header: [String]
    let rows: [[String]]

    var body: some View {
        let columns = max(header.count, rows.map(\.count).max() ?? 0)
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(0..<columns, id: \.self) { c in
                        cell(c < header.count ? header[c] : "", bold: true)
                    }
                }
                .background(Theme.raise)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    Theme.line.frame(height: 1).gridCellUnsizedAxes(.horizontal)
                    GridRow {
                        ForEach(0..<columns, id: \.self) { c in cell(c < row.count ? row[c] : "", bold: false) }
                    }
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
    }

    private func cell(_ text: String, bold: Bool) -> some View {
        Text(BrainBlock.inline(text))
            .font(.system(size: 12, weight: bold ? .semibold : .regular))
            .foregroundStyle(bold ? Theme.muted : Theme.fg)
            .textSelection(.enabled)
            .lineLimit(3)
            .frame(minWidth: 40, maxWidth: 260, alignment: .leading)
            .padding(.vertical, 6).padding(.horizontal, 9)
    }
}

// MARK: - UI blocks

private struct BrainUIBlock: View {
    let spec: [String: Any]

    var body: some View {
        switch spec["type"] as? String {
        case "buttons": BrainButtons(items: spec["items"] as? [[String: Any]] ?? [])
        case "chart": BrainChart(spec: spec)
        case "stats": BrainStats(items: spec["items"] as? [[String: Any]] ?? [])
        case "sessions": BrainSessions(items: spec["items"] as? [[String: Any]] ?? [])
        case "agents": BrainAgents(ids: spec["ids"] as? [String])
        case "usage": BrainUsage()
        case "callout": BrainCallout(spec: spec)
        default: EmptyView()
        }
    }
}

/// `{"type":"buttons","items":[{"label":"…","action":"prompt","text":"…","style":"primary"}]}`
private struct BrainButtons: View {
    let items: [[String: Any]]
    @Environment(AppStore.self) private var store
    @State private var used: Set<Int> = []

    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                let label = item["label"] as? String ?? "Go"
                let style = item["style"] as? String
                Button {
                    used.insert(index)
                    BrainActions.perform(item, store: store)
                } label: {
                    Text(label).font(.system(size: 12, weight: .medium)).lineLimit(1)
                }
                .buttonStyle(SidebarButtonStyle(primary: style == "primary", compact: true))
                .opacity(used.contains(index) && item["action"] as? String == "prompt" ? 0.55 : 1)
            }
        }
    }
}

/// `{"type":"chart","kind":"bar|line|area","title":"…","labels":[…],"series":[{"name":"…","values":[…]}],"unit":"…"}`
private struct BrainChart: View {
    let spec: [String: Any]

    private struct Point: Identifiable {
        let id: Int
        let label: String
        let series: String
        let value: Double
    }

    var body: some View {
        let labels = (spec["labels"] as? [Any])?.map { "\($0)" } ?? []
        let series = (spec["series"] as? [[String: Any]]) ?? []
        let names = series.enumerated().map { ($0.element["name"] as? String) ?? "Series \($0.offset + 1)" }
        let points: [Point] = series.enumerated().flatMap { s, item in
            ((item["values"] as? [Any]) ?? []).enumerated().compactMap { i, v -> Point? in
                guard i < labels.count, let n = (v as? NSNumber)?.doubleValue else { return nil }
                return Point(id: s * 10_000 + i, label: labels[i], series: names[s], value: n)
            }
        }
        let kind = spec["kind"] as? String ?? "bar"
        let unit = spec["unit"] as? String

        VStack(alignment: .leading, spacing: 8) {
            if let title = spec["title"] as? String {
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.fg)
            }
            Chart(points) { p in
                switch kind {
                case "line":
                    LineMark(x: .value("Label", p.label), y: .value("Value", p.value))
                        .foregroundStyle(by: .value("Series", p.series))
                        .symbol(Circle())
                case "area":
                    AreaMark(x: .value("Label", p.label), y: .value("Value", p.value))
                        .foregroundStyle(by: .value("Series", p.series))
                default:
                    BarMark(x: .value("Label", p.label), y: .value("Value", p.value))
                        .foregroundStyle(by: .value("Series", p.series))
                        .position(by: .value("Series", p.series))
                        .cornerRadius(3)
                }
            }
            .chartForegroundStyleScale(domain: names, range: names.indices.map { Self.colors[$0 % Self.colors.count] })
            .chartLegend(.hidden)
            .chartXAxis {
                AxisMarks { _ in
                    AxisValueLabel().foregroundStyle(Theme.faint).font(.system(size: 10))
                }
            }
            .chartYAxis {
                AxisMarks { value in
                    AxisGridLine().foregroundStyle(Theme.line)
                    AxisValueLabel {
                        if let n = value.as(Double.self) {
                            Text(n.formatted(.number.notation(.compactName)) + (unit.map { " \($0)" } ?? ""))
                        }
                    }
                    .foregroundStyle(Theme.faint).font(.system(size: 10))
                }
            }
            .frame(height: 170)
            if names.count > 1 {
                HStack(spacing: 12) {
                    ForEach(Array(names.enumerated()), id: \.offset) { i, name in
                        HStack(spacing: 5) {
                            RoundedRectangle(cornerRadius: 2).fill(Self.colors[i % Self.colors.count]).frame(width: 8, height: 8)
                            Text(name).font(.system(size: 11)).foregroundStyle(Theme.muted)
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
    }

    private static let colors: [ThemeColor] = [Theme.accent, Theme.working, Theme.done, Theme.attention, Theme.idle]
}

/// `{"type":"stats","items":[{"label":"…","value":"…","detail":"…","tone":"accent|working|done|attention|error"}]}`
private struct BrainStats: View {
    let items: [[String: Any]]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 8)], alignment: .leading, spacing: 8) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                VStack(alignment: .leading, spacing: 3) {
                    Text((item["label"] as? String ?? "").uppercased())
                        .font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.faint)
                        .lineLimit(1)
                    Text(item["value"].map { "\($0)" } ?? "–")
                        .font(.system(size: 18, weight: .semibold, design: .rounded))
                        .foregroundStyle(tone(item["tone"] as? String))
                        .lineLimit(1).minimumScaleFactor(0.6)
                    if let detail = item["detail"] as? String {
                        Text(detail).font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
            }
        }
    }
}

/// `{"type":"sessions","items":[{"id":"<session id>","title":"…","project":"…","account":"…","when":"…","detail":"…"}]}`
private struct BrainSessions: View {
    let items: [[String: Any]]
    @Environment(AppStore.self) private var store

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                if index > 0 { Theme.line.frame(height: 1) }
                let id = item["id"] as? String ?? ""
                let session = store.sessions.first { $0.id == id || (id.count >= 8 && $0.id.hasPrefix(id)) }
                let live = session.flatMap { store.terminal(forClaudeSession: $0.id) }
                HStack(alignment: .center, spacing: 10) {
                    Circle().fill(live.map { Theme.color(for: $0.state) } ?? Theme.faint).frame(width: 7, height: 7)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item["title"] as? String ?? session?.title ?? "Untitled")
                            .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.fg).lineLimit(1)
                        Text([item["project"] as? String, item["account"] as? String, item["when"] as? String]
                                .compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 11)).foregroundStyle(Theme.faint).lineLimit(1)
                        if let detail = item["detail"] as? String {
                            Text(BrainBlock.inline(detail)).font(.system(size: 11.5)).foregroundStyle(Theme.muted).lineLimit(2)
                        }
                    }
                    Spacer(minLength: 6)
                    if let session {
                        Button(live == nil ? "Resume" : "Show") { BrainActions.open(session, store: store) }
                            .buttonStyle(SidebarButtonStyle(compact: true))
                    } else {
                        Text("Not in a Profile").font(.system(size: 10.5)).foregroundStyle(Theme.faint)
                            .help("Add its folder to a profile to resume it here")
                    }
                }
                .padding(.vertical, 8).padding(.horizontal, 10)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
    }
}

/// `{"type":"agents","ids":["<agent id>", …]}` (omit ids for every agent). Live.
private struct BrainAgents: View {
    let ids: [String]?
    @Environment(AppStore.self) private var store

    var body: some View {
        let agents = store.agents(in: nil).filter { ids == nil || ids!.contains($0.id.uuidString) }
        VStack(spacing: 0) {
            if agents.isEmpty {
                Text("No agents running").font(.system(size: 12)).foregroundStyle(Theme.faint)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            ForEach(Array(agents.enumerated()), id: \.element.id) { index, t in
                if index > 0 { Theme.line.frame(height: 1) }
                HStack(spacing: 10) {
                    Circle().fill(Theme.color(for: t.state)).frame(width: 7, height: 7)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.project(t.projectID)?.name ?? "Agent")
                            .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.fg).lineLimit(1)
                        Text([store.profile(t.profileID)?.name, Self.stateTitle(t)].compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 11)).foregroundStyle(Theme.faint).lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    if t.state == .needsYou, let p = t.pendingPermission, !p.isQuestion {
                        Button("Deny") { store.answer(t.id, .no) }.buttonStyle(SidebarButtonStyle(compact: true))
                        Button("Allow") { store.answer(t.id, .yes) }.buttonStyle(SidebarButtonStyle(primary: true, compact: true))
                    }
                    Button("Show") { ControlTools.reveal(t, store) }.buttonStyle(SidebarButtonStyle(compact: true))
                }
                .padding(.vertical, 8).padding(.horizontal, 10)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
    }

    private static func stateTitle(_ t: TerminalSession) -> String {
        switch t.state {
        case .shell: "Shell"
        case .idle: "Idle"
        case .working: "Working"
        case .needsYou: t.pendingPermission?.isQuestion == true ? "Asking a question" : "Needs permission"
        case .done: "Done"
        }
    }
}

/// `{"type":"usage"}`: plan usage per Claude account. Live.
private struct BrainUsage: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        let accounts: [(names: String, status: UsageStatus?)] = {
            var order: [String] = []
            var names: [String: [String]] = [:]
            for p in store.profiles {
                let key = store.claudeDirectory(forProfile: p.id).standardizedFileURL.path
                if names[key] == nil { order.append(key) }
                names[key, default: []].append(p.name)
            }
            return order.map { (names[$0]!.joined(separator: ", "), store.usage[$0]) }
        }()
        VStack(spacing: 0) {
            ForEach(Array(accounts.enumerated()), id: \.offset) { index, account in
                if index > 0 { Theme.line.frame(height: 1) }
                HStack(spacing: 12) {
                    Text(account.names).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.fg)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    switch account.status {
                    case .loaded(let u)?:
                        UsageMeter(label: "5-hour", percent: u.fiveHourPercent, resetsAt: u.fiveHourResetsAt)
                        UsageMeter(label: "Weekly", percent: u.weeklyPercent, resetsAt: u.weeklyResetsAt)
                    case .unavailable(let why)?:
                        Text(why).font(.system(size: 11)).foregroundStyle(Theme.faint).lineLimit(1)
                    case nil:
                        Text("Loading…").font(.system(size: 11)).foregroundStyle(Theme.faint)
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(Theme.muted)
                .padding(.vertical, 8).padding(.horizontal, 10)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
    }
}

/// `{"type":"callout","tone":"info|success|warning","title":"…","text":"…"}`
private struct BrainCallout: View {
    let spec: [String: Any]

    var body: some View {
        let toneName = spec["tone"] as? String ?? "info"
        let color = toneName == "warning" ? Theme.attention : toneName == "success" ? Theme.done : Theme.accent
        let icon = toneName == "warning" ? "exclamationmark.triangle" : toneName == "success" ? "checkmark.circle" : "lightbulb"
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: icon).font(.system(size: 12, weight: .medium)).foregroundStyle(color).padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                if let title = spec["title"] as? String {
                    Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.fg)
                }
                if let text = spec["text"] as? String {
                    Text(BrainBlock.inline(text)).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
        .overlay(alignment: .leading) { color.frame(width: 3).clipShape(RoundedRectangle(cornerRadius: 1.5)) }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
    }
}

private func tone(_ name: String?) -> ThemeColor {
    switch name {
    case "working": Theme.working
    case "done", "success": Theme.done
    case "attention", "warning": Theme.attention
    case "error": Theme.error
    case "accent": Theme.accent
    default: Theme.fg
    }
}

// MARK: - Actions

@MainActor
enum BrainActions {
    /// Runs a button's action. Unknown or failed actions fall back to sending the label as a message.
    static func perform(_ item: [String: Any], store: AppStore) {
        let chat = BrainChat.shared
        switch item["action"] as? String {
        case "show_agent":
            if let id = (item["agent_id"] as? String).flatMap(UUID.init), let t = store.terminals[id] {
                ControlTools.reveal(t, store)
            }
        case "show_profile":
            if let id = (item["profile_id"] as? String).flatMap(UUID.init), store.profile(id) != nil {
                NSApplication.shared.activate()
                store.openProfileWindow?(id)
            }
        case "open_session":
            let id = item["session_id"] as? String ?? ""
            if let s = store.sessions.first(where: { $0.id == id || (id.count >= 8 && $0.id.hasPrefix(id)) }) {
                open(s, store: store)
            }
        case "new_session":
            if let id = (item["project_id"] as? String).flatMap(UUID.init), store.project(id) != nil,
               let terminal = store.newClaude(in: id, prompt: item["prompt"] as? String, mode: .newTab),
               let t = store.terminals[terminal] {
                ControlTools.reveal(t, store)
            }
        case "open_folder":
            if let path = item["path"] as? String {
                let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        case "open_url":
            if let s = item["url"] as? String, let url = URL(string: s), ["https", "http"].contains(url.scheme) {
                NSWorkspace.shared.open(url)
            }
        default:
            chat.send(item["text"] as? String ?? item["label"] as? String ?? "")
        }
    }

    /// Resume (or bring forward) a past session in its profile's window.
    static func open(_ session: ClaudeSession, store: AppStore) {
        store.open(session, mode: .newTab)
        if let t = store.terminal(forClaudeSession: session.id) { ControlTools.reveal(t, store) }
    }
}

// MARK: - Layout

/// Lays children out left to right, wrapping to new rows.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            x += s.width + spacing
            rowHeight = max(rowHeight, s.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, width), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX, x + s.width > bounds.maxX { x = bounds.minX; y += rowHeight + spacing; rowHeight = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            rowHeight = max(rowHeight, s.height)
        }
    }
}
