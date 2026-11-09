import Foundation

/// OWNER: terminal agent. Creates the PTY backend and sets `store.backend`.
enum TerminalLayer {
    @MainActor static func install(on store: AppStore) {}
}
