import AppKit
import SwiftUI

/// Recursive view for a tab's `PaneNode`.
struct PaneTreeView: View {
    let node: PaneNode
    let tabID: UUID
    let profileID: UUID
    let activeTerminalID: UUID?

    var body: some View {
        switch node {
        case .pane(let terminalID):
            PaneLeaf(terminalID: terminalID, isActive: terminalID == activeTerminalID)
        case .split(let id, let axis, let ratio, let first, let second):
            SplitNodeView(splitID: id, axis: axis, ratio: ratio, first: first, second: second,
                          tabID: tabID, profileID: profileID, activeTerminalID: activeTerminalID)
        }
    }
}

/// Looks up the terminal; only re-renders when terminals are added or removed, not on output.
private struct PaneLeaf: View {
    @Environment(AppStore.self) private var store
    let terminalID: UUID
    let isActive: Bool

    var body: some View {
        if let terminal = store.terminals[terminalID] {
            PaneView(terminal: terminal, isActive: isActive)
        } else {
            RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.line, lineWidth: 1)
        }
    }
}

/// Two children with a 7pt draggable gutter. The ratio is held locally while dragging and saved on release,
/// so the tree (and the terminal NSViews) are not rebuilt per drag tick.
private struct SplitNodeView: View {
    @Environment(AppStore.self) private var store
    let splitID: UUID
    let axis: SplitAxis
    let ratio: Double
    let first: PaneNode
    let second: PaneNode
    let tabID: UUID
    let profileID: UUID
    let activeTerminalID: UUID?

    @State private var liveRatio: Double?
    @State private var hovering = false
    @State private var cursorPushed = false

    private static let gutter: CGFloat = 7
    private static let minSide: CGFloat = 160

    private var horizontal: Bool { axis == .horizontal }

    var body: some View {
        GeometryReader { geo in
            let total = horizontal ? geo.size.width : geo.size.height
            let available = max(total - Self.gutter, 1)
            let r = liveRatio ?? ratio
            let firstSize = (available * r).rounded()
            let layout = horizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))

            layout {
                child(first)
                    .frame(width: horizontal ? firstSize : nil, height: horizontal ? nil : firstSize)
                gutterView(available: available)
                child(second)
                    .frame(width: horizontal ? available - firstSize : nil,
                           height: horizontal ? nil : available - firstSize)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .coordinateSpace(.named(splitID))
        .onDisappear { setCursor(false) }
    }

    private func child(_ node: PaneNode) -> some View {
        PaneTreeView(node: node, tabID: tabID, profileID: profileID, activeTerminalID: activeTerminalID)
    }

    private func gutterView(available: CGFloat) -> some View {
        let lit = hovering || liveRatio != nil
        return ZStack {
            Color.clear
            Theme.accent
                .frame(width: horizontal ? 1 : nil, height: horizontal ? nil : 1)
                .opacity(lit ? 1 : 0)
                .animation(.easeOut(duration: 0.12), value: lit)
        }
        .frame(width: horizontal ? Self.gutter : nil, height: horizontal ? nil : Self.gutter)
        .contentShape(Rectangle())
        .onHover { inside in
            hovering = inside
            setCursor(inside || liveRatio != nil)
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .named(splitID))
                .onChanged { value in
                    let pos = horizontal ? value.location.x : value.location.y
                    liveRatio = clamp((pos - Self.gutter / 2) / available, available: available)
                    setCursor(true)
                }
                .onEnded { _ in
                    if let r = liveRatio {
                        store.setSplitRatio(r, splitID: splitID, tabID: tabID, profileID: profileID)
                    }
                    liveRatio = nil
                    setCursor(hovering)
                }
        )
        .onTapGesture(count: 2) {
            store.setSplitRatio(0.5, splitID: splitID, tabID: tabID, profileID: profileID)
        }
        .help("Drag to resize · double-click to reset")
        .accessibilityElement()
        .accessibilityLabel("Resize split")
    }

    private func clamp(_ r: Double, available: CGFloat) -> Double {
        let minR = min(0.45, Double(Self.minSide / available))
        return min(max(r, minR), 1 - minR)
    }

    private func setCursor(_ on: Bool) {
        if on, !cursorPushed {
            (horizontal ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push()
            cursorPushed = true
        } else if !on, cursorPushed {
            NSCursor.pop()
            cursorPushed = false
        }
    }
}
