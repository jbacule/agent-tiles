import SwiftUI
import AppKit

/// The menu bar item: an icon that shows what needs you, and a themed dropdown to jump to agents, see what is
/// working or finished, and check usage. Turned on and off in Settings → Notifications ("Menu bar icon").
struct AgentTilesMenuBar: Scene {
    let store: AppStore
    @Bindable var settings: NotificationSettings

    var body: some Scene {
        MenuBarExtra(isInserted: $settings.menuBarIcon) {
            MenuBarPanel()
                .environment(store)
                .appTheme(store.lastProfileID.flatMap(store.profile)?.theme ?? .midnight)
        } label: {
            MenuBarLabel(store: store)
        }
        .menuBarExtraStyle(.window)
    }
}

// MARK: - Icon

private struct MenuBarLabel: View {
    let store: AppStore

    var body: some View {
        let agents = store.agents(in: nil)
        let waiting = agents.filter { $0.state == .needsYou }.count
        let working = agents.contains { $0.state == .working }
        let palette = (store.lastProfileID.flatMap(store.profile)?.theme ?? .midnight).palette
        Image(nsImage: MenuBarIcon.image(waiting: waiting, working: working, palette: palette))
            .accessibilityLabel(waiting > 0 ? "Agent Tiles, \(waiting) waiting on you" : "Agent Tiles")
    }
}

/// Draws the status item image. Idle: tile outline. Working: filled tiles. Needs you: filled tiles and an
/// attention pill with the count. Idle and working are template images (the menu bar tints them); the
/// needs-you image is drawn in color, with the glyph tinted to the menu bar's label color at draw time.
enum MenuBarIcon {
    static func image(waiting: Int, working: Bool, palette: ThemePalette) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
        let name = waiting > 0 || working ? "square.grid.2x2.fill" : "square.grid.2x2"
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: "Agent Tiles")?
            .withSymbolConfiguration(config) else { return NSImage() }
        guard waiting > 0 else {
            symbol.isTemplate = true
            return symbol
        }

        let text = NSAttributedString(string: waiting > 99 ? "99+" : "\(waiting)", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .bold),
            .foregroundColor: Theme.accentInk.nsColor(in: palette, dark: true),
        ])
        let textSize = text.size()
        let pillHeight: CGFloat = 14
        let pillWidth = max(pillHeight, ceil(textSize.width) + 8)
        let gap: CGFloat = 3
        let height = max(symbol.size.height, pillHeight)
        let size = NSSize(width: symbol.size.width + gap + pillWidth, height: height)
        let pillFill = Theme.attention.nsColor(in: palette, dark: true)

        let image = NSImage(size: size, flipped: false) { _ in
            // Glyph, tinted with the label color of whatever appearance the menu bar draws in.
            let glyphRect = NSRect(x: 0, y: (height - symbol.size.height) / 2,
                                   width: symbol.size.width, height: symbol.size.height)
            symbol.draw(in: glyphRect)
            NSColor.labelColor.set()
            glyphRect.fill(using: .sourceAtop)

            let pill = NSRect(x: symbol.size.width + gap, y: (height - pillHeight) / 2,
                              width: pillWidth, height: pillHeight)
            pillFill.setFill()
            NSBezierPath(roundedRect: pill, xRadius: pillHeight / 2, yRadius: pillHeight / 2).fill()
            text.draw(at: NSPoint(x: pill.midX - textSize.width / 2, y: pill.midY - textSize.height / 2))
            return true
        }
        image.isTemplate = false
        return image
    }
}

// MARK: - Dropdown

private struct MenuBarPanel: View {
    /// The dropdown's tabs; the last one used opens next time.
    @AppStorage("menuBar.tab") private var tab = "agents"
    @Environment(AppStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss

    /// Longest list shown per section; the rest are counted.
    private static let sectionLimit = 6

    var body: some View {
        let agents = store.agents(in: nil)
        let waiting = agents.filter { $0.state == .needsYou }
        let working = agents.filter { $0.state == .working }
            .sorted { ($0.turnStartedAt ?? $0.updatedAt) < ($1.turnStartedAt ?? $1.updatedAt) }
        let finished = agents.filter { $0.state == .done }
            .sorted { ($0.turnEndedAt ?? $0.updatedAt) > ($1.turnEndedAt ?? $1.updatedAt) }

        VStack(alignment: .leading, spacing: 0) {
            header(waiting: waiting.count, working: working.count)
            tabs
            if tab == "assistant" {
                Theme.line.frame(height: 1)
                BrainChatView(compact: true) {
                    dismiss()
                    BrainPanel.show(store: store)
                }
                .frame(width: 420, height: 520)
            } else {
                agentsTab(waiting: waiting, working: working, finished: finished)
            }
        }
        .frame(width: tab == "assistant" ? 420 : 330)
        .background(Theme.raise)
    }

    private var tabs: some View {
        HStack(spacing: 2) {
            ForEach([("agents", "Agents"), ("assistant", "Assistant")], id: \.0) { key, title in
                Button { tab = key } label: {
                    Text(title)
                        .font(.system(size: 12, weight: tab == key ? .semibold : .regular))
                        .foregroundStyle(tab == key ? Theme.fg : Theme.muted)
                        .frame(maxWidth: .infinity).frame(height: 24)
                        .background(RoundedRectangle(cornerRadius: 6).fill(tab == key ? Theme.pane : ThemeColor.clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.panel))
        .padding(.horizontal, 10).padding(.bottom, 8)
    }

    @ViewBuilder
    private func agentsTab(waiting: [TerminalSession], working: [TerminalSession],
                           finished: [TerminalSession]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if waiting.isEmpty && working.isEmpty && finished.isEmpty {
                Text("No agents need you, and none are working.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.faint)
                    .padding(.horizontal, 12).padding(.vertical, 10)
            }
            section("Needs you", waiting) { t in
                MenuBarAgentRow(terminal: t, place: place(t), detail: detail(t)) { reveal(t) }
            }
            section("Working", working) { t in
                MenuBarAgentRow(terminal: t, place: place(t), since: t.turnStartedAt) { reveal(t) }
            }
            section("Finished", finished) { t in
                MenuBarAgentRow(terminal: t, place: place(t),
                                trailing: RelativeTime.short(t.turnEndedAt ?? t.updatedAt)) { reveal(t) }
            }

            MenuDivider().padding(.top, 4)
            usage
            MenuDivider()

            VStack(spacing: 0) {
                let newProject = newSessionProject
                footerRow(.button("New Claude Session", icon: "plus", disabled: newProject == nil) {
                    guard let newProject, let project = store.project(newProject) else { return }
                    store.newClaude(in: newProject, mode: .newTab)
                    showWindow(project.profileID)
                })
                footerRow(.button("Open Agent Tiles", icon: "macwindow") { showWindow(nil) })
                footerRow(.button("Settings…", icon: "gearshape") {
                    NSApplication.shared.activate()
                    openSettings()
                })
            }
            .padding(.horizontal, 4).padding(.bottom, 4)
        }
    }

    // MARK: Sections

    private func header(waiting: Int, working: Int) -> some View {
        HStack(spacing: 8) {
            Text("Agent Tiles").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.fg)
            Spacer(minLength: 8)
            if waiting > 0 {
                Text("\(waiting) waiting")
                    .font(Theme.monoSmall).foregroundStyle(Theme.attention)
                    .padding(.horizontal, 6).frame(height: 18)
                    .background(Capsule().fill(Theme.attentionSoft))
            }
            if working > 0 {
                Text("\(working) working").font(Theme.monoSmall).foregroundStyle(Theme.muted)
            }
        }
        .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 6)
    }

    @ViewBuilder
    private func section<Row: View>(_ title: String, _ terminals: [TerminalSession],
                                    @ViewBuilder row: @escaping (TerminalSession) -> Row) -> some View {
        if !terminals.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                SectionLabel(title: title)
                    .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 3)
                ForEach(terminals.prefix(Self.sectionLimit)) { row($0) }
                if terminals.count > Self.sectionLimit {
                    Text("and \(terminals.count - Self.sectionLimit) more")
                        .font(.system(size: 11)).foregroundStyle(Theme.faint)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                }
            }
            .padding(.horizontal, 4)
        }
    }

    /// Usage meters for each Claude account a profile uses. With more than one account, each is named by
    /// the profiles that use it.
    private var usage: some View {
        let accounts = Dictionary(grouping: store.profiles) {
            store.claudeDirectory(forProfile: $0.id).standardizedFileURL.path
        }
        let keys = accounts.keys.sorted()
        return VStack(alignment: .leading, spacing: 2) {
            SectionLabel(title: "Usage").padding(.horizontal, 8).padding(.bottom, 2)
            ForEach(keys, id: \.self) { key in
                let names = accounts[key, default: []].map(\.name).joined(separator: ", ")
                MenuBarUsageRow(title: keys.count > 1 ? names : nil, account: names,
                                folder: ClaudeAccounts.displayPath(URL(fileURLWithPath: key)),
                                status: store.usage[key], local: store.localUsage[key])
            }
        }
        .padding(.horizontal, 4).padding(.vertical, 8)
    }

    private func footerRow(_ item: ThemedMenuItem) -> some View {
        ThemedMenuRow(item: item) {
            dismiss()
            DispatchQueue.main.async(execute: item.action)
        }
    }

    // MARK: Text

    /// "project · profile" (profile only when there is more than one).
    private func place(_ t: TerminalSession) -> String {
        let project = store.project(t.projectID)?.name
        let profile = store.profiles.count > 1 ? store.profile(t.profileID)?.name : nil
        return [project, profile].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func detail(_ t: TerminalSession) -> String? {
        guard let permission = t.pendingPermission else { return nil }
        if permission.isQuestion { return "Has questions for you" }
        return permission.summary.isEmpty ? permission.message : permission.summary
    }

    // MARK: Actions

    /// New sessions start in the last-used window's profile, in its active (or first) project.
    private var newSessionProject: UUID? {
        let profile = store.lastProfileID ?? store.profiles.first?.id
        return profile.flatMap { store.defaultProjectID(for: $0) }
    }

    /// Jump to an agent's terminal, the same way a clicked notification does.
    private func reveal(_ t: TerminalSession) {
        dismiss()
        let id = t.id
        let profileID = t.profileID
        DispatchQueue.main.async {
            NSApplication.shared.activate()
            store.focus(id)
            if store.profilesWithOpenWindow.isEmpty {
                openWindow(value: profileID)
            } else {
                // A window shows (or switches to) the terminal's profile. See WindowRoot.
                NotificationCenter.default.post(name: .agentTilesRevealTerminal, object: id)
            }
        }
    }

    /// Bring a window forward: the profile's own window if it has one, else the last-used window, else a new
    /// one. `nil` means the last-used profile.
    private func showWindow(_ profileID: UUID?) {
        NSApplication.shared.activate()
        let open = store.profilesWithOpenWindow
        let target = profileID.flatMap { open.contains($0) || open.isEmpty ? $0 : nil }
            ?? store.lastProfileID.flatMap { open.contains($0) || open.isEmpty ? $0 : nil }
            ?? open.first
            ?? store.profiles.first?.id
        if let target { openWindow(value: target) }
    }
}

// MARK: - Usage

/// One Claude account's 5-hour and weekly meters. Hovering opens `MenuBarUsageDetails` beside the dropdown.
private struct MenuBarUsageRow: View {
    /// Shown above the meters when there is more than one account.
    let title: String?
    let account: String
    let folder: String
    let status: UsageStatus?
    let local: LocalUsage?
    @State private var hovering = false
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title {
                Text(title).font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1)
            }
            HStack(spacing: 6) {
                switch status {
                case .loaded(let usage):
                    HStack(spacing: 14) {
                        UsageMeter(label: "5-hour", percent: usage.fiveHourPercent, resetsAt: nil)
                        UsageMeter(label: "Weekly", percent: usage.weeklyPercent, resetsAt: nil)
                    }
                case .unavailable:
                    Text("Usage unavailable").foregroundStyle(Theme.faint)
                case nil:
                    Text("Loading usage…").foregroundStyle(Theme.faint)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(hovering || open ? Theme.muted : Theme.faint)
            }
        }
        .font(Theme.monoSmall)
        .foregroundStyle(Theme.muted)
        .monospacedDigit()
        .padding(.horizontal, 8).padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoverRow(hovering || open)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .hoverSubmenu(isOpen: $open) {
            MenuBarUsageDetails(account: account, folder: folder, status: status, local: local)
        }
        .onChange(of: open) { _, isOpen in
            if isOpen { Task { await AgentMonitoring.refreshLocalUsage(maxAge: 60) } }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Hover for usage details")
    }
}

/// Plan limits from Anthropic (with exact reset times, per-model weekly limits and extra usage) and the last
/// 7 days of tokens from this Mac's session logs.
private struct MenuBarUsageDetails: View {
    let account: String
    let folder: String
    let status: UsageStatus?
    let local: LocalUsage?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                Text(account).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.fg).lineLimit(1)
                Text(folder).font(Theme.monoSmall).foregroundStyle(Theme.faint).lineLimit(1).truncationMode(.middle)
            }
            .padding(.bottom, 8)

            SectionLabel(title: "Plan limits").padding(.bottom, 6)
            limits
            MenuDivider().padding(.horizontal, -6).padding(.vertical, 4)
            SectionLabel(title: "Last 7 days · this Mac").padding(.bottom, 6)
            recent
        }
        .font(Theme.monoSmall)
        .foregroundStyle(Theme.muted)
        .monospacedDigit()
        .padding(8)
        .frame(width: 290, alignment: .leading)
    }

    // MARK: Plan limits

    @ViewBuilder
    private var limits: some View {
        switch status {
        case .loaded(let usage):
            VStack(alignment: .leading, spacing: 10) {
                UsageLimitRow(title: "Current session", percent: usage.fiveHourPercent, resetsAt: usage.fiveHourResetsAt)
                UsageLimitRow(title: "Week · all models", percent: usage.weeklyPercent, resetsAt: usage.weeklyResetsAt)
                ForEach(usage.scopedWeekly ?? [], id: \.self) { limit in
                    UsageLimitRow(title: "Week · \(limit.label)", percent: limit.percent, resetsAt: limit.resetsAt)
                }
                if let extra = usage.extraUsage { extraUsage(extra) }
            }
            .padding(.bottom, 4)
        case .unavailable(let reason):
            Text(reason).font(.system(size: 11.5)).foregroundStyle(Theme.faint)
                .fixedSize(horizontal: false, vertical: true).padding(.bottom, 4)
        case nil:
            Text("Loading usage…").foregroundStyle(Theme.faint).padding(.bottom, 4)
        }
    }

    @ViewBuilder
    private func extraUsage(_ extra: ExtraUsage) -> some View {
        if extra.isEnabled, let used = extra.usedCredits {
            let spent = Self.money(used, extra.currency)
            let detail = extra.monthlyLimit.map { "\(spent) of \(Self.money($0, extra.currency))" } ?? "\(spent) spent"
            UsageLimitRow(title: "Extra usage", percent: extra.percent, detail: detail, caption: "This month")
        } else {
            HStack {
                Text("Extra usage").foregroundStyle(Theme.fg)
                Spacer()
                Text("Off").foregroundStyle(Theme.faint)
            }
        }
    }

    /// Amounts arrive in minor units (cents for USD).
    private static func money(_ minor: Double, _ currency: String?) -> String {
        (minor / 100).formatted(.currency(code: currency ?? "USD"))
    }

    // MARK: Last 7 days

    @ViewBuilder
    private var recent: some View {
        if let local, local.total > 0 {
            VStack(alignment: .leading, spacing: 10) {
                DayBars(days: local.days)
                HStack(alignment: .firstTextBaseline) {
                    stat("Tokens", Self.tokens(local.total))
                    Spacer()
                    stat("Sessions", "\(local.sessions)")
                }
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(local.models.prefix(3), id: \.self) { model in
                        HStack {
                            Text(model.name).foregroundStyle(model == local.models.first ? Theme.fg : Theme.muted)
                            Spacer()
                            Text(Self.tokens(model.tokens)).foregroundStyle(Theme.faint)
                            Text("\(Int((Double(model.tokens) / Double(local.total) * 100).rounded()))%")
                                .frame(minWidth: 34, alignment: .trailing)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("In \(Self.tokens(local.input)) · Out \(Self.tokens(local.output))")
                    Text("Cache \(Self.tokens(local.cacheRead)) read · \(Self.tokens(local.cacheWrite)) write")
                }
                .foregroundStyle(Theme.faint)
            }
        } else if local != nil {
            Text("No Claude sessions in the last 7 days.").foregroundStyle(Theme.faint)
        } else {
            Text("Reading session logs…").foregroundStyle(Theme.faint)
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Text(label)
            Text(value).fontWeight(.medium).foregroundStyle(Theme.fg)
        }
    }

    /// "980", "12.4k", "3.1m", "4.2b" (like `/stats`).
    static func tokens(_ n: Int) -> String {
        let v = Double(n)
        func short(_ x: Double, _ unit: String) -> String {
            (x >= 100 ? String(format: "%.0f", x) : String(format: "%.1f", x)) + unit
        }
        if v >= 1e9 { return short(v / 1e9, "b") }
        if v >= 1e6 { return short(v / 1e6, "m") }
        if v >= 1e3 { return short(v / 1e3, "k") }
        return "\(n)"
    }
}

/// "Current session        22%", a full-width bar, then "Resets 10:59 AM · in 2h 14m".
private struct UsageLimitRow: View {
    let title: String
    var percent: Double?
    var resetsAt: Date? = nil
    /// Replaces the percentage on the right.
    var detail: String? = nil
    /// Replaces the reset line.
    var caption: String? = nil

    var body: some View {
        let value = Int(min(100, max(0, percent ?? 0)).rounded())
        let color = value >= 90 ? Theme.error : value >= 75 ? Theme.attention : Theme.accent
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).foregroundStyle(Theme.fg).lineLimit(1)
                Spacer(minLength: 8)
                Text(detail ?? "\(value)%")
                    .fontWeight(.medium)
                    .foregroundStyle(value >= 75 ? color : Theme.fg)
            }
            if percent != nil {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 3).fill(Theme.raise)
                        RoundedRectangle(cornerRadius: 3).fill(color)
                            .frame(width: geo.size.width * CGFloat(value) / 100)
                    }
                }
                .frame(height: 5)
            }
            if let text = caption ?? resetsAt.map(Self.resetText) {
                Text(text).foregroundStyle(Theme.faint).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// "Resets 10:59 AM · in 2h 14m" today or within a day, else "Resets Thu, Nov 13, 4:59 AM".
    static func resetText(_ date: Date) -> String {
        let secs = Int(date.timeIntervalSinceNow)
        guard secs > 0 else { return "Resets soon" }
        if secs < 86_400 {
            let h = secs / 3600, m = secs % 3600 / 60
            let time = date.formatted(date: .omitted, time: .shortened)
            return "Resets \(time) · in " + (h > 0 ? "\(h)h \(m)m" : "\(m)m")
        }
        return "Resets " + date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
    }
}

/// Tokens per day as seven columns, today last and in full color.
private struct DayBars: View {
    let days: [LocalUsage.Day]
    private let height: CGFloat = 40

    var body: some View {
        let peak = max(1, days.map(\.tokens).max() ?? 1)
        HStack(alignment: .bottom, spacing: 6) {
            ForEach(Array(days.enumerated()), id: \.offset) { index, day in
                let isToday = index == days.count - 1
                VStack(spacing: 3) {
                    Text(day.tokens > 0 ? MenuBarUsageDetails.tokens(day.tokens) : "")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(Theme.faint)
                        .lineLimit(1).fixedSize()
                    RoundedRectangle(cornerRadius: 2)
                        .fill(isToday ? Theme.accent : Theme.accent.opacity(0.45))
                        .frame(height: day.tokens > 0 ? max(2, height * CGFloat(day.tokens) / CGFloat(peak)) : 1)
                        .frame(maxWidth: .infinity)
                    Text(day.date.formatted(.dateTime.weekday(.narrow)))
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(isToday ? Theme.fg : Theme.faint)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(day.date.formatted(.dateTime.weekday(.wide))): \(MenuBarUsageDetails.tokens(day.tokens)) tokens")
            }
        }
    }
}

// MARK: - Agent row

private struct MenuBarAgentRow: View {
    let terminal: TerminalSession
    let place: String
    var detail: String?
    /// Shown as a live "4m 12s" on the right (working agents).
    var since: Date?
    var trailing: String?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                StateDot(state: terminal.state, size: 7)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                VStack(alignment: .leading, spacing: 2) {
                    Text(terminal.title)
                        .font(.system(size: 12.5)).foregroundStyle(Theme.fg).lineLimit(1)
                    if !place.isEmpty {
                        Text(place).font(.system(size: 11)).foregroundStyle(Theme.faint).lineLimit(1)
                    }
                    if let detail {
                        Text(detail)
                            .font(Theme.monoSmall).foregroundStyle(Theme.attention)
                            .lineLimit(2).truncationMode(.tail)
                    }
                }
                Spacer(minLength: 8)
                if let since {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(Self.elapsed(since, now: context.date))
                    }
                    .font(Theme.monoSmall).foregroundStyle(Theme.muted).monospacedDigit()
                } else if let trailing {
                    Text(trailing).font(Theme.monoSmall).foregroundStyle(Theme.faint)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hoverRow(hovering)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Show in Agent Tiles")
    }

    /// "42s", "4m 12s", "1h 03m".
    static func elapsed(_ start: Date, now: Date) -> String {
        let s = max(0, Int(now.timeIntervalSince(start)))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m \(String(format: "%02d", s % 60))s" }
        return "\(s / 3600)h \(String(format: "%02d", s % 3600 / 60))m"
    }
}
