import Foundation

/// Source of the scheduled Claude tasks listed in the sidebar.
protocol ScheduleProvider {
    func loadSchedules() async -> [ScheduleItem]
}

/// Scheduled tasks created in the Claude desktop app's Code tab. It keeps them in
/// `~/Library/Application Support/Claude/claude-code-sessions/<account>/<org>/scheduled-tasks.json`;
/// each task's prompt is the body of its `SKILL.md`. Read-only.
struct DesktopScheduleProvider: ScheduleProvider {
    static var root: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
    }

    func loadSchedules() async -> [ScheduleItem] {
        await Task.detached(priority: .utility) { Self.read() }.value
    }

    static func read() -> [ScheduleItem] {
        let fm = FileManager.default
        var items: [ScheduleItem] = []
        let accounts = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
        for account in accounts {
            let orgs = (try? fm.contentsOfDirectory(atPath: root.appendingPathComponent(account).path)) ?? []
            for org in orgs {
                let file = root.appendingPathComponent(account).appendingPathComponent(org)
                    .appendingPathComponent("scheduled-tasks.json")
                guard let data = try? Data(contentsOf: file),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let tasks = json["scheduledTasks"] as? [[String: Any]] else { continue }
                items += tasks.compactMap(item)
            }
        }
        var seen = Set<String>()
        return items.filter { seen.insert($0.id).inserted }.sorted { $0.name < $1.name }
    }

    private static func item(_ t: [String: Any]) -> ScheduleItem? {
        guard let id = t["id"] as? String else { return nil }
        let cron = t["cronExpression"] as? String ?? ""
        let enabled = t["enabled"] as? Bool ?? true
        let parsed = Cron(cron)
        let prompt = (t["filePath"] as? String).flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }.map(stripFrontMatter)
        return ScheduleItem(id: id,
                            name: (t["displayName"] as? String) ?? id,
                            cadence: enabled ? (parsed?.summary ?? cron) : "Paused",
                            nextRun: enabled ? parsed?.next(after: .now) : nil,
                            lastRunFailed: false,
                            projectPath: t["cwd"] as? String,
                            prompt: prompt)
    }

    private static func stripFrontMatter(_ text: String) -> String {
        guard text.hasPrefix("---"), let end = text.range(of: "\n---", range: text.index(text.startIndex, offsetBy: 3)..<text.endIndex)
        else { return text }
        return String(text[end.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Minimal 5-field cron (minute hour day-of-month month day-of-week): numbers, `*`, lists, ranges, steps.
struct Cron {
    let minutes, hours, days, months, weekdays: Set<Int>
    let raw: [String]

    init?(_ expression: String) {
        let f = expression.split(separator: " ").map(String.init)
        guard f.count == 5,
              let mi = Cron.field(f[0], 0...59), let h = Cron.field(f[1], 0...23), let d = Cron.field(f[2], 1...31),
              let mo = Cron.field(f[3], 1...12), let w = Cron.field(f[4], 0...7) else { return nil }
        minutes = mi; hours = h; days = d; months = mo
        weekdays = Set(w.map { $0 == 7 ? 0 : $0 })
        raw = f
    }

    private static func field(_ s: String, _ range: ClosedRange<Int>) -> Set<Int>? {
        var out = Set<Int>()
        for part in s.split(separator: ",") {
            let pieces = part.split(separator: "/")
            let step = pieces.count == 2 ? Int(pieces[1]) ?? 0 : 1
            guard step > 0 else { return nil }
            let base = pieces[0]
            var lo = range.lowerBound, hi = range.upperBound
            if base != "*" {
                let bounds = base.split(separator: "-").compactMap { Int($0) }
                guard let first = bounds.first else { return nil }
                lo = first; hi = bounds.count == 2 ? bounds[1] : (pieces.count == 2 ? range.upperBound : first)
            }
            guard lo <= hi else { return nil }
            out.formUnion(stride(from: lo, through: hi, by: step))
        }
        return out.isEmpty ? nil : out
    }

    /// Short label like "Mon 09:00", "Daily 23:30", "Weekdays 08:00", "Hourly".
    var summary: String {
        let names = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        guard minutes.count == 1, hours.count == 1, raw[2] == "*", raw[3] == "*" else {
            if raw[1] == "*" && raw[2] == "*" && raw[3] == "*" && raw[4] == "*" && minutes.count == 1 { return "Hourly" }
            return raw.joined(separator: " ")
        }
        let time = String(format: "%02d:%02d", hours.first!, minutes.first!)
        if raw[4] == "*" { return "Daily \(time)" }
        if weekdays == [1, 2, 3, 4, 5] { return "Weekdays \(time)" }
        return weekdays.sorted().map { names[$0] }.joined(separator: ", ") + " \(time)"
    }

    /// Next matching minute after `date` (searches up to ~1 year).
    func next(after date: Date) -> Date? {
        let cal = Calendar.current
        guard var t = cal.date(bySetting: .second, value: 0, of: date.addingTimeInterval(60)) else { return nil }
        let domRestricted = raw[2] != "*", dowRestricted = raw[4] != "*"
        for _ in 0..<(366 * 24 * 60) {
            let c = cal.dateComponents([.minute, .hour, .day, .month, .weekday], from: t)
            let dayOK: Bool = {
                let dom = days.contains(c.day!), dow = weekdays.contains(c.weekday! - 1)
                if domRestricted && dowRestricted { return dom || dow }
                return dom && dow
            }()
            if months.contains(c.month!) && dayOK {
                if hours.contains(c.hour!) && minutes.contains(c.minute!) { return t }
                t = t.addingTimeInterval(60)
            } else {
                // Skip to the next day.
                t = cal.startOfDay(for: t.addingTimeInterval(86_400))
            }
        }
        return nil
    }
}
