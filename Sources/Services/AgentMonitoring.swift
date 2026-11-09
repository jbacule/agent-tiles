import Foundation

/// OWNER: agents agent. Detects agent state, posts notifications, loads usage/artifacts/schedules.
enum AgentMonitoring {
    @MainActor static func install(on store: AppStore) {}
}
