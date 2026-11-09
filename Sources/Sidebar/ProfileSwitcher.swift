import SwiftUI
import AppKit

/// Pinned button at the top of the sidebar: current profile, its project count and waiting agents.
/// Opens a menu to switch profiles or open one in its own window.
struct ProfileSwitcher: View {
    var onNewProfile: () -> Void
    var onProfileSettings: () -> Void

    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context
    @State private var showMenu = false
    @State private var hovering = false

    var body: some View {
        let profile = store.profile(context.profileID)
        let projectCount = store.projects(in: context.profileID).count
        let waiting = store.attentionCount(in: context.profileID)
        let elsewhere = store.otherProfilesNeedAttention(than: context.profileID)

        Button { showMenu.toggle() } label: {
            HStack(spacing: 9) {
                ProfileAvatar(initial: profile?.initial ?? "?", size: 28)
                    .overlay(alignment: .topTrailing) {
                        if elsewhere {
                            Circle()
                                .fill(Theme.attention)
                                .frame(width: 9, height: 9)
                                .overlay(Circle().strokeBorder(Theme.panel, lineWidth: 2))
                                .offset(x: 3, y: -3)
                                .help("Another profile needs you")
                        }
                    }
                VStack(alignment: .leading, spacing: 1) {
                    Text(profile?.name ?? "Profile")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.fg)
                        .lineLimit(1)
                    subtitle(projects: projectCount, waiting: waiting)
                        .font(.system(size: 11))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.faint)
            }
            .padding(.leading, 6).padding(.trailing, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8).fill(hovering || showMenu ? Theme.raise : .clear))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(hovering || showMenu ? Theme.line2 : Theme.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("Switch profile, current: \(profile?.name ?? "")")
        .popover(isPresented: $showMenu, arrowEdge: .bottom) {
            ProfileMenu(dismiss: { showMenu = false }, onNewProfile: {
                showMenu = false
                onNewProfile()
            }, onProfileSettings: {
                showMenu = false
                onProfileSettings()
            })
            .environment(store)
            .environment(context)
        }
    }

    private func subtitle(projects: Int, waiting: Int) -> Text {
        let count = "\(projects) project\(projects == 1 ? "" : "s")"
        guard waiting > 0 else { return Text(count).foregroundStyle(Theme.muted) }
        let need = Text("\(waiting) need\(waiting == 1 ? "s" : "") you").foregroundStyle(Theme.attention)
        return Text("\(count) · \(need)").foregroundStyle(Theme.muted)
    }
}

/// The profile list shown by `ProfileSwitcher`.
private struct ProfileMenu: View {
    var dismiss: () -> Void
    var onNewProfile: () -> Void
    var onProfileSettings: () -> Void

    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(store.profiles.enumerated()), id: \.element.id) { index, profile in
                ProfileMenuRow(
                    profile: profile,
                    index: index,
                    isCurrent: profile.id == context.profileID,
                    hasWindow: store.profilesWithOpenWindow.contains(profile.id) && profile.id != context.profileID,
                    waiting: store.attentionCount(in: profile.id),
                    select: { select(profile.id) },
                    openInWindow: { openInWindow(profile.id) }
                )
            }
            Rectangle().fill(Theme.line2).frame(height: 1).padding(.vertical, 4).padding(.horizontal, 2)
            MenuActionRow(icon: "slider.horizontal.3", title: "Profile settings…", action: onProfileSettings)
            MenuActionRow(icon: "plus", title: "New profile…", action: onNewProfile)
            Text("⌥-click or right-click a profile to open it in its own window")
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.faint)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8).padding(.top, 4).padding(.bottom, 2)
        }
        .padding(4)
        .frame(width: 260)
        .background(Theme.raise)
    }

    private func select(_ id: UUID) {
        dismiss()
        guard id != context.profileID else { return }
        if store.profilesWithOpenWindow.contains(id) {
            openWindow(value: id)
        } else {
            context.profileID = id
        }
    }

    private func openInWindow(_ id: UUID) {
        dismiss()
        guard id != context.profileID else { return }
        openWindow(value: id)
    }
}

private struct ProfileMenuRow: View {
    let profile: Profile
    let index: Int
    let isCurrent: Bool
    let hasWindow: Bool
    let waiting: Int
    let select: () -> Void
    let openInWindow: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 9) {
            Text(isCurrent ? "✓" : "")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .frame(width: 14)
            ProfileAvatar(initial: profile.initial)
            Text(profile.name)
                .foregroundStyle(Theme.fg)
                .lineLimit(1)
            Spacer(minLength: 4)
            if waiting > 0 {
                Text("\(waiting)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Theme.attention)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 18, minHeight: 18)
                    .background(Capsule().fill(Theme.attentionSoft))
            }
            trailing
        }
        .padding(.horizontal, 8)
        .frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 5).fill(hovering ? Theme.accentSoft : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture {
            if NSEvent.modifierFlags.contains(.option), !isCurrent { openInWindow() } else { select() }
        }
        .contextMenu {
            Button(hasWindow ? "Show Window" : "Switch to \(profile.name)", action: select)
                .disabled(isCurrent)
            Button("Open in New Window", action: openInWindow)
                .disabled(isCurrent || hasWindow)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Open in New Window", openInWindow)
    }

    @ViewBuilder private var trailing: some View {
        if !isCurrent && (hovering || hasWindow) {
            SidebarIconButton(systemImage: "macwindow.on.rectangle",
                              help: hasWindow ? "Show its window" : "Open in new window",
                              hoverFill: Theme.panel, isOn: hasWindow, action: openInWindow)
                .frame(height: 20)
        } else if index < ShortcutAction.profiles.count,
                  let keys = ShortcutStore.shared.binding(for: ShortcutAction.profiles[index])?.display {
            Text(keys)
                .font(Theme.monoSmall)
                .foregroundStyle(Theme.faint)
        }
    }
}

/// A plain action row at the bottom of the profile menu.
private struct MenuActionRow: View {
    var icon: String
    var title: String
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Color.clear.frame(width: 14, height: 1)
                Image(systemName: icon).font(.system(size: 11, weight: .medium)).frame(width: 22)
                Text(title)
                Spacer(minLength: 0)
            }
            .foregroundStyle(hovering ? Theme.fg : Theme.muted)
            .padding(.horizontal, 8).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 5).fill(hovering ? Theme.accentSoft : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
