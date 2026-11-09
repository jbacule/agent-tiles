import AppKit
import SwiftUI

/// The user's shortcut choices. Only changes from the defaults are saved (UserDefaults `shortcuts.overrides`),
/// so new defaults in later versions reach users who haven't touched that action.
@MainActor
@Observable
final class ShortcutStore {
    static let shared = ShortcutStore()

    /// Action raw value → binding the user chose. A nil binding means "no shortcut".
    private var overrides: [String: Override] = [:]

    private struct Override: Codable, Equatable { var binding: KeyBinding? }
    private static let defaultsKey = "shortcuts.overrides"

    /// Keys macOS or text editing rely on. Assigning them would break Quit, Copy, Paste and the like.
    static let reserved: [KeyBinding: String] = [
        .cmd("q"): "Quit", .cmd(","): "Settings", .cmd("h"): "Hide", .cmd("h", option: true): "Hide Others",
        .cmd("m"): "Minimize", .cmd("w"): "Close Window", .cmd("n"): "New Window",
        .cmd("c"): "Copy", .cmd("v"): "Paste", .cmd("x"): "Cut", .cmd("a"): "Select All",
        .cmd("z"): "Undo", .cmd("z", shift: true): "Redo", .cmd("`"): "Cycle Windows",
        KeyBinding(key: "f", command: true, control: true): "Enter Full Screen",
    ]

    init() {
        guard let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
              let saved = try? JSONDecoder().decode([String: Override].self, from: data) else { return }
        overrides = saved
    }

    func binding(for action: ShortcutAction) -> KeyBinding? {
        overrides[action.rawValue].map(\.binding) ?? action.defaultBinding
    }

    func shortcut(for action: ShortcutAction) -> KeyboardShortcut? {
        binding(for: action)?.keyboardShortcut
    }

    /// `" (⌘T)"` for tooltips, or empty when the action has no shortcut.
    func hint(_ action: ShortcutAction) -> String {
        binding(for: action).map { " (\($0.display))" } ?? ""
    }

    func isCustomized(_ action: ShortcutAction) -> Bool { overrides[action.rawValue] != nil }

    /// The other action already using `binding`, if any.
    func action(using binding: KeyBinding, except action: ShortcutAction? = nil) -> ShortcutAction? {
        ShortcutAction.allCases.first { $0 != action && self.binding(for: $0) == binding }
    }

    /// Assign a binding (nil clears it). An action that used the same keys loses them; it is returned.
    @discardableResult
    func set(_ binding: KeyBinding?, for action: ShortcutAction) -> ShortcutAction? {
        var displaced: ShortcutAction?
        if let binding, let other = self.action(using: binding, except: action) {
            store(nil, for: other)
            displaced = other
        }
        store(binding, for: action)
        save()
        return displaced
    }

    func reset(_ action: ShortcutAction) {
        // Taking back the default may collide with something the user assigned it to since.
        if let def = action.defaultBinding, let other = self.action(using: def, except: action) {
            store(nil, for: other)
        }
        overrides[action.rawValue] = nil
        save()
    }

    func resetAll() {
        overrides = [:]
        save()
    }

    var hasCustomizations: Bool { !overrides.isEmpty }

    private func store(_ binding: KeyBinding?, for action: ShortcutAction) {
        overrides[action.rawValue] = binding == action.defaultBinding ? nil : Override(binding: binding)
    }

    private func save() {
        if overrides.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
        } else if let data = try? JSONEncoder().encode(overrides) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}

extension KeyBinding {
    /// The binding for a key press, ignoring Caps Lock. Shifted symbols keep their base key (⇧⌘] not ⌘}).
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        command = flags.contains(.command)
        shift = flags.contains(.shift)
        option = flags.contains(.option)
        control = flags.contains(.control)
        if let special = Self.specialKeys[event.keyCode] {
            key = special.rawValue
        } else if let chars = event.characters(byApplyingModifiers: []), let c = chars.lowercased().first,
                  !c.isWhitespace, !(c.unicodeScalars.first.map { CharacterSet.controlCharacters.contains($0) } ?? true) {
            key = String(c)
        } else {
            return nil
        }
    }

    /// Hardware key codes for named keys (same on every layout).
    private static let specialKeys: [UInt16: Special] = [
        36: .return, 76: .return, 48: .tab, 49: .space, 51: .delete, 117: .forwardDelete, 53: .escape,
        126: .up, 125: .down, 123: .left, 124: .right, 115: .home, 119: .end, 116: .pageUp, 121: .pageDown,
        122: .f1, 120: .f2, 99: .f3, 118: .f4, 96: .f5, 97: .f6, 98: .f7, 100: .f8,
        101: .f9, 109: .f10, 103: .f11, 111: .f12,
    ]
}
