import SwiftUI

/// Search palette (⌘P by default): find sessions, projects, open terminals and schedules across all profiles, or run
/// an action. ↑/↓ move, ↩ opens (in a new tab), ⌥↩ opens in a split, ←/→ change type (with an empty
/// query), Esc closes.
struct CommandPalette: View {
    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context
    @Environment(\.openWindow) private var openWindow

    var onAddFolder: () -> Void = {}
    var onNewProfile: () -> Void = {}

    @State private var query = ""
    @State private var kind: Kind = .all
    @State private var selection = 0
    @FocusState private var fieldFocused: Bool

    enum Kind: String, CaseIterable, Identifiable {
        case all = "All", sessions = "Sessions", projects = "Projects", terminals = "Terminals", scheduled = "Scheduled"
        var id: String { rawValue }
    }

    var body: some View {
        let groups = self.groups
        let flat = groups.flatMap(\.items)

        VStack(spacing: 0) {
            // Search field
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 15)).foregroundStyle(Theme.muted)
                TextField("Search", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 17))
                    .focused($fieldFocused)
                    .onSubmit { activate(flat, split: false) }
                Button { close() } label: {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.muted)
                        .frame(width: 26, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Close (Esc)")
            }
            .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 12)

            // Type filters
            HStack(spacing: 4) {
                ForEach(Kind.allCases) { k in
                    Button { kind = k; selection = 0 } label: {
                        Text(k.rawValue)
                            .font(.system(size: 13, weight: kind == k ? .medium : .regular))
                            .foregroundStyle(kind == k ? Theme.fg : Theme.muted)
                            .padding(.horizontal, 10).frame(height: 28)
                            .background(RoundedRectangle(cornerRadius: 6).fill(kind == k ? Theme.raise : .clear))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.bottom, 10)
            .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }

            // Results
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if flat.isEmpty {
                            Text(query.isEmpty ? "Nothing here yet." : "No matches for “\(query)”.")
                                .font(.system(size: 13)).foregroundStyle(Theme.muted)
                                .padding(.horizontal, 18).padding(.vertical, 18)
                        }
                        ForEach(groups) { group in
                            Text(group.title)
                                .font(.system(size: 12)).foregroundStyle(Theme.faint)
                                .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 4)
                            ForEach(group.items) { item in
                                let index = flat.firstIndex { $0.id == item.id } ?? 0
                                PaletteRow(item: item, isSelected: index == selection)
                                    .id(item.id)
                                    .onTapGesture { selection = index; activate(flat, split: false) }
                                    .onHover { if $0 { selection = index } }
                            }
                        }
                    }
                    .padding(.horizontal, 6).padding(.bottom, 8)
                }
                .frame(maxHeight: 420)
                .onChange(of: selection) { _, new in
                    if flat.indices.contains(new) { proxy.scrollTo(flat[new].id) }
                }
            }

            // Key hints
            HStack(spacing: 14) {
                KeyHint(label: "Close", keys: ["esc"])
                KeyHint(label: "Change type", keys: ["←", "→"])
                KeyHint(label: "Open", keys: ["↩"])
                KeyHint(label: "Open in split", keys: ["⌥", "↩"])
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 18).frame(height: 40)
            .overlay(alignment: .top) { Theme.line.frame(height: 1) }
        }
        .frame(width: 640)
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.line2))
        .shadow(color: .black.opacity(0.35), radius: 30, y: 12)
        .onAppear { fieldFocused = true }
        .onChange(of: query) { selection = 0 }
        .onKeyPress(.escape) { close(); return .handled }
        .onKeyPress(.downArrow) { selection = min(selection + 1, max(flat.count - 1, 0)); return .handled }
        .onKeyPress(.upArrow) { selection = max(selection - 1, 0); return .handled }
        .onKeyPress(.leftArrow) { query.isEmpty ? (cycle(-1), .handled).1 : .ignored }
        .onKeyPress(.rightArrow) { query.isEmpty ? (cycle(1), .handled).1 : .ignored }
        .onKeyPress(.return, phases: .down) { press in
            activate(flat, split: press.modifiers.contains(.option))
            return .handled
        }
    }

    private func cycle(_ step: Int) {
        let all = Kind.allCases
        let i = all.firstIndex(of: kind) ?? 0
        kind = all[(i + step + all.count) % all.count]
        selection = 0
    }

    private func close() {
        context.showPalette = false
    }

    private func activate(_ items: [PaletteItem], split: Bool) {
        guard items.indices.contains(selection) else { return }
        let item = items[selection]
        close()
        item.run(split ? .splitRight : .newTab)
    }

    // MARK: Results

    struct Group: Identifiable {
        var title: String
        var items: [PaletteItem]
        var id: String { title }
    }

    private var groups: [Group] {
        let q = query.trimmingCharacters(in: .whitespaces)
        var out: [Group] = []
        func add(_ title: String, _ items: [PaletteItem], limit: Int = 50) {
            let matched = q.isEmpty ? items : items.filter { $0.matches(q) }
            if !matched.isEmpty { out.append(Group(title: title, items: Array(matched.prefix(limit)))) }
        }

        let sessions = store.sessions.sorted { $0.lastActivity > $1.lastActivity }
        let terminals = store.terminals.values.sorted { $0.updatedAt > $1.updatedAt }

        switch kind {
        case .all:
            if q.isEmpty {
                add("Open terminals", terminals.map(terminalItem), limit: 6)
                add("Recents", sessions.map(sessionItem), limit: 8)
                add("Actions", actions)
            } else {
                add("Sessions", sessions.map(sessionItem), limit: 12)
                add("Projects", store.projects.map(projectItem))
                add("Open terminals", terminals.map(terminalItem))
                add("Scheduled", store.schedules.map(scheduleItem))
                add("Actions", actions)
            }
        case .sessions: add("Sessions", sessions.map(sessionItem), limit: 200)
        case .projects: add("Projects", store.projects.map(projectItem))
        case .terminals: add("Open terminals", terminals.map(terminalItem))
        case .scheduled: add("Scheduled", store.schedules.map(scheduleItem))
        }
        return out
    }

    private func profileName(_ id: UUID) -> String? {
        store.profiles.count > 1 ? store.profile(id)?.name : nil
    }

    private func sessionItem(_ s: ClaudeSession) -> PaletteItem {
        let project = store.project(s.projectID)
        let live = store.terminal(forClaudeSession: s.id)
        return PaletteItem(id: "s:" + s.id, icon: "bubble.left", title: s.title,
                           subtitle: [project?.name, project.flatMap { profileName($0.profileID) }].compactMap { $0 }.joined(separator: " · "),
                           trailing: live.map { $0.state.label } ?? RelativeTime.short(s.lastActivity),
                           state: live?.state) { mode in
            guard let project else { return }
            show(profile: project.profileID)
            store.open(s, mode: mode)
        }
    }

    private func projectItem(_ p: Project) -> PaletteItem {
        PaletteItem(id: "p:" + p.id.uuidString, icon: "folder", title: p.name,
                    subtitle: [p.displayPath, profileName(p.profileID)].compactMap { $0 }.joined(separator: " · "),
                    trailing: "New terminal") { mode in
            show(profile: p.profileID)
            store.newShell(in: p.id, mode: mode)
        }
    }

    private func terminalItem(_ t: TerminalSession) -> PaletteItem {
        let project = store.project(t.projectID)
        return PaletteItem(id: "t:" + t.id.uuidString, icon: t.isAgent ? "sparkles" : "terminal", title: t.title,
                           subtitle: [project?.name, profileName(t.profileID), store.isBackground(t.id) ? "background" : nil]
                               .compactMap { $0 }.joined(separator: " · "),
                           trailing: t.state.label, state: t.state) { mode in
            show(profile: t.profileID)
            if store.isBackground(t.id) { store.place(t.id, mode: mode, title: project?.name ?? t.title) }
            else { store.focus(t.id) }
        }
    }

    private func scheduleItem(_ s: ScheduleItem) -> PaletteItem {
        PaletteItem(id: "sc:" + s.id, icon: "clock", title: s.name,
                    subtitle: s.cadence + (s.nextRun.map { " · next " + $0.formatted(.dateTime.month().day().hour().minute()) } ?? ""),
                    trailing: "Run now") { mode in
            let project = store.workspace(context.profileID).activeTerminalID.flatMap { store.terminals[$0]?.projectID }
                ?? store.projects(in: context.profileID).first?.id
            if let project, let prompt = s.prompt { store.newClaude(in: project, prompt: prompt, mode: mode) }
        }
    }

    private var actions: [PaletteItem] {
        let project = store.workspace(context.profileID).activeTerminalID.flatMap { store.terminals[$0]?.projectID }
            ?? store.projects(in: context.profileID).first?.id
        var items: [PaletteItem] = []
        if let project {
            items.append(PaletteItem(id: "a:shell", icon: "terminal", title: "New terminal", subtitle: store.project(project)?.name ?? "",
                                     trailing: "⌘T") { mode in store.newShell(in: project, mode: mode) })
            items.append(PaletteItem(id: "a:claude", icon: "plus.bubble", title: "New Claude session", subtitle: store.project(project)?.name ?? "",
                                     trailing: "") { mode in store.newClaude(in: project, mode: mode) })
            items.append(PaletteItem(id: "a:claude-worktree", icon: "arrow.triangle.branch", title: "New Claude session in worktree",
                                     subtitle: store.project(project)?.name ?? "",
                                     trailing: "") { mode in store.newClaude(in: project, inWorktree: true, mode: mode) })
        }
        items.append(PaletteItem(id: "a:folder", icon: "folder.badge.plus", title: "Add folder…", subtitle: "", trailing: "") { _ in onAddFolder() })
        items.append(PaletteItem(id: "a:profile", icon: "person.crop.circle.badge.plus", title: "New profile…", subtitle: "", trailing: "") { _ in onNewProfile() })
        items.append(PaletteItem(id: "a:agents", icon: "sidebar.right", title: context.showInspector ? "Hide agents panel" : "Show agents panel",
                                 subtitle: "", trailing: "") { _ in context.showInspector.toggle() })
        return items
    }

    /// Bring a profile into view: its own window if it has one, else switch this window.
    private func show(profile id: UUID) {
        guard id != context.profileID else { return }
        if store.profilesWithOpenWindow.contains(id) { openWindow(value: id) } else { context.profileID = id }
    }
}

struct PaletteItem: Identifiable {
    var id: String
    var icon: String
    var title: String
    var subtitle: String
    var trailing: String
    var state: AgentState? = nil
    var run: (OpenMode) -> Void

    /// Every word of the query appears in the title or subtitle (case-insensitive).
    func matches(_ query: String) -> Bool {
        let hay = (title + " " + subtitle).lowercased()
        return query.lowercased().split(separator: " ").allSatisfy { hay.contains($0) }
    }
}

private struct PaletteRow: View {
    let item: PaletteItem
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: item.icon)
                .font(.system(size: 14))
                .foregroundStyle(isSelected ? Theme.fg : Theme.muted)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.system(size: 14)).foregroundStyle(Theme.fg).lineLimit(1)
                if !item.subtitle.isEmpty {
                    Text(item.subtitle).font(.system(size: 11.5)).foregroundStyle(Theme.faint).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let state = item.state { StateDot(state: state, size: 7) }
            if !item.trailing.isEmpty {
                Text(item.trailing).font(Theme.monoSmall).foregroundStyle(Theme.muted)
            }
            if isSelected {
                Image(systemName: "return").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.muted)
            }
        }
        .padding(.horizontal, 12).frame(height: item.subtitle.isEmpty ? 38 : 46)
        .background(RoundedRectangle(cornerRadius: 8).fill(isSelected ? Theme.raise : .clear))
        .contentShape(Rectangle())
    }
}

private struct KeyHint: View {
    let label: String
    let keys: [String]

    var body: some View {
        HStack(spacing: 5) {
            Text(label).font(.system(size: 12)).foregroundStyle(Theme.muted)
            ForEach(keys, id: \.self) { key in
                Text(key).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.muted)
                    .padding(.horizontal, 5).frame(minWidth: 18, minHeight: 18)
                    .background(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.line2))
            }
        }
    }
}
