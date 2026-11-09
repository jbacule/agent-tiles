import SwiftUI

/// "New profile" sheet. Creates the profile and switches this window to it.
struct NewProfileSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        SheetChrome(title: "New profile",
                    subtitle: "A profile groups its own folders, tabs and agents. Terminals in other profiles keep running.") {
            SheetField(label: "Profile name") {
                SheetTextField(placeholder: "Client work", text: $name, onSubmit: create)
            }
        } footer: {
            Button("Cancel") { dismiss() }
                .buttonStyle(SidebarButtonStyle())
                .keyboardShortcut(.cancelAction)
            Button("Create profile", action: create)
                .buttonStyle(SidebarButtonStyle(primary: true))
                .keyboardShortcut(.defaultAction)
                .disabled(trimmed.isEmpty)
        }
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func create() {
        guard !trimmed.isEmpty else { return }
        let profile = store.addProfile(named: trimmed)
        context.profileID = profile.id
        dismiss()
    }
}
