import Foundation

/// Source of the 5-hour / weekly usage shown in the status bar.
///
/// TODO(usage): connect a real source. Claude Code shows plan usage with `/usage`, but there is no documented,
/// local, read-only API for it. Until one exists, `store.usage` stays nil and the status bar shows "Usage —".
/// Never fabricate numbers here.
protocol UsageProvider {
    func loadUsage() async -> UsageSnapshot?
}

struct NotConnectedUsageProvider: UsageProvider {
    func loadUsage() async -> UsageSnapshot? { nil }
}
