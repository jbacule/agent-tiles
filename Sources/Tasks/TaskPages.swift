import SwiftUI

/// The page filling the center for `WindowContext.page`: a task, New Task, or a schedule's editor.
struct CenterPageView: View {
    let page: WindowContext.CenterPage

    var body: some View {
        switch page {
        case .task(let id): TaskPage(taskID: id)
        case .newTask(let projectID): NewTaskPage(projectID: projectID)
        case .schedule(let id): ScheduleEditorPage(scheduleID: id, projectID: nil)
        case .newSchedule(let projectID): ScheduleEditorPage(scheduleID: nil, projectID: projectID)
        }
    }
}

/// The page's tab, after the channel tabs.
struct PageTabItemView: View {
    @Environment(WindowContext.self) private var context
    let page: WindowContext.CenterPage
    @State private var hovering = false

    var body: some View {
        let (icon, title) = label
        CappedWidthLayout(maxWidth: 220) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Text(title).font(.system(size: 12.5)).lineLimit(1).truncationMode(.tail)
                Button { context.closePage() } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(IconButtonStyle(size: 20))
                .opacity(0.8)
                .help("Close")
            }
            .foregroundStyle(Theme.fg)
            .padding(.leading, 12).padding(.trailing, 8)
            .frame(maxHeight: .infinity)
        }
        .frame(maxHeight: .infinity)
        .frame(height: 36)
        .background(context.page == page ? Theme.bg : ThemeColor.clear)
        .overlay(alignment: .trailing) { Theme.line.frame(width: 1) }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(title)
    }

    private var label: (String, String) {
        switch page {
        case .task(let id): ("square.stack.3d.up", DuetTasks.shared.task(id)?.title ?? "Task")
        case .newTask: ("plus.square", "New Task")
        case .schedule(let id): ("clock", Scheduler.shared.schedule(id)?.name ?? "Schedule")
        case .newSchedule: ("clock.badge.plus", "New Schedule")
        }
    }
}

/// Page frame: a title band like the channel editor, a scrolling body and an optional bottom bar.
private struct PageFrame<Content: View, Bar: View>: View {
    let title: String
    @ViewBuilder var trailing: () -> AnyView
    @ViewBuilder var content: () -> Content
    @ViewBuilder var bar: () -> Bar

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.fg)
                    .lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 8)
                trailing()
            }
            .padding(.horizontal, 18)
            .frame(height: WindowChrome.topBarHeight)
            Theme.line.frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) { content() }
                    .padding(18)
                    .frame(maxWidth: 640, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            bar()
        }
        .background(Theme.bg)
    }
}

/// A multi-line prompt field with the sheet field look.
struct PromptField: View {
    let placeholder: String
    @Binding var text: String
    var minLines = 4
    @FocusState private var focused: Bool

    var body: some View {
        TextField(placeholder, text: $text, axis: .vertical)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .foregroundStyle(Theme.fg)
            .lineLimit(minLines...14)
            .focused($focused)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.pane))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(focused ? Theme.accent : Theme.line2, lineWidth: 1))
            .onAppear { focused = true }
    }
}

/// Options shared by New Task and the schedule editor.
@MainActor
enum TaskFormOptions {
    static let models: [ThemedDropdown<String>.Option] = [
        .init(value: "", title: "Default Model"), .init(value: "opus", title: "Opus"),
        .init(value: "sonnet", title: "Sonnet"), .init(value: "haiku", title: "Haiku"),
    ]

    static let access: [ThemedDropdown<String>.Option] = TaskAccess.allCases.map { .init(value: $0.rawValue, title: $0.title) }

    static func accessDetail(_ access: TaskAccess) -> String {
        switch access {
        case .ask: "Edits and commands wait for your approval, on the Mac or iPhone."
        case .auto: "Claude decides what's safe to run and asks about the rest."
        case .full: "No permission prompts: it can run anything you could in a terminal, including git push and deploys."
        }
    }

    static func projects(_ store: AppStore, _ profileID: UUID) -> [ThemedDropdown<String>.Option] {
        store.projects(in: profileID).map { .init(value: $0.id.uuidString, title: $0.name) }
    }
}

// MARK: - New Task

private struct NewTaskPage: View {
    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context
    let projectID: UUID?
    @State private var project = ""
    @State private var prompt = ""
    @State private var worktree = true
    @State private var access = TaskAccess.ask.rawValue
    @State private var model = ""
    @State private var error: String?

    var body: some View {
        PageFrame(title: "New Task", trailing: { AnyView(EmptyView()) }) {
            Text("A task runs a prompt in the background, by default in its own git worktree and branch, so it doesn't "
                 + "touch the project folder. Follow it here or on your iPhone, and continue it when it's done.")
                .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 14)
            SheetField(label: "Project") {
                ThemedDropdown(selection: project, options: TaskFormOptions.projects(store, context.profileID)) { project = $0 }
                    .frame(maxWidth: 320, alignment: .leading)
            }
            SheetField(label: "Prompt") {
                PromptField(placeholder: "What should Claude do?", text: $prompt)
            }
            SettingsSwitchRow(title: "Own Worktree", detail: "Work on a new branch in its own folder.", dot: nil, isOn: $worktree)
                .padding(.bottom, 8)
            SettingsPickerRow(title: "Access", detail: TaskFormOptions.accessDetail(TaskAccess(rawValue: access) ?? .ask),
                              selection: access, options: TaskFormOptions.access) { access = $0 }
                .padding(.bottom, 8)
            SettingsPickerRow(title: "Model", detail: nil, selection: model, options: TaskFormOptions.models) { model = $0 }
            if let error {
                Text(error).font(.system(size: 12)).foregroundStyle(Theme.error).padding(.top, 10)
            }
        } bar: {
            PageBar {
                Button("Cancel") { context.closePage() }
                    .buttonStyle(SidebarButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button("Start Task", action: start)
                    .buttonStyle(SidebarButtonStyle(primary: true))
                    .disabled(UUID(uuidString: project) == nil || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .onAppear {
            let id = projectID ?? store.defaultProjectID(for: context.profileID) ?? store.projects(in: context.profileID).first?.id
            project = id?.uuidString ?? ""
        }
    }

    private func start() {
        guard let id = UUID(uuidString: project), let p = store.project(id) else { return }
        let options = DuetTasks.StartOptions(worktree: worktree, model: model.isEmpty ? nil : model,
                                             access: DuetAccess.Access(TaskAccess(rawValue: access) ?? .ask))
        switch DuetTasks.shared.start(project: p, prompt: prompt, options: options, source: .mac) {
        case .success(let task): context.openPage(.task(task.id))
        case .failure(let e): error = e.message
        }
    }
}

/// The bottom bar with right-aligned buttons.
private struct PageBar<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            Theme.line.frame(height: 1)
            HStack(spacing: 8) {
                Spacer()
                content()
            }
            .padding(12)
            .background(Theme.panel)
        }
    }
}

// MARK: - Task

private struct TaskPage: View {
    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context
    let taskID: String
    @State private var details: DuetTasks.Details?
    @State private var followUp = ""
    @State private var error: String?

    var body: some View {
        if let task = DuetTasks.shared.task(taskID) {
            let terminal = DuetTasks.shared.terminal(for: task)
            PageFrame(title: task.title, trailing: {
                AnyView(HStack(spacing: 6) {
                    Button("Show Terminal") { if let terminal { store.focus(terminal.id) } }
                        .buttonStyle(SidebarButtonStyle(compact: true))
                        .disabled(terminal == nil)
                    if task.state.isActive {
                        Button("Stop") { DuetTasks.shared.stop(task.id, note: "Stopped on the Mac.") }
                            .buttonStyle(SidebarButtonStyle(compact: true))
                    }
                    ThemedMenu(items: { TaskActions.items(task, store: store, context: context) }) { EllipsisMenuLabel() }
                })
            }) {
                header(task)
                if let prompt = task.prompt {
                    block("Prompt") {
                        Text(prompt).font(.system(size: 12.5)).foregroundStyle(Theme.fg)
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if task.state == .needs_you, let p = terminal?.pendingPermission {
                    block("Waiting on You") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(p.isQuestion && p.questions?.isEmpty == false ? "Claude asked a question." : p.summary)
                                .font(.system(size: 12.5)).foregroundStyle(Theme.fg)
                                .fixedSize(horizontal: false, vertical: true)
                            if let message = p.message, !message.isEmpty {
                                Text(message).font(.system(size: 12)).foregroundStyle(Theme.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Button("Answer in Terminal") { if let terminal { store.focus(terminal.id) } }
                                .buttonStyle(SidebarButtonStyle(primary: true, compact: true))
                        }
                    }
                }
                if let note = task.note, task.state == .failed || task.state == .stopped {
                    Text(note).font(.system(size: 12)).foregroundStyle(task.state == .failed ? Theme.error : Theme.muted)
                        .padding(.bottom, 12)
                }
                if let summary = details?.summary ?? task.summary {
                    block("Summary") { BrainMessageView(text: summary, done: true) }
                }
                if let details {
                    changes(details)
                }
            } bar: {
                if task.state == .done || task.state == .stopped {
                    VStack(alignment: .leading, spacing: 0) {
                        Theme.line.frame(height: 1)
                        HStack(alignment: .bottom, spacing: 8) {
                            PromptField(placeholder: "Follow-up for this task…", text: $followUp, minLines: 1)
                            Button("Continue") { send(task) }
                                .buttonStyle(SidebarButtonStyle(primary: true))
                                .disabled(followUp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                .keyboardShortcut(.return, modifiers: .command)
                        }
                        .padding(12)
                        if let error {
                            Text(error).font(.system(size: 12)).foregroundStyle(Theme.error)
                                .padding(.horizontal, 12).padding(.bottom, 10)
                        }
                    }
                    .background(Theme.panel)
                }
            }
            .task(id: "\(task.id)-\(task.state.rawValue)") {
                details = await DuetTasks.shared.details(task)
            }
        } else {
            VStack(spacing: 8) {
                Text("This task was removed.").font(.system(size: 13)).foregroundStyle(Theme.muted)
                Button("Close") { context.closePage() }.buttonStyle(SidebarButtonStyle())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func header(_ task: DuetTask) -> some View {
        let project = store.project(task.projectID)?.name ?? "Removed project"
        var parts = [project, task.origin.title]
        if let id = task.scheduleID, let s = Scheduler.shared.schedule(id) { parts[1] = "Schedule: " + s.name }
        if let branch = details?.branch ?? task.branch { parts.append(branch) }
        parts.append((task.access.map { $0.shared.title } ?? "Workspace Access"))
        parts.append("started " + RelativeTime.short(task.startedAt) + " ago")
        return HStack(spacing: 8) {
            TaskStateMark(state: task.state)
            Text(task.state.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.fg)
            Text(parts.joined(separator: " · ")).font(Theme.monoSmall).foregroundStyle(Theme.faint).lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.bottom, 14)
    }

    @ViewBuilder
    private func changes(_ d: DuetTasks.Details) -> some View {
        if let stat = d.stat, !stat.isEmpty || !d.commits.isEmpty {
            block("Changes") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        Text("\(stat.files) file\(stat.files == 1 ? "" : "s")").foregroundStyle(Theme.fg)
                        Text("+\(stat.added)").foregroundStyle(Theme.done)
                        Text("−\(stat.removed)").foregroundStyle(Theme.error)
                        if stat.untracked > 0 { Text("\(stat.untracked) new").foregroundStyle(Theme.muted) }
                    }
                    .font(Theme.mono)
                    ForEach(Array(d.commits.enumerated()), id: \.offset) { _, subject in
                        HStack(spacing: 6) {
                            Image(systemName: "smallcircle.filled.circle").font(.system(size: 8)).foregroundStyle(Theme.faint)
                            Text(subject).font(.system(size: 12)).foregroundStyle(Theme.fg).lineLimit(1)
                        }
                    }
                }
            }
        }
    }

    private func block<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(title: title)
            content()
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.pane))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
        }
        .padding(.bottom, 14)
    }

    private func send(_ task: DuetTask) {
        if let e = DuetTasks.shared.continueTask(task.id, prompt: followUp) {
            error = e
        } else {
            followUp = ""
            error = nil
        }
    }
}

// MARK: - Schedule editor

private struct ScheduleEditorPage: View {
    @Environment(AppStore.self) private var store
    @Environment(WindowContext.self) private var context
    let scheduleID: UUID?
    let projectID: UUID?
    @State private var spec: ScheduleSpec?
    @State private var error: String?

    var body: some View {
        let existing = scheduleID.flatMap(Scheduler.shared.schedule)
        PageFrame(title: existing.map { "Edit \($0.name)" } ?? "New Schedule", trailing: {
            AnyView(Group {
                if let existing {
                    ThemedMenu(items: { ScheduleActions.items(existing, context: context) }) { EllipsisMenuLabel() }
                }
            })
        }) {
            if spec != nil {
                form
            }
        } bar: {
            PageBar {
                if let error {
                    Text(error).font(.system(size: 12)).foregroundStyle(Theme.error)
                }
                Button("Cancel") { context.closePage() }
                    .buttonStyle(SidebarButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(existing == nil ? "Create Schedule" : "Save Changes", action: save)
                    .buttonStyle(SidebarButtonStyle(primary: true))
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .onAppear(perform: load)
    }

    @ViewBuilder private var form: some View {
        let binding = Binding(get: { spec! }, set: { spec = $0 })
        Text("Agent Tiles starts the prompt as a task in the project at each run, while this Mac is awake and Agent "
             + "Tiles is open. A run missed by less than 6 hours starts when the Mac wakes; older ones are skipped.")
            .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, 14)
        SheetField(label: "Name") {
            SheetTextField(placeholder: "e.g. Morning triage", text: binding.name)
        }
        SheetField(label: "Project") {
            ThemedDropdown(selection: binding.wrappedValue.projectID.uuidString,
                           options: TaskFormOptions.projects(store, context.profileID)) {
                if let id = UUID(uuidString: $0) { spec?.projectID = id }
            }
            .frame(maxWidth: 320, alignment: .leading)
        }
        SheetField(label: "Prompt") {
            PromptField(placeholder: "What should Claude do on each run?", text: binding.prompt)
        }
        SheetField(label: "Repeat") {
            CadenceEditor(cadence: binding.cadence)
        }
        SettingsSwitchRow(title: "Enabled", detail: binding.wrappedValue.nextRun().map {
            "Next run " + $0.formatted(date: .abbreviated, time: .shortened) + "."
        } ?? "No upcoming run.", dot: nil, isOn: binding.enabled)
            .padding(.bottom, 8)
        SettingsSwitchRow(title: "Own Worktree", detail: "Each run works on a new branch in its own folder.", dot: nil,
                          isOn: binding.worktree)
            .padding(.bottom, 8)
        SettingsPickerRow(title: "Access", detail: TaskFormOptions.accessDetail(binding.wrappedValue.access),
                          selection: binding.wrappedValue.access.rawValue, options: TaskFormOptions.access) {
            spec?.access = TaskAccess(rawValue: $0) ?? .auto
        }
        .padding(.bottom, 8)
        SettingsPickerRow(title: "Model", detail: nil, selection: binding.wrappedValue.model ?? "",
                          options: TaskFormOptions.models) { spec?.model = $0.isEmpty ? nil : $0 }
        if let existing = scheduleID.flatMap(Scheduler.shared.schedule), let last = existing.lastRunAt {
            HStack(spacing: 6) {
                Text("Last run " + last.formatted(date: .abbreviated, time: .shortened) + ": " + (existing.lastResult ?? ""))
                    .font(.system(size: 12))
                    .foregroundStyle(existing.lastRunFailed ? Theme.error : Theme.muted)
                if let id = existing.lastTaskID, DuetTasks.shared.task(id) != nil {
                    Button("Open Task") { context.openPage(.task(id)) }.buttonStyle(SidebarButtonStyle(compact: true))
                }
            }
            .padding(.top, 14)
        }
    }

    private func load() {
        if let id = scheduleID, let existing = Scheduler.shared.schedule(id) {
            spec = existing
            return
        }
        let project = projectID ?? store.defaultProjectID(for: context.profileID) ?? store.projects(in: context.profileID).first?.id
        spec = ScheduleSpec(profileID: context.profileID, projectID: project ?? UUID(), name: "", prompt: "",
                            cadence: .weekdays(at: 9 * 60))
    }

    private func save() {
        guard let spec else { return }
        if let e = Scheduler.shared.save(spec) {
            error = e
        } else {
            context.openPage(.schedule(spec.id))
            error = nil
        }
    }
}

/// Picks a cadence: kind, then its time, days, interval or date.
struct CadenceEditor: View {
    @Binding var cadence: Cadence

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ThemedDropdown(selection: cadence.kind.rawValue,
                           options: Cadence.Kind.allCases.map { .init(value: $0.rawValue, title: $0.title) }) {
                if let kind = Cadence.Kind(rawValue: $0) { change(to: kind) }
            }
            .frame(maxWidth: 220, alignment: .leading)
            switch cadence.kind {
            case .once:
                DatePicker("", selection: Binding(get: { cadence.date ?? .now.addingTimeInterval(3600) },
                                                  set: { cadence.date = $0 }),
                           in: Date.now..., displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden()
                    .datePickerStyle(.field)
                    .frame(maxWidth: 240, alignment: .leading)
            case .hourly:
                ThemedDropdown(selection: cadence.hours ?? 1,
                               options: [1, 2, 3, 4, 6, 8, 12].map { .init(value: $0, title: $0 == 1 ? "Every Hour" : "Every \($0) Hours") }) {
                    cadence.hours = $0
                }
                .frame(maxWidth: 220, alignment: .leading)
            case .daily, .weekdays, .weekly:
                if cadence.kind == .weekly { days }
                DatePicker("", selection: timeBinding, displayedComponents: .hourAndMinute)
                    .labelsHidden()
                    .datePickerStyle(.field)
                    .frame(maxWidth: 120, alignment: .leading)
            }
            Text(cadence.describe()).font(Theme.monoSmall).foregroundStyle(Theme.faint)
        }
    }

    private var days: some View {
        let symbols = Calendar.current.veryShortWeekdaySymbols
        return HStack(spacing: 4) {
            ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { day in
                let on = cadence.weekdays?.contains(day) ?? false
                Button {
                    var set = Set(cadence.weekdays ?? [])
                    if on { set.remove(day) } else { set.insert(day) }
                    cadence.weekdays = set.sorted()
                } label: {
                    Text(symbols[day - 1])
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(on ? Theme.accentInk : Theme.muted)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(on ? Theme.accent : Theme.raise))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var timeBinding: Binding<Date> {
        Binding(get: {
            let m = cadence.minute ?? 9 * 60
            return Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: .now) ?? .now
        }, set: {
            let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
            cadence.minute = (c.hour ?? 9) * 60 + (c.minute ?? 0)
        })
    }

    private func change(to kind: Cadence.Kind) {
        var next = cadence
        next.kind = kind
        switch kind {
        case .once: next.date = next.date ?? Date.now.addingTimeInterval(3600)
        case .hourly: next.hours = next.hours ?? 1
        case .weekly:
            next.minute = next.minute ?? 9 * 60
            if next.weekdays?.isEmpty ?? true { next.weekdays = [Calendar.current.component(.weekday, from: .now)] }
        case .daily, .weekdays: next.minute = next.minute ?? 9 * 60
        }
        cadence = next
    }
}
