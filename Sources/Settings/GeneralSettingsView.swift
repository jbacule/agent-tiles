import SwiftUI

/// Settings → General: app-wide behavior.
struct GeneralSettingsView: View {
    @State private var restoreWindows = WindowPlacement.isEnabled

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SectionLabel(title: "Windows")
                    .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 4)
                SettingsSwitchRow(
                    title: "Reopen profile windows where they were",
                    detail: "Each profile's window opens at its own size and position. When Agent Tiles opens, "
                        + "windows also go back to the desktop they were on. If that desktop is gone, they "
                        + "open where you are.",
                    dot: nil, isOn: $restoreWindows)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
            }
            .padding(.horizontal, 20).padding(.bottom, 16)
        }
        .onChange(of: restoreWindows) { _, on in WindowPlacement.isEnabled = on }
    }
}
