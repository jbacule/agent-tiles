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

/// A thin arc turning over a faint track. The turn is a Core Animation layer animation, so the render server
/// draws it: no SwiftUI body runs and nothing re-lays out per frame, and it costs nothing while the window
/// is hidden. (A SwiftUI `repeatForever` or `TimelineView` redraws the window every frame, for every
/// working agent, which kept the app near 45% CPU.)
struct WorkingSpinner: View {
    var size: CGFloat
    var lineWidth: CGFloat = 1.5
    var animated = true
    @Environment(\.themePalette) private var palette
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        SpinnerLayerView(size: size, lineWidth: lineWidth, animated: animated,
                         color: Theme.working.nsColor(in: palette, dark: scheme == .dark).cgColor)
            .frame(width: size, height: size)
    }
}

private struct SpinnerLayerView: NSViewRepresentable {
    var size: CGFloat
    var lineWidth: CGFloat
    var animated: Bool
    var color: CGColor

    func makeNSView(context: Context) -> SpinnerNSView { SpinnerNSView() }

    func updateNSView(_ view: SpinnerNSView, context: Context) {
        view.configure(size: size, lineWidth: lineWidth, animated: animated, color: color)
    }
}

final class SpinnerNSView: NSView {
    private let track = CAShapeLayer()
    private let arc = CAShapeLayer()
    private var animated = true
    private static let spinKey = "spin"

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for shape in [track, arc] {
            shape.fillColor = nil
            shape.lineCap = .round
            layer?.addSublayer(shape)
        }
        arc.strokeEnd = 0.3
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    func configure(size: CGFloat, lineWidth: CGFloat, animated: Bool, color: CGColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let bounds = CGRect(x: 0, y: 0, width: size, height: size)
        let path = CGPath(ellipseIn: bounds.insetBy(dx: lineWidth / 2, dy: lineWidth / 2), transform: nil)
        for shape in [track, arc] {
            shape.frame = bounds
            shape.path = path
            shape.lineWidth = lineWidth
        }
        track.strokeColor = color.copy(alpha: color.alpha * 0.22)
        arc.strokeColor = color
        CATransaction.commit()
        self.animated = animated
        updateSpin()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateSpin()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        track.contentsScale = scale
        arc.contentsScale = scale
    }

    private func updateSpin() {
        let spinning = animated && window != nil
        if !spinning {
            arc.removeAnimation(forKey: Self.spinKey)
            arc.transform = CATransform3DMakeRotation(.pi / 2, 0, 0, 1)   // Arc starting at the top.
            return
        }
        guard arc.animation(forKey: Self.spinKey) == nil else { return }
        arc.transform = CATransform3DIdentity
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = 2 * Double.pi
        spin.duration = 0.9
        spin.repeatCount = .infinity
        spin.isRemovedOnCompletion = false   // Survives the window or app going inactive.
        arc.add(spin, forKey: Self.spinKey)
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
