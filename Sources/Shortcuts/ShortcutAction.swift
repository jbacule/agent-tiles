import AppKit
import SwiftUI

/// Groups shown in the Shortcuts settings and used to order the list.
enum ShortcutCategory: String, CaseIterable, Identifiable {
    case terminals = "Terminals"
    case panes = "Panes"
    case tabs = "Tabs"
    case agents = "Agents"
    case view = "View"
    case profiles = "Profiles"
    var id: String { rawValue }
}

/// Every app action that can have a keyboard shortcut. The raw value is the persisted key, so don't rename cases.
enum ShortcutAction: String, CaseIterable, Identifiable {
    // Terminals
    case newTerminalTab, newClaudeSession, newClaudeWorktreeSession, splitRight, splitDown, addFolder, revealInFinder
    // Panes
    case toggleMaximize, nextPane, previousPane, movePaneToNewTab, clearTerminal, sendPaneToBackground, endTerminal
    case toggleChat
    // Tabs
    case nextTab, previousTab, closeTab
    case tab1, tab2, tab3, tab4, tab5, tab6, tab7, tab8, lastTab
    // Agents
    case jumpToWaitingAgent, allow, allowAlways, deny
    // View
    case search, toggleSidebar, toggleInspector, toggleAllProfilesAgents, zoomIn, zoomOut, actualSize
    case toggleBrain, toggleChannels
    // Profiles
    case nextProfile, previousProfile, newProfile, profileSettings
    case profile1, profile2, profile3, profile4, profile5, profile6, profile7, profile8, profile9

    var id: String { rawValue }

    static let tabs: [ShortcutAction] = [.tab1, .tab2, .tab3, .tab4, .tab5, .tab6, .tab7, .tab8]
    static let profiles: [ShortcutAction] = [.profile1, .profile2, .profile3, .profile4, .profile5,
                                             .profile6, .profile7, .profile8, .profile9]

    var category: ShortcutCategory {
        switch self {
        case .newTerminalTab, .newClaudeSession, .newClaudeWorktreeSession, .splitRight, .splitDown, .addFolder,
             .revealInFinder: .terminals
        case .toggleMaximize, .nextPane, .previousPane, .movePaneToNewTab, .clearTerminal, .sendPaneToBackground,
             .endTerminal, .toggleChat: .panes
        case .nextTab, .previousTab, .closeTab, .tab1, .tab2, .tab3, .tab4, .tab5, .tab6, .tab7, .tab8, .lastTab: .tabs
        case .jumpToWaitingAgent, .allow, .allowAlways, .deny: .agents
        case .search, .toggleSidebar, .toggleInspector, .toggleAllProfilesAgents, .zoomIn, .zoomOut, .actualSize,
             .toggleBrain, .toggleChannels: .view
        default: .profiles
        }
    }

    /// Name in menus and settings.
    var title: String {
        if let i = Self.tabs.firstIndex(of: self) { return "Go to Tab \(i + 1)" }
        if let i = Self.profiles.firstIndex(of: self) { return "Switch to Profile \(i + 1)" }
        switch self {
        case .newTerminalTab: return "New Terminal Tab"
        case .newClaudeSession: return "New Claude Session"
        case .newClaudeWorktreeSession: return "New Claude Session in Worktree"
        case .splitRight: return "Split Right"
        case .splitDown: return "Split Down"
        case .addFolder: return "Add Folder…"
        case .revealInFinder: return "Reveal Project in Finder"
        case .toggleMaximize: return "Maximize or Restore Pane"
        case .nextPane: return "Next Pane"
        case .previousPane: return "Previous Pane"
        case .movePaneToNewTab: return "Move Pane to New Tab"
        case .sendPaneToBackground: return "Send Pane to Background"
        case .clearTerminal: return "Clear Terminal"
        case .endTerminal: return "End Terminal"
        case .toggleChat: return "Switch between Chat and Terminal"
        case .nextTab: return "Next Tab"
        case .previousTab: return "Previous Tab"
        case .closeTab: return "Close Tab"
        case .lastTab: return "Go to Last Tab"
        case .jumpToWaitingAgent: return "Jump to Agent Waiting for Approval"
        case .allow: return "Allow"
        case .allowAlways: return "Allow, Don't Ask Again"
        case .deny: return "Deny"
        case .search: return "Search…"
        case .toggleSidebar: return "Toggle Sidebar"
        case .toggleInspector: return "Toggle Agents Panel"
        case .toggleAllProfilesAgents: return "Show Agents From All Profiles"
        case .zoomIn: return "Bigger Text"
        case .zoomOut: return "Smaller Text"
        case .actualSize: return "Actual Text Size"
        case .toggleBrain: return "Agent Tiles Assistant"
        case .toggleChannels: return "New Channel"
        case .nextProfile: return "Next Profile"
        case .previousProfile: return "Previous Profile"
        case .newProfile: return "New Profile…"
        case .profileSettings: return "Profile Settings…"
        default: return rawValue
        }
    }

    /// One line under the title in settings.
    var detail: String? {
        switch self {
        case .newClaudeSession: "Starts Claude in the active terminal's project"
        case .newClaudeWorktreeSession: "Starts Claude in a new git worktree of the active terminal's project"
        case .closeTab: "Terminals keep running in the background"
        case .allow, .allowAlways, .deny: "Answers the active pane's permission prompt"
        case .clearTerminal: "Clears the screen and scrollback"
        case .toggleChat: "Shows a Claude pane's conversation as a chat, with its pictures"
        case .jumpToWaitingAgent: "Across all profiles"
        case .zoomIn, .zoomOut, .actualSize: "Text size in every terminal"
        case .toggleBrain: "Opens on the desktop you're on, from any profile"
        case .toggleChannels: "Opens in the window's center: message several projects at once"
        default: nil
        }
    }

    var defaultBinding: KeyBinding? {
        if let i = Self.tabs.firstIndex(of: self) { return .cmd(Character("\(i + 1)")) }
        if let i = Self.profiles.firstIndex(of: self) { return KeyBinding(key: "\(i + 1)", control: true) }
        switch self {
        case .newTerminalTab: return .cmd("t")
        case .newClaudeSession: return .cmd("t", shift: true)
        case .newClaudeWorktreeSession: return .cmd("t", shift: true, option: true)
        case .splitRight: return .cmd("d")
        case .splitDown: return .cmd("d", shift: true)
        case .addFolder: return .cmd("o")
        case .revealInFinder: return .cmd("r", option: true)
        case .toggleMaximize: return KeyBinding(key: KeyBinding.Special.return.rawValue, command: true, shift: true)
        case .nextPane: return .cmd("]")
        case .previousPane: return .cmd("[")
        case .movePaneToNewTab: return .cmd("t", option: true)
        case .sendPaneToBackground: return .cmd("w", option: true)
        case .clearTerminal: return .cmd("k")
        case .endTerminal: return nil
        case .toggleChat: return .cmd("c", shift: true)
        case .nextTab: return .cmd("]", shift: true)
        case .previousTab: return .cmd("[", shift: true)
        case .closeTab: return .cmd("w", shift: true)
        case .lastTab: return .cmd("9")
        case .jumpToWaitingAgent: return .cmd("j", shift: true)
        case .allow: return .cmd("1", option: true)
        case .allowAlways: return .cmd("2", option: true)
        case .deny: return .cmd("3", option: true)
        case .search: return .cmd("p")
        case .toggleSidebar: return KeyBinding(key: "s", command: true, control: true)
        case .toggleInspector: return KeyBinding(key: "i", command: true, control: true)
        case .toggleAllProfilesAgents: return nil
        case .zoomIn: return .cmd("=")
        case .zoomOut: return .cmd("-")
        case .actualSize: return .cmd("0")
        case .toggleBrain: return .cmd("b")
        case .toggleChannels: return .cmd("b", shift: true)
        case .nextProfile: return KeyBinding(key: "]", command: true, control: true)
        case .previousProfile: return KeyBinding(key: "[", command: true, control: true)
        case .newProfile: return .cmd("n", shift: true)
        case .profileSettings: return nil
        default: return nil
        }
    }
}

/// A key plus modifiers, stored as plain values so it can be saved and compared.
struct KeyBinding: Codable, Hashable {
    /// A single lowercase character (`"t"`, `"]"`, `"1"`) or a `Special` raw value.
    var key: String
    var command = false
    var shift = false
    var option = false
    var control = false

    static func cmd(_ key: Character, shift: Bool = false, option: Bool = false) -> KeyBinding {
        KeyBinding(key: String(key), command: true, shift: shift, option: option)
    }

    /// Named keys that aren't a printable character.
    enum Special: String, CaseIterable {
        case `return`, tab, space, delete, forwardDelete, escape
        case up, down, left, right, home, end, pageUp, pageDown
        case f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12

        var symbol: String {
            switch self {
            case .return: "↩"
            case .tab: "⇥"
            case .space: "Space"
            case .delete: "⌫"
            case .forwardDelete: "⌦"
            case .escape: "⎋"
            case .up: "↑"
            case .down: "↓"
            case .left: "←"
            case .right: "→"
            case .home: "↖"
            case .end: "↘"
            case .pageUp: "⇞"
            case .pageDown: "⇟"
            default: rawValue.uppercased()
            }
        }

        var isFunctionKey: Bool { rawValue.first == "f" && Int(rawValue.dropFirst()) != nil }

        var keyEquivalent: KeyEquivalent {
            switch self {
            case .return: return .return
            case .tab: return .tab
            case .space: return .space
            case .delete: return .delete
            case .forwardDelete: return .deleteForward
            case .escape: return .escape
            case .up: return .upArrow
            case .down: return .downArrow
            case .left: return .leftArrow
            case .right: return .rightArrow
            case .home: return .home
            case .end: return .end
            case .pageUp: return .pageUp
            case .pageDown: return .pageDown
            default:
                // F1…F12 map to AppKit's function-key characters.
                let n = Int(rawValue.dropFirst()) ?? 1
                return KeyEquivalent(Character(UnicodeScalar(NSF1FunctionKey + n - 1)!))
            }
        }
    }

    var special: Special? { Special(rawValue: key) }

    var hasPrimaryModifier: Bool { command || control || option }

    var modifiers: EventModifiers {
        var m: EventModifiers = []
        if command { m.insert(.command) }
        if shift { m.insert(.shift) }
        if option { m.insert(.option) }
        if control { m.insert(.control) }
        return m
    }

    var keyboardShortcut: KeyboardShortcut? {
        if let special { return KeyboardShortcut(special.keyEquivalent, modifiers: modifiers) }
        guard let c = key.first else { return nil }
        return KeyboardShortcut(KeyEquivalent(c), modifiers: modifiers)
    }

    /// `⌃⌥⇧⌘K`, the order macOS menus use.
    var display: String {
        (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "")
            + (special?.symbol ?? key.uppercased())
    }
}
