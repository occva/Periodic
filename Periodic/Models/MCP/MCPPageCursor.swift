import CryptoKit
import Foundation

struct MCPPageCursor: Codable, Sendable {
    static let lifetime: TimeInterval = 5 * 60

    let datasetID: UUID
    let datasetRevision: Int64
    let credentialID: UUID
    let toolName: String
    let querySignature: String
    let nextOffset: Int
    let expiresAt: Date

    // Bind every normalized filter without exposing notes or account text in the cursor.
    static func digest(of query: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return Data(SHA256.hash(data: try encoder.encode(query))).base64EncodedString()
    }

    func encoded() throws -> String {
        let payload = try Self.encoder.encode(self)
        let signature = Data(HMAC<SHA256>.authenticationCode(
            for: payload,
            using: Self.signingKey
        ))
        return try Self.encoder.encode(SignedCursor(payload: payload, signature: signature))
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ value: String) throws -> MCPPageCursor {
        var base64 = value.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        base64.append(String(repeating: "=", count: (4 - base64.count % 4) % 4))
        guard let data = Data(base64Encoded: base64),
              let signed = try? Self.decoder.decode(SignedCursor.self, from: data),
              HMAC<SHA256>.isValidAuthenticationCode(
                signed.signature,
                authenticating: signed.payload,
                using: Self.signingKey
              ),
              let cursor = try? Self.decoder.decode(MCPPageCursor.self, from: signed.payload) else {
            throw MCPBusinessError(.cursorInvalid, message: "分页游标无效。")
        }
        return cursor
    }

    func validate(
        metadata: AutomationDatasetMetadata,
        credentialID: UUID,
        toolName: MCPToolName,
        querySignature: String
    ) throws {
        guard datasetID == metadata.id else {
            throw MCPBusinessError(.cursorStale, message: "数据集已更换，请重新发起查询。")
        }
        guard datasetRevision == metadata.revision else {
            throw MCPBusinessError(.cursorStale, message: "数据已变化，请重新发起查询。")
        }
        guard self.credentialID == credentialID,
              self.toolName == toolName.rawValue,
              self.querySignature == querySignature,
              nextOffset >= 0,
              expiresAt > .now else {
            throw MCPBusinessError(.cursorInvalid, message: "分页游标不属于当前查询。")
        }
    }

    init(
        datasetID: UUID,
        datasetRevision: Int64,
        credentialID: UUID,
        toolName: MCPToolName,
        querySignature: String,
        nextOffset: Int,
        expiresAt: Date = .now.addingTimeInterval(MCPPageCursor.lifetime)
    ) {
        self.datasetID = datasetID
        self.datasetRevision = datasetRevision
        self.credentialID = credentialID
        self.toolName = toolName.rawValue
        self.querySignature = querySignature
        self.nextOffset = nextOffset
        self.expiresAt = expiresAt
    }

    private struct SignedCursor: Codable {
        let payload: Data
        let signature: Data
    }

    private static let signingKey = SymmetricKey(size: .bits256)
    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()
}
