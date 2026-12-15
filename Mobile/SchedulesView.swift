import SwiftUI

// Schedules Agent Tiles runs on the Mac (`Shared/ScheduleModel.swift`): list and editor on the phone.

struct SchedulesListView: View {
    @Environment(RemoteClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @AppStorage("filter.profile") private var profileFilter = ""
    @Binding var path: [ChannelRoute]

    var body: some View {
        let schedules = MobileSchedules.visible(client.snapshot, profileFilter)
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if client.snapshot != nil, client.snapshot?.schedules == nil {
                    Text("Update Agent Tiles on your Mac to use schedules.")
                        .font(.system(size: 15)).foregroundStyle(Theme.muted).padding(.top, 30)
                } else if schedules.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Run Prompts on a Schedule")
                            .font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.fg)
                        Text(ScheduleEditorView.intro)
                            .font(.system(size: 14)).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("New Schedule") { path.append(.newSchedule) }
                            .buttonStyle(TileButtonStyle(kind: .primary, compact: true))
                            .disabled(client.status != .connected)
                    }
                    .card()
                    .padding(.top, 8)
                }
                ForEach(schedules) { spec in
                    Button { path.append(.schedule(spec.id)) } label: { ScheduleCard(spec: spec) }
                        .buttonStyle(.plain)
                }
            }
            .readableWidth()
            .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 32)
        }
        .background(Theme.bg.ignoresSafeArea())
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 10) {
                CircleButton(symbol: "chevron.left", label: "Back") { dismiss() }
                Text("Schedules").font(.system(size: 28, weight: .bold)).foregroundStyle(Theme.fg)
                Spacer()
                CircleButton(symbol: "plus", label: "New Schedule") { path.append(.newSchedule) }
                    .disabled(client.status != .connected || client.snapshot?.schedules == nil)
            }
            .readableWidth()
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 10)
            .background(Theme.bg)
        }
    }
}

enum MobileSchedules {
    static func visible(_ snapshot: RemoteSnapshot?, _ profileFilter: String) -> [ScheduleSpec] {
        let filter = UUID(uuidString: profileFilter)
        return (snapshot?.schedules ?? []).filter { filter == nil || $0.profileID == filter }
            .sorted { ($0.nextRun() ?? .distantFuture, $0.name) < ($1.nextRun() ?? .distantFuture, $1.name) }
    }

    static func subline(_ spec: ScheduleSpec) -> String {
        if !spec.enabled { return spec.cadence.describe() + " · Paused" }
        guard let next = spec.nextRun() else { return spec.cadence.describe() + " · No more runs" }
        return spec.cadence.describe() + " · Next " + next.formatted(.relative(presentation: .named))
    }
}

struct ScheduleCard: View {
    @Environment(RemoteClient.self) private var client
    let spec: ScheduleSpec

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: spec.enabled ? "clock" : "pause.circle")
                .font(.system(size: 13)).foregroundStyle(Theme.muted)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 7).fill(Theme.raise))
            VStack(alignment: .leading, spacing: 3) {
                Text(spec.name).font(.system(size: 15.5, weight: .medium)).foregroundStyle(Theme.fg).lineLimit(1)
                Text(MobileSchedules.subline(spec)).font(.system(size: 12.5)).foregroundStyle(Theme.muted).lineLimit(1)
                if let project = client.snapshot?.projects.first(where: { $0.id == spec.projectID }) {
                    Text(project.name).font(.system(size: 12.5)).foregroundStyle(Theme.faint).lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            if spec.lastRunFailed {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.error)
            }
        }
        .opacity(spec.enabled ? 1 : 0.7)
        .card(padding: 12)
    }
}

// MARK: - Editor

struct ScheduleEditorView: View {
    @Environment(RemoteClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @AppStorage("filter.profile") private var profileFilter = ""
    let scheduleID: UUID?
    @Binding var path: [ChannelRoute]
    @State private var spec: ScheduleSpec?
    @State private var projectID: UUID?
    @State private var busy = false
    @State private var error: String?
    @State private var confirmDelete = false

    static let intro = "Your Mac starts the prompt as a task in the project at each run, while it's awake and Agent "
        + "Tiles is open. A run missed by less than 6 hours starts when the Mac wakes."

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 10) {
                    CircleButton(symbol: "chevron.left", label: "Back") { dismiss() }
                    Text(scheduleID == nil ? "New Schedule" : "Edit Schedule")
                        .font(.system(size: 22, weight: .bold)).foregroundStyle(Theme.fg)
                    Spacer()
                }
                if scheduleID == nil {
                    Text(Self.intro).font(.system(size: 14)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if spec != nil { form }
            }
            .readableWidth()
            .padding(20)
        }
        .background(Theme.bg.ignoresSafeArea())
        .onAppear(perform: load)
    }

    @ViewBuilder private var form: some View {
        let binding = Binding(get: { spec! }, set: { spec = $0 })
        field("Name", placeholder: "e.g. Morning triage", text: binding.name)
        if scheduleID == nil {
            ProjectPicker(profileFilter: profileFilter, selection: $projectID)
        }
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(title: "Prompt")
            TextField("What should Claude do on each run?", text: binding.prompt, axis: .vertical)
                .lineLimit(4...12)
                .font(.system(size: 15.5)).foregroundStyle(Theme.fg).tint(Theme.accent)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.raise))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line2))
        }
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(title: "Repeat")
            MobileCadenceEditor(cadence: binding.cadence).card()
        }
        Toggle(isOn: binding.enabled) {
            Text("Enabled").font(.system(size: 15.5, weight: .medium)).foregroundStyle(Theme.fg)
        }
        .tint(Theme.accent)
        .card()
        TaskOptionsCard(worktree: binding.worktree, access: binding.access)
        if let s = scheduleID.flatMap({ id in client.snapshot?.schedules?.first { $0.id == id } }), let last = s.lastRunAt {
            Text("Last run " + last.formatted(date: .abbreviated, time: .shortened) + ": " + (s.lastResult ?? ""))
                .font(.system(size: 13)).foregroundStyle(s.lastRunFailed ? Theme.error : Theme.muted)
        }
        if let error { Text(error).font(.system(size: 14)).foregroundStyle(Theme.error) }
        Button(scheduleID == nil ? "Create Schedule" : "Save Changes", action: save)
            .buttonStyle(TileButtonStyle(kind: .primary))
            .disabled(busy || client.status != .connected || (scheduleID == nil && projectID == nil))
        if let scheduleID {
            Button("Run Now") { act(.scheduleRunNow(scheduleID: scheduleID)) }
                .buttonStyle(TileButtonStyle())
                .disabled(busy || client.status != .connected)
            Button(confirmDelete ? "Tap Again to Delete" : "Delete Schedule") {
                if confirmDelete { act(.scheduleDelete(scheduleID: scheduleID)) { dismiss() } } else { confirmDelete = true }
            }
            .buttonStyle(TileButtonStyle(kind: .destructive))
            .disabled(busy || client.status != .connected)
        }
    }

    private func field(_ label: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(title: label)
            TextField(placeholder, text: text)
                .font(.system(size: 15.5)).foregroundStyle(Theme.fg).tint(Theme.accent)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.raise))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line2))
        }
    }

    private func load() {
        if let scheduleID, let existing = client.snapshot?.schedules?.first(where: { $0.id == scheduleID }) {
            spec = existing
            projectID = existing.projectID
            return
        }
        let profile = UUID(uuidString: profileFilter) ?? client.snapshot?.profiles.first?.id ?? UUID()
        spec = ScheduleSpec(profileID: profile, projectID: UUID(), name: "", prompt: "", cadence: .weekdays(at: 9 * 60))
    }

    private func save() {
        guard var spec else { return }
        if let projectID, let project = client.snapshot?.projects.first(where: { $0.id == projectID }) {
            spec.projectID = projectID
            spec.profileID = project.profileID
        }
        act(.scheduleSave(spec)) { dismiss() }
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

/// Cadence kind, then its time, days, interval or date.
struct MobileCadenceEditor: View {
    @Binding var cadence: Cadence

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Repeat", selection: Binding(get: { cadence.kind }, set: change)) {
                ForEach(Cadence.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            .tint(Theme.accent)
            switch cadence.kind {
            case .once:
                DatePicker("When", selection: Binding(get: { cadence.date ?? .now.addingTimeInterval(3600) },
                                                      set: { cadence.date = $0 }), in: Date.now...)
                    .tint(Theme.accent)
            case .hourly:
                Stepper("Every \(cadence.hours ?? 1) hour\((cadence.hours ?? 1) == 1 ? "" : "s")",
                        value: Binding(get: { cadence.hours ?? 1 }, set: { cadence.hours = $0 }), in: 1...24)
            case .daily, .weekdays, .weekly:
                if cadence.kind == .weekly { days }
                DatePicker("Time", selection: timeBinding, displayedComponents: .hourAndMinute).tint(Theme.accent)
            }
            Text(cadence.describe()).font(.system(size: 13, design: .monospaced)).foregroundStyle(Theme.muted)
        }
        .foregroundStyle(Theme.fg)
    }

    private var days: some View {
        let symbols = Calendar.current.veryShortWeekdaySymbols
        return HStack(spacing: 6) {
            ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { day in
                let on = cadence.weekdays?.contains(day) ?? false
                Button {
                    var set = Set(cadence.weekdays ?? [])
                    if on { set.remove(day) } else { set.insert(day) }
                    cadence.weekdays = set.sorted()
                } label: {
                    Text(symbols[day - 1])
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(on ? Theme.accentInk : Theme.fg)
                        .frame(width: 36, height: 36)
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

    private func change(_ kind: Cadence.Kind) {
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
