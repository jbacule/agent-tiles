import SwiftUI
import AppKit
import UserNotifications

/// Settings → Notifications: which agent events notify, sounds, details, and the macOS permission.
struct NotificationSettingsView: View {
    @State private var settings = NotificationSettings.shared
    @State private var status: UNAuthorizationStatus?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                permissionCard
                    .padding(.top, 14)

                SectionLabel(title: "Notify me when")
                    .padding(.horizontal, 10).padding(.top, 18).padding(.bottom, 4)
                card {
                    row("An agent needs you", "A permission prompt or a question waiting on your answer. "
                        + "Approval notifications have Allow and Deny buttons.",
                        dot: Theme.attention, isOn: $settings.needsYou, sound: $settings.needsYouSound)
                    divider
                    row("An agent completes", "Claude finished its turn.",
                        dot: Theme.done, isOn: $settings.completed, sound: $settings.completedSound)
                }

                SectionLabel(title: "Options")
                    .padding(.horizontal, 10).padding(.top, 18).padding(.bottom, 4)
                card {
                    row("Notify while Agent Tiles is in front",
                        "For agents not showing in a window's current tab. When off, notifications only appear while you're in another app.",
                        isOn: $settings.whileActive)
                    divider
                    row("Show details", "Include Claude's last reply or the tool waiting for approval.",
                        isOn: $settings.showDetails)
                    divider
                    row("Dock badge", "The number of agents waiting on you.", isOn: $settings.dockBadge)
                    divider
                    row("Menu bar icon", "Shows how many agents are waiting on you. Click it to jump to an agent "
                        + "or check usage.", isOn: $settings.menuBarIcon)
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 16)
        }
        .onAppear(perform: refreshStatus)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshStatus()
        }
        .onChange(of: settings.dockBadge) { AgentMonitoring.notifier?.updateBadge() }
    }

    // MARK: Permission

    private var permissionCard: some View {
        HStack(spacing: 12) {
            Image(systemName: statusIcon)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(statusColor)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(statusTitle).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.fg)
                Text(statusDetail).font(.system(size: 11)).foregroundStyle(Theme.faint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            switch status {
            case .notDetermined?:
                Button("Allow Notifications") {
                    NotificationPoster.authorize { _ in refreshStatus() }
                }
                .buttonStyle(SidebarButtonStyle(primary: true, compact: true))
            case .denied?:
                Button("Open System Settings", action: openSystemSettings)
                    .buttonStyle(SidebarButtonStyle(compact: true))
            default:
                Button("Send Test") { AgentMonitoring.notifier?.postTest() }
                    .buttonStyle(SidebarButtonStyle(compact: true))
                    .disabled(status == nil)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 11)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
    }

    private var statusIcon: String {
        switch status {
        case .denied?: "bell.slash"
        case .notDetermined?, nil: "bell"
        default: "bell.badge"
        }
    }

    private var statusColor: ThemeColor {
        switch status {
        case .denied?: Theme.error
        case .notDetermined?, nil: Theme.muted
        default: Theme.done
        }
    }

    private var statusTitle: String {
        switch status {
        case .denied?: "Notifications are off for Agent Tiles"
        case .notDetermined?: "Notifications aren't set up yet"
        case nil: "Checking notification permission…"
        default: "Notifications are on"
        }
    }

    private var statusDetail: String {
        switch status {
        case .denied?: "Turn on Allow Notifications for Agent Tiles in System Settings → Notifications."
        case .notDetermined?: "macOS asks once. You can also wait: it asks the first time an agent notifies."
        case nil: ""
        default: "Banner style, Focus and lock-screen previews are set in System Settings → Notifications."
        }
    }

    private func refreshStatus() {
        Task { @MainActor in
            status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        }
    }

    private func openSystemSettings() {
        let id = Bundle.main.bundleIdentifier ?? ""
        let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)")
            ?? URL(string: "x-apple.systempreferences:com.apple.preference.notifications")!
        NSWorkspace.shared.open(url)
    }

    // MARK: Rows

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0, content: content)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
    }

    private var divider: some View { Theme.line.frame(height: 1).padding(.leading, 12) }

    private func row(_ title: String, _ detail: String?, dot: ThemeColor? = nil, isOn: Binding<Bool>,
                     sound: Binding<Bool>? = nil) -> some View {
        SettingsSwitchRow(title: title, detail: detail, dot: dot, isOn: isOn, sound: sound)
    }
}

/// A settings row with a title, optional detail and a themed switch. Clicking the row toggles it.
/// With `sound`, a speaker button beside the switch turns that event's sound on or off.
private struct SettingsSwitchRow: View {
    let title: String
    let detail: String?
    let dot: ThemeColor?
    @Binding var isOn: Bool
    var sound: Binding<Bool>?
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 10) {
            Button { isOn.toggle() } label: {
                HStack(spacing: 10) {
                    if let dot { Circle().fill(dot).frame(width: 7, height: 7) }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.system(size: 12.5)).foregroundStyle(Theme.fg)
                        if let detail {
                            Text(detail).font(.system(size: 11)).foregroundStyle(Theme.faint)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 8)
                }
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(isOn ? "On" : "Off")
            .accessibilityAddTraits(.isToggle)

            if let sound {
                let on = sound.wrappedValue
                SidebarIconButton(systemImage: on ? "speaker.wave.2.fill" : "speaker.slash",
                                  help: on ? "Sound on — click to mute" : "Sound off — click to play a sound",
                                  size: 26, isOn: on && isOn) { sound.wrappedValue.toggle() }
                    .disabled(!isOn)
                    .opacity(isOn ? 1 : 0.4)
            }

            Button { isOn.toggle() } label: { ThemedSwitch(isOn: isOn) }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(minHeight: 40)
        .opacity(isEnabled ? 1 : 0.45)
    }
}

/// The app's on/off switch: accent track when on, raised track with a border when off.
struct ThemedSwitch: View {
    let isOn: Bool

    var body: some View {
        Capsule()
            .fill(isOn ? Theme.accent : Theme.raise)
            .overlay(Capsule().strokeBorder(isOn ? .clear : Theme.line2, lineWidth: 1))
            .frame(width: 30, height: 17)
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle()
                    .fill(isOn ? Theme.accentInk : Theme.muted)
                    .frame(width: 11, height: 11)
                    .padding(.horizontal, 3)
            }
            .animation(.easeOut(duration: 0.12), value: isOn)
    }
}
