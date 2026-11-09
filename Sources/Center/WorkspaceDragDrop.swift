import SwiftUI
import UniformTypeIdentifiers

/// What is being dragged inside a workspace.
enum WorkspaceDragItem: Equatable {
    case pane(UUID)
    case tab(UUID)
}

/// In-app drag session for tabs and panes. The pasteboard carries only a private type (so the terminal view,
/// which accepts text and files, ignores it); the item itself is kept here.
@MainActor
enum WorkspaceDrag {
    static let type = UTType(exportedAs: "dev.jbacule.agenttiles.workspace-item")
    private(set) static var current: (item: WorkspaceDragItem, profileID: UUID)?

    static func begin(_ item: WorkspaceDragItem, profileID: UUID) -> NSItemProvider {
        current = (item, profileID)
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .ownProcess) { done in
            done(Data(), nil)
            return nil
        }
        return provider
    }

    /// The dragged item, if it is ours and from this profile's window.
    static func item(_ info: DropInfo, profileID: UUID) -> WorkspaceDragItem? {
        guard info.hasItemsConforming(to: [type]), let current, current.profileID == profileID else { return nil }
        return current.item
    }

    static func end() { current = nil }
}

// MARK: - Panes

/// Drop on a pane: a pane splits beside it (or swaps at the center); a tab merges in beside it.
struct PaneDropDelegate: DropDelegate {
    let store: AppStore
    let terminalID: UUID
    let profileID: UUID
    let size: CGSize
    @Binding var edge: PaneDropEdge?

    private func item(_ info: DropInfo) -> WorkspaceDragItem? {
        switch WorkspaceDrag.item(info, profileID: profileID) {
        case .pane(let id) where id != terminalID: return .pane(id)
        case .tab(let id) where !(store.workspace(profileID).tabs.first { $0.id == id }?.layout.contains(terminalID) ?? true):
            return .tab(id)
        default: return nil
        }
    }

    func validateDrop(info: DropInfo) -> Bool { item(info) != nil }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard let item = item(info) else {
            edge = nil
            return DropProposal(operation: .forbidden)
        }
        if case .pane = item {
            edge = .at(info.location, in: size, allowCenter: true)
        } else {
            edge = .at(info.location, in: size, allowCenter: false)
        }
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) { edge = nil }

    func performDrop(info: DropInfo) -> Bool {
        defer { edge = nil; WorkspaceDrag.end() }
        guard let item = item(info), let edge else { return false }
        switch item {
        case .pane(let id): store.movePane(id, onto: terminalID, edge: edge, in: profileID)
        case .tab(let id): store.moveTab(id, onto: terminalID, edge: edge, in: profileID)
        }
        return true
    }
}

/// Tinted half (or whole, for a swap) of the pane where the drop will land.
struct PaneDropOverlay: View {
    let edge: PaneDropEdge?

    var body: some View {
        GeometryReader { geo in
            if let edge {
                let w = geo.size.width, h = geo.size.height
                let rect: CGRect = switch edge {
                case .left: CGRect(x: 0, y: 0, width: w / 2, height: h)
                case .right: CGRect(x: w / 2, y: 0, width: w / 2, height: h)
                case .top: CGRect(x: 0, y: 0, width: w, height: h / 2)
                case .bottom: CGRect(x: 0, y: h / 2, width: w, height: h / 2)
                case .center: CGRect(x: 0, y: 0, width: w, height: h)
                }
                RoundedRectangle(cornerRadius: 6)
                    .fill(Theme.accent.opacity(0.14))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.accent, lineWidth: 1.5))
                    .overlay {
                        if edge == .center {
                            Label("Swap", systemImage: "arrow.left.arrow.right")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.accentInk)
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .background(Capsule().fill(Theme.accent))
                        }
                    }
                    .padding(4)
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
            }
        }
        .animation(.easeOut(duration: 0.12), value: edge)
        .allowsHitTesting(false)
    }
}

// MARK: - Tabs

enum TabDropIndicator: Equatable {
    case before, after
    /// A pane will move into this tab.
    case into
}

/// Drop on a tab: tabs reorder around it; a pane moves into it. Holding a pane or tab over a tab opens it,
/// so the drag can then land on an exact pane edge in it.
struct TabDropDelegate: DropDelegate {
    let store: AppStore
    let tabID: UUID
    let profileID: UUID
    let width: CGFloat
    @Binding var indicator: TabDropIndicator?
    @Binding var switchTask: Task<Void, Never>?

    private func item(_ info: DropInfo) -> WorkspaceDragItem? {
        switch WorkspaceDrag.item(info, profileID: profileID) {
        case .tab(let id) where id != tabID: return .tab(id)
        case .pane(let id) where !(store.workspace(profileID).tabs.first { $0.id == tabID }?.layout.contains(id) ?? true):
            return .pane(id)
        default: return nil
        }
    }

    func validateDrop(info: DropInfo) -> Bool { item(info) != nil }

    func dropEntered(info: DropInfo) {
        // Panes and tabs alike: once this tab opens, the drag can land on one of its pane edges
        // (a tab then merges into that split).
        guard item(info) != nil, store.workspace(profileID).activeTabID != tabID else { return }
        switchTask?.cancel()
        let store = store, tabID = tabID, profileID = profileID
        switchTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled else { return }
            store.selectTab(tabID, in: profileID)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        switch item(info) {
        case .tab: indicator = info.location.x < width / 2 ? .before : .after
        case .pane: indicator = .into
        case nil:
            indicator = nil
            return DropProposal(operation: .forbidden)
        }
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        indicator = nil
        switchTask?.cancel()
        switchTask = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        let placement = indicator
        defer { dropExited(info: info); WorkspaceDrag.end() }
        switch item(info) {
        case .tab(let id): store.moveTab(id, relativeTo: tabID, after: placement == .after, in: profileID)
        case .pane(let id): store.movePane(id, intoTab: tabID, in: profileID)
        case nil: return false
        }
        return true
    }
}

/// Drop on the tab bar past the last tab: a tab moves to the end; a pane opens in a new tab.
struct TabBarEndDropDelegate: DropDelegate {
    let store: AppStore
    let profileID: UUID
    @Binding var isTargeted: Bool

    func validateDrop(info: DropInfo) -> Bool { WorkspaceDrag.item(info, profileID: profileID) != nil }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        isTargeted = validateDrop(info: info)
        return DropProposal(operation: isTargeted ? .move : .forbidden)
    }

    func dropExited(info: DropInfo) { isTargeted = false }

    func performDrop(info: DropInfo) -> Bool {
        defer { isTargeted = false; WorkspaceDrag.end() }
        switch WorkspaceDrag.item(info, profileID: profileID) {
        case .tab(let id): store.moveTab(id, relativeTo: nil, after: true, in: profileID)
        case .pane(let id): store.movePaneToNewTab(id, in: profileID)
        case nil: return false
        }
        return true
    }
}
