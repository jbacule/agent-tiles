import SwiftUI

/// The app's Settings window (⌘,): a section list on the left, the section on the right, in the main
/// window's style (panel sidebar, bg content, 38pt top band shared with the traffic lights).
struct SettingsView: View {
    enum Section: String, CaseIterable, Identifiable {
        case general = "General"
        case assistant = "Assistant"
        case shortcuts = "Shortcuts"
        case notifications = "Notifications"
        case mobile = "Mobile"
        case duet = "Claude Duet"
        case about = "About"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .general: "gearshape"
            case .assistant: "brain"
            case .shortcuts: "keyboard"
            case .notifications: "bell"
            case .mobile: "iphone"
            case .duet: "point.3.connected.trianglepath.dotted"
            case .about: "info.circle"
            }
        }
    }

    /// Plain `@State`, saved to UserDefaults on change: with `@AppStorage` the section list's rows (read inside
    /// `ForEach`) kept the old selection while the page switched.
    @State private var section: Section =
        UserDefaults.standard.string(forKey: Self.sectionKey).flatMap(Section.init(rawValue:)) ?? .shortcuts
    private static let sectionKey = "settings.section"

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Color.clear
                    .frame(height: WindowChrome.topBarHeight)
                    .contentShape(Rectangle())
                    .gesture(WindowDragGesture())
                SectionLabel(title: "Settings")
                    .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 6)
                ForEach(Section.allCases) { item in
                    SettingsNavRow(title: item.rawValue, icon: item.icon, isSelected: section == item) {
                        section = item
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 8)
            .frame(width: 190)
            .frame(maxHeight: .infinity)
            .background(Theme.panel)
            .overlay(alignment: .trailing) { Theme.line.frame(width: 1) }

            VStack(spacing: 0) {
                HStack {
                    Text(section.rawValue)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.fg)
                    Spacer()
                }
                .padding(.horizontal, 20)
                .frame(height: WindowChrome.topBarHeight)
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
                .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }

                switch section {
                case .general: GeneralSettingsView()
                case .assistant: AssistantSettingsView()
                case .shortcuts: ShortcutSettingsView()
                case .notifications: NotificationSettingsView()
                case .mobile: MobileSettingsView()
                case .duet: DuetSettingsView()
                case .about: AboutSettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.bg)
        }
        .ignoresSafeArea()
        .onChange(of: section) { _, new in UserDefaults.standard.set(new.rawValue, forKey: Self.sectionKey) }
        .frame(width: 780, height: 600)
        .background(WindowChromeConfigurator(isMovable: true))
    }
}

/// A row in the Settings section list, styled like the sidebar's rows.
private struct SettingsNavRow: View {
    let title: String
    let icon: String
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isSelected ? Theme.accent : Theme.muted)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 13))
                    .foregroundStyle(isSelected || hovering ? Theme.fg : Theme.muted)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .hoverRow(hovering, selected: isSelected)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// App icon, name and version.
private struct AboutSettingsView: View {
    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "Version \(short) (\(build))"
    }

    var body: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
            Text("Agent Tiles")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.fg)
            Text(version)
                .font(Theme.monoSmall)
                .foregroundStyle(Theme.muted)
            Text("A native macOS workspace for Claude Code.")
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.muted)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Every action with its shortcut, grouped by category. Click a shortcut to record a new one.
struct ShortcutSettingsView: View {
    @State private var shortcuts = ShortcutStore.shared
    @State private var query = ""
    /// The action currently recording keys; only one at a time.
    @State private var recording: ShortcutAction?
    @State private var notice: Notice?

    struct Notice: Equatable {
        var action: ShortcutAction
        var text: String
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.muted)
                    TextField("Filter actions or keys", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                }
                .padding(.horizontal, 9).frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 7).fill(Theme.pane))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.line))

                Button("Restore Defaults") {
                    recording = nil
                    notice = nil
                    shortcuts.resetAll()
                }
                .buttonStyle(SidebarButtonStyle(compact: true))
                .disabled(!shortcuts.hasCustomizations)
            }
            .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 10)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(ShortcutCategory.allCases) { category in
                        let actions = filtered(category)
                        if !actions.isEmpty {
                            SectionLabel(title: category.rawValue)
                                .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 4)
                            VStack(spacing: 0) {
                                ForEach(actions) { action in
                                    row(action)
                                    if action != actions.last { Theme.line.frame(height: 1).padding(.leading, 12) }
                                }
                            }
                            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
                        }
                    }
                    if ShortcutCategory.allCases.allSatisfy({ filtered($0).isEmpty }) {
                        Text("No actions match “\(query)”.")
                            .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                            .padding(.top, 20).frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, 20).padding(.bottom, 16)
            }

            Text("Click a shortcut, then press the new keys. Esc cancels, ⌫ removes the shortcut. "
                 + "Shortcuts need ⌘, ⌃ or ⌥ so they don't take keys meant for the terminal.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.faint)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.vertical, 10)
                .overlay(alignment: .top) { Theme.line.frame(height: 1) }
        }
    }

    private func row(_ action: ShortcutAction) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(action.title).font(.system(size: 12.5)).foregroundStyle(Theme.fg)
                if let text = notice?.action == action ? notice?.text : nil {
                    Text(text).font(.system(size: 11)).foregroundStyle(Theme.attention)
                } else if let detail = action.detail {
                    Text(detail).font(.system(size: 11)).foregroundStyle(Theme.faint)
                }
            }
            Spacer(minLength: 8)
            if shortcuts.isCustomized(action) {
                SidebarIconButton(systemImage: "arrow.uturn.backward",
                                  help: "Restore default (\(action.defaultBinding?.display ?? "none"))") {
                    recording = nil
                    shortcuts.reset(action)
                    notice = nil
                }
            }
            ShortcutRecorder(binding: shortcuts.binding(for: action),
                             isRecording: Binding(get: { recording == action },
                                                  set: { recording = $0 ? action : nil }),
                             onRecord: { record($0, for: action) })
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 40)
    }

    private func filtered(_ category: ShortcutCategory) -> [ShortcutAction] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return ShortcutAction.allCases.filter { action in
            guard action.category == category else { return false }
            guard !q.isEmpty else { return true }
            let keys = shortcuts.binding(for: action)?.display.lowercased() ?? ""
            return action.title.lowercased().contains(q) || keys.contains(q)
        }
    }

    /// Validate and save recorded keys. nil clears the shortcut.
    private func record(_ binding: KeyBinding?, for action: ShortcutAction) {
        guard let binding else {
            shortcuts.set(nil, for: action)
            notice = nil
            return
        }
        if !binding.hasPrimaryModifier && binding.special?.isFunctionKey != true {
            notice = Notice(action: action, text: "Add ⌘, ⌃ or ⌥ — plain keys go to the terminal")
            return
        }
        if let use = ShortcutStore.reserved[binding] {
            notice = Notice(action: action, text: "\(binding.display) is reserved for \(use)")
            return
        }
        if let displaced = shortcuts.set(binding, for: action) {
            notice = Notice(action: action, text: "Removed \(binding.display) from “\(displaced.title)”")
        } else {
            notice = nil
        }
    }
}

/// A key-cap style field that shows a shortcut and records a new one when clicked.
struct ShortcutRecorder: View {
    let binding: KeyBinding?
    @Binding var isRecording: Bool
    /// Called with the pressed keys, or nil when ⌫ clears the shortcut.
    let onRecord: (KeyBinding?) -> Void

    @State private var monitor: Any?
    @State private var hovering = false

    var body: some View {
        Button { isRecording.toggle() } label: {
            Group {
                if isRecording {
                    Text("Type shortcut…").foregroundStyle(Theme.accent)
                } else if let binding {
                    Text(binding.display).foregroundStyle(Theme.fg)
                } else {
                    Text("None").foregroundStyle(Theme.faint)
                }
            }
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .lineLimit(1)
            .frame(width: 128, height: 26)
            .background(RoundedRectangle(cornerRadius: 6)
                .fill(isRecording ? Theme.accentSoft : (hovering ? Theme.raise : Theme.panel)))
            .overlay(RoundedRectangle(cornerRadius: 6)
                .strokeBorder(isRecording ? Theme.accent : Theme.line2, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(isRecording ? "Press keys · Esc cancels · ⌫ removes" : "Click to change")
        .onChange(of: isRecording) { _, on in on ? startMonitor() : stopMonitor() }
        .onDisappear { stopMonitor() }
    }

    private func startMonitor() {
        stopMonitor()
        // A local monitor sees keys before the menu bar does, so recording ⌘T doesn't also open a tab.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { event in
            if event.type == .leftMouseDown {
                // Clicking elsewhere ends recording; the click itself still goes through.
                DispatchQueue.main.async { isRecording = false }
                return event
            }
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if flags.isEmpty, event.keyCode == 53 {           // Esc
                isRecording = false
            } else if flags.isEmpty, event.keyCode == 51 || event.keyCode == 117 {  // ⌫ / ⌦
                onRecord(nil)
                isRecording = false
            } else if let binding = KeyBinding(event: event) {
                onRecord(binding)
                isRecording = false
            }
            return nil
        }
    }

    private func stopMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
