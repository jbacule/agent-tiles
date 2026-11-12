import AppKit

/// Agent Tiles Assistant's own menu bar icon: one click drops the chat panel down under it, another hides it.
/// Settings → General → Brain Chat turns it off.
@MainActor
enum BrainStatusItem {
    private static let enabledKey = "brain.menuBarIcon"
    private static var item: NSStatusItem?
    private static weak var store: AppStore?
    private static let target = Target()

    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: enabledKey)
            newValue ? insert() : remove()
        }
    }

    static func install(on store: AppStore) {
        self.store = store
        // The status bar needs the app to have finished launching.
        DispatchQueue.main.async { if isEnabled { insert() } }
    }

    private static func insert() {
        guard item == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = "BrainChat"
        if let button = item.button {
            let image = NSImage(systemSymbolName: "brain", accessibilityDescription: "Agent Tiles Assistant")
            image?.isTemplate = true
            button.image = image?.withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
            button.toolTip = "Agent Tiles Assistant" + ShortcutStore.shared.hint(.toggleBrain)
            button.target = target
            button.action = #selector(Target.clicked(_:))
        }
        self.item = item
    }

    private static func remove() {
        guard let item else { return }
        NSStatusBar.system.removeStatusItem(item)
        self.item = nil
    }

    private final class Target: NSObject {
        @objc func clicked(_ sender: NSStatusBarButton) {
            MainActor.assumeIsolated {
                guard let store = BrainStatusItem.store else { return }
                let anchor = sender.window?.convertToScreen(sender.convert(sender.bounds, to: nil))
                BrainPanel.toggle(store: store, below: anchor)
            }
        }
    }
}
