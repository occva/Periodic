import Foundation

enum AppConfiguration {
    static var displayName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Periodic"
    }
    static let mainWindowID = "main"
    static let subsystem = Bundle.main.bundleIdentifier ?? "local.lhg.Periodic"

    static var storeURL: URL {
        URL.applicationSupportDirectory
            .appending(path: "Periodic", directoryHint: .isDirectory)
            .appending(path: "default.store")
    }

    static var mcpCredentialURL: URL {
        URL.applicationSupportDirectory
            .appending(path: "Periodic", directoryHint: .isDirectory)
            .appending(path: "MCP", directoryHint: .isDirectory)
            .appending(path: "credential.json")
    }
}
