import SwiftUI
import AppKit

/// Design tokens from the Agent Tiles mockup. Dark-first with a light variant.
enum Theme {
    static let bg = dynamic(dark: 0x0b0d12, light: 0xe7eaf0)
    static let panel = dynamic(dark: 0x12151c, light: 0xf5f6f9)
    static let pane = dynamic(dark: 0x0d1016, light: 0xffffff)
    static let raise = dynamic(dark: 0x191d27, light: 0xeceff5)
    static let line = dynamic(dark: 0x232836, light: 0xdadfe8)
    static let line2 = dynamic(dark: 0x2d3344, light: 0xc9cfdc)
    static let fg = dynamic(dark: 0xd8dce7, light: 0x1a1e29)
    static let muted = dynamic(dark: 0x878ea2, light: 0x5d6579)
    static let faint = dynamic(dark: 0x5a6175, light: 0x8b92a5)
    static let accent = dynamic(dark: 0x86a8ff, light: 0x3559cc)
    static let accentInk = dynamic(dark: 0x0b0d12, light: 0xffffff)
    static let attention = dynamic(dark: 0xf2b24e, light: 0xa86a0c)
    static let working = dynamic(dark: 0x53c4d8, light: 0x0c7f95)
    static let done = dynamic(dark: 0x71d093, light: 0x1f7f47)
    static let idle = dynamic(dark: 0x8a91a6, light: 0x7a8297)
    static let error = dynamic(dark: 0xef7171, light: 0xc53b3b)

    static let mono = Font.system(size: 12, design: .monospaced)
    static let monoSmall = Font.system(size: 11, design: .monospaced)
    static let sectionLabel = Font.system(size: 11, weight: .medium)

    static func color(for state: AgentState) -> Color {
        switch state {
        case .shell: faint
        case .idle: idle
        case .working: working
        case .needsYou: attention
        case .done: done
        }
    }

    private static func dynamic(dark: UInt32, light: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        })
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xff) / 255,
                  green: CGFloat((hex >> 8) & 0xff) / 255,
                  blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
    }
}

/// Small colored dot for agent state. Pulses while working.
struct StateDot: View {
    var state: AgentState?
    var size: CGFloat = 8
    @State private var pulse = false

    var body: some View {
        Group {
            if state == .shell {
                Circle().strokeBorder(Theme.faint, lineWidth: 1.5)
            } else {
                Circle().fill(state.map(Theme.color(for:)) ?? Theme.faint.opacity(0.5))
            }
        }
        .frame(width: size, height: size)
        .overlay {
            if state == .working {
                Circle().stroke(Theme.working.opacity(pulse ? 0 : 0.5), lineWidth: pulse ? 6 : 0)
                    .animation(.easeOut(duration: 1.6).repeatForever(autoreverses: false), value: pulse)
            }
        }
        .onAppear { pulse = state == .working }
    }
}
