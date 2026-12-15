import Foundation
import Observation

/// Schedules Agent Tiles runs itself (`ScheduleSpec`, `Shared/ScheduleModel.swift`): each due run starts a task
/// (`DuetTasks.start`, source `.schedule`) in the schedule's project. Runs happen while the Mac is awake and Agent
/// Tiles is open; a run missed by less than `ScheduleSpec.catchUp` starts late, an older one is skipped.
/// Saved in `<support>/schedules.json`.
@MainActor
@Observable
final class Scheduler {
    static let shared = Scheduler()

    private(set) var schedules: [ScheduleSpec] = []
    @ObservationIgnored private weak var store: AppStore?
    @ObservationIgnored private var timer: Timer?

    nonisolated static var url: URL { AppPaths.supportDirectory.appendingPathComponent("schedules.json") }

    static func install(on store: AppStore) {
        shared.store = store
        shared.load()
        // Every 30 seconds, and right away so a run missed while Agent Tiles was closed starts now.
        shared.timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            Task { @MainActor in Scheduler.shared.tick() }
        }
        Task { @MainActor in shared.tick() }
    }

    func schedules(in profileID: UUID) -> [ScheduleSpec] {
        schedules.filter { $0.profileID == profileID }
            .sorted { ($0.nextRun() ?? .distantFuture, $0.name) < ($1.nextRun() ?? .distantFuture, $1.name) }
    }

    func schedule(_ id: UUID) -> ScheduleSpec? { schedules.first { $0.id == id } }

    /// For `RemoteSnapshot`: without the check time, which changes every 30 seconds and would resend the snapshot.
    var remoteSchedules: [ScheduleSpec] {
        schedules.map { var s = $0; s.checkedAt = nil; return s }
    }

    // MARK: Editing

    /// Adds or replaces a schedule. Returns an error message, or nil when saved.
    @discardableResult
    func save(_ spec: ScheduleSpec) -> String? {
        var spec = spec
        spec.name = spec.name.trimmingCharacters(in: .whitespacesAndNewlines)
        spec.prompt = spec.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spec.prompt.isEmpty else { return "The prompt is empty." }
        guard let project = store?.project(spec.projectID) else { return "Pick a project." }
        guard project.profileID == spec.profileID else { return "That project is in another profile." }
        if spec.name.isEmpty { spec.name = String(spec.prompt.split(separator: "\n").first ?? "").prefix(60).description }
        if spec.cadence.kind == .weekly, spec.cadence.weekdays?.isEmpty ?? true { return "Pick at least one day." }
        if let effort = spec.effort, !DuetTasks.efforts.contains(effort) { return "Unknown effort level." }
        if let i = schedules.firstIndex(where: { $0.id == spec.id }) {
            let old = schedules[i]
            // Run history belongs to the Mac: an edit (from the phone too) never rewrites it.
            spec.createdAt = old.createdAt
            spec.checkedAt = old.checkedAt
            spec.lastRunAt = old.lastRunAt
            spec.lastTaskID = old.lastTaskID
            spec.lastResult = old.lastResult
            // A changed cadence counts from now, so editing doesn't fire a run that was due under the old one.
            if old.cadence != spec.cadence || (!old.enabled && spec.enabled) { spec.checkedAt = .now }
            schedules[i] = spec
        } else {
            spec.createdAt = .now
            spec.checkedAt = .now
            schedules.append(spec)
        }
        persist()
        return nil
    }

    func setEnabled(_ id: UUID, _ enabled: Bool) {
        guard var spec = schedule(id) else { return }
        spec.enabled = enabled
        save(spec)
    }

    func delete(_ id: UUID) {
        schedules.removeAll { $0.id == id }
        persist()
    }

    func duplicate(_ id: UUID) -> ScheduleSpec? {
        guard var copy = schedule(id) else { return nil }
        copy.id = UUID()
        copy.name += " Copy"
        copy.enabled = false
        copy.lastRunAt = nil
        copy.lastTaskID = nil
        copy.lastResult = nil
        return save(copy) == nil ? schedule(copy.id) : nil
    }

    /// Starts a run now, whatever the cadence. Returns an error message, or nil.
    @discardableResult
    func runNow(_ id: UUID) -> String? {
        guard let spec = schedule(id) else { return "No such schedule." }
        return run(spec, at: .now)
    }

    // MARK: Running

    func tick(now: Date = .now) {
        for spec in schedules {
            switch spec.decide(now: now) {
            case .wait:
                break
            case .run:
                run(spec, at: now)
            case .skip(let due):
                update(spec.id) {
                    $0.lastResult = "Skipped: missed the run at \(Self.shortTime(due)) while the Mac was off or asleep."
                }
            }
            update(spec.id) { $0.checkedAt = now }
        }
    }

    @discardableResult
    private func run(_ spec: ScheduleSpec, at now: Date) -> String? {
        guard let store, let project = store.project(spec.projectID), project.profileID == spec.profileID else {
            update(spec.id) { $0.lastRunAt = now; $0.lastResult = "Failed: the project was removed." }
            return "The project was removed."
        }
        let options = DuetTasks.StartOptions(worktree: spec.worktree, model: spec.model, effort: spec.effort,
                                             access: DuetAccess.Access(spec.access), scheduleID: spec.id)
        switch DuetTasks.shared.start(project: project, prompt: spec.prompt, options: options, source: .schedule) {
        case .success(let task):
            update(spec.id) { $0.lastRunAt = now; $0.lastTaskID = task.id; $0.lastResult = "Started" }
            return nil
        case .failure(let error):
            update(spec.id) { $0.lastRunAt = now; $0.lastResult = "Failed: " + error.message }
            return error.message
        }
    }

    private func update(_ id: UUID, _ change: (inout ScheduleSpec) -> Void) {
        guard let i = schedules.firstIndex(where: { $0.id == id }) else { return }
        var spec = schedules[i]
        change(&spec)
        guard spec != schedules[i] else { return }
        schedules[i] = spec
        persist()
    }

    private static func shortTime(_ date: Date) -> String {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMMd HH:mm")
        return f.string(from: date)
    }

    // MARK: Persistence

    private func persist() {
        guard !AppPaths.isRunningTests else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(schedules) { try? data.write(to: Self.url, options: .atomic) }
    }

    private func load() {
        guard !AppPaths.isRunningTests else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: Self.url),
              let list = try? decoder.decode([ScheduleSpec].self, from: data) else { return }
        schedules = list
    }
}

extension DuetAccess.Access {
    init(_ access: TaskAccess) {
        self = switch access {
        case .ask: .ask
        case .auto: .auto
        case .full: .full
        }
    }

    var shared: TaskAccess {
        switch self {
        case .ask: .ask
        case .auto: .auto
        case .full: .full
        }
    }
}
