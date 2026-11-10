import SwiftUI

/// "New profile" sheet. Creates the profile and switches this window to it.
struct NewProfileSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var account: String?
    @State private var theme: AppTheme = .midnight

    var body: some View {
        SheetChrome(title: "New profile",
                    subtitle: "A profile groups its own folders, tabs and agents. Terminals in other profiles keep running.") {
            SheetField(label: "Profile name") {
                SheetTextField(placeholder: "Client work", text: $name, onSubmit: create)
            }
            SheetField(label: "Claude account") {
                ClaudeAccountPicker(selection: $account)
            }
            SheetField(label: "Theme") {
                ThemePicker(selection: $theme)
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
        .appTheme(theme)   // Preview the picked theme on the sheet itself.
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func create() {
        guard !trimmed.isEmpty else { return }
        let profile = store.addProfile(named: trimmed)
        if account != nil { store.setClaudeDirectory(account, forProfile: profile.id) }
        if theme != .midnight { store.setTheme(theme, forProfile: profile.id) }
        context.profileID = profile.id
        dismiss()
    }
}

/// "Profile settings" sheet: rename the window's profile, pick its Claude account and theme.
struct ProfileSettingsSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var account: String?
    @State private var theme: AppTheme = .midnight
    @State private var loaded = false

    var body: some View {
        SheetChrome(title: "Profile settings",
                    subtitle: "Changes apply to new terminals. Terminals already running keep their account.") {
            SheetField(label: "Profile name") {
                SheetTextField(placeholder: "Profile name", text: $name, onSubmit: save)
            }
            SheetField(label: "Claude account") {
                ClaudeAccountPicker(selection: $account)
            }
            SheetField(label: "Theme") {
                ThemePicker(selection: $theme)
            }
        } footer: {
            Button("Cancel") { dismiss() }
                .buttonStyle(SidebarButtonStyle())
                .keyboardShortcut(.cancelAction)
            Button("Save", action: save)
                .buttonStyle(SidebarButtonStyle(primary: true))
                .keyboardShortcut(.defaultAction)
                .disabled(trimmed.isEmpty)
        }
        .appTheme(theme)   // Preview the picked theme on the sheet itself.
        .onAppear {
            guard !loaded, let p = store.profile(context.profileID) else { return }
            name = p.name
            account = p.claudeConfigDir
            theme = p.theme
            loaded = true
        }
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save() {
        guard !trimmed.isEmpty, let i = store.profiles.firstIndex(where: { $0.id == context.profileID }) else { return }
        store.profiles[i].name = trimmed
        store.setClaudeDirectory(account, forProfile: context.profileID)
        store.setTheme(theme, forProfile: context.profileID)
        Task { await AgentMonitoring.refreshUsage() }
        dismiss()
    }
}
