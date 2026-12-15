import SwiftUI

/// Sidebar list of the window's profile's background tasks: active ones first, then the latest finished ones.
/// A row opens the task's page in the center.
struct TasksSection: View {
    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context
    @AppStorage("sidebar.tasks.collapsed") private var collapsed = false
    @State private var showAll = false

    static let recentLimit = 5

    var body: some View {
        let all = DuetTasks.shared.tasks.filter { $0.profileID == context.profileID }
        let active = all.filter(\.state.isActive)
        let finished = all.filter { !$0.state.isActive }
        let needsYou = active.filter { $0.state == .needs_you }.count
        SidebarAccordion(title: "Tasks", isCollapsed: $collapsed) {
            HStack(spacing: 0) {
                if needsYou > 0 {
                    Text("\(needsYou) need you").foregroundStyle(Theme.attention)
                    Text(" · ")
                }
                Text("\(active.count) active")
            }
            .padding(.trailing, 26)
        } content: {
            if all.isEmpty {
                Button { context.openPage(.newTask(projectID: nil)) } label: {
                    SidebarEmptyLine(text: "No tasks · New Task…")
                }
                .buttonStyle(.plain)
                .help("Run a prompt in the background, in its own worktree")
            } else {
                ForEach(active) { TaskRow(task: $0) }
                ForEach(showAll ? finished : Array(finished.prefix(Self.recentLimit))) { TaskRow(task: $0) }
                if finished.count > Self.recentLimit {
                    Button { showAll.toggle() } label: {
                        SidebarEmptyLine(text: showAll ? "Show fewer" : "Show \(finished.count - Self.recentLimit) more")
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            SidebarIconButton(systemImage: "plus", help: "New Task", isOn: context.page == .newTask(projectID: nil)) {
                context.openPage(.newTask(projectID: nil))
            }
            .padding(.top, 6).padding(.trailing, 4)
        }
    }
}

private struct TaskRow: View {
    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context
    let task: DuetTask

    var body: some View {
        let project = store.project(task.projectID)?.name ?? "Removed project"
        Button { context.openPage(.task(task.id)) } label: {
            SidebarItemRow(systemImage: task.origin.icon, title: task.title) {
                Text([project, task.state.title, RelativeTime.short(task.updatedAt)].joined(separator: " · "))
            } actions: {
                EmptyView()
            }
            .overlay(alignment: .trailing) {
                TaskStateMark(state: task.state).padding(.trailing, 10)
            }
            .hoverRow(false, selected: context.page == .task(task.id))
        }
        .buttonStyle(.plain)
        .help(task.title)
        .themedContextMenu { TaskActions.items(task, store: store, context: context) }
    }
}

/// The state marker used in task rows and pages.
struct TaskStateMark: View {
    let state: DuetTask.State

    var body: some View {
        switch state {
        case .queued, .working: StateDot(state: .working, size: 7)
        case .needs_you: StateDot(state: .needsYou, size: 7)
        case .done: Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.done)
        case .stopped: Image(systemName: "stop.fill").font(.system(size: 8)).foregroundStyle(Theme.faint)
        case .failed: Image(systemName: "exclamationmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.error)
        }
    }
}

/// The actions shared by a task's row menu and its page.
@MainActor
enum TaskActions {
    static func items(_ task: DuetTask, store: AppStore, context: WindowContext) -> [ThemedMenuItem] {
        let terminal = DuetTasks.shared.terminal(for: task)
        var items: [ThemedMenuItem] = [
            .button("Open Task", icon: "doc.text") { context.openPage(.task(task.id)) },
            .button("Show Terminal", icon: "terminal", disabled: terminal == nil) {
                if let terminal { store.focus(terminal.id) }
            },
        ]
        if task.state.isActive {
            items += [.divider, .button("Stop Task", icon: "stop.circle", destructive: true) {
                DuetTasks.shared.stop(task.id, note: "Stopped on the Mac.")
            }]
        } else {
            items += [.divider, .button("Remove from List", icon: "trash", destructive: true) {
                if context.page == .task(task.id) { context.closePage() }
                DuetTasks.shared.removeAll { $0.id == task.id }
            }]
        }
        return items
    }
}

extension DuetTask.Source {
    var icon: String {
        switch self {
        case .mac: "square.stack.3d.up"
        case .phone: "iphone"
        case .duet: "sparkles"
        case .schedule: "clock.arrow.circlepath"
        case .session: "terminal"
        }
    }
}

// MARK: - Schedules

/// Sidebar list of the window's profile's schedules (run by Agent Tiles), then the Claude desktop app's scheduled
/// tasks, read-only, under From Claude Desktop.
struct SchedulesSection: View {
    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context
    @AppStorage("sidebar.schedules.collapsed") private var collapsed = false

    var body: some View {
        let mine = Scheduler.shared.schedules(in: context.profileID)
        let desktop = store.schedules
        let failed = mine.filter(\.lastRunFailed).count + desktop.filter(\.lastRunFailed).count
        SidebarAccordion(title: "Schedules", isCollapsed: $collapsed) {
            HStack(spacing: 0) {
                if failed > 0 {
                    Text("\(failed) failed").foregroundStyle(Theme.error)
                    Text(" · ")
                }
                Text("\(mine.count + desktop.count)")
            }
            .padding(.trailing, 26)
        } content: {
            if mine.isEmpty && desktop.isEmpty {
                Button { context.openPage(.newSchedule(projectID: nil)) } label: {
                    SidebarEmptyLine(text: "No schedules · New Schedule…")
                }
                .buttonStyle(.plain)
                .help("Run a prompt as a task on a schedule")
            }
            ForEach(mine) { ScheduleRow(spec: $0) }
            if !desktop.isEmpty {
                SectionLabel(title: "From Claude Desktop").padding(.leading, 8).padding(.top, mine.isEmpty ? 2 : 8)
                ForEach(desktop) { DesktopScheduleRow(schedule: $0) }
            }
        }
        .overlay(alignment: .topTrailing) {
            SidebarIconButton(systemImage: "plus", help: "New Schedule", isOn: context.page == .newSchedule(projectID: nil)) {
                context.openPage(.newSchedule(projectID: nil))
            }
            .padding(.top, 6).padding(.trailing, 4)
        }
    }
}

private struct ScheduleRow: View {
    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context
    let spec: ScheduleSpec

    var body: some View {
        Button { context.openPage(.schedule(spec.id)) } label: {
            SidebarItemRow(systemImage: spec.enabled ? "clock" : "pause.circle", title: spec.name) {
                ScheduleSubline(spec: spec)
            } actions: {
                Button("Run Now") { Scheduler.shared.runNow(spec.id) }
                    .buttonStyle(SidebarButtonStyle(compact: true))
                    .help("Start a run now, in the background")
            }
            .opacity(spec.enabled ? 1 : 0.65)
            .hoverRow(false, selected: context.page == .schedule(spec.id))
        }
        .buttonStyle(.plain)
        .help([spec.name, store.project(spec.projectID)?.name].compactMap { $0 }.joined(separator: " · "))
        .themedContextMenu { ScheduleActions.items(spec, context: context) }
    }
}

struct ScheduleSubline: View {
    let spec: ScheduleSpec

    var body: some View {
        if spec.lastRunFailed {
            Text("\(spec.cadence.describe()) · \(Text("last run failed").foregroundStyle(Theme.error))")
        } else if !spec.enabled {
            Text(spec.cadence.describe() + " · paused")
        } else {
            let next = spec.nextRun().map { "next \(RelativeTime.until($0))" }
            Text([spec.cadence.describe(), next ?? "no more runs"].joined(separator: " · "))
        }
    }
}

@MainActor
enum ScheduleActions {
    static func items(_ spec: ScheduleSpec, context: WindowContext) -> [ThemedMenuItem] {
        [
            .button("Edit Schedule", icon: "pencil") { context.openPage(.schedule(spec.id)) },
            .button("Run Now", icon: "play") { Scheduler.shared.runNow(spec.id) },
            .button(spec.enabled ? "Pause" : "Resume", icon: spec.enabled ? "pause" : "play.circle") {
                Scheduler.shared.setEnabled(spec.id, !spec.enabled)
            },
            .button("Duplicate", icon: "plus.square.on.square") {
                if let copy = Scheduler.shared.duplicate(spec.id) { context.openPage(.schedule(copy.id)) }
            },
            .divider,
            .button("Delete Schedule", icon: "trash", destructive: true) {
                if context.page == .schedule(spec.id) { context.closePage() }
                Scheduler.shared.delete(spec.id)
            },
        ]
    }
}

/// A Claude desktop app schedule (read-only here), with Run Now.
private struct DesktopScheduleRow: View {
    @Environment(AppStore.self) private var store
    let schedule: ScheduleItem

    var body: some View {
        let project = schedule.projectPath.flatMap { store.project(atPath: $0) }
        SidebarItemRow(systemImage: "clock", title: schedule.name) {
            subline
        } actions: {
            Button("Run Now") { store.runScheduleNow(schedule) }
                .buttonStyle(SidebarButtonStyle(compact: true))
                .disabled(project == nil)
                .help(project == nil ? "No project for \(schedule.projectPath ?? "this schedule")" : "Run now in the background")
        }
        .help([schedule.name, project?.name, "Edit it in the Claude desktop app"].compactMap { $0 }.joined(separator: " · "))
    }

    private var subline: Text {
        if schedule.lastRunFailed {
            return Text("\(schedule.cadence) · \(Text("last run failed").foregroundStyle(Theme.error))")
        }
        let next = schedule.nextRun.map { "next \(RelativeTime.until($0))" }
        return Text([schedule.cadence, next].compactMap { $0 }.joined(separator: " · "))
    }
}
