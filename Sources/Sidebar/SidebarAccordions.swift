import SwiftUI
import AppKit

/// Collapsible sidebar section (mockup `.side-sec` + `.sec-h.acc`).
struct SidebarAccordion<Trailing: View, Content: View>: View {
    let title: String
    @Binding var isCollapsed: Bool
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content

    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The trailing buttons sit beside the toggle, not inside it, so accessibility can press them.
            HStack(spacing: 6) {
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { isCollapsed.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .frame(width: 12)
                            .rotationEffect(.degrees(isCollapsed ? -90 : 0))
                        Text(title.uppercased())
                            .font(Theme.sectionLabel)
                            .tracking(0.8)
                        Spacer(minLength: 0)
                    }
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .accessibilityValue(isCollapsed ? "collapsed" : "expanded")
                trailing()
                    .font(Theme.monoSmall)
            }
            .foregroundStyle(hovering ? Theme.fg : Theme.faint)
            .padding(.leading, 6).padding(.trailing, 4)
            .frame(height: 26)
            .hoverRow(hovering)
            .onHover { hovering = $0 }
            .padding(.top, 4)

            if !isCollapsed {
                content()
            }
        }
        .padding(.horizontal, 6).padding(.bottom, 6)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

/// Icon tile + title + mono subline (mockup `.item`). `actions` show on hover.
struct SidebarItemRow<Subline: View, Actions: View>: View {
    let systemImage: String
    let title: String
    @ViewBuilder var subline: () -> Subline
    @ViewBuilder var actions: () -> Actions

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.system(size: 11))
                .foregroundStyle(Theme.muted)
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 5).fill(hovering ? Theme.panel : Theme.raise))
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.fg)
                    .lineLimit(1)
                subline()
                    .font(Theme.monoSmall)
                    .foregroundStyle(Theme.faint)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if hovering { actions() }
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
        .hoverRow(hovering)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

struct SidebarEmptyLine: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(Theme.faint)
            .padding(.horizontal, 8).padding(.vertical, 4)
    }
}

