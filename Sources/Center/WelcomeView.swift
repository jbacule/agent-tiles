import SwiftUI

/// First-run guide in the main area while a profile has no folders yet: what Agent Tiles does and the three
/// steps to get going. Disappears once a folder is added.
struct WelcomeView: View {
    @Environment(WindowContext.self) private var context
    private let shortcuts = ShortcutStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Welcome to Agent Tiles")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Theme.fg)
                .padding(.bottom, 6)
            Text("Run Claude Code side by side and see at a glance which agent is working, which is done and which needs you.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 20)

            VStack(alignment: .leading, spacing: 14) {
                step(1, "Add a Project Folder",
                     "Pick a folder you work on. Its past Claude sessions show up in the sidebar.")
                step(2, "Start Claude",
                     "Click a session to resume it, or start a new one with \(key(.newClaudeSession)). Split panes with \(key(.splitRight)).")
                step(3, "Keep an Eye on Your Agents",
                     "The Agents panel and the menu bar show each agent's state. When one is waiting on you, \(key(.jumpToWaitingAgent)) jumps to it.")
            }
            .padding(.bottom, 22)

            Button("Add Folder…") { context.requestSheet("addFolder") }
                .buttonStyle(CenterButtonStyle(primary: true))
            Text("Agent Tiles connects to Claude Code's hooks for each profile's account on its own, so states are exact.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.faint)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
        }
        .frame(maxWidth: 420, alignment: .leading)
        .padding(24)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.pane))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line))
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func key(_ action: ShortcutAction) -> String {
        shortcuts.binding(for: action)?.display ?? action.title
    }

    private func step(_ n: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(n)")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.accent)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Theme.accentSoft))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.fg)
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
