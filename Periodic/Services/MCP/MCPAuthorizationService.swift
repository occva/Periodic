import CryptoKit
import Foundation

struct MCPUserDefaults: @unchecked Sendable {
    let value: UserDefaults

    init(_ value: UserDefaults) {
        self.value = value
    }
}

actor MCPAuthorizationService {
    static let credentialLifetime: TimeInterval = 7 * 24 * 60 * 60


    private let defaults: UserDefaults
    private let proposals: MCPProposalRegistry
    private let now: @Sendable () -> Date
    private let credentialStore: MCPSharedCredentialStore
    private let decoder = JSONDecoder()
    private var credential: MCPSharedCredential?
    private var hasInvalidStoredCredential = false

    init(
        defaults: MCPUserDefaults = MCPUserDefaults(.standard),
        proposals: MCPProposalRegistry = MCPProposalRegistry(),
        credentialStore: MCPSharedCredentialStore = MCPSharedCredentialStore(
            url: AppConfiguration.mcpCredentialURL
        ),
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.defaults = defaults.value
        self.proposals = proposals
        self.credentialStore = credentialStore
        self.now = now

        if !defaults.value.bool(forKey: PreferenceKey.completedMCPSharedCredentialMigration) {
            defaults.value.removeObject(forKey: PreferenceKey.mcpClients)
            defaults.value.removeObject(forKey: PreferenceKey.mcpOAuthRegistrations)
            defaults.value.set(true, forKey: PreferenceKey.completedMCPSharedCredentialMigration)
        }

        do {
            if let storedState = try credentialStore.load() {
                credential = storedState.credential
                defaults.value.removeObject(forKey: PreferenceKey.mcpSharedCredential)
            } else if let data = defaults.value.data(forKey: PreferenceKey.mcpSharedCredential) {
                let migrated = try decoder.decode(MCPSharedCredential.self, from: data)
                try credentialStore.save(migrated)
                credential = migrated
                defaults.value.removeObject(forKey: PreferenceKey.mcpSharedCredential)
            }
        } catch {
            hasInvalidStoredCredential = true
        }
    }

    func globalMode() -> MCPAccessMode {
        defaults.string(forKey: PreferenceKey.mcpGlobalMode)
            .flatMap(MCPAccessMode.init(rawValue:)) ?? .readOnly
    }

    func setGlobalMode(_ mode: MCPAccessMode) async {
        let wasFull = globalMode() == .full
        defaults.set(mode.rawValue, forKey: PreferenceKey.mcpGlobalMode)
        if wasFull, mode == .readOnly {
            await proposals.rejectAllPending(reason: MCPBusinessErrorCode.accessModeDowngraded.rawValue)
        }
    }

    func issueSharedCredential() async throws -> MCPSharedCredentialIssue {
        let token = try MCPTokenGenerator.generate()
        let date = now()
        let issued = MCPSharedCredential(
            id: UUID(),
            tokenDigest: Self.digest(token),
            createdAt: date,
            lastAccessedAt: nil,
            expiresAt: date.addingTimeInterval(Self.credentialLifetime),
            expiredAt: nil
        )
        try credentialStore.save(issued)
        credential = issued
        hasInvalidStoredCredential = false
        await proposals.rejectAllPending(reason: MCPBusinessErrorCode.authenticationRequired.rawValue)
        return MCPSharedCredentialIssue(credential: issued, token: token)
    }

    func sharedCredential() async throws -> MCPSharedCredential? {
        try ensureStoredCredentialIsReadable()
        try await expireCredentialIfNeeded(at: now())
        return credential
    }

    func revokeSharedCredential() async throws {
        try credentialStore.save(nil)
        credential = nil
        hasInvalidStoredCredential = false
        await proposals.rejectAllPending(reason: MCPBusinessErrorCode.authenticationRequired.rawValue)
    }

    func authenticate(bearerToken: String) async throws -> MCPAccessContext {
        try ensureStoredCredentialIsReadable()
        guard !bearerToken.isEmpty, var credential else {
            throw MCPBusinessError(.authenticationRequired, message: "缺少 Bearer 访问令牌。")
        }
        let candidateDigest = Self.digest(bearerToken)
        guard Self.constantTimeEqual(credential.tokenDigest, candidateDigest) else {
            throw MCPBusinessError(.authenticationRequired, message: "Bearer 访问令牌无效。")
        }

        let date = now()
        if credential.isExpired(at: date) {
            try await markExpired(credential, at: date)
            throw MCPBusinessError(.credentialExpired, message: "MCP 共享访问令牌已过期。")
        }

        let nextAccess = max(credential.lastAccessedAt ?? credential.createdAt, date)
        let nextExpiry = max(
            credential.expiresAt,
            date.addingTimeInterval(Self.credentialLifetime)
        )
        credential.lastAccessedAt = nextAccess
        credential.expiresAt = nextExpiry
        try credentialStore.save(credential)
        self.credential = credential
        return context(for: credential)
    }

    func reauthorize(credentialID: UUID, tool: MCPToolName) async throws -> MCPAccessContext {
        try ensureStoredCredentialIsReadable()
        try await expireCredentialIfNeeded(at: now())
        guard let credential, credential.id == credentialID else {
            throw MCPBusinessError(.authenticationRequired, message: "MCP 访问令牌已失效。")
        }
        let authorization = context(for: credential)
        try authorize(tool: tool, context: authorization)
        return authorization
    }

    func reauthorize(
        bearerToken: String,
        expectedCredentialID: UUID,
        tool: MCPToolName
    ) async throws -> MCPAccessContext {
        let authorization = try await authenticate(bearerToken: bearerToken)
        guard authorization.credential.id == expectedCredentialID else {
            throw MCPBusinessError(.authenticationRequired, message: "MCP 访问令牌已失效。")
        }
        try authorize(tool: tool, context: authorization)
        return authorization
    }

    func authorize(tool: MCPToolName, context: MCPAccessContext) throws {
        let contract = MCPToolContracts.contract(for: tool)
        guard !contract.requiresFullMode || context.policy.effectiveMode == .full else {
            throw MCPBusinessError(.accessModeReadOnly, message: "当前全局访问模式不允许写提案工具。")
        }
        guard contract.requiredPermissions.isSubset(of: context.policy.effectivePermissions) else {
            throw MCPBusinessError(.toolNotAllowed, message: "当前全局访问模式不允许调用此工具。")
        }
    }

    func flushUsage() throws {
        try credentialStore.save(credential)
    }

    private func context(for credential: MCPSharedCredential) -> MCPAccessContext {
        MCPAccessContext(
            credential: credential,
            policy: MCPAccessPolicy(globalMode: globalMode())
        )
    }

    private func expireCredentialIfNeeded(at date: Date) async throws {
        guard let credential, credential.isExpired(at: date) else { return }
        try await markExpired(credential, at: date)
    }

    private func markExpired(_ value: MCPSharedCredential, at date: Date) async throws {
        guard value.expiredAt == nil else { return }
        var expired = value
        expired.expiredAt = date
        try credentialStore.save(expired)
        credential = expired
        await proposals.rejectAllPending(reason: MCPBusinessErrorCode.credentialExpired.rawValue)
    }

    private func ensureStoredCredentialIsReadable() throws {
        guard !hasInvalidStoredCredential else {
            throw MCPBusinessError(.internalError, message: "无法读取 MCP 共享访问凭据。")
        }
    }


    private static func digest(_ token: String) -> Data {
        Data(SHA256.hash(data: Data(token.utf8)))
    }

    private static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        lhs.withUnsafeBytes { leftBytes in
            rhs.withUnsafeBytes { rightBytes in
                let left = leftBytes.bindMemory(to: UInt8.self)
                let right = rightBytes.bindMemory(to: UInt8.self)
                var difference = UInt8(truncatingIfNeeded: left.count ^ right.count)
                for index in 0..<max(left.count, right.count) {
                    difference |= (index < left.count ? left[index] : 0)
                        ^ (index < right.count ? right[index] : 0)
                }
                return difference == 0
            }
        }
    }
}
