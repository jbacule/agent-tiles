import Foundation

// Schedules Agent Tiles runs itself: a prompt started as a task in a project on a cadence, per profile. The Mac keeps
// them in `<support>/schedules.json` (`Scheduler`); the phone sees and edits them through `RemoteSnapshot.schedules`.
// Shared so both apps compute the same next run and describe cadences the same way.

/// A schedule's access level, mirroring `DuetAccess.Access` on the Mac (the phone doesn't have that type).
enum TaskAccess: String, Codable, CaseIterable, Sendable {
    case ask, auto, full

    var title: String {
        switch self {
        case .ask: "Ask for Approval"
        case .auto: "Auto"
        case .full: "Full Access"
        }
    }
}

struct Cadence: Codable, Equatable, Hashable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case once, hourly, daily, weekdays, weekly

        var title: String {
            switch self {
            case .once: "Once"
            case .hourly: "Every Few Hours"
            case .daily: "Daily"
            case .weekdays: "Weekdays"
            case .weekly: "Weekly"
            }
        }
    }

    var kind: Kind
    /// For `.once`: when.
    var date: Date?
    /// For `.hourly`: every this many hours (1–24), counted from `date` (or midnight).
    var hours: Int?
    /// For daily, weekdays and weekly: the time of day, in minutes after midnight (local time).
    var minute: Int?
    /// For `.weekly`: Calendar weekdays, 1 = Sunday … 7 = Saturday.
    var weekdays: [Int]?

    static func daily(at minute: Int) -> Cadence { Cadence(kind: .daily, minute: minute) }
    static func weekdays(at minute: Int) -> Cadence { Cadence(kind: .weekdays, minute: minute) }
    static func weekly(_ days: [Int], at minute: Int) -> Cadence { Cadence(kind: .weekly, minute: minute, weekdays: days) }
    static func every(hours: Int, from start: Date? = nil) -> Cadence { Cadence(kind: .hourly, date: start, hours: hours) }
    static func once(_ date: Date) -> Cadence { Cadence(kind: .once, date: date) }

    /// The first run strictly after `date`, or nil (a one-time schedule whose time has passed).
    func nextRun(after date: Date, calendar: Calendar = .current) -> Date? {
        switch kind {
        case .once:
            guard let at = self.date, at > date else { return nil }
            return at
        case .hourly:
            let step = TimeInterval(max(1, min(24, hours ?? 1)) * 3600)
            let anchor = self.date ?? calendar.startOfDay(for: date)
            if anchor > date { return anchor }
            let passed = (date.timeIntervalSince(anchor) / step).rounded(.down) + 1
            return anchor.addingTimeInterval(passed * step)
        case .daily, .weekdays, .weekly:
            let minute = max(0, min(24 * 60 - 1, self.minute ?? 9 * 60))
            let allowed: Set<Int> = switch kind {
            case .weekdays: [2, 3, 4, 5, 6]
            case .weekly: Set(weekdays ?? []).isEmpty ? [calendar.component(.weekday, from: date)] : Set(weekdays ?? [])
            default: Set(1...7)
            }
            // Walk forward day by day (at most 8 days) to the next allowed day whose time is still ahead.
            var day = calendar.startOfDay(for: date)
            for _ in 0..<9 {
                if allowed.contains(calendar.component(.weekday, from: day)),
                   let at = calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: day),
                   at > date {
                    return at
                }
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { return nil }
                day = next
            }
            return nil
        }
    }

    /// "Weekdays at 09:00", "Every 3 hours", "Once on Dec 16, 14:30".
    func describe(calendar: Calendar = .current) -> String {
        let time: String = {
            let m = minute ?? 9 * 60
            return String(format: "%02d:%02d", m / 60, m % 60)
        }()
        switch kind {
        case .once:
            guard let date else { return "Once" }
            let f = DateFormatter()
            f.calendar = calendar
            f.setLocalizedDateFormatFromTemplate("MMMd HH:mm")
            return "Once on " + f.string(from: date)
        case .hourly:
            let h = max(1, hours ?? 1)
            return h == 1 ? "Every hour" : "Every \(h) hours"
        case .daily: return "Daily at \(time)"
        case .weekdays: return "Weekdays at \(time)"
        case .weekly:
            let symbols = calendar.shortWeekdaySymbols
            let days = (weekdays ?? []).sorted { Self.mondayFirst($0) < Self.mondayFirst($1) }
                .compactMap { (1...7).contains($0) ? symbols[$0 - 1] : nil }
            return (days.isEmpty ? "Weekly" : days.joined(separator: ", ")) + " at \(time)"
        }
    }

    /// Sort key putting Monday first.
    static func mondayFirst(_ weekday: Int) -> Int { (weekday + 5) % 7 }
}

/// A schedule as both apps see it.
struct ScheduleSpec: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var profileID: UUID
    var projectID: UUID
    var name: String
    var prompt: String
    var cadence: Cadence
    var enabled = true
    var access: TaskAccess = .auto
    var worktree = true
    var model: String?
    var effort: String?
    var createdAt = Date.now

    // Run history, kept by the Mac.
    var lastRunAt: Date?
    var lastTaskID: String?
    /// "Started", "Failed: …", "Skipped: …".
    var lastResult: String?
    /// When the Mac last looked, so a run missed while it was asleep or closed is noticed once.
    var checkedAt: Date?

    var lastRunFailed: Bool { lastResult?.hasPrefix("Failed") == true }

    /// The next run after now, for display.
    func nextRun(now: Date = .now, calendar: Calendar = .current) -> Date? {
        guard enabled else { return nil }
        return cadence.nextRun(after: max(now, checkedAt ?? createdAt), calendar: calendar)
    }

    enum Decision: Equatable {
        /// Nothing due.
        case wait
        /// Start a run now (`due` is the time it was meant for).
        case run(due: Date)
        /// A run was missed by more than the catch-up window; skip to the next one.
        case skip(due: Date)
    }

    /// Runs missed by less than this start late (the Mac was asleep or Agent Tiles was closed); older ones are skipped.
    static let catchUp: TimeInterval = 6 * 3600

    /// What to do at `now`, given when the Mac last looked (`checkedAt`, else when the schedule was made).
    func decide(now: Date, calendar: Calendar = .current) -> Decision {
        guard enabled else { return .wait }
        let since = checkedAt ?? createdAt
        guard let due = cadence.nextRun(after: since, calendar: calendar), due <= now else { return .wait }
        // Only the latest missed run counts: one catch-up run, never a burst.
        var latest = due
        while let next = cadence.nextRun(after: latest, calendar: calendar), next <= now { latest = next }
        return now.timeIntervalSince(latest) <= Self.catchUp ? .run(due: latest) : .skip(due: latest)
    }
}
