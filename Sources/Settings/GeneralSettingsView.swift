import SwiftUI

/// Settings → General: app-wide behavior.
struct GeneralSettingsView: View {
    @State private var restoreWindows = WindowDesktops.isEnabled

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SectionLabel(title: "Windows")
                    .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 4)
                SettingsSwitchRow(
                    title: "Reopen profile windows on their desktop",
                    detail: "When Agent Tiles opens, each profile's window goes back to the desktop it was on "
                        + "last time. If that desktop is gone, it opens where you are.",
                    dot: nil, isOn: $restoreWindows)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
            }
            .padding(.horizontal, 20).padding(.bottom, 16)
        }
        .onChange(of: restoreWindows) { _, on in WindowDesktops.isEnabled = on }
    }
}
