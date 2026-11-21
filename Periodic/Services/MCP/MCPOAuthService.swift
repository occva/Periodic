import CryptoKit
import Foundation

actor MCPOAuthService {
    private struct PendingAuthorization: Sendable {
        let request: MCPConnectionAuthorizationRequest
        let redirectURI: String
        let state: String?
        let codeChallenge: String
        var redirectResult: String?
    }

    private struct AuthorizationCode: Sendable {
        let clientID: String
        let clientName: String
        let redirectURI: String
        let codeChallenge: String
        let permissions: Set<MCPPermission>
        let expiresAt: Date
    }

    private let defaults: UserDefaults
    private let authorization: MCPAuthorizationService
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var pendingAuthorizations: [UUID: PendingAuthorization] = [:]
    private var authorizationCodes: [String: AuthorizationCode] = [:]
    private static let maximumRegistrations = 256
    private static let maximumPendingAuthorizations = 32

    init(
        defaults: MCPUserDefaults,
        authorization: MCPAuthorizationService
    ) {
        self.defaults = defaults.value
        self.authorization = authorization
    }

    func registerClient(
        clientName: String,
        redirectURIs: [String],
        grantTypes: [String],
        responseTypes: [String],
        tokenEndpointAuthMethod: String,
        applicationType: String?
    ) throws -> MCPOAuthClientRegistration {
        let normalizedRedirects = try redirectURIs.map(validateRedirectURI)
        guard !normalizedRedirects.isEmpty else {
            throw MCPOAuthError.invalidRedirectURI
        }
        guard Set(grantTypes).isSubset(of: ["authorization_code"]),
              Set(responseTypes).isSubset(of: ["code"]),
              tokenEndpointAuthMethod == "none" else {
            throw MCPOAuthError.invalidRequest("Periodic 仅支持公开客户端的 Authorization Code + PKCE。")
        }

        var registrations = try loadRegistrations()
        guard registrations.count < Self.maximumRegistrations else {
            throw MCPOAuthError.invalidRequest("MCP OAuth 客户端注册数量已达到上限。")
        }
        let registration = MCPOAuthClientRegistration(
            id: UUID().uuidString,
            clientName: normalizedClientName(clientName),
            redirectURIs: normalizedRedirects,
            grantTypes: grantTypes.isEmpty ? ["authorization_code"] : grantTypes,
            responseTypes: responseTypes.isEmpty ? ["code"] : responseTypes,
            tokenEndpointAuthMethod: tokenEndpointAuthMethod,
            applicationType: applicationType,
            createdAt: .now
        )
        registrations.append(registration)
        try saveRegistrations(registrations)
        return registration
    }

    func beginAuthorization(
        clientID: String,
        redirectURI: String,
        codeChallenge: String,
        codeChallengeMethod: String,
        scope: String?,
        state: String?,
        resource: String,
        expectedResource: String
    ) throws -> MCPConnectionAuthorizationRequest {
        removeExpiredState()
        guard let registration = try loadRegistrations().first(where: { $0.id == clientID }) else {
            throw MCPOAuthError.invalidClient
        }
        let normalizedRedirect = try validateRedirectURI(redirectURI)
        guard registration.redirectURIs.contains(normalizedRedirect) else {
            throw MCPOAuthError.invalidRedirectURI
        }
        guard codeChallengeMethod == "S256", !codeChallenge.isEmpty else {
            throw MCPOAuthError.invalidRequest("Periodic 要求使用 PKCE S256。")
        }
        guard isValidPKCEChallenge(codeChallenge) else {
            throw MCPOAuthError.invalidRequest("MCP OAuth PKCE challenge 格式无效。")
        }
        guard resource == expectedResource else {
            throw MCPOAuthError.invalidRequest("OAuth resource 与 MCP 地址不匹配。")
        }
        guard pendingAuthorizations.values.filter({ $0.redirectResult == nil }).count
                < Self.maximumPendingAuthorizations else {
            throw MCPOAuthError.invalidRequest("等待确认的 MCP 连接请求过多，请稍后重试。")
        }

        let permissions = try requestedPermissions(scope)
        let now = Date.now
        let request = MCPConnectionAuthorizationRequest(
            id: UUID(),
            clientID: clientID,
            clientName: registration.clientName,
            redirectURI: normalizedRedirect,
            requestedPermissions: permissions,
            createdAt: now,
            expiresAt: now.addingTimeInterval(5 * 60)
        )
        pendingAuthorizations[request.id] = PendingAuthorization(
            request: request,
            redirectURI: normalizedRedirect,
            state: state,
            codeChallenge: codeChallenge,
            redirectResult: nil
        )
        return request
    }

    func pendingRequests() -> [MCPConnectionAuthorizationRequest] {
        removeExpiredState()
        return pendingAuthorizations.values
            .filter { $0.redirectResult == nil }
            .map(\.request)
            .sorted { $0.createdAt < $1.createdAt }
    }

    func approve(requestID: UUID, issuer: String) async throws {
        removeExpiredState()
        guard var pending = pendingAuthorizations[requestID],
              pending.redirectResult == nil else {
            throw MCPOAuthError.authorizationExpired
        }
        let code = try MCPTokenGenerator.generate()
        authorizationCodes[code] = AuthorizationCode(
            clientID: pending.request.clientID,
            clientName: pending.request.clientName,
            redirectURI: pending.redirectURI,
            codeChallenge: pending.codeChallenge,
            permissions: pending.request.requestedPermissions,
            expiresAt: .now.addingTimeInterval(2 * 60)
        )
        pending.redirectResult = redirectURL(
            base: pending.redirectURI,
            values: [
                ("code", code),
                ("state", pending.state),
                ("iss", issuer)
            ]
        )
        pendingAuthorizations[requestID] = pending
    }

    func reject(requestID: UUID, issuer: String) throws {
        removeExpiredState()
        guard var pending = pendingAuthorizations[requestID],
              pending.redirectResult == nil else {
            throw MCPOAuthError.authorizationExpired
        }
        pending.redirectResult = redirectURL(
            base: pending.redirectURI,
            values: [
                ("error", "access_denied"),
                ("error_description", "The user denied the Periodic MCP connection."),
                ("state", pending.state),
                ("iss", issuer)
            ]
        )
        pendingAuthorizations[requestID] = pending
    }

    func rejectAllPending(issuer: String) {
        removeExpiredState()
        for requestID in Array(pendingAuthorizations.keys) {
            try? reject(requestID: requestID, issuer: issuer)
        }
    }

    func status(requestID: UUID) -> MCPOAuthAuthorizationStatus {
        removeExpiredState()
        guard let pending = pendingAuthorizations[requestID] else {
            return .redirect("")
        }
        if let redirect = pending.redirectResult {
            return .redirect(redirect)
        }
        return .pending
    }

    func exchangeAuthorizationCode(
        code: String,
        clientID: String,
        redirectURI: String,
        codeVerifier: String
    ) async throws -> MCPOAuthToken {
        removeExpiredState()
        guard let record = authorizationCodes.removeValue(forKey: code),
              record.clientID == clientID,
              record.redirectURI == redirectURI,
              record.expiresAt > .now,
              Self.isValidPKCEVerifier(codeVerifier),
              Self.pkceChallenge(for: codeVerifier) == record.codeChallenge else {
            throw MCPOAuthError.invalidGrant
        }
        let mode: MCPAccessMode = record.permissions.contains { $0.requiresFullMode }
            ? .full
            : .readOnly
        let credential: MCPClientCredential
        do {
            credential = try await authorization.issueCredential(
                name: record.clientName,
                mode: mode,
                permissions: record.permissions
            )
        } catch {
            authorizationCodes[code] = record
            throw error
        }
        return MCPOAuthToken(
            accessToken: credential.token,
            scope: scopeText(record.permissions)
        )
    }

    private func requestedPermissions(_ scope: String?) throws -> Set<MCPPermission> {
        guard let scope, !scope.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return Set(MCPPermission.allCases).subtracting([.operationsApprove])
        }
        let rawScopes = scope.split(whereSeparator: \.isWhitespace).map(String.init)
        let permissions = Set(rawScopes.compactMap(MCPPermission.init(rawValue:)))
        guard permissions.count == Set(rawScopes).count else {
            throw MCPOAuthError.invalidScope
        }
        return permissions
    }

    private func validateRedirectURI(_ rawValue: String) throws -> String {
        guard let components = URLComponents(string: rawValue),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              components.user == nil,
              components.password == nil,
              components.fragment == nil else {
            throw MCPOAuthError.invalidRedirectURI
        }
        if scheme == "https" {
            return rawValue
        }
        guard scheme == "http",
              host == "localhost" || host == "127.0.0.1" || host == "::1" else {
            throw MCPOAuthError.invalidRedirectURI
        }
        return rawValue
    }

    private func normalizedClientName(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "MCP 客户端" : String(trimmed.prefix(80))
    }

    private func loadRegistrations() throws -> [MCPOAuthClientRegistration] {
        guard let data = defaults.data(forKey: PreferenceKey.mcpOAuthRegistrations) else {
            return []
        }
        return try decoder.decode([MCPOAuthClientRegistration].self, from: data)
    }

    private func saveRegistrations(_ registrations: [MCPOAuthClientRegistration]) throws {
        defaults.set(try encoder.encode(registrations), forKey: PreferenceKey.mcpOAuthRegistrations)
    }

    private func removeExpiredState() {
        let now = Date.now
        pendingAuthorizations = pendingAuthorizations.filter {
            $0.value.request.expiresAt > now
        }
        authorizationCodes = authorizationCodes.filter { $0.value.expiresAt > now }
    }

    private func scopeText(_ permissions: Set<MCPPermission>) -> String {
        permissions.map(\.rawValue).sorted().joined(separator: " ")
    }

    private func redirectURL(
        base: String,
        values: [(String, String?)]
    ) -> String {
        guard var components = URLComponents(string: base) else { return base }
        var queryItems = components.queryItems ?? []
        queryItems.append(contentsOf: values.compactMap { name, value in
            value.map { URLQueryItem(name: name, value: $0) }
        })
        components.queryItems = queryItems
        return components.string ?? base
    }

    private static func pkceChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return Data(digest)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private func isValidPKCEChallenge(_ value: String) -> Bool {
        value.count == 43 && value.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_")
        }
    }

    private static func isValidPKCEVerifier(_ value: String) -> Bool {
        (43...128).contains(value.count) && value.allSatisfy {
            $0.isASCII
                && ($0.isLetter || $0.isNumber || $0 == "-"
                    || $0 == "." || $0 == "_" || $0 == "~")
        }
    }
}
