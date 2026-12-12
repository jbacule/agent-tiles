import SwiftUI

/// Soft tints derived from the theme (mockup `--accent-soft`, `--attn-soft`).
extension Theme {
    static var accentSoft: ThemeColor { accent.opacity(0.14) }
    static var attentionSoft: ThemeColor { attention.opacity(0.13) }
}

enum SidebarMetrics {
    static let rowHeight: CGFloat = 28
    static let corner: CGFloat = 6
    /// Leading inset of rows nested under a project: lines up with the name after its 18pt initial tile.
    static let nestedInset: CGFloat = 30
}

/// Compact relative time: `now`, `6m`, `3h`, `2d`, `5w`, `1y`.
enum RelativeTime {
    static func short(_ date: Date, now: Date = .now) -> String {
        let s = max(0, now.timeIntervalSince(date))
        switch s {
        case ..<60: return "now"
        case ..<3600: return "\(Int(s / 60))m"
        case ..<86_400: return "\(Int(s / 3600))h"
        case ..<(86_400 * 14): return "\(Int(s / 86_400))d"
        case ..<(86_400 * 365): return "\(Int(s / (86_400 * 7)))w"
        default: return "\(Int(s / (86_400 * 365)))y"
        }
    }

    /// For future times (schedules): `in 5m`, `in 3h`, `tomorrow 09:00`-style kept compact.
    static func until(_ date: Date, now: Date = .now) -> String {
        let s = date.timeIntervalSince(now)
        if s <= 60 { return "now" }
        if s < 3600 { return "in \(Int(s / 60))m" }
        if Calendar.current.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if s < 86_400 * 6 {
            return date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

/// Uppercase 11pt section label with letter spacing (mockup `.sec-h`).
struct SectionLabel: View {
    let title: String
    var body: some View {
        Text(title.uppercased())
            .font(Theme.sectionLabel)
            .tracking(0.8)
            .foregroundStyle(Theme.faint)
            .lineLimit(1)
    }
}

/// Small square icon button (mockup `.ib`).
struct SidebarIconButton: View {
    let systemImage: String
    let help: String
    var size: CGFloat = 22
    /// Fill used on hover; rows that already show `raise` on hover use `panel`.
    var hoverFill: ThemeColor = Theme.raise
    /// Persistent "on" look (accent tint), e.g. a profile whose window is open.
    var isOn = false
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isOn ? Theme.accent : (hovering ? Theme.fg : Theme.muted))
                .frame(width: size, height: size)
                .background(RoundedRectangle(cornerRadius: 5)
                    .fill(isOn ? Theme.accentSoft : (hovering ? hoverFill : .clear)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .onHover { hovering = $0 }
    }
}

/// Profile or project initial in a rounded tile (mockup `.av`).
struct ProfileAvatar: View {
    let initial: String
    var size: CGFloat = 22

    var body: some View {
        Text(initial)
            .font(.system(size: size >= 28 ? 12 : (size < 20 ? 10 : 11), weight: .semibold, design: .monospaced))
            .foregroundStyle(Theme.accent)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size >= 28 ? 6 : (size < 20 ? 4 : 5)).fill(Theme.accentSoft))
    }
}

/// Row background that highlights on hover.
struct HoverRowBackground: ViewModifier {
    var isHovering: Bool
    var isSelected = false

    func body(content: Content) -> some View {
        content.background(
            RoundedRectangle(cornerRadius: SidebarMetrics.corner)
                .fill(isSelected ? Theme.accentSoft : (isHovering ? Theme.raise : .clear))
        )
    }
}

extension View {
    func hoverRow(_ hovering: Bool, selected: Bool = false) -> some View {
        modifier(HoverRowBackground(isHovering: hovering, isSelected: selected))
    }
}

/// Pill button used inside sheets and row actions (mockup `.btn` / `.btn.pri`).
struct SidebarButtonStyle: ButtonStyle {
    var primary = false
    var compact = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 11 : 12.5, weight: .medium))
            .padding(.horizontal, compact ? 7 : 14)
            .frame(height: compact ? 22 : 30)
            .foregroundStyle(primary ? Theme.accentInk : Theme.fg)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(primary ? Theme.accent : Theme.raise)
                    .opacity(configuration.isPressed ? 0.8 : 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(primary ? .clear : Theme.line2, lineWidth: 1)
            )
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(Rectangle())
    }
}
