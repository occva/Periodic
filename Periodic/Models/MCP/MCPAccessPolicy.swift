import Foundation

enum MCPAccessMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case readOnly
    case full

    var id: Self { self }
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

    var requiresFullMode: Bool {
        switch self {
        case .recordsRead, .paymentsRead, .notesRead, .assetsMetadataRead:
            false
        case .appleIconsSearch, .exchangeRatesRefresh, .recordsPropose,
             .paymentsPropose, .destructivePropose:
            true
        }
    }
}

struct MCPAccessPolicy: Hashable, Sendable {
    let globalMode: MCPAccessMode

    var effectiveMode: MCPAccessMode { globalMode }

    var effectivePermissions: Set<MCPPermission> {
        Set(MCPPermission.allCases.filter { globalMode == .full || !$0.requiresFullMode })
    }

    func allows(_ permission: MCPPermission) -> Bool {
        effectivePermissions.contains(permission)
    }
}

struct MCPSharedCredential: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    let tokenDigest: Data
    let createdAt: Date
    var lastAccessedAt: Date?
    var expiresAt: Date
    var expiredAt: Date?

    func isExpired(at date: Date) -> Bool {
        expiredAt != nil || expiresAt <= date
    }
}

struct MCPSharedCredentialIssue: Sendable {
    let credential: MCPSharedCredential
    let token: String
}

struct MCPAccessContext: Sendable {
    let credential: MCPSharedCredential
    let policy: MCPAccessPolicy
}
