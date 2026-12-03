import Foundation

struct MCPSharedCredentialStore: Sendable {
    struct State: Codable, Sendable {
        let credential: MCPSharedCredential?
    }

    let url: URL
    private let writeData: @Sendable (Data, URL) throws -> Void

    init(
        url: URL,
        writeData: @escaping @Sendable (Data, URL) throws -> Void = { data, url in
            try SecureAtomicFileWriter.write(data, to: url, createsParentDirectory: true)
        }
    ) {
        self.url = url
        self.writeData = writeData
    }

    func load() throws -> State? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        try SecureAtomicFileWriter.verifyOwnerOnlyPermissions(at: url)
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(State.self, from: data)
    }

    func save(_ credential: MCPSharedCredential?) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(State(credential: credential))
        try writeData(data, url)
    }
}
