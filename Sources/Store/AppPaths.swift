import Foundation

/// Where this build keeps its files. The installed app uses `~/Library/Application Support/AgentTiles`;
/// the Debug build ("Agent Tiles Dev") uses `AgentTiles-Dev`, so both can run side by side without sharing
/// saved state or Claude Code hook events. The name comes from `AgentTilesSupportFolder` in Info.plist,
/// set per configuration in `project.yml`.
enum AppPaths {
    static let folderName: String = {
        let name = Bundle.main.object(forInfoDictionaryKey: "AgentTilesSupportFolder") as? String ?? ""
        return name.isEmpty ? "AgentTiles" : name
    }()

    static var isDev: Bool { folderName != "AgentTiles" }

    /// The app is hosting unit tests (`AgentTilesTests`).
    static let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    /// Created on first use.
    static var supportDirectory: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(folderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
