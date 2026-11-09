import Foundation

enum SplitAxis: String, Codable, Hashable {
    /// Side by side (split right).
    case horizontal
    /// Stacked (split down).
    case vertical
}

enum OpenMode: Hashable {
    case newTab
    case splitRight
    case splitDown
}

/// A tab's pane tree. Leaves are terminals; splits hold a resizable ratio.
indirect enum PaneNode: Hashable {
    case pane(terminalID: UUID)
    case split(id: UUID, axis: SplitAxis, ratio: Double, first: PaneNode, second: PaneNode)

    var terminalIDs: [UUID] {
        switch self {
        case .pane(let id): [id]
        case .split(_, _, _, let a, let b): a.terminalIDs + b.terminalIDs
        }
    }

    func contains(_ terminalID: UUID) -> Bool { terminalIDs.contains(terminalID) }

    /// Replace the pane holding `target` with a split of it and `newTerminal`.
    func splitting(_ target: UUID, with newTerminal: UUID, axis: SplitAxis) -> PaneNode {
        switch self {
        case .pane(let id):
            guard id == target else { return self }
            return .split(id: UUID(), axis: axis, ratio: 0.5, first: self, second: .pane(terminalID: newTerminal))
        case .split(let sid, let ax, let r, let a, let b):
            return .split(id: sid, axis: ax, ratio: r,
                          first: a.splitting(target, with: newTerminal, axis: axis),
                          second: b.splitting(target, with: newTerminal, axis: axis))
        }
    }

    /// Remove a terminal; a split with one remaining child collapses into that child. Returns nil if empty.
    func removing(_ terminalID: UUID) -> PaneNode? {
        switch self {
        case .pane(let id):
            return id == terminalID ? nil : self
        case .split(let sid, let ax, let r, let a, let b):
            let na = a.removing(terminalID), nb = b.removing(terminalID)
            switch (na, nb) {
            case (nil, nil): return nil
            case (let x?, nil): return x
            case (nil, let y?): return y
            case (let x?, let y?): return .split(id: sid, axis: ax, ratio: r, first: x, second: y)
            }
        }
    }

    func settingRatio(_ ratio: Double, forSplit splitID: UUID) -> PaneNode {
        switch self {
        case .pane: return self
        case .split(let sid, let ax, let r, let a, let b):
            if sid == splitID { return .split(id: sid, axis: ax, ratio: min(max(ratio, 0.1), 0.9), first: a, second: b) }
            return .split(id: sid, axis: ax, ratio: r,
                          first: a.settingRatio(ratio, forSplit: splitID),
                          second: b.settingRatio(ratio, forSplit: splitID))
        }
    }
}

/// Where a dragged pane or tab lands on a target pane.
enum PaneDropEdge: Hashable {
    case left, right, top, bottom
    /// Swap places with the target pane.
    case center

    /// The edge nearest `point`, or `center` when the point is well inside and `allowCenter` is set.
    static func at(_ point: CGPoint, in size: CGSize, allowCenter: Bool) -> PaneDropEdge {
        let nx = point.x / max(size.width, 1), ny = point.y / max(size.height, 1)
        let distances: [(PaneDropEdge, CGFloat)] = [(.left, nx), (.right, 1 - nx), (.top, ny), (.bottom, 1 - ny)]
        let nearest = distances.min { $0.1 < $1.1 }!
        return allowCenter && nearest.1 > 0.25 ? .center : nearest.0
    }
}

extension PaneNode {
    /// Place `node` beside the pane holding `target`, splitting that pane toward `edge`.
    func inserting(_ node: PaneNode, beside target: UUID, edge: PaneDropEdge) -> PaneNode {
        switch self {
        case .pane(let id):
            guard id == target, edge != .center else { return self }
            let axis: SplitAxis = edge == .left || edge == .right ? .horizontal : .vertical
            let leading = edge == .left || edge == .top
            return .split(id: UUID(), axis: axis, ratio: 0.5, first: leading ? node : self, second: leading ? self : node)
        case .split(let sid, let ax, let r, let a, let b):
            return .split(id: sid, axis: ax, ratio: r,
                          first: a.inserting(node, beside: target, edge: edge),
                          second: b.inserting(node, beside: target, edge: edge))
        }
    }

    /// Exchange two terminals' positions (either may be absent from this tree).
    func swapping(_ a: UUID, _ b: UUID) -> PaneNode {
        switch self {
        case .pane(let id):
            return id == a ? .pane(terminalID: b) : id == b ? .pane(terminalID: a) : self
        case .split(let sid, let ax, let r, let x, let y):
            return .split(id: sid, axis: ax, ratio: r, first: x.swapping(a, b), second: y.swapping(a, b))
        }
    }
}

struct WorkspaceTab: Identifiable, Hashable {
    var id: UUID = UUID()
    var title: String
    var layout: PaneNode
    /// A pane shown alone, filling the tab, until restored. Ignored unless it is in a split of this tab.
    var maximizedTerminalID: UUID?

    /// The pane currently filling the tab, if any.
    var maximizedPane: UUID? {
        maximizedTerminalID.flatMap { layout.contains($0) && layout.terminalIDs.count > 1 ? $0 : nil }
    }
}

/// Per-profile tabs and focus.
struct Workspace: Hashable {
    var tabs: [WorkspaceTab] = []
    var activeTabID: UUID?
    var activeTerminalID: UUID?

    var activeTab: WorkspaceTab? { tabs.first { $0.id == activeTabID } }
}
