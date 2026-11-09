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
                    trailing()
                        .font(Theme.monoSmall)
                }
                .foregroundStyle(hovering ? Theme.fg : Theme.faint)
                .padding(.leading, 6).padding(.trailing, 4)
                .frame(height: 26)
                .hoverRow(hovering)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .padding(.top, 4)
            .accessibilityLabel(title)
            .accessibilityValue(isCollapsed ? "collapsed" : "expanded")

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

struct ArtifactsSection: View {
    @Environment(AppStore.self) private var store
    @AppStorage("sidebar.artifacts.collapsed") private var collapsed = false

    var body: some View {
        SidebarAccordion(title: "Artifacts", isCollapsed: $collapsed) {
            Text("\(store.artifacts.count)")
        } content: {
            if store.artifacts.isEmpty {
                SidebarEmptyLine(text: "Not connected yet")
                    .help("Artifacts live in your claude.ai account. Agent Tiles can't read them yet.")
            } else {
                ForEach(store.artifacts) { artifact in
                    SidebarItemRow(systemImage: icon(for: artifact.kind), title: artifact.title) {
                        Text("\(artifact.kind) · \(RelativeTime.short(artifact.updatedAt))")
                    } actions: {
                        EmptyView()
                    }
                    .help(artifact.title)
                    .onTapGesture {
                        if let url = artifact.url { NSWorkspace.shared.open(url) }
                    }
                    .contextMenu {
                        if let url = artifact.url {
                            Button("Open") { NSWorkspace.shared.open(url) }
                            Button("Copy Link") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(url.absoluteString, forType: .string)
                            }
                        }
                    }
                }
            }
        }
    }

    private func icon(for kind: String) -> String {
        switch kind.lowercased() {
        case let k where k.contains("chart") || k.contains("dashboard"): "chart.bar"
        case let k where k.contains("slide") || k.contains("deck"): "rectangle.on.rectangle"
        case let k where k.contains("doc"): "doc.text"
        default: "doc.richtext"
        }
    }
}

struct SchedulesSection: View {
    @Environment(AppStore.self) private var store
    @AppStorage("sidebar.schedules.collapsed") private var collapsed = false

    var body: some View {
        let failed = store.schedules.filter(\.lastRunFailed).count
        SidebarAccordion(title: "Schedules", isCollapsed: $collapsed) {
            HStack(spacing: 0) {
                if failed > 0 {
                    Text("\(failed) failed").foregroundStyle(Theme.error)
                    Text(" · ")
                }
                Text("\(store.schedules.count)")
            }
        } content: {
            if store.schedules.isEmpty {
                SidebarEmptyLine(text: "No schedules")
            } else {
                ForEach(store.schedules) { schedule in
                    let project = schedule.projectPath.flatMap { store.project(atPath: $0) }
                    SidebarItemRow(systemImage: "clock", title: schedule.name) {
                        subline(schedule)
                    } actions: {
                        Button("Run now") { store.runScheduleNow(schedule) }
                            .buttonStyle(SidebarButtonStyle(compact: true))
                            .disabled(project == nil)
                            .help(project == nil ? "No project for \(schedule.projectPath ?? "this schedule")" : "Run now in the background")
                    }
                    .help([schedule.name, project?.name].compactMap { $0 }.joined(separator: " · "))
                }
            }
        }
    }

    private func subline(_ s: ScheduleItem) -> Text {
        if s.lastRunFailed {
            return Text("\(s.cadence) · \(Text("last run failed").foregroundStyle(Theme.error))")
        }
        let next = s.nextRun.map { "next \(RelativeTime.until($0))" }
        return Text([s.cadence, next].compactMap { $0 }.joined(separator: " · "))
    }
}
