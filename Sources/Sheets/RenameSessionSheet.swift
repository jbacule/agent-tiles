import SwiftUI

/// Renames a Claude session (same as `/rename` in Claude Code).
struct RenameSessionSheet: View {
    let session: ClaudeSession
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var error: String?

    init(session: ClaudeSession) {
        self.session = session
        _title = State(initialValue: session.title == "Untitled session" ? "" : session.title)
    }

    var body: some View {
        SheetChrome(title: "Rename Session",
                    subtitle: "The new name also shows in claude --resume.") {
            SheetField(label: "Name") {
                SheetTextField(placeholder: "Session name", text: $title, onSubmit: save)
            }
            if let error {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.error)
                    .padding(.top, 8)
            }
        } footer: {
            Button("Cancel") { dismiss() }
                .buttonStyle(SidebarButtonStyle())
                .keyboardShortcut(.cancelAction)
            Button("Rename", action: save)
                .buttonStyle(SidebarButtonStyle(primary: true))
                .keyboardShortcut(.defaultAction)
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func save() {
        switch store.renameSession(session, to: title) {
        case .success: dismiss()
        case .failure(let f): error = f.message
        }
    }
}
