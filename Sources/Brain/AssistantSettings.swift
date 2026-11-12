import SwiftUI

/// Agent Tiles Assistant defaults (Settings → Assistant): which assistant runs it, the Claude account folder its
/// All Profiles chats use, and the model and effort each new chat starts with. Each chat keeps its own model and
/// effort after that (the composer's chip changes them).
enum AssistantSettings {
    struct Option: Hashable {
        let value: String
        let title: String
    }

    /// Only Claude Code for now; the setting leaves room for others.
    static let providers = [Option(value: "claude", title: "Claude Code")]

    /// Empty value: whatever the account's own Claude Code setting is.
    static let models = [
        Option(value: "fable", title: "Fable 5.2"),
        Option(value: "opus", title: "Opus 5.5"),
        Option(value: "sonnet", title: "Sonnet 5.5"),
        Option(value: "haiku", title: "Haiku 5.5"),
        Option(value: "", title: "Account Default"),
    ]

    static let efforts = [
        Option(value: "low", title: "Low"),
        Option(value: "medium", title: "Medium"),
        Option(value: "high", title: "High"),
        Option(value: "xhigh", title: "Extra High"),
        Option(value: "max", title: "Max"),
        Option(value: "", title: "Account Default"),
    ]

    static func modelTitle(_ value: String) -> String {
        models.first { $0.value == value }?.title ?? value.capitalized
    }

    static func effortTitle(_ value: String) -> String {
        efforts.first { $0.value == value }?.title ?? value.capitalized
    }

    private static let providerKey = "assistant.provider"
    private static let accountKey = "assistant.account"
    private static let modelKey = "assistant.model"
    private static let effortKey = "assistant.effort"

    static var provider: String {
        get { UserDefaults.standard.string(forKey: providerKey) ?? "claude" }
        set { UserDefaults.standard.set(newValue, forKey: providerKey) }
    }

    /// Account folder (as shown, `~/.claude-…`) for All Profiles chats; nil is the one the `claude` command uses.
    static var accountPath: String? {
        get { UserDefaults.standard.string(forKey: accountKey) }
        set { UserDefaults.standard.set(newValue, forKey: accountKey) }
    }

    static var accountDirectory: URL {
        accountPath.map { ClaudeAccounts.resolve($0) } ?? ClaudeAccounts.commandDirectory
    }

    static var model: String {
        get { UserDefaults.standard.string(forKey: modelKey) ?? "sonnet" }
        set { UserDefaults.standard.set(newValue, forKey: modelKey) }
    }

    static var effort: String {
        get { UserDefaults.standard.string(forKey: effortKey) ?? "medium" }
        set { UserDefaults.standard.set(newValue, forKey: effortKey) }
    }
}

/// Settings → Assistant.
struct AssistantSettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var provider = AssistantSettings.provider
    @State private var account = AssistantSettings.accountPath ?? Self.commandAccount
    @State private var model = AssistantSettings.model
    @State private var effort = AssistantSettings.effort

    /// Stands for "the account the `claude` command uses" in the dropdown.
    private static let commandAccount = "command"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SectionLabel(title: "Agent Tiles Assistant")
                    .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 4)
                VStack(spacing: 0) {
                    SettingsPickerRow(title: "Assistant",
                                      detail: "What runs the chat. Claude Code is the only one for now.",
                                      selection: provider,
                                      options: AssistantSettings.providers.map { .init(value: $0.value, title: $0.title) }) {
                        provider = $0
                    }
                    Theme.line.frame(height: 1)
                    SettingsPickerRow(title: "Claude Account",
                                      detail: "The account All Profiles chats run on and use the limits of. A chat "
                                        + "focused on one profile uses that profile's account.",
                                      selection: account,
                                      options: accountOptions, mono: true) {
                        account = $0
                    }
                }
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))

                SectionLabel(title: "New Chats")
                    .padding(.horizontal, 10).padding(.top, 18).padding(.bottom, 4)
                VStack(spacing: 0) {
                    SettingsPickerRow(title: "Default Model",
                                      detail: "Each chat can switch from the chip in the message box.",
                                      selection: model,
                                      options: AssistantSettings.models.map { .init(value: $0.value, title: $0.title) }) {
                        model = $0
                    }
                    Theme.line.frame(height: 1)
                    SettingsPickerRow(title: "Default Effort",
                                      detail: "Higher effort thinks longer and uses more of your limits.",
                                      selection: effort,
                                      options: AssistantSettings.efforts.map { .init(value: $0.value, title: $0.title) }) {
                        effort = $0
                    }
                }
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
            }
            .padding(.horizontal, 20).padding(.bottom, 16)
        }
        .onChange(of: provider) { _, v in AssistantSettings.provider = v }
        .onChange(of: account) { _, v in AssistantSettings.accountPath = v == Self.commandAccount ? nil : v }
        .onChange(of: model) { _, v in AssistantSettings.model = v }
        .onChange(of: effort) { _, v in AssistantSettings.effort = v }
    }

    /// Every account folder, named by the profiles that use it.
    private var accountOptions: [ThemedDropdown<String>.Option] {
        let command = ClaudeAccounts.displayPath(ClaudeAccounts.commandDirectory)
        var options: [ThemedDropdown<String>.Option] = [
            .init(value: Self.commandAccount, title: "Default (\(command))"),
            .divider,
        ]
        for dir in ClaudeAccounts.candidates() {
            let path = dir.standardizedFileURL.path
            let names = store.profiles
                .filter { store.claudeDirectory(forProfile: $0.id).standardizedFileURL.path == path }
                .map(\.name)
            let shown = ClaudeAccounts.displayPath(dir)
            options.append(.init(value: shown, title: names.isEmpty ? shown : "\(shown) · \(names.joined(separator: ", "))"))
        }
        if account != Self.commandAccount, !options.contains(where: { $0.value == account }) {
            options.append(.init(value: account, title: account))
        }
        return options
    }
}

/// A settings row with a title and detail on the left and a themed dropdown on the right.
struct SettingsPickerRow: View {
    let title: String
    let detail: String?
    let selection: String
    let options: [ThemedDropdown<String>.Option]
    var mono = false
    let onSelect: (String) -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12.5)).foregroundStyle(Theme.fg)
                if let detail {
                    Text(detail).font(.system(size: 11)).foregroundStyle(Theme.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            ThemedDropdown(selection: selection, options: options, mono: mono, onSelect: onSelect)
                .frame(width: 250)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
    }
}
