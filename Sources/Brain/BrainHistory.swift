import SwiftUI

/// The assistant's conversation history, shown in a themed popup from the header's clock button.
///
/// Built for long lists: a search field (titles and everything the user asked), date groups with pinned headers,
/// and a lazily built list in a fixed-height scroll area. Rename and delete sit on each row (a popup can't open
/// another popup, so there's no `…` menu); delete asks once more on the row itself.
struct BrainHistoryList: View {
    let chat: BrainChat
    let store: AppStore
    let dismiss: () -> Void

    @State private var query = ""
    @State private var renaming: UUID?
    @State private var renameText = ""
    @FocusState private var searchFocused: Bool

    var body: some View {
        let all = chat.conversations
        let shown = filtered(all)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Theme.faint)
                TextField("Search chats", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5)).foregroundStyle(Theme.fg)
                    .focused($searchFocused)
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(Theme.faint)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.pane))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
            .padding(4)

            if shown.isEmpty {
                Text(all.isEmpty ? "No saved chats yet." : "No chats match “\(query)”.")
                    .font(.system(size: 12)).foregroundStyle(Theme.faint)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).padding(.vertical, 12)
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                        ForEach(Self.groups(shown), id: \.title) { group in
                            Section {
                                ForEach(group.items) { row($0) }
                            } header: {
                                SectionLabel(title: group.title)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 3)
                                    .background(Theme.raise)
                            }
                        }
                    }
                }
            }
            if !all.isEmpty {
                Theme.line.frame(height: 1).padding(.top, 2)
                Text(query.isEmpty ? Self.count(all.count) : "\(shown.count) of \(Self.count(all.count))")
                    .font(.system(size: 10.5)).foregroundStyle(Theme.faint)
                    .padding(.horizontal, 8).padding(.vertical, 5)
            }
        }
        .frame(width: 340, height: Self.height(for: all.count))
        .onAppear { searchFocused = true }
    }

    @ViewBuilder
    private func row(_ c: BrainChat.Conversation) -> some View {
        if renaming == c.id {
            TextField("Chat name", text: $renameText)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5)).foregroundStyle(Theme.fg)
                .padding(.horizontal, 8).frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.pane))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.accent))
                .onSubmit {
                    chat.rename(c.id, to: renameText)
                    renaming = nil
                }
                .onExitCommand { renaming = nil }
        } else {
            BrainHistoryRow(conversation: c,
                            scope: c.scopeProfileID.flatMap { store.profile($0)?.name } ?? "All Profiles",
                            isCurrent: c.id == chat.currentID,
                            onOpen: {
                                chat.open(c.id)
                                dismiss()
                            },
                            onRename: {
                                renameText = c.title
                                renaming = c.id
                            },
                            onDelete: { chat.delete(c.id) })
        }
    }

    /// All words must appear in the title or in what the user asked.
    private func filtered(_ list: [BrainChat.Conversation]) -> [BrainChat.Conversation] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return list }
        return list.filter { c in
            let hay = c.title.lowercased() + " " + c.searchText
            return words.allSatisfy(hay.contains)
        }
    }

    private static func count(_ n: Int) -> String { n == 1 ? "1 chat" : "\(n) chats" }

    /// Fixed for the whole time the popup is open (it can't resize), sized to the full list.
    private static func height(for count: Int) -> CGFloat {
        min(440, max(150, CGFloat(count) * 40 + 110))
    }

    struct Group { let title: String; let items: [BrainChat.Conversation] }

    /// Today, Yesterday, Previous 7 Days, Previous 30 Days, then one group per month.
    static func groups(_ list: [BrainChat.Conversation], now: Date = .now) -> [Group] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        let monthFormatter = DateFormatter()
        monthFormatter.dateFormat = "MMMM yyyy"
        var order: [String] = []
        var buckets: [String: [BrainChat.Conversation]] = [:]
        for c in list {
            let day = cal.startOfDay(for: c.updated)
            let days = cal.dateComponents([.day], from: day, to: today).day ?? 0
            let title: String
            switch days {
            case ..<1: title = "Today"
            case 1: title = "Yesterday"
            case 2..<7: title = "Previous 7 Days"
            case 7..<30: title = "Previous 30 Days"
            default: title = monthFormatter.string(from: c.updated)
            }
            if buckets[title] == nil { order.append(title) }
            buckets[title, default: []].append(c)
        }
        return order.map { Group(title: $0, items: buckets[$0] ?? []) }
    }
}

private struct BrainHistoryRow: View {
    let conversation: BrainChat.Conversation
    let scope: String
    let isCurrent: Bool
    let onOpen: () -> Void
    let onRename: () -> Void
    let onDelete: () -> Void

    @State private var hovering = false
    @State private var confirmingDelete = false

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(conversation.title.isEmpty ? "Untitled chat" : conversation.title)
                        .font(.system(size: 12.5, weight: isCurrent ? .semibold : .regular))
                        .foregroundStyle(Theme.fg)
                        .lineLimit(1)
                    Text("\(scope) · \(RelativeTime.short(conversation.updated))")
                        .font(.system(size: 10.5)).foregroundStyle(Theme.faint)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if confirmingDelete {
                Button("Delete") { onDelete() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.error)
                    .padding(.horizontal, 6)
                    .help("Removes it from this list. Its Claude transcript stays on disk.")
            } else if hovering {
                SidebarIconButton(systemImage: "pencil", help: "Rename", size: 20, hoverFill: Theme.panel, action: onRename)
                SidebarIconButton(systemImage: "trash", help: "Delete", size: 20, hoverFill: Theme.panel) {
                    confirmingDelete = true
                }
            }
        }
        .padding(.horizontal, 8).frame(height: 38)
        .hoverRow(hovering, selected: isCurrent)
        .onHover { inside in
            hovering = inside
            if !inside { confirmingDelete = false }
        }
    }
}
