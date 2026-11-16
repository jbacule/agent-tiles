import SwiftUI
import Sparkle

/// Sparkle updates for the installed (Release) app. Off until the build has a feed URL and a public key
/// (`AGENT_TILES_UPDATE_FEED_URL` / `AGENT_TILES_UPDATE_PUBLIC_KEY` in project.yml; see docs/RELEASING.md),
/// and always off in Agent Tiles Dev and under tests, which are updated by building.
@MainActor
@Observable
final class AppUpdater {
    static let shared = AppUpdater()

    /// Updates are set up for this build; "Check for Updates…" shows only then.
    let isAvailable: Bool
    private(set) var canCheck = false
    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observation: NSKeyValueObservation?

    private init() {
        func info(_ key: String) -> String {
            (Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "").trimmingCharacters(in: .whitespaces)
        }
        isAvailable = !AppPaths.isDev && !AppPaths.isRunningTests
            && !info("SUFeedURL").isEmpty && !info("SUPublicEDKey").isEmpty
        guard isAvailable else { return }
        let c = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        controller = c
        observation = c.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            let can = updater.canCheckForUpdates
            Task { @MainActor in self?.canCheck = can }
        }
    }

    func checkForUpdates() { controller?.checkForUpdates(nil) }
}

/// "Check for Updates…" under About in the app menu, when updates are set up.
struct CheckForUpdatesCommand: Commands {
    let updater: AppUpdater

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            if updater.isAvailable {
                Button("Check for Updates…") { updater.checkForUpdates() }
                    .disabled(!updater.canCheck)
            }
        }
    }
}
