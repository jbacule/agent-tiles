import SwiftUI
import AppKit

// Dropdowns and `…` menus drawn in the app's own style (Theme.raise card, line2 border, accent-soft hover)
// instead of the system NSMenu or an arrowed popover. Right-click context menus stay native.

// MARK: - Popup panel

extension View {
    /// Shows `content` in a borderless panel just below this view, like a dropdown menu. It closes on a
    /// click outside, Esc, or when the window loses focus.
    func themedPopup<Content: View>(isPresented: Binding<Bool>, alignment: HorizontalAlignment = .leading,
                                    @ViewBuilder content: @escaping () -> Content) -> some View {
        background(PopupAnchor(isPresented: isPresented, alignment: alignment,
                               content: { AnyView(PopupCard(content: content)) }))
    }

    /// Right-click (or ⌃-click) menu in the themed style, opened at the pointer. Replaces `.contextMenu`.
    func themedContextMenu(_ items: @escaping () -> [ThemedMenuItem]) -> some View {
        modifier(ThemedContextMenu(items: items))
    }
}

private struct ThemedContextMenu: ViewModifier {
    let items: () -> [ThemedMenuItem]
    /// Where the menu opens, in screen coordinates; nil when closed.
    @State private var point: NSPoint?

    func body(content: Content) -> some View {
        content
            .overlay(RightClickCatcher { point = $0 })
            .background(PopupAnchor(
                isPresented: Binding(get: { point != nil }, set: { if !$0 { point = nil } }),
                alignment: .leading, point: point,
                content: { AnyView(PopupCard {
                    ThemedMenuList(items: items(), minWidth: 190, dismiss: { point = nil })
                }) }))
    }
}

/// Transparent overlay that takes only right-clicks and ⌃-clicks; every other event (left clicks, drags,
/// hover) passes through to the view underneath.
private struct RightClickCatcher: NSViewRepresentable {
    let onRightClick: (NSPoint) -> Void

    func makeNSView(context: Context) -> CatcherView { CatcherView() }
    func updateNSView(_ view: CatcherView, context: Context) { view.onRightClick = onRightClick }

    final class CatcherView: NSView {
        var onRightClick: (NSPoint) -> Void = { _ in }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent else { return nil }
            let isContextClick = event.type == .rightMouseDown
                || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
            return isContextClick ? super.hitTest(point) : nil
        }

        override func rightMouseDown(with event: NSEvent) { open(event) }
        override func mouseDown(with event: NSEvent) { open(event) }   // Only ⌃-clicks get here.
        override func menu(for event: NSEvent) -> NSMenu? { nil }

        private func open(_ event: NSEvent) {
            guard let window else { return }
            onRightClick(window.convertPoint(toScreen: event.locationInWindow))
        }
    }
}

/// The card every popup sits in. Pads itself by `PopupCard.shadowInset` so its panel has room for the shadow.
struct PopupCard<Content: View>: View {
    static var shadowInset: CGFloat { 10 }
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .padding(4)
            .background(RoundedRectangle(cornerRadius: 9).fill(Theme.raise))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.line2, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .fixedSize()
            .padding(Self.shadowInset)   // Room for the shadow inside the panel.
            .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }
}

private struct PopupAnchor: NSViewRepresentable {
    @Binding var isPresented: Bool
    var alignment: HorizontalAlignment
    /// Open at this screen point (context menus) instead of below the anchor view.
    var point: NSPoint? = nil
    var content: () -> AnyView

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let c = context.coordinator
        c.onClose = { isPresented = false }
        // The panel hosts its own view tree, outside this window's environment; carry the theme over.
        let palette = context.environment.themePalette
        let scheme = context.environment.colorScheme
        let content = { AnyView(self.content().environment(\.themePalette, palette).environment(\.colorScheme, scheme)) }
        if isPresented {
            // A click on the trigger while open first closes the popup (focus leaves the panel), then the
            // trigger's action reopens it. Treat that as "close".
            if point == nil, c.panel == nil, let closed = c.closedAt, Date().timeIntervalSince(closed) < 0.3 {
                DispatchQueue.main.async { isPresented = false }
                return
            }
            if let panel = c.panel, c.shownAt == point {
                panel.host.rootView = content()
            } else {
                c.close()
                c.show(content(), below: view, at: point, alignment: alignment)
            }
        } else {
            c.close()
        }
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) { coordinator.close() }

    @MainActor
    final class Coordinator {
        var panel: PopupPanel?
        var shownAt: NSPoint?
        var closedAt: Date?
        var onClose: () -> Void = {}
        private var observers: [NSObjectProtocol] = []
        private var keyMonitor: Any?

        func show(_ root: AnyView, below anchor: NSView, at point: NSPoint?, alignment: HorizontalAlignment) {
            guard let window = anchor.window else { return }
            let panel = PopupPanel(root: root)
            let size = panel.host.fittingSize
            let rect = point.map { NSRect(origin: $0, size: .zero).offsetBy(dx: 0, dy: 4) }
                ?? window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
            let inset: CGFloat = 10   // Matches PopupCard's shadow padding.
            var x = alignment == .trailing ? rect.maxX - size.width + inset : rect.minX - inset
            var y = rect.minY - size.height + inset - 4
            if let screen = window.screen?.visibleFrame {
                x = min(max(x, screen.minX), screen.maxX - size.width)
                if y < screen.minY { y = rect.maxY - inset + 4 }   // No room below: open above.
            }
            panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
            window.addChildWindow(panel, ordered: .above)
            panel.makeKeyAndOrderFront(nil)
            self.panel = panel
            shownAt = point

            observers.append(NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.dismiss() }
                })
            // Esc closes. So does any click outside the popup: a right-click doesn't take focus from the
            // panel, so without this a second right-click menu would open on top of the first.
            keyMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
                    guard let self, let panel = self.panel else { return event }
                    if event.type == .keyDown {
                        guard event.keyCode == 53, event.window === panel else { return event }
                        self.dismiss()
                        return nil
                    }
                    if event.window !== panel { self.dismiss() }
                    return event
                }
        }

        private func dismiss() {
            guard panel != nil else { return }
            close()
            closedAt = Date()
            onClose()
        }

        func close() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
            guard let panel else { return }
            self.panel = nil
            shownAt = nil
            let parent = panel.parent
            parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            parent?.makeKey()
        }
    }
}

final class PopupPanel: NSPanel {
    let host: NSHostingView<AnyView>

    init(root: AnyView) {
        host = NSHostingView(rootView: root)
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false   // The card draws its own.
        level = .popUpMenu
        isReleasedWhenClosed = false
        contentView = host
    }

    // Key so the rows get hover and the panel knows when a click lands elsewhere.
    override var canBecomeKey: Bool { true }
}

// MARK: - Menu rows

/// One entry in a `ThemedMenu`.
struct ThemedMenuItem: Identifiable {
    enum Kind { case action, divider }
    let id = UUID()
    var kind: Kind = .action
    var title = ""
    var icon: String?
    var shortcut: ShortcutAction?
    var isDestructive = false
    var isDisabled = false
    var isChecked = false
    var action: () -> Void = {}

    static func button(_ title: String, icon: String? = nil, shortcut: ShortcutAction? = nil,
                       destructive: Bool = false, disabled: Bool = false, checked: Bool = false,
                       action: @escaping () -> Void) -> ThemedMenuItem {
        ThemedMenuItem(title: title, icon: icon, shortcut: shortcut, isDestructive: destructive,
                       isDisabled: disabled, isChecked: checked, action: action)
    }

    static var divider: ThemedMenuItem { ThemedMenuItem(kind: .divider) }
}

/// The rows of a menu, for use inside `themedPopup`.
struct ThemedMenuList: View {
    let items: [ThemedMenuItem]
    var minWidth: CGFloat = 200
    var dismiss: () -> Void

    var body: some View {
        let showsChecks = items.contains(where: \.isChecked)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items) { item in
                switch item.kind {
                case .divider: MenuDivider()
                case .action:
                    ThemedMenuRow(item: item, showsCheck: showsChecks) {
                        dismiss()
                        // Let the popup close before actions that open sheets or move focus.
                        DispatchQueue.main.async(execute: item.action)
                    }
                }
            }
        }
        .frame(minWidth: minWidth)
    }
}

struct MenuDivider: View {
    var body: some View {
        Theme.line2.frame(height: 1).padding(.vertical, 4).padding(.horizontal, 6)
    }
}

/// A menu row: optional check, icon, title and the action's shortcut on the right.
struct ThemedMenuRow: View {
    let item: ThemedMenuItem
    var showsCheck = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let tint = item.isDestructive ? Theme.error : Theme.fg
        Button(action: action) {
            HStack(spacing: 8) {
                if showsCheck {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.accent)
                        .opacity(item.isChecked ? 1 : 0)
                        .frame(width: 12)
                }
                if let icon = item.icon {
                    Image(systemName: icon).font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(item.isDestructive ? Theme.error : (hovering ? Theme.fg : Theme.muted))
                        .frame(width: 18)
                }
                Text(item.title).font(.system(size: 12.5)).foregroundStyle(tint).lineLimit(1)
                Spacer(minLength: 16)
                if let shortcut = item.shortcut, let keys = ShortcutStore.shared.binding(for: shortcut)?.display {
                    Text(keys).font(Theme.monoSmall).foregroundStyle(Theme.faint)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 5)
                .fill(hovering && !item.isDisabled
                      ? (item.isDestructive ? Theme.error.opacity(0.14) : Theme.accentSoft) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(item.isDisabled)
        .opacity(item.isDisabled ? 0.4 : 1)
        .onHover { hovering = $0 }
    }
}

// MARK: - Menu button

/// A `…` style button that opens a themed menu. `items` is built when the menu opens.
struct ThemedMenu<Label: View>: View {
    var alignment: HorizontalAlignment = .trailing
    var minWidth: CGFloat = 200
    let items: () -> [ThemedMenuItem]
    @ViewBuilder var label: () -> Label
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: { label() }
            .buttonStyle(.plain)
            .themedPopup(isPresented: $open, alignment: alignment) {
                ThemedMenuList(items: items(), minWidth: minWidth, dismiss: { open = false })
            }
    }
}

/// The square `…` icon used for menus in headers.
struct EllipsisMenuLabel: View {
    var size: CGFloat = 24
    var isOpen = false
    @State private var hovering = false

    var body: some View {
        Image(systemName: "ellipsis")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(hovering ? Theme.fg : Theme.muted)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: 5).fill(hovering ? Theme.raise : .clear))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

// MARK: - Dropdown field

/// A field-style dropdown for forms (replaces `Picker(.menu)`): shows the current choice with a chevron.
struct ThemedDropdown<Value: Hashable>: View {
    struct Option: Identifiable {
        var id: String { "\(value)" + (title) }
        let value: Value?
        let title: String
        var isDivider = false
        static var divider: Option { Option(value: nil, title: "", isDivider: true) }
    }

    let selection: Value
    let options: [Option]
    var mono = false
    var onSelect: (Value) -> Void
    @State private var open = false
    @State private var hovering = false
    @State private var width: CGFloat = 220

    var body: some View {
        let current = options.first { $0.value == selection }?.title ?? ""
        Button { open.toggle() } label: {
            HStack(spacing: 8) {
                Text(current)
                    .font(.system(size: 12.5, design: mono ? .monospaced : .default))
                    .foregroundStyle(Theme.fg)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 6)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Theme.faint)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 6).fill(hovering || open ? Theme.raise : Theme.pane))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(open ? Theme.accent : Theme.line2, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .themedPopup(isPresented: $open) {
            ThemedMenuList(items: options.map { option in
                option.isDivider ? .divider : .button(option.title, checked: option.value == selection) {
                    if let value = option.value { onSelect(value) }
                }
            }, minWidth: width - 8, dismiss: { open = false })
        }
    }
}
