import SwiftUI

/// One agent in the inspector (mockup `.card`).
struct AgentCard: View {
    @Environment(AppStore.self) private var store
    let terminal: TerminalSession
    let showsProfile: Bool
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
                if background { Chip(text: "background") }
            }

            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text(meta(now: context.date))
                    .font(Theme.monoSmall).foregroundStyle(Theme.faint)
                    .lineLimit(1).truncationMode(.tail)
            }
            .padding(.leading, 15).padding(.top, 2)

            if needsYou {
                Text(t.pendingPermission?.summary ?? "Claude needs your input")
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.attention)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(.leading, 15).padding(.top, 5)
            } else {
                Text(t.lastActivity.isEmpty ? "—" : t.lastActivity)
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.muted)
                    .lineLimit(1).truncationMode(.tail)
                    .padding(.leading, 15).padding(.top, 5)
            }

            if needsYou {
                HStack(spacing: 5) {
                    Button("Allow") { store.answer(t.id, .yes) }
                        .buttonStyle(TileButtonStyle(primary: true))
                    Button("Deny") { store.answer(t.id, .no) }
                        .buttonStyle(TileButtonStyle())
                    Button(background ? "Attach" : "Jump to", action: reveal)
                        .buttonStyle(TileButtonStyle())
                }
                .padding(.leading, 15).padding(.top, 8)
            } else if background {
                HStack(spacing: 5) {
                    Button("Attach in tab") { place(.newTab) }
                        .buttonStyle(TileButtonStyle())
                    Button("In split") { place(.splitRight) }
                        .buttonStyle(TileButtonStyle())
                    Button("End") { store.kill(t.id) }
                        .buttonStyle(TileButtonStyle())
                        .help("End this terminal's process")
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
        .overlay(RoundedRectangle(cornerRadius: 7)
            .strokeBorder(needsYou ? Theme.attention : (hovering ? Theme.line2 : Theme.line)))
        .contentShape(RoundedRectangle(cornerRadius: 7))
        .onHover { hovering = $0 }
        .onTapGesture(perform: reveal)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(t.title), \(t.state.label)")
        .accessibilityAction(named: "Show terminal", reveal)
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
        var parts: [String] = []
        if let project = store.project(terminal.projectID) { parts.append(project.name) }
        if showsProfile, let profile = store.profile(terminal.profileID) { parts.append(profile.name) }
        parts.append(Self.relative(terminal.updatedAt, now: now))
        return parts.joined(separator: " · ")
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
