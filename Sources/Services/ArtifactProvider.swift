import Foundation

/// Source of the user's Claude artifacts listed in the sidebar.
///
/// TODO(artifacts): artifacts live in the user's Claude account; no documented local API is known.
/// Until one exists, `store.artifacts` stays empty. Never fabricate items here.
protocol ArtifactProvider {
    func loadArtifacts() async -> [ArtifactItem]
}

struct NotConnectedArtifactProvider: ArtifactProvider {
    func loadArtifacts() async -> [ArtifactItem] { [] }
}
