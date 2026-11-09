import Foundation

/// Source of the user's Claude artifacts listed in the sidebar, per Claude account folder.
///
/// Artifacts live in the user's claude.ai account. The listing endpoint the CLI's `/artifacts` uses
/// (`/api/frame/artifacts`) only serves Claude Code's own session credentials — a plain OAuth token gets
/// "artifacts listing serves session-credential callers only" — and `/artifacts` isn't available in
/// `claude -p`. So the sidebar links to claude.ai and to an interactive `/artifacts` session instead.
protocol ArtifactProvider {
    func loadArtifacts(accountDirectory: URL) async -> ArtifactsStatus
}

struct UnavailableArtifactProvider: ArtifactProvider {
    func loadArtifacts(accountDirectory: URL) async -> ArtifactsStatus {
        .unavailable("Artifacts can only be listed by Claude Code itself.")
    }
}

enum ClaudeArtifactLinks {
    /// The web gallery of the signed-in account's artifacts.
    static let gallery = URL(string: "https://claude.ai/code/artifacts")!
}
