import Foundation

/// Source of the user's scheduled Claude tasks listed in the sidebar.
///
/// TODO(schedules): scheduled tasks come from the user's Claude account; no documented local API is known.
/// Until one exists, `store.schedules` stays empty. Never fabricate items here.
protocol ScheduleProvider {
    func loadSchedules() async -> [ScheduleItem]
}

struct NotConnectedScheduleProvider: ScheduleProvider {
    func loadSchedules() async -> [ScheduleItem] { [] }
}
