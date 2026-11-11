import SwiftUI

/// One agent in the inspector (mockup `.card`).
struct AgentCard: View {
    @Environment(AppStore.self) private var store
    let terminal: TerminalSession
    let showsProfile: Bool
    /// The terminal is the active pane of this window's profile.
    var isFocused = false
    /// Shows the terminal's profile (switching or bringing forward a window) without focusing anything.
    let showProfile: () -> Void
    @State private var hovering = false

    var body: some View {
        let t = terminal
        let needsYou = t.state == .needsYou
        let background = store.isBackground(t.id)

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                StateDot(state: t.state).id(t.state)
                Text(t.title.isEmpty ? "Claude" : t.title)
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.fg)
                    .lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if hovering, !needsYou {
                    hoverActions(background: background)
                } else if background {
                    Chip(text: "background")
                }
            }
            .frame(minHeight: 20)

            // Working turns tick every second; everything else only needs "5m ago" accuracy.
            TimelineView(.periodic(from: .now, by: t.state == .working ? 1 : 30)) { context in
                Text(meta(now: context.date))
                    .font(Theme.monoSmall).foregroundStyle(Theme.faint)
                    .lineLimit(1).truncationMode(.tail)
            }
            .padding(.leading, 15).padding(.top, 2)

            detail
                .padding(.leading, 15).padding(.top, 5)

            if let note = t.headsUp {
                headsUp(note)
                    .padding(.leading, 15).padding(.top, 6)
            }

            if needsYou {
                HStack(spacing: 5) {
                    if t.pendingPermission?.isQuestion == true {
                        // Questions are answered in the terminal, where each choice is visible.
                        Button("Answer", action: reveal)
                            .buttonStyle(TileButtonStyle(primary: true))
                    } else {
                        Button("Allow") { store.answer(t.id, .yes) }
                            .buttonStyle(TileButtonStyle(primary: true))
                        Button("Deny") { store.answer(t.id, .no) }
                            .buttonStyle(TileButtonStyle())
                        Button(background ? "Attach" : "Jump to", action: reveal)
                            .buttonStyle(TileButtonStyle())
                    }
                }
                .padding(.leading, 15).padding(.top, 8)
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 7).fill(Theme.pane)
            if needsYou { RoundedRectangle(cornerRadius: 7).fill(Theme.attention.opacity(0.13)) }
        }
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(borderColor(needsYou: needsYou)))
        .contentShape(RoundedRectangle(cornerRadius: 7))
        .onHover { hovering = $0 }
        .onTapGesture(perform: reveal)
        .help(background ? "Open in a new tab" : "Show terminal")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(t.title), \(t.state.label)")
        .accessibilityAction(named: "Show terminal", reveal)
    }

    private func borderColor(needsYou: Bool) -> ThemeColor {
        if needsYou { return Theme.attention }
        if isFocused { return Theme.accent.opacity(0.55) }
        return hovering ? Theme.line2 : Theme.line
    }

    /// The line(s) under the meta: the permission being asked, the current tool, or Claude's last reply.
    @ViewBuilder private var detail: some View {
        let t = terminal
        switch t.state {
        case .needsYou:
            Text(t.pendingPermission?.summary ?? "Claude needs your input")
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.attention)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        case .done where !t.lastReply.isEmpty || !t.lastActivity.isEmpty, .idle where !t.lastReply.isEmpty:
            Text(t.lastReply.isEmpty ? t.lastActivity : t.lastReply)
                .font(.system(size: 11.5)).foregroundStyle(Theme.muted)
                .lineSpacing(1.5)
                .lineLimit(2).truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
        default:
            if !t.lastActivity.isEmpty {
                Text(t.lastActivity)
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.muted)
                    .lineLimit(1).truncationMode(.tail)
            }
        }
    }

    /// The last "✦ Heads up" note from Claude Code, kept after Claude closes it.
    private func headsUp(_ note: HeadsUpNote) -> some View {
        HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text("✦ \(note.tag)").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.accent)
                    Text(note.shownAt, style: .relative).font(Theme.monoSmall).foregroundStyle(Theme.faint)
                }
                Text(note.text)
                    .font(.system(size: 11.5)).foregroundStyle(Theme.fg)
                    .lineSpacing(1.5)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            SidebarIconButton(systemImage: "xmark", help: "Clear this note", size: 18) {
                terminal.headsUp = nil
            }
        }
        .padding(.horizontal, 7).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 5).fill(Theme.accentSoft))
        .help("Claude Code closes these notes after about 20 seconds. In the terminal: 1 Learn more · 2 Knew this already · 0 Dismiss")
    }

    /// Small icon actions shown while the pointer is over the card (clicking the card itself shows the terminal).
    @ViewBuilder private func hoverActions(background: Bool) -> some View {
        HStack(spacing: 1) {
            if terminal.state == .done {
                SidebarIconButton(systemImage: "checkmark", help: "Mark as seen", size: 20, hoverFill: Theme.raise) {
                    store.markSeen(terminal.id)
                }
            }
            if background {
                SidebarIconButton(systemImage: "rectangle.split.2x1", help: "Open in a split", size: 20) {
                    place(.splitRight)
                }
                SidebarIconButton(systemImage: "xmark", help: "End this terminal's process", size: 20) {
                    store.kill(terminal.id)
                }
            }
        }
    }

    private func place(_ mode: OpenMode) {
        let title = store.project(terminal.projectID)?.name ?? "Terminal"
        // Show the terminal's profile first so the placement is visible.
        showProfile()
        if store.isBackground(terminal.id) { store.place(terminal.id, mode: mode, title: title) }
    }

    private func reveal() {
        showProfile()
        store.focus(terminal.id)
    }

    private func meta(now: Date) -> String {
        let t = terminal
        var parts: [String] = []
        if let project = store.project(t.projectID) { parts.append(project.name) }
        if showsProfile, let profile = store.profile(t.profileID) { parts.append(profile.name) }
        switch t.state {
        case .working:
            parts.append("working \(Self.duration(now.timeIntervalSince(t.turnStartedAt ?? t.updatedAt)))")
        case .needsYou:
            parts.append("asked \(Self.relative(t.updatedAt, now: now))")
        case .done:
            let end = t.turnEndedAt ?? t.updatedAt
            var done = "done " + end.formatted(date: Calendar.current.isDate(end, inSameDayAs: now) ? .omitted : .abbreviated,
                                               time: .shortened)
            if let start = t.turnStartedAt { done += " · took \(Self.duration(end.timeIntervalSince(start)))" }
            parts.append(done)
        case .idle, .shell:
            let since = Self.relative(t.updatedAt, now: now)
            parts.append(since == "just now" ? "idle" : "idle \(since)")
        }
        return parts.joined(separator: " · ")
    }

    /// "14s", "2m 14s", "1h 5m".
    static func duration(_ interval: TimeInterval) -> String {
        let s = max(0, Int(interval))
        switch s {
        case ..<60: return "\(s)s"
        case ..<3600: return "\(s / 60)m \(s % 60)s"
        default: return "\(s / 3600)h \(s % 3600 / 60)m"
        }
    }

    static func relative(_ date: Date, now: Date) -> String {
        let s = max(0, Int(now.timeIntervalSince(date)))
        switch s {
        case ..<60: return "just now"
        case ..<3600: return "\(s / 60)m ago"
        case ..<86400: return "\(s / 3600)h ago"
        default: return "\(s / 86400)d ago"
        }
    }
}

/// Small mono label (mockup `.chip`); `accent` for the "background" chip.
struct Chip: View {
    var text: String
    var accent = true

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, design: .monospaced))
            .foregroundStyle(accent ? Theme.accent : Theme.muted)
            .lineLimit(1)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4).fill(accent ? Theme.accent.opacity(0.14) : Theme.raise))
    }
}
