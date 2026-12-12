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
                footerRow(.button("Assistant", icon: "brain", shortcut: .toggleBrain) {
                    BrainPanel.show(store: store)
                })
                footerRow(.button("New Channel", icon: "number", shortcut: .toggleChannels) {
                    showWindow(nil)
                    // After the window is up (a new one needs a moment to start listening).
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { ChannelNavigation.newChannel() }
                })
                footerRow(.button("Settings…", icon: "gearshape") {
                    NSApplication.shared.activate()
                    openSettings()
                })
            }
            .padding(.horizontal, 4).padding(.bottom, 4)
        }
        .frame(width: 330)
        .background(Theme.raise)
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
                                status: store.usage[key], local: store.localUsage[key],
                                onReset: canReset(key) ? { resetLimit(key) } : nil)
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

    /// Whether a profile on this account has a project to run `/limit-reset` in.
    private func canReset(_ accountPath: String) -> Bool {
        store.profiles.contains {
            store.claudeDirectory(forProfile: $0.id).standardizedFileURL.path == accountPath
                && store.defaultProjectID(for: $0.id) != nil
        }
    }

    /// Opens `/limit-reset` in a new tab of a profile on this account and brings its window forward.
    private func resetLimit(_ accountPath: String) {
        dismiss()
        DispatchQueue.main.async {
            guard let profileID = store.startLimitReset(accountPath: accountPath) else { return }
            showWindow(profileID)
        }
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
