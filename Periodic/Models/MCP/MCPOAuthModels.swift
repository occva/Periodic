import Foundation

struct MCPOAuthClientRegistration: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let clientName: String
    let redirectURIs: [String]
    let grantTypes: [String]
    let responseTypes: [String]
    let tokenEndpointAuthMethod: String
    let applicationType: String?
    let createdAt: Date
}

struct MCPConnectionAuthorizationRequest: Identifiable, Hashable, Sendable {
    let id: UUID
    let clientID: String
    let clientName: String
    let redirectURI: String
    let requestedPermissions: Set<MCPPermission>
    let createdAt: Date
    let expiresAt: Date
}

enum MCPOAuthAuthorizationStatus: Sendable {
    case pending
    case redirect(String)
}

struct MCPOAuthToken: Sendable {
    let accessToken: String
    let scope: String
}

enum MCPOAuthError: LocalizedError, Sendable {
    case invalidRequest(String)
    case invalidClient
    case invalidRedirectURI
    case invalidScope
    case invalidGrant
    case unsupportedGrantType
    case authorizationExpired

    var errorDescription: String? {
        switch self {
        case .invalidRequest(let message):
            message
        case .invalidClient:
            "MCP OAuth 客户端无效。"
        case .invalidRedirectURI:
            "MCP OAuth 回调地址无效。"
        case .invalidScope:
            "MCP OAuth 权限范围无效。"
        case .invalidGrant:
            "MCP OAuth 授权码无效。"
        case .unsupportedGrantType:
            "MCP OAuth 不支持此授权类型。"
        case .authorizationExpired:
            "MCP OAuth 授权请求已过期。"
        }
    }
}

extension MCPPermission {
    var authorizationTitle: String {
        switch self {
        case .recordsRead:
            "读取订阅与模板"
        case .paymentsRead:
            "读取付款记录"
        case .notesRead:
            "读取备注"
        case .assetsMetadataRead:
            "读取资源元数据"
        case .appleIconsSearch:
            "搜索 Apple 图标"
        case .exchangeRatesRefresh:
            "刷新汇率"
        case .recordsPropose:
            "提出订阅与模板变更"
        case .paymentsPropose:
            "提出付款变更"
        case .destructivePropose:
            "提出删除等高风险变更"
        case .operationsApprove:
            "根据本次对话确认批准或拒绝提案"
        }
    }
}
