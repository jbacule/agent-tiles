import SwiftUI

struct AppCommands: Commands {
    let store: AppStore
    @FocusedValue(\.windowContext) private var context

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("New Terminal Tab") { newShell(.newTab) }
                .keyboardShortcut("t")
            Button("Split Right") { newShell(.splitRight) }
                .keyboardShortcut("d")
            Button("Split Down") { newShell(.splitDown) }
                .keyboardShortcut("d", modifiers: [.command, .shift])
            Button("Maximize or Restore Pane") {
                if let id = activeTerminal { store.toggleMaximized(id) }
            }
            .keyboardShortcut(.return, modifiers: [.command, .shift])
            Divider()
            Button("Send Pane to Background") {
                if let id = activeTerminal { store.detach(id) }
            }
            .keyboardShortcut("w", modifiers: [.command, .option])
        }
        CommandGroup(before: .sidebar) {
            Button("Search…") { context?.showPalette.toggle() }
                .keyboardShortcut("k")
            Divider()
        }
        CommandMenu("Profiles") {
            ForEach(Array(store.profiles.enumerated()), id: \.element.id) { index, profile in
                Button(profile.name) { context?.profileID = profile.id }
                    .keyboardShortcut(index < 9 ? KeyEquivalent(Character("\(index + 1)")) : "0", modifiers: .control)
                    .disabled(index >= 9)
            }
        }
    }

    private var activeTerminal: UUID? {
        guard let context else { return nil }
        return store.workspace(context.profileID).activeTerminalID
    }

    private func newShell(_ mode: OpenMode) {
        guard let context else { return }
        let project = activeTerminal.flatMap { store.terminals[$0]?.projectID }
            ?? store.projects(in: context.profileID).first?.id
        if let project { store.newShell(in: project, mode: mode) }
    }
}
