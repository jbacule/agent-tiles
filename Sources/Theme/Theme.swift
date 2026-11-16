import SwiftUI
import AppKit

/// Design tokens from the Agent Tiles mockup. Each token is a `ThemeColor` that resolves against the
/// window's palette (`\.themePalette`), so every profile can pick its own theme (`AppTheme`).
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

    static let mono = Font.system(size: 12, design: .monospaced)
    static let monoSmall = Font.system(size: 11, design: .monospaced)
    static let sectionLabel = Font.system(size: 11, weight: .medium)

    static func color(for state: AgentState) -> ThemeColor {
        switch state {
        case .shell: faint
        case .idle: idle
        case .working: working
        case .needsYou: attention
        case .done: done
        }
    }
}

// MARK: - Themes

/// The themes a profile can pick. All are dark; Midnight (the original look) also has a light variant
/// that follows the system appearance.
enum AppTheme: String, CaseIterable, Identifiable {
    case midnight, graphite, dusk, ember

    var id: String { rawValue }

    var title: String {
        switch self {
        case .midnight: "Midnight"
        case .graphite: "Graphite"
        case .dusk: "Dusk"
        case .ember: "Ember"
        }
    }

    var palette: ThemePalette {
        switch self {
        case .midnight: .midnight
        case .graphite: .graphite
        case .dusk: .dusk
        case .ember: .ember
        }
    }
}

/// One theme's colors. `light` is nil for dark-only themes, which stay dark in Light Mode.
struct ThemePalette: Equatable, Sendable {
    var dark: Colors
    var light: Colors?

    struct Colors: Equatable, Sendable {
        var bg, panel, pane, raise, line, line2, fg, muted, faint: UInt32
        var accent, accentInk, attention, working, done, idle, error: UInt32

        subscript(token: ThemeColor.Token) -> UInt32 {
            switch token {
            case .bg: bg
            case .panel: panel
            case .pane: pane
            case .raise: raise
            case .line: line
            case .line2: line2
            case .fg: fg
            case .muted: muted
            case .faint: faint
            case .accent: accent
            case .accentInk: accentInk
            case .attention: attention
            case .working: working
            case .done: done
            case .idle: idle
            case .error: error
            }
        }
    }

    var isDarkOnly: Bool { light == nil }

    func hex(_ token: ThemeColor.Token, dark isDark: Bool) -> UInt32 {
        (isDark ? dark : light ?? dark)[token]
    }

    /// Blue-black, periwinkle accent. The original Agent Tiles look.
    static let midnight = ThemePalette(
        dark: Colors(bg: 0x0b0d12, panel: 0x12151c, pane: 0x0d1016, raise: 0x191d27, line: 0x232836,
                     line2: 0x2d3344, fg: 0xd8dce7, muted: 0x878ea2, faint: 0x5a6175, accent: 0x86a8ff,
                     accentInk: 0x0b0d12, attention: 0xf2b24e, working: 0x53c4d8, done: 0x71d093,
                     idle: 0x8a91a6, error: 0xef7171),
        light: Colors(bg: 0xe7eaf0, panel: 0xf5f6f9, pane: 0xffffff, raise: 0xeceff5, line: 0xdadfe8,
                      line2: 0xc9cfdc, fg: 0x1a1e29, muted: 0x5d6579, faint: 0x8b92a5, accent: 0x3559cc,
                      accentInk: 0xffffff, attention: 0xa86a0c, working: 0x0c7f95, done: 0x1f7f47,
                      idle: 0x7a8297, error: 0xc53b3b))

    /// Neutral charcoal with no color cast, mint accent.
    static let graphite = ThemePalette(
        dark: Colors(bg: 0x101010, panel: 0x171717, pane: 0x121212, raise: 0x1f1f1f, line: 0x292929,
                     line2: 0x353535, fg: 0xdcdcdc, muted: 0x8e8e8e, faint: 0x5f5f5f, accent: 0x7dd3b6,
                     accentInk: 0x101010, attention: 0xf0b350, working: 0x6cc0de, done: 0x86cf8e,
                     idle: 0x8c8c8c, error: 0xee7a72))

    /// Deep violet night, lavender accent.
    static let dusk = ThemePalette(
        dark: Colors(bg: 0x0f0c16, panel: 0x16121f, pane: 0x110e19, raise: 0x1e1929, line: 0x292337,
                     line2: 0x352d46, fg: 0xdfd9ea, muted: 0x908aa3, faint: 0x625b76, accent: 0xbfa3ff,
                     accentInk: 0x0f0c16, attention: 0xf3b65c, working: 0x6ccbe0, done: 0x7fd3a0,
                     idle: 0x928ca6, error: 0xf27c8c))

    /// Warm espresso brown, copper accent.
    static let ember = ThemePalette(
        dark: Colors(bg: 0x110e0c, panel: 0x191512, pane: 0x13100e, raise: 0x221d19, line: 0x2e2722,
                     line2: 0x3a322b, fg: 0xe6ddd3, muted: 0x9b9085, faint: 0x6a6058, accent: 0xeda071,
                     accentInk: 0x110e0c, attention: 0xf0c64e, working: 0x6fc3c9, done: 0x9ccf7e,
                     idle: 0x998f85, error: 0xef6f62))
}

extension EnvironmentValues {
    /// The palette `Theme` tokens resolve against. Set per window from its profile's theme.
    @Entry var themePalette: ThemePalette = .midnight
}

extension View {
    /// Applies a theme to this view tree. Dark-only themes also force the dark color scheme, so native
    /// bits (text fields, carets) match in Light Mode.
    @ViewBuilder func appTheme(_ theme: AppTheme) -> some View {
        let palette = theme.palette
        if palette.isDarkOnly {
            environment(\.themePalette, palette).environment(\.colorScheme, .dark)
        } else {
            environment(\.themePalette, palette)
        }
    }
}

/// A theme token. Usable anywhere a `Color` would be: as a `ShapeStyle` (`foregroundStyle`, `fill`,
/// `background`, …) and as a view that fills its frame (`Theme.line.frame(height: 1)`).
struct ThemeColor: ShapeStyle, View, Equatable {
    enum Token: Sendable { case bg, panel, pane, raise, line, line2, fg, muted, faint
        case accent, accentInk, attention, working, done, idle, error }

    /// nil is fully transparent (`ThemeColor.clear`).
    var token: Token?
    var alpha: Double = 1

    init(_ token: Token?, alpha: Double = 1) {
        self.token = token
        self.alpha = alpha
    }

    static let clear = ThemeColor(nil, alpha: 0)

    func opacity(_ value: Double) -> ThemeColor { ThemeColor(token, alpha: alpha * value) }

    func resolve(in environment: EnvironmentValues) -> Color {
        Color(nsColor: nsColor(in: environment.themePalette, dark: environment.colorScheme == .dark))
    }

    /// Concrete color for AppKit views (the terminal).
    func nsColor(in palette: ThemePalette, dark: Bool) -> NSColor {
        guard let token else { return .clear }
        return NSColor(hex: palette.hex(token, dark: dark), alpha: alpha)
    }

    var body: some View { Rectangle().fill(self) }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xff) / 255,
                  green: CGFloat((hex >> 8) & 0xff) / 255,
                  blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
    }
}

/// Agent state marker. A spinning arc while working, a dot with a soft halo when Claude needs you, a hollow
/// ring for a plain shell, and a plain dot otherwise. It always takes `size`×`size` in layout; the spinner and
/// halo draw slightly larger without moving the row's text.
struct StateDot: View {
    var state: AgentState?
    var size: CGFloat = 8
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Color.clear
            .frame(width: size, height: size)
            .overlay { marker }
            .accessibilityHidden(true)
    }

    @ViewBuilder private var marker: some View {
        switch state {
        case .working:
            WorkingSpinner(size: size + 4, lineWidth: max(1.5, size * 0.24), animated: !reduceMotion)
        case .needsYou:
            ZStack {
                Circle().fill(Theme.attention.opacity(0.22)).frame(width: size * 2, height: size * 2)
                Circle().fill(Theme.attention).frame(width: size, height: size)
            }
        case .shell:
            Circle().strokeBorder(Theme.faint, lineWidth: 1.5).frame(width: size, height: size)
        case let state?:
            Circle().fill(Theme.color(for: state)).frame(width: size, height: size)
        case nil:
            Circle().fill(Theme.faint.opacity(0.5)).frame(width: size, height: size)
        }
    }
}

/// A thin arc turning over a faint track. Driven by the clock instead of a repeating animation, so it never
/// drifts when the row around it moves or re-lays out.
struct WorkingSpinner: View {
    var size: CGFloat
    var lineWidth: CGFloat = 1.5
    var animated = true

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !animated)) { context in
            let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) / 0.9
            ZStack {
                Circle().stroke(Theme.working.opacity(0.22), lineWidth: lineWidth)
                Circle()
                    .trim(from: 0, to: 0.3)
                    .stroke(Theme.working, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(animated ? turn * 360 : -90))
            }
            .padding(lineWidth / 2)
            .frame(width: size, height: size)
        }
    }
}

/// Git branch mark (two commits on a line, a third branching off), used for sessions in a worktree.
struct BranchGlyph: View {
    var size: CGFloat = 11
    var color: ThemeColor = Theme.faint

    var body: some View {
        BranchShape()
            .stroke(color, style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
            .frame(width: size * 0.82, height: size)
    }
}

private struct BranchShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        let r = w * 0.17
        let left = rect.minX + w * 0.25, right = rect.minX + w * 0.75
        let top = CGPoint(x: left, y: rect.minY + r + 0.6)
        let bottom = CGPoint(x: left, y: rect.maxY - r - 0.6)
        let side = CGPoint(x: right, y: rect.minY + h * 0.32)
        var p = Path()
        for c in [top, bottom, side] {
            p.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        }
        p.move(to: CGPoint(x: left, y: top.y + r))
        p.addLine(to: CGPoint(x: left, y: bottom.y - r))
        p.move(to: CGPoint(x: right, y: side.y + r))
        p.addCurve(to: CGPoint(x: left, y: bottom.y - r - h * 0.08),
                   control1: CGPoint(x: right, y: side.y + h * 0.28),
                   control2: CGPoint(x: left, y: side.y + h * 0.18))
        return p
    }
}
