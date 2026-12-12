import SwiftUI

/// The iPhone app's tokens: the same palettes as the Mac (`Shared/ThemePalette.swift`).
enum Theme {
    static let bg = ThemeColor(.bg)
    static let panel = ThemeColor(.panel)
    static let pane = ThemeColor(.pane)
    static let raise = ThemeColor(.raise)
    static let line = ThemeColor(.line)
    static let line2 = ThemeColor(.line2)
    static let fg = ThemeColor(.fg)
    static let muted = ThemeColor(.muted)
    static let faint = ThemeColor(.faint)
    static let accent = ThemeColor(.accent)
    static let accentInk = ThemeColor(.accentInk)
    static let attention = ThemeColor(.attention)
    static let working = ThemeColor(.working)
    static let done = ThemeColor(.done)
    static let idle = ThemeColor(.idle)
    static let error = ThemeColor(.error)

    static let mono = Font.system(size: 13, design: .monospaced)
    static let monoSmall = Font.system(size: 12, design: .monospaced)

    static func color(for state: RemoteAgentState) -> ThemeColor {
        switch state {
        case .idle: idle
        case .working: working
        case .needsYou: attention
        case .done: done
        }
    }
}

/// Small colored dot for agent state. Pulses while working.
struct StateDot: View {
    var state: RemoteAgentState
    var size: CGFloat = 9
    @State private var pulse = false

    var body: some View {
        Circle().fill(Theme.color(for: state))
            .frame(width: size, height: size)
            .overlay {
                if state == .working {
                    Circle().stroke(Theme.working.opacity(pulse ? 0 : 0.5), lineWidth: pulse ? 7 : 0)
                        .animation(.easeOut(duration: 1.6).repeatForever(autoreverses: false), value: pulse)
                }
            }
            .onAppear { pulse = state == .working }
            .onChange(of: state) { _, s in pulse = s == .working }
    }
}

/// Small caps section title, like the Mac's `SectionLabel`.
struct SectionLabel: View {
    let title: String
    var count: Int?

    var body: some View {
        HStack(spacing: 6) {
            Text(title.uppercased())
                .font(.system(size: 11.5, weight: .semibold))
                .kerning(0.6)
                .foregroundStyle(Theme.faint)
            if let count {
                Text("\(count)").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.muted)
            }
            Spacer()
        }
    }
}

/// Filled (primary), raised (secondary) or red-tinted (destructive) buttons.
struct TileButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, destructive, attention }
    var kind: Kind = .secondary
    var compact = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 14 : 15.5, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, compact ? 14 : 18)
            .frame(minHeight: compact ? 36 : 48)
            .frame(maxWidth: compact ? nil : .infinity)
            .background(RoundedRectangle(cornerRadius: compact ? 9 : 12).fill(background))
            .overlay(RoundedRectangle(cornerRadius: compact ? 9 : 12).strokeBorder(border))
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
            .contentShape(RoundedRectangle(cornerRadius: compact ? 9 : 12))
    }

    private var foreground: ThemeColor {
        switch kind {
        case .primary: Theme.accentInk
        case .attention: Theme.accentInk
        case .secondary: Theme.fg
        case .destructive: Theme.error
        }
    }

    private var background: ThemeColor {
        switch kind {
        case .primary: Theme.accent
        case .attention: Theme.attention
        case .secondary: Theme.raise
        case .destructive: Theme.error.opacity(0.12)
        }
    }

    private var border: ThemeColor {
        switch kind {
        case .primary, .attention: ThemeColor.clear
        case .secondary: Theme.line2
        case .destructive: Theme.error.opacity(0.35)
        }
    }
}

extension View {
    /// A card on `Theme.pane` with a `Theme.line` border.
    func card(padding: CGFloat = 14, highlight: ThemeColor? = nil) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14).fill(Theme.pane))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(highlight ?? Theme.line, lineWidth: highlight == nil ? 1 : 1.5))
    }

    /// Caps content at a readable width and centers it, for the iPad's wide columns and sheets. Narrower than the
    /// cap (any iPhone), it changes nothing.
    func readableWidth(_ maxWidth: CGFloat = Theme.readableWidth) -> some View {
        frame(maxWidth: maxWidth).frame(maxWidth: .infinity)
    }
}

extension Theme {
    /// The widest a column of text, a form or a message box gets.
    static let readableWidth: CGFloat = 720
}

/// "iPad" or "iPhone", for text that names this device.
enum Device {
    static var name: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }
}

/// Small rounded label, e.g. "worktree".
struct Badge: View {
    let text: String
    var color: ThemeColor = Theme.muted

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Capsule().fill(Theme.raise))
            .overlay(Capsule().strokeBorder(Theme.line))
    }
}

enum Durations {
    /// "2m 10s", "1h 4m", "8s".
    static func short(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return s % 60 == 0 || s >= 600 ? "\(s / 60)m" : "\(s / 60)m \(s % 60)s" }
        return "\(s / 3600)h \(s % 3600 / 60)m"
    }

    /// What the agent row shows on the right.
    static func timing(_ agent: RemoteAgent, now: Date) -> String {
        switch agent.state {
        case .working:
            return short(now.timeIntervalSince(agent.turnStartedAt ?? agent.updatedAt))
        case .done:
            if let start = agent.turnStartedAt, let end = agent.turnEndedAt, end >= start {
                return "took \(short(end.timeIntervalSince(start)))"
            }
            return "\(short(now.timeIntervalSince(agent.updatedAt))) ago"
        case .needsYou, .idle:
            return "\(short(now.timeIntervalSince(agent.updatedAt))) ago"
        }
    }
}
