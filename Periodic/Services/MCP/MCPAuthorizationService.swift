import CryptoKit
import Foundation

struct MCPUserDefaults: @unchecked Sendable {
    let value: UserDefaults

    init(_ value: UserDefaults) {
        self.value = value
    }
}

actor MCPAuthorizationService {
    private let defaults: UserDefaults
    private let proposals: MCPProposalRegistry
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(
        defaults: MCPUserDefaults = MCPUserDefaults(.standard),
        proposals: MCPProposalRegistry = MCPProposalRegistry()
    ) {
        self.defaults = defaults.value
        self.proposals = proposals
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

    func issueCredential(
        name: String,
        mode: MCPAccessMode,
        permissions: Set<MCPPermission>
    ) async throws -> MCPClientCredential {
        var records = try clients()
        let token = try MCPTokenGenerator.generate()
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let client = MCPClientRecord.make(
            name: normalizedName.isEmpty ? "MCP 客户端" : String(normalizedName.prefix(80)),
            mode: mode,
            permissions: permissions,
            authorizationKind: .oauth,
            tokenDigest: Self.digest(token)
        )
        records.append(client)
        try save(records)
        return MCPClientCredential(client: client, token: token)
    }

    func clientRecords() throws -> [MCPClientRecord] {
        try clients()
    }

    func revokeClient(id: UUID) async throws {
        var records = try clients()
        guard records.contains(where: { $0.id == id }) else { return }
        records.removeAll { $0.id == id }
        try save(records)
        await proposals.rejectPending(
            clientID: id,
            reason: MCPBusinessErrorCode.authenticationRequired.rawValue
        )
    }

    private func clients() throws -> [MCPClientRecord] {
        guard let data = defaults.data(forKey: PreferenceKey.mcpClients) else { return [] }
        let decoded = try decoder.decode([MCPClientRecord].self, from: data)
        let active = decoded.filter {
            $0.authorizationKind == .oauth && $0.tokenDigest != nil
        }
        if active.count != decoded.count {
            try save(active)
        }
        return active.sorted { $0.createdAt < $1.createdAt }
    }

    func authenticate(bearerToken: String) throws -> MCPClientAccessContext {
        guard !bearerToken.isEmpty else {
            throw MCPBusinessError(.authenticationRequired, message: "缺少 Bearer 访问令牌。")
        }
        let candidateDigest = Self.digest(bearerToken)
        var records = try clients()
        for index in records.indices {
            guard let storedDigest = records[index].tokenDigest,
                  Self.constantTimeEqual(storedDigest, candidateDigest) else {
                continue
            }
            guard records[index].isEnabled else {
                throw MCPBusinessError(.clientDisabled, message: "MCP 客户端已停用。")
            }
            records[index].lastAccessedAt = .now
            try save(records)
            return context(for: records[index])
        }
        throw MCPBusinessError(.authenticationRequired, message: "Bearer 访问令牌无效。")
    }

    func reauthorize(clientID: UUID, tool: MCPToolName) throws -> MCPClientAccessContext {
        guard let record = try clients().first(where: { $0.id == clientID }),
              record.isEnabled else {
            throw MCPBusinessError(.authenticationRequired, message: "MCP 访问令牌已失效。")
        }
        let authorization = context(for: record)
        try authorize(tool: tool, context: authorization)
        return authorization
    }

    func reauthorize(
        bearerToken: String,
        expectedClientID: UUID,
        tool: MCPToolName
    ) throws -> MCPClientAccessContext {
        let authorization = try authenticate(bearerToken: bearerToken)
        guard authorization.client.id == expectedClientID else {
            throw MCPBusinessError(.authenticationRequired, message: "MCP 访问令牌已失效。")
        }
        try authorize(tool: tool, context: authorization)
        return authorization
    }

    func authorize(tool: MCPToolName, context: MCPClientAccessContext) throws {
        let contract = MCPToolContracts.contract(for: tool)
        guard !contract.requiresFullMode || context.policy.effectiveMode == .full else {
            throw MCPBusinessError(.accessModeReadOnly, message: "当前全局访问模式不允许写提案工具。")
        }
        guard contract.requiredPermissions.isSubset(of: context.policy.effectivePermissions) else {
            throw MCPBusinessError(.sensitiveScopeDenied, message: "当前 MCP 连接没有调用此工具的权限。")
        }
    }

    private func context(for client: MCPClientRecord) -> MCPClientAccessContext {
        MCPClientAccessContext(
            client: client,
            policy: MCPAccessPolicy(
                globalMode: globalMode(),
                clientMode: client.mode,
                permissions: client.permissions
            )
        )
    }

    private func save(_ records: [MCPClientRecord]) throws {
        defaults.set(try encoder.encode(records), forKey: PreferenceKey.mcpClients)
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
