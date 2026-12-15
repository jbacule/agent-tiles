import SwiftUI

// Tasks on the phone: background Claude sessions the Mac runs (from the Mac, here, a schedule or Claude Duet).
// Pushed over the agents screen through `ChannelRoute`, or shown in the iPad's detail column.

/// Every task in the profile picked on the agents screen: what needs you, what's working, then the finished ones.
struct TasksListView: View {
    @Environment(RemoteClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @AppStorage("filter.profile") private var profileFilter = ""
    @Binding var path: [ChannelRoute]
    @State private var confirmClear = false

    var body: some View {
        let tasks = MobileTasks.visible(client.snapshot, profileFilter)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if client.snapshot != nil, client.snapshot?.tasks == nil {
                    Text("Update Agent Tiles on your Mac to use tasks.")
                        .font(.system(size: 15)).foregroundStyle(Theme.muted).padding(.top, 30)
                } else if tasks.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Run Work in the Background")
                            .font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.fg)
                        Text(NewTaskView.intro)
                            .font(.system(size: 14)).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("New Task") { path.append(.newTask) }
                            .buttonStyle(TileButtonStyle(kind: .primary, compact: true))
                            .disabled(client.status != .connected)
                    }
                    .card()
                    .padding(.top, 8)
                }
                ForEach(MobileTasks.groups(tasks), id: \.title) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        SectionLabel(title: group.title, count: group.tasks.count)
                        ForEach(group.tasks) { task in
                            Button { path.append(.task(task.id)) } label: { TaskCard(task: task) }
                                .buttonStyle(.plain)
                        }
                    }
                }
                if tasks.contains(where: { !$0.state.isActive }), let profile = UUID(uuidString: profileFilter) {
                    Button(confirmClear ? "Tap Again to Clear" : "Clear Finished Tasks") {
                        if confirmClear {
                            Task { try? await client.perform(.taskClearFinished(profileID: profile)) }
                            confirmClear = false
                        } else {
                            confirmClear = true
                        }
                    }
                    .buttonStyle(TileButtonStyle(compact: true))
                    .disabled(client.status != .connected)
                }
            }
            .readableWidth()
            .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 32)
        }
        .background(Theme.bg.ignoresSafeArea())
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 10) {
                CircleButton(symbol: "chevron.left", label: "Back") { dismiss() }
                Text("Tasks").font(.system(size: 28, weight: .bold)).foregroundStyle(Theme.fg)
                Spacer()
                CircleButton(symbol: "plus", label: "New Task") { path.append(.newTask) }
                    .disabled(client.status != .connected || client.snapshot?.tasks == nil)
            }
            .readableWidth()
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 10)
            .background(Theme.bg)
        }
    }
}

/// Filtering and grouping shared by the agents screen and the task list.
enum MobileTasks {
    static func visible(_ snapshot: RemoteSnapshot?, _ profileFilter: String) -> [RemoteTask] {
        let filter = UUID(uuidString: profileFilter)
        return (snapshot?.tasks ?? []).filter { filter == nil || $0.profileID == filter }
    }

    struct Group { let title: String; let tasks: [RemoteTask] }

    static func groups(_ tasks: [RemoteTask]) -> [Group] {
        [
            Group(title: "Needs You", tasks: tasks.filter { $0.state == .needs_you }),
            Group(title: "Working", tasks: tasks.filter { $0.state == .working || $0.state == .queued }),
            Group(title: "Finished", tasks: tasks.filter { !$0.state.isActive }),
        ].filter { !$0.tasks.isEmpty }
    }

    static func icon(_ source: String) -> String {
        switch source {
        case "phone": "iphone"
        case "duet": "sparkles"
        case "schedule": "clock.arrow.circlepath"
        case "session": "terminal"
        default: "desktopcomputer"
        }
    }

    static func sourceTitle(_ task: RemoteTask) -> String {
        switch task.source {
        case "phone": "iPhone"
        case "duet": "Claude Duet"
        case "schedule": task.schedule.map { "Schedule: \($0)" } ?? "Schedule"
        case "session": "Claude Code"
        default: "Mac"
        }
    }
}

/// The state marker of a task.
struct TaskStateBadge: View {
    let state: RemoteTask.State

    var body: some View {
        HStack(spacing: 5) {
            switch state {
            case .queued, .working: ProgressView().controlSize(.mini).tint(Theme.working)
            case .needs_you: Circle().fill(Theme.attention).frame(width: 8, height: 8)
            case .done: Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.done)
            case .stopped: Image(systemName: "stop.fill").font(.system(size: 9)).foregroundStyle(Theme.faint)
            case .failed: Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(Theme.error)
            }
            Text(state.title).font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(state == .needs_you ? Theme.attention : state == .failed ? Theme.error : Theme.muted)
        }
    }
}

/// A task in a list: title, state, project and when.
struct TaskCard: View {
    let task: RemoteTask

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: MobileTasks.icon(task.source))
                    .font(.system(size: 13)).foregroundStyle(Theme.muted)
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Theme.raise))
                VStack(alignment: .leading, spacing: 3) {
                    Text(task.title).font(.system(size: 15.5, weight: .medium)).foregroundStyle(Theme.fg)
                        .lineLimit(2).multilineTextAlignment(.leading)
                    Text([task.project, MobileTasks.sourceTitle(task), task.updatedAt.formatted(.relative(presentation: .numeric))]
                        .joined(separator: " · "))
                        .font(.system(size: 12.5)).foregroundStyle(Theme.muted).lineLimit(1)
                }
                Spacer(minLength: 6)
                TaskStateBadge(state: task.state)
            }
            if let summary = task.summary, task.state == .done {
                Text(MobileTasks.plain(summary))
                    .font(.system(size: 13)).foregroundStyle(Theme.muted).lineLimit(2)
                    .padding(.leading, 38)
            }
        }
        .card(padding: 12, highlight: task.state == .needs_you ? Theme.attention.opacity(0.5) : nil)
    }
}

extension MobileTasks {
    /// The summary without its `<duet-summary>` tags, for a one-line preview.
    static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "<duet-summary>", with: "").replacingOccurrences(of: "</duet-summary>", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Task

struct TaskDetailView: View {
    @Environment(RemoteClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    let taskID: String
    @Binding var path: [ChannelRoute]
    @State private var followUp = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        let task = client.snapshot?.tasks?.first { $0.id == taskID }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    CircleButton(symbol: "chevron.left", label: "Back") { dismiss() }
                    Spacer()
                    if let task, task.state.isActive {
                        Button("Stop") { act(.taskStop(taskID: task.id)) }
                            .buttonStyle(TileButtonStyle(kind: .destructive, compact: true))
                            .disabled(busy || client.status != .connected)
                    }
                }
                if let task {
                    content(task)
                } else {
                    Text("This task is gone from your Mac's list.")
                        .font(.system(size: 15)).foregroundStyle(Theme.muted).padding(.top, 30)
                }
            }
            .readableWidth()
            .padding(16)
        }
        .background(Theme.bg.ignoresSafeArea())
    }

    @ViewBuilder private func content(_ task: RemoteTask) -> some View {
        Text(task.title).font(.system(size: 22, weight: .bold)).foregroundStyle(Theme.fg)
            .fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 10) {
            TaskStateBadge(state: task.state)
            Text([task.project, MobileTasks.sourceTitle(task)].joined(separator: " · "))
                .font(.system(size: 13)).foregroundStyle(Theme.muted).lineLimit(1)
        }
        VStack(alignment: .leading, spacing: 6) {
            detailLine("Branch", task.branch ?? "Project folder")
            detailLine("Access", task.access?.title ?? "Workspace setting")
            detailLine("Started", task.startedAt.formatted(date: .abbreviated, time: .shortened))
        }
        .card(padding: 12)
        if let note = task.note, task.state == .failed || task.state == .stopped {
            Text(note).font(.system(size: 14)).foregroundStyle(task.state == .failed ? Theme.error : Theme.muted)
        }
        if let agentID = task.agentID {
            Button(task.state == .needs_you ? "Answer on the Agent" : "Open Agent") { path.append(.agent(agentID)) }
                .buttonStyle(TileButtonStyle(kind: task.state == .needs_you ? .attention : .secondary))
        }
        if let summary = task.summary {
            VStack(alignment: .leading, spacing: 8) {
                SectionLabel(title: "Summary")
                MarkdownText(text: MobileTasks.plain(summary)).card(padding: 12)
            }
        }
        if task.state == .done || task.state == .stopped {
            VStack(alignment: .leading, spacing: 8) {
                SectionLabel(title: "Follow-Up")
                TextField("What should it do next?", text: $followUp, axis: .vertical)
                    .lineLimit(2...8)
                    .font(.system(size: 15.5)).foregroundStyle(Theme.fg).tint(Theme.accent)
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Theme.raise))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line2))
                Button("Continue Task") {
                    act(.taskContinue(taskID: task.id, prompt: followUp)) { followUp = "" }
                }
                .buttonStyle(TileButtonStyle(kind: .primary))
                .disabled(busy || followUp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || client.status != .connected)
            }
        }
        if let error { Text(error).font(.system(size: 14)).foregroundStyle(Theme.error) }
    }

    private func detailLine(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(.system(size: 13.5)).foregroundStyle(Theme.muted)
            Spacer()
            Text(value).font(.system(size: 13.5, design: .monospaced)).foregroundStyle(Theme.fg).lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private func act(_ action: RemoteAction, then: @escaping () -> Void = {}) {
        busy = true
        error = nil
        Task {
            do {
                try await client.perform(action)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                then()
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}

// MARK: - New Task

struct NewTaskView: View {
    @Environment(RemoteClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @AppStorage("filter.profile") private var profileFilter = ""
    @Binding var path: [ChannelRoute]
    @State private var projectID: UUID?
    @State private var prompt = ""
    @State private var worktree = true
    @State private var access = TaskAccess.ask
    @State private var busy = false
    @State private var error: String?

    static let intro = "A task runs a prompt on your Mac in the background, by default in its own git worktree and branch. "
        + "Follow it here and continue it when it's done."

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 10) {
                    CircleButton(symbol: "chevron.left", label: "Back") { dismiss() }
                    Text("New Task").font(.system(size: 22, weight: .bold)).foregroundStyle(Theme.fg)
                    Spacer()
                }
                Text(Self.intro).font(.system(size: 14)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                ProjectPicker(profileFilter: profileFilter, selection: $projectID)
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(title: "Prompt")
                    TextField("What should Claude do?", text: $prompt, axis: .vertical)
                        .lineLimit(4...12)
                        .font(.system(size: 15.5)).foregroundStyle(Theme.fg).tint(Theme.accent)
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.raise))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line2))
                }
                TaskOptionsCard(worktree: $worktree, access: $access)
                if let error { Text(error).font(.system(size: 14)).foregroundStyle(Theme.error) }
                Button("Start Task", action: start)
                    .buttonStyle(TileButtonStyle(kind: .primary))
                    .disabled(busy || projectID == nil || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || client.status != .connected)
            }
            .readableWidth()
            .padding(20)
        }
        .background(Theme.bg.ignoresSafeArea())
    }

    private func start() {
        guard let projectID else { return }
        busy = true
        error = nil
        Task {
            do {
                let before = Set((client.snapshot?.tasks ?? []).map(\.id))
                try await client.perform(.taskStart(projectID: projectID, prompt: prompt, worktree: worktree,
                                                    access: access, model: nil))
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                // The Mac doesn't answer with the id: wait for the next snapshot to carry the task.
                var created: String?
                for _ in 0..<20 where created == nil {
                    created = client.snapshot?.tasks?.first { !before.contains($0.id) }?.id
                    if created == nil { try? await Task.sleep(for: .milliseconds(150)) }
                }
                if !path.isEmpty { path.removeLast() }
                if let created { path.append(.task(created)) }
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}

/// Picks one project, from the profile picked on the agents screen (or every profile, by section).
struct ProjectPicker: View {
    @Environment(RemoteClient.self) private var client
    let profileFilter: String
    @Binding var selection: UUID?

    var body: some View {
        let snapshot = client.snapshot
        let filter = UUID(uuidString: profileFilter)
        let profiles = (snapshot?.profiles ?? []).filter { filter == nil || $0.id == filter }
        ForEach(profiles) { profile in
            let projects = (snapshot?.projects ?? []).filter { $0.profileID == profile.id }
            if !projects.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(title: profiles.count > 1 ? "Project in \(profile.name)" : "Project")
                    VStack(spacing: 0) {
                        ForEach(projects) { p in
                            Button { selection = p.id } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: selection == p.id ? "largecircle.fill.circle" : "circle")
                                        .font(.system(size: 19)).foregroundStyle(selection == p.id ? Theme.accent : Theme.faint)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(p.name).font(.system(size: 15.5, weight: .medium)).foregroundStyle(Theme.fg)
                                        if let branch = p.branch {
                                            Text(branch).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                                        }
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 14).frame(minHeight: 50)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .overlay(alignment: .bottom) {
                                if p.id != projects.last?.id { Theme.line.frame(height: 1).padding(.leading, 45) }
                            }
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: 14).fill(Theme.pane))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.line))
                }
            }
        }
    }
}

/// Worktree and access, shared by New Task and the schedule editor.
struct TaskOptionsCard: View {
    @Binding var worktree: Bool
    @Binding var access: TaskAccess

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle(isOn: $worktree) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Own Worktree").font(.system(size: 15.5, weight: .medium)).foregroundStyle(Theme.fg)
                    Text("Work on a new branch in its own folder.").font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                }
            }
            .tint(Theme.accent)
            Theme.line.frame(height: 1)
            VStack(alignment: .leading, spacing: 8) {
                Text("Access").font(.system(size: 15.5, weight: .medium)).foregroundStyle(Theme.fg)
                HStack(spacing: 6) {
                    ForEach(TaskAccess.allCases, id: \.self) { level in
                        Button { access = level } label: {
                            Text(level.title)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(access == level ? Theme.accentInk : Theme.fg)
                                .lineLimit(1).minimumScaleFactor(0.8)
                                .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 34)
                                .background(Capsule().fill(access == level ? Theme.accent : Theme.raise))
                        }
                        .buttonStyle(.plain)
                    }
                }
                Text(Self.detail(access)).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .card()
    }

    static func detail(_ access: TaskAccess) -> String {
        switch access {
        case .ask: "Edits and commands wait for your approval, here or on the Mac."
        case .auto: "Claude decides what's safe to run and asks about the rest."
        case .full: "No permission prompts: it can run anything, including git push and deploys."
        }
    }
}
