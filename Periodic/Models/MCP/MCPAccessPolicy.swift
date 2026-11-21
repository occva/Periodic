import Foundation

enum MCPAccessMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case readOnly
    case full

    var id: Self { self }

    func limited(by globalMode: MCPAccessMode) -> MCPAccessMode {
        globalMode == .readOnly ? .readOnly : self
    }
}

enum MCPPermission: String, Codable, CaseIterable, Hashable, Sendable {
    case recordsRead = "records.read"
    case paymentsRead = "payments.read"
    case notesRead = "notes.read"
    case assetsMetadataRead = "assets.metadata.read"
    case appleIconsSearch = "appleIcons.search"
    case exchangeRatesRefresh = "exchangeRates.refresh"
    case recordsPropose = "records.propose"
    case paymentsPropose = "payments.propose"
    case destructivePropose = "destructive.propose"
    case operationsApprove = "operations.approve"

    var requiresFullMode: Bool {
        switch self {
        case .recordsRead, .paymentsRead, .notesRead, .assetsMetadataRead:
            false
        case .appleIconsSearch, .exchangeRatesRefresh, .recordsPropose,
             .paymentsPropose, .destructivePropose, .operationsApprove:
            true
        }
    }
}

enum MCPClientAuthorizationKind: String, Codable, Hashable, Sendable {
    case oauth
}

struct MCPAccessPolicy: Hashable, Sendable {
    let globalMode: MCPAccessMode
    let clientMode: MCPAccessMode
    let permissions: Set<MCPPermission>

    var effectiveMode: MCPAccessMode { clientMode.limited(by: globalMode) }

    var effectivePermissions: Set<MCPPermission> {
        permissions.filter { effectiveMode == .full || !$0.requiresFullMode }
    }

    func allows(_ permission: MCPPermission) -> Bool {
        effectivePermissions.contains(permission)
    }
}

struct MCPClientRecord: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    var name: String
    var mode: MCPAccessMode
    var permissions: Set<MCPPermission>
    var isEnabled: Bool
    var authorizationKind: MCPClientAuthorizationKind?
    let tokenDigest: Data?
    let createdAt: Date
    var lastAccessedAt: Date?

    static func make(
        name: String,
        mode: MCPAccessMode,
        permissions: Set<MCPPermission>,
        authorizationKind: MCPClientAuthorizationKind,
        tokenDigest: Data
    ) -> MCPClientRecord {
        MCPClientRecord(
            id: UUID(),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            mode: mode,
            permissions: permissions,
            isEnabled: true,
            authorizationKind: authorizationKind,
            tokenDigest: tokenDigest,
            createdAt: .now,
            lastAccessedAt: nil
        )
    }
}

struct MCPClientCredential: Sendable {
    let client: MCPClientRecord
    let token: String
}

struct MCPClientAccessContext: Sendable {
    let client: MCPClientRecord
    let policy: MCPAccessPolicy
}
