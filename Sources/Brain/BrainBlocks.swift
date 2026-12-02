import SwiftUI
import Charts

/// Rich content in Brain chat replies.
///
/// Plain Markdown blocks (headings, lists, tables, code) plus fenced ```ui blocks holding JSON: `buttons`,
/// `chart`, `stats`, `sessions`, `agents`, `usage`, `callout`, `worktrees` and `files`. `agents`, `usage`,
/// `worktrees` and `files` render live app state;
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
            if let id = (item["profile_id"] as? String).flatMap(UUID.init) {
                ProfileNavigation.show(id, store: store)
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
