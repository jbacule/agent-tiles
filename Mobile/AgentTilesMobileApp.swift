import SwiftUI

@main
struct AgentTilesMobileApp: App {
    @State private var client = RemoteClient()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(client)
                // A pairing link opened from Messages, Mail or AirDrop.
                .onOpenURL { url in
                    if let pairing = RemotePairing(url: url) { client.pair(with: pairing) }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: client.connect()
            case .background: client.disconnect()
            default: break
            }
        }
    }
}

struct RootView: View {
    @Environment(RemoteClient.self) private var client
    /// The profile chip picked on the agents screen; its theme colors the app. Empty means All Profiles.
    @AppStorage("filter.profile") private var profileFilter = ""

    var body: some View {
        Group {
            if client.pairing == nil {
                PairingView()
            } else {
                AgentsView(profileFilter: $profileFilter)
            }
        }
        .appTheme(theme)
        .preferredColorScheme(.dark)
    }

    private var theme: AppTheme {
        guard let id = UUID(uuidString: profileFilter), let profile = client.profile(id) else { return .midnight }
        return AppTheme(rawValue: profile.theme) ?? .midnight
    }
}
