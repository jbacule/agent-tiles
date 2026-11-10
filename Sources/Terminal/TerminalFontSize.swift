import AppKit

/// The terminal text size, shared by every terminal and saved in UserDefaults (`terminal.fontSize`).
/// Changed with Bigger (⌘+), Smaller (⌘−) and Actual Size (⌘0) in the View menu.
@MainActor
enum TerminalFontSize {
    static let standard: CGFloat = 12
    static let range: ClosedRange<CGFloat> = 8...32
    private static let defaultsKey = "terminal.fontSize"

    static private(set) var current: CGFloat = {
        let saved = CGFloat(UserDefaults.standard.double(forKey: defaultsKey))
        return saved > 0 ? saved.clamped(to: range) : standard
    }()

    static var font: NSFont { NSFont.monospacedSystemFont(ofSize: current, weight: .regular) }

    static func increase() { set(current + 1) }
    static func decrease() { set(current - 1) }
    static func reset() { set(standard) }

    /// ⌘+ is ⇧⌘= on most layouts, and the keypad has its own +. The menu item only matches the binding
    /// itself (⌘=), so take these variants here too, unless another action uses them.
    static func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                guard isBiggerVariant(event) else { return event }
                increase()
                return nil
            }
        }
    }

    private static var keyMonitor: Any?

    private static func isBiggerVariant(_ event: NSEvent) -> Bool {
        let store = ShortcutStore.shared
        guard let pressed = KeyBinding(event: event), store.action(using: pressed) == nil,
              let bigger = store.binding(for: .zoomIn) else { return false }
        var unshifted = pressed
        unshifted.shift = false
        if pressed.shift, unshifted == bigger { return true }
        return pressed.key == "+" && pressed.command && bigger == .cmd("=")
    }

    private static func set(_ size: CGFloat) {
        let size = size.clamped(to: range)
        guard size != current else { return }
        current = size
        if size == standard {
            UserDefaults.standard.removeObject(forKey: defaultsKey)
        } else {
            UserDefaults.standard.set(Double(size), forKey: defaultsKey)
        }
        TerminalLayer.backend?.fontSizeDidChange()
    }
}

private extension CGFloat {
    func clamped(to range: ClosedRange<CGFloat>) -> CGFloat { Swift.min(Swift.max(self, range.lowerBound), range.upperBound) }
}
