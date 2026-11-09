import SwiftUI
import AppKit

/// Picks a profile's Claude Code account folder (`CLAUDE_CONFIG_DIR`). nil = follow the `claude` command.
struct ClaudeAccountPicker: View {
    @Binding var selection: String?
    @State private var custom: [String] = []

    private var options: [String] {
        var paths = ClaudeAccounts.candidates().map { ClaudeAccounts.displayPath($0) }
        for c in custom + [selection].compactMap({ $0 }) where !paths.contains(c) { paths.append(c) }
        return paths
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Claude account", selection: Binding(
                get: { selection ?? "" },
                set: { value in
                    if value == "__choose__" { choose() } else { selection = value.isEmpty ? nil : value }
                })
            ) {
                Text("Same as the claude command (\(ClaudeAccounts.displayPath(ClaudeAccounts.commandDirectory)))").tag("")
                Divider()
                ForEach(options, id: \.self) { Text($0).tag($0) }
                Divider()
                Text("Other folder…").tag("__choose__")
            }
            .labelsHidden()
            .pickerStyle(.menu)

            Text("Sessions, hooks, usage and new terminals in this profile use this account (CLAUDE_CONFIG_DIR).")
                .font(.system(size: 11))
                .foregroundStyle(Theme.faint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = ClaudeAccounts.home
        panel.prompt = "Use Folder"
        panel.message = "Choose a Claude Code account folder, such as ~/.claude-work"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let path = ClaudeAccounts.displayPath(url)
        custom.append(path)
        selection = path
    }
}
