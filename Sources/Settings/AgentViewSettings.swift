import Foundation

/// Which view Claude agents open in: their terminal or their conversation as a chat. One choice for panes on this
/// Mac (Settings → General) and one for the phone app (Settings → Mobile), sent to it in the snapshot.
enum AgentViewSettings {
    private static let macKey = "agents.defaultView"
    private static let phoneKey = "remote.defaultView"

    /// The view a new Claude pane starts in. Each pane can still be switched on its own.
    static var mac: AgentViewMode {
        get { UserDefaults.standard.string(forKey: macKey).flatMap(AgentViewMode.init(rawValue:)) ?? .terminal }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: macKey) }
    }

    /// The view an agent opens in on the phone.
    static var phone: AgentViewMode {
        get { UserDefaults.standard.string(forKey: phoneKey).flatMap(AgentViewMode.init(rawValue:)) ?? .terminal }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: phoneKey) }
    }

    static var options: [ThemedDropdown<String>.Option] {
        AgentViewMode.allCases.map { .init(value: $0.rawValue, title: $0.title) }
    }
}
