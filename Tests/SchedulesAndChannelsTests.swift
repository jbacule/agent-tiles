import Foundation
import Testing
@testable import Agent_Tiles_Dev

/// A fixed calendar so the tests don't depend on the Mac's time zone.
private func calendar(_ zone: String = "America/New_York") -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: zone)!
    return c
}

private func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0, _ cal: Calendar = calendar()) -> Date {
    cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
}

struct CadenceTests {
    let cal = calendar()

    @Test func dailyRunsAtTheTimeTodayOrTomorrow() {
        let c = Cadence.daily(at: 9 * 60 + 30)
        #expect(c.nextRun(after: date(2026, 12, 15, 8), calendar: cal) == date(2026, 12, 15, 9, 30))
        #expect(c.nextRun(after: date(2026, 12, 15, 9, 30), calendar: cal) == date(2026, 12, 16, 9, 30))
        #expect(c.nextRun(after: date(2026, 12, 15, 22), calendar: cal) == date(2026, 12, 16, 9, 30))
    }

    @Test func weekdaysSkipTheWeekend() {
        let c = Cadence.weekdays(at: 9 * 60)
        // Friday Dec 18, 2026 after 9:00 → Monday Dec 21.
        #expect(c.nextRun(after: date(2026, 12, 18, 10), calendar: cal) == date(2026, 12, 21, 9))
        // Saturday → Monday.
        #expect(c.nextRun(after: date(2026, 12, 19, 7), calendar: cal) == date(2026, 12, 21, 9))
    }

    @Test func weeklyRunsOnTheChosenDays() {
        // Tuesdays (3) and Thursdays (5) at 14:00.
        let c = Cadence.weekly([3, 5], at: 14 * 60)
        #expect(c.nextRun(after: date(2026, 12, 15, 13), calendar: cal) == date(2026, 12, 15, 14))   // Tuesday
        #expect(c.nextRun(after: date(2026, 12, 15, 15), calendar: cal) == date(2026, 12, 17, 14))   // → Thursday
        #expect(c.nextRun(after: date(2026, 12, 17, 15), calendar: cal) == date(2026, 12, 22, 14))   // → next Tuesday
    }

    @Test func hourlyCountsFromItsStart() {
        let start = date(2026, 12, 15, 8)
        let c = Cadence.every(hours: 3, from: start)
        #expect(c.nextRun(after: date(2026, 12, 15, 7), calendar: cal) == start)
        #expect(c.nextRun(after: start, calendar: cal) == date(2026, 12, 15, 11))
        #expect(c.nextRun(after: date(2026, 12, 15, 12, 5), calendar: cal) == date(2026, 12, 15, 14))
    }

    @Test func onceRunsOnlyOnce() {
        let at = date(2026, 12, 20, 10)
        let c = Cadence.once(at)
        #expect(c.nextRun(after: date(2026, 12, 15), calendar: cal) == at)
        #expect(c.nextRun(after: at, calendar: cal) == nil)
    }

    @Test func dailyKeepsItsLocalTimeAcrossDaylightSaving() {
        // US clocks spring forward on Mar 8, 2026.
        let c = Cadence.daily(at: 9 * 60)
        #expect(c.nextRun(after: date(2026, 3, 7, 10), calendar: cal) == date(2026, 3, 8, 9))
        #expect(cal.component(.hour, from: c.nextRun(after: date(2026, 3, 8, 10), calendar: cal)!) == 9)
    }

    @Test func describesCadences() {
        #expect(Cadence.weekdays(at: 9 * 60).describe(calendar: cal) == "Weekdays at 09:00")
        #expect(Cadence.daily(at: 17 * 60 + 5).describe(calendar: cal) == "Daily at 17:05")
        #expect(Cadence.every(hours: 1).describe(calendar: cal) == "Every hour")
        #expect(Cadence.every(hours: 4).describe(calendar: cal) == "Every 4 hours")
        var c = cal
        c.locale = Locale(identifier: "en_US")
        #expect(Cadence.weekly([5, 2], at: 8 * 60).describe(calendar: c) == "Mon, Thu at 08:00")
    }
}

struct ScheduleDecisionTests {
    let cal = calendar()

    private func spec(_ cadence: Cadence, checked: Date, enabled: Bool = true) -> ScheduleSpec {
        var s = ScheduleSpec(profileID: UUID(), projectID: UUID(), name: "Triage", prompt: "Triage issues", cadence: cadence)
        s.createdAt = checked.addingTimeInterval(-86_400)
        s.checkedAt = checked
        s.enabled = enabled
        return s
    }

    @Test func waitsUntilDue() {
        let s = spec(.daily(at: 9 * 60), checked: date(2026, 12, 15, 8, 59))
        #expect(s.decide(now: date(2026, 12, 15, 8, 59).addingTimeInterval(30), calendar: cal) == .wait)
        #expect(s.decide(now: date(2026, 12, 15, 9), calendar: cal) == .run(due: date(2026, 12, 15, 9)))
    }

    @Test func catchesUpOnceAfterSleepingAShortWhile() {
        // Asleep from 8:00 to 11:00: the 9:00 run starts late, once.
        let s = spec(.every(hours: 1, from: date(2026, 12, 15)), checked: date(2026, 12, 15, 8, 0))
        #expect(s.decide(now: date(2026, 12, 15, 11, 10), calendar: cal) == .run(due: date(2026, 12, 15, 11)))
    }

    @Test func skipsRunsMissedLongAgo() {
        // Closed over the weekend: Friday's check, Monday 10:00 now. The latest missed run (Monday 9:00) is
        // within the window, so it runs; a gap longer than the window with no later run is skipped.
        let weekday = spec(.weekdays(at: 9 * 60), checked: date(2026, 12, 18, 18))
        #expect(weekday.decide(now: date(2026, 12, 21, 10), calendar: cal) == .run(due: date(2026, 12, 21, 9)))
        let once = spec(.once(date(2026, 12, 15, 9)), checked: date(2026, 12, 15, 8))
        #expect(once.decide(now: date(2026, 12, 15, 20), calendar: cal) == .skip(due: date(2026, 12, 15, 9)))
    }

    @Test func pausedSchedulesNeverRun() {
        let s = spec(.daily(at: 9 * 60), checked: date(2026, 12, 15, 8), enabled: false)
        #expect(s.decide(now: date(2026, 12, 15, 10), calendar: cal) == .wait)
        #expect(s.nextRun(now: date(2026, 12, 15, 10), calendar: cal) == nil)
    }

    @Test func schedulesRoundTripAndAccessMaps() throws {
        let s = spec(.weekly([2, 4], at: 600), checked: date(2026, 12, 15))
        let data = try RemoteCoding.encoder.encode(s)
        #expect(try RemoteCoding.decoder.decode(ScheduleSpec.self, from: data) == s)
        #expect(DuetAccess.Access(TaskAccess.full) == .full)
        #expect(DuetAccess.Access.auto.shared == .auto)
        #expect(TaskAccess.allCases.map(\.title) == DuetAccess.Access.allCases.map(\.title))
    }
}

struct ChannelScopeTests {
    @Test func oldChannelsTakeTheirFirstProjectsProfile() {
        let personal = UUID(), gusi = UUID()
        let a = UUID(), b = UUID(), c = UUID()
        let profiles = [a: personal, b: gusi, c: personal]
        var channel = Channel(name: "mixed", projectIDs: [a, b, c])
        channel.sessions = [b.uuidString: "session-b", a.uuidString: "session-a"]
        let out = ChannelHub.scopedToProfiles([channel]) { profiles[$0] }
        #expect(out.count == 1)
        #expect(out[0].profileID == personal)
        #expect(out[0].projectIDs == [a, c])
        #expect(out[0].sessions == [a.uuidString: "session-a"])
        #expect(out[0].messages.last?.kind == .note)
    }

    @Test func unknownProjectsAreKeptAndNothingIsDeleted() {
        let unknown = UUID()
        let channel = Channel(name: "later", projectIDs: [unknown])
        let out = ChannelHub.scopedToProfiles([channel]) { _ in nil }
        #expect(out == [channel])
    }

    @Test func scopedChannelsAreLeftAlone() {
        let profile = UUID(), p = UUID()
        let channel = Channel(name: "web", profileID: profile, projectIDs: [p])
        #expect(ChannelHub.scopedToProfiles([channel]) { _ in profile } == [channel])
    }
}

struct RemoteProtocolAdditionsTests {
    @Test func olderSnapshotsStillDecode() throws {
        let json = #"{"macName":"Mac","profiles":[],"projects":[],"agents":[],"channels":[]}"#
        let snapshot = try RemoteCoding.decoder.decode(RemoteSnapshot.self, from: Data(json.utf8))
        #expect(snapshot.tasks == nil && snapshot.schedules == nil && snapshot.channelGroups == nil)
    }

    @Test func newSnapshotFieldsRoundTrip() throws {
        let profile = UUID(), project = UUID()
        let task = RemoteTask(id: "t_1", profileID: profile, projectID: project, project: "web", title: "Fix login",
                              state: .needs_you, source: "phone", schedule: nil, branch: "task/fix-login", access: .auto,
                              startedAt: Date(timeIntervalSince1970: 1_000), updatedAt: Date(timeIntervalSince1970: 2_000),
                              note: nil, agentID: UUID(), summary: "Done")
        let group = RemoteChannelGroup(id: UUID(), profileID: profile, name: "Clients")
        var spec = ScheduleSpec(profileID: profile, projectID: project, name: "Nightly", prompt: "Run tests",
                                cadence: .daily(at: 1_380))
        spec.createdAt = Date(timeIntervalSince1970: 5_000)
        let snapshot = RemoteSnapshot(macName: "Mac", profiles: [], projects: [], agents: [], channels: [],
                                      channelGroups: [group], tasks: [task], schedules: [spec])
        let decoded = try RemoteCoding.decoder.decode(RemoteSnapshot.self, from: RemoteCoding.encoder.encode(snapshot))
        #expect(decoded == snapshot)
    }

    @Test func newActionsRoundTrip() throws {
        let actions: [RemoteAction] = [
            .taskStart(projectID: UUID(), prompt: "Go", worktree: true, access: .full, model: "opus"),
            .scheduleSave(ScheduleSpec(profileID: UUID(), projectID: UUID(), name: "n", prompt: "p", cadence: .every(hours: 2))),
            .channelSetGroup(channelID: UUID(), groupID: nil),
        ]
        for action in actions {
            let data = try RemoteCoding.encoder.encode(action)
            let back = try RemoteCoding.decoder.decode(RemoteAction.self, from: data)
            #expect(try RemoteCoding.encoder.encode(back) == data)
        }
    }
}
