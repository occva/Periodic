import Foundation
import Testing
@testable import Periodic

private final class MCPTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date

    init(_ value: Date) {
        self.value = value
    }

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func advance(_ interval: TimeInterval) {
        lock.lock()
        value = value.addingTimeInterval(interval)
        lock.unlock()
    }
}

private func makeMCPTestCredentialStore() -> (store: MCPSharedCredentialStore, root: URL) {
    let root = FileManager.default.temporaryDirectory
        .appending(path: "PeriodicCredentialTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    return (
        MCPSharedCredentialStore(url: root.appending(path: "credential.json")),
        root
    )
}

private func issueFullMCPTestCredential(
    _ authorization: MCPAuthorizationService
) async throws -> (credential: MCPSharedCredential, token: String) {
    await authorization.setGlobalMode(.full)
    let issue = try await authorization.issueSharedCredential()
    return (issue.credential, issue.token)
}

struct MCPAccessPolicyTests {
    @Test func requestQuotaReopensOnlyExpiredSlots() async throws {
        let limiter = MCPRequestLimiter()
        let id = UUID()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        for index in 0..<120 {
            let time = start.addingTimeInterval(index == 0 ? 0 : 1)
            let rejection = await limiter.acquire(credentialID: id, now: time)
            try #require(rejection == nil)
            await limiter.release(credentialID: id)
        }
        let denied = await limiter.acquire(credentialID: id, now: start.addingTimeInterval(59.25))
        #expect(denied?.retryAfterMilliseconds == 750)
        let boundary = start.addingTimeInterval(60)
        #expect(await limiter.acquire(credentialID: id, now: boundary) == nil)
        await limiter.release(credentialID: id)
        let stillLimited = await limiter.acquire(credentialID: id, now: boundary)
        #expect(stillLimited?.retryAfterMilliseconds == 1_000)
        #expect(await limiter.acquire(credentialID: UUID(), now: boundary) == nil)
    }

    @Test func concurrencySlotReopensOnRelease() async {
        let limiter = MCPRequestLimiter()
        let id = UUID()
        for _ in 0..<4 {
            #expect(await limiter.acquire(credentialID: id) == nil)
        }
        let busy = await limiter.acquire(credentialID: id)
        #expect(busy?.retryAfterMilliseconds == 250)
        await limiter.release(credentialID: id)
        #expect(await limiter.acquire(credentialID: id) == nil)
    }

    @Test func globalReadOnlyRemovesWriteCapabilities() {
        let policy = MCPAccessPolicy(globalMode: .readOnly)

        #expect(policy.effectiveMode == .readOnly)
        #expect(
            policy.effectivePermissions
                == Set(MCPPermission.allCases.filter { !$0.requiresFullMode })
        )
        #expect(!MCPToolContracts.contract(for: .prepareUpdateSubscription).isAvailable(under: policy))
        #expect(MCPToolContracts.contract(for: .listPayments).isAvailable(under: policy))
    }

    @MainActor
    @Test func sharedCredentialPersistsDigestAndUsesGlobalAccessMode() async throws {
        let suiteName = "PeriodicTests.MCPAuthorization.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let credentialStore = makeMCPTestCredentialStore()
        defer { try? FileManager.default.removeItem(at: credentialStore.root) }
        let authorization = MCPAuthorizationService(
            defaults: MCPUserDefaults(defaults),
            credentialStore: credentialStore.store
        )
        let issued = try await authorization.issueSharedCredential()
        let persisted = try Data(contentsOf: credentialStore.store.url)
        #expect(!String(decoding: persisted, as: UTF8.self).contains(issued.token))
        await #expect(throws: MCPBusinessError.self) {
            _ = try await authorization.authenticate(bearerToken: issued.token + "-invalid")
        }

        let reloadedAuthorization = MCPAuthorizationService(
            defaults: MCPUserDefaults(defaults),
            credentialStore: credentialStore.store
        )
        let readOnly = try await reloadedAuthorization.authenticate(bearerToken: issued.token)
        #expect(readOnly.credential.id == issued.credential.id)
        #expect(readOnly.policy.effectiveMode == .readOnly)

        await reloadedAuthorization.setGlobalMode(.full)
        let full = try await reloadedAuthorization.reauthorize(
            credentialID: issued.credential.id,
            tool: .prepareCreateSubscription
        )
        #expect(full.policy.effectiveMode == .full)
        #expect(full.policy.effectivePermissions == Set(MCPPermission.allCases))

        try await reloadedAuthorization.revokeSharedCredential()
        await #expect(throws: MCPBusinessError.self) {
            _ = try await reloadedAuthorization.authenticate(bearerToken: issued.token)
        }
        #expect(try credentialStore.store.load()?.credential == nil)
    }

    @MainActor
    @Test func failedCredentialPersistenceDoesNotAdvanceMemoryState() async throws {
        let suiteName = "PeriodicTests.MCPPersistenceFailure.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let root = FileManager.default.temporaryDirectory
            .appending(path: "PeriodicCredentialFailureTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MCPSharedCredentialStore(
            url: root.appending(path: "credential.json"),
            writeData: { _, _ in throw POSIXError(.EIO) }
        )
        let authorization = MCPAuthorizationService(
            defaults: MCPUserDefaults(defaults),
            credentialStore: store
        )

        await #expect(throws: POSIXError.self) {
            _ = try await authorization.issueSharedCredential()
        }
        #expect(try await authorization.sharedCredential() == nil)
    }

    @Test func atomicCredentialWriteReportsDirectorySyncFailure() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "PeriodicDirectorySyncTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(throws: POSIXError.self) {
            try SecureAtomicFileWriter.write(
                Data("credential".utf8),
                to: root.appending(path: "credential.json"),
                createsParentDirectory: true,
                synchronizeDirectory: { _ in throw POSIXError(.EIO) }
            )
        }
    }

    @MainActor
    @Test func successfulAuthenticationSlidesExpiryWithoutRotatingToken() async throws {
        let suiteName = "PeriodicTests.MCPSlidingExpiry.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let clock = MCPTestClock(Date(timeIntervalSince1970: 2_000_000_000))
        let credentialStore = makeMCPTestCredentialStore()
        defer { try? FileManager.default.removeItem(at: credentialStore.root) }
        let authorization = MCPAuthorizationService(
            defaults: MCPUserDefaults(defaults),
            credentialStore: credentialStore.store,
            now: { clock.now() }
        )
        let issued = try await authorization.issueSharedCredential()

        clock.advance(6 * 24 * 60 * 60)
        let authenticated = try await authorization.authenticate(bearerToken: issued.token)
        #expect(
            authenticated.credential.expiresAt
                == clock.now().addingTimeInterval(MCPAuthorizationService.credentialLifetime)
        )

        let reloadedAfterUse = MCPAuthorizationService(
            defaults: MCPUserDefaults(defaults),
            credentialStore: credentialStore.store,
            now: { clock.now() }
        )
        let persistedAfterUse = try await reloadedAfterUse.authenticate(bearerToken: issued.token)
        #expect(persistedAfterUse.credential.expiresAt == authenticated.credential.expiresAt)

        clock.advance(MCPAuthorizationService.credentialLifetime + 1)
        do {
            _ = try await authorization.authenticate(bearerToken: issued.token)
            Issue.record("连续七天未使用的共享凭据必须过期")
        } catch let error as MCPBusinessError {
            #expect(error.code == .credentialExpired)
        }
        #expect(try await authorization.sharedCredential()?.expiredAt != nil)
    }

    @MainActor
    @Test func legacyOAuthStateIsRemovedOnce() async throws {
        let suiteName = "PeriodicTests.MCPLegacyAuthorization.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let credentialStore = makeMCPTestCredentialStore()
        defer { try? FileManager.default.removeItem(at: credentialStore.root) }
        defaults.set(Data([1, 2, 3]), forKey: PreferenceKey.mcpClients)
        defaults.set(Data([4, 5, 6]), forKey: PreferenceKey.mcpOAuthRegistrations)

        let authorization = MCPAuthorizationService(
            defaults: MCPUserDefaults(defaults),
            credentialStore: credentialStore.store
        )

        #expect(try await authorization.sharedCredential() == nil)
        #expect(defaults.data(forKey: PreferenceKey.mcpClients) == nil)
        #expect(defaults.data(forKey: PreferenceKey.mcpOAuthRegistrations) == nil)
        #expect(defaults.bool(forKey: PreferenceKey.completedMCPSharedCredentialMigration))
    }

    @MainActor
    @Test func userDefaultsSharedCredentialMigratesToSecureFile() async throws {
        let suiteName = "PeriodicTests.MCPSharedCredentialMigration.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let credentialStore = makeMCPTestCredentialStore()
        defer { try? FileManager.default.removeItem(at: credentialStore.root) }
        let legacy = MCPSharedCredential(
            id: UUID(),
            tokenDigest: Data(repeating: 7, count: 32),
            createdAt: .now,
            lastAccessedAt: nil,
            expiresAt: .now.addingTimeInterval(60),
            expiredAt: nil
        )
        defaults.set(try JSONEncoder().encode(legacy), forKey: PreferenceKey.mcpSharedCredential)

        let authorization = MCPAuthorizationService(
            defaults: MCPUserDefaults(defaults),
            credentialStore: credentialStore.store
        )

        #expect(try await authorization.sharedCredential()?.id == legacy.id)
        #expect(try credentialStore.store.load()?.credential?.id == legacy.id)
        #expect(defaults.data(forKey: PreferenceKey.mcpSharedCredential) == nil)
    }

    @Test func fullToolCatalogUsesGlobalCapabilitiesAndOmitsRemoteApproval() throws {
        let policy = MCPAccessPolicy(globalMode: .full)
        let tools = MCPToolCatalog.tools(for: policy)
        let names = Set(tools.map(\.name))

        #expect(names.contains(MCPToolName.searchSubscriptions.rawValue))
        #expect(names.contains(MCPToolName.listPayments.rawValue))
        #expect(names.contains(MCPToolName.prepareDeleteSubscriptions.rawValue))
        #expect(names.contains(MCPToolName.searchAppleIcons.rawValue))
        #expect(!names.contains("periodic_approve_operations"))
        #expect(!names.contains("periodic_reject_operations"))
        let iconSearch = try #require(
            tools.first { $0.name == MCPToolName.searchAppleIcons.rawValue }
        )
        let prepare = try #require(
            tools.first { $0.name == MCPToolName.prepareCreateSubscription.rawValue }
        )
        #expect(!iconSearch.idempotentHint)
        #expect(prepare.idempotentHint)
    }

    @Test func secureAtomicWriterReplacesPermissiveFileWithOwnerOnlyFile() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "PeriodicSecureWriterTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let target = root.appending(path: "credential.token")
        try Data("old".utf8).write(to: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: target.path)

        try SecureAtomicFileWriter.write(Data("new".utf8), to: target)

        try SecureAtomicFileWriter.verifyOwnerOnlyPermissions(at: target)
        #expect(try Data(contentsOf: target) == Data("new".utf8))
    }

    @MainActor
    @Test func failedCredentialWriteDoesNotInstallNewInMemoryCredential() async throws {
        let suiteName = "PeriodicTests.MCPCredentialFailure.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let root = FileManager.default.temporaryDirectory
            .appending(path: "PeriodicCredentialFailure-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("not a directory".utf8).write(to: root)
        let store = MCPSharedCredentialStore(
            url: root.appending(path: "credential.json")
        )
        let authorization = MCPAuthorizationService(
            defaults: MCPUserDefaults(defaults),
            credentialStore: store
        )

        await #expect(throws: (any Error).self) {
            _ = try await authorization.issueSharedCredential()
        }
        #expect(try await authorization.sharedCredential() == nil)
    }

    @Test func cursorRejectsDatasetAndQueryChanges() throws {
        let metadata = AutomationDatasetMetadata(id: UUID(), revision: 8)
        let cursor = MCPPageCursor(
            datasetID: metadata.id,
            datasetRevision: metadata.revision,
            credentialID: UUID(),
            toolName: .searchSubscriptions,
            querySignature: "active|updatedAt",
            nextOffset: 50
        )
        let encoded = try cursor.encoded()
        let decoded = try MCPPageCursor.decode(encoded)

        try decoded.validate(
            metadata: metadata,
            credentialID: cursor.credentialID,
            toolName: .searchSubscriptions,
            querySignature: "active|updatedAt"
        )
        #expect(throws: MCPBusinessError.self) {
            try decoded.validate(
                metadata: AutomationDatasetMetadata(id: metadata.id, revision: 9),
                credentialID: cursor.credentialID,
                toolName: .searchSubscriptions,
                querySignature: "active|updatedAt"
            )
        }
        #expect(throws: MCPBusinessError.self) {
            try decoded.validate(
                metadata: metadata,
                credentialID: cursor.credentialID,
                toolName: .searchSubscriptions,
                querySignature: "inactive|updatedAt"
            )
        }
    }

    @Test func mutationSchemasPublishDecimalMoneyAndFieldPatches() throws {
        let tools = MCPToolCatalog.tools(for: fullAccessPolicy)
        let createDescriptor = try #require(
            tools.first { $0.name == MCPToolName.prepareCreateSubscription.rawValue }
        )
        guard case .object(let createSchema) = createDescriptor.inputSchema,
              case .object(let createProperties)? = createSchema["properties"] else {
            Issue.record("创建订阅工具缺少 properties")
            return
        }
        #expect(createProperties["amount"] != nil)
        #expect(createProperties["amountMinor"] == nil)
        #expect(createProperties["accountLabel"] == nil)
        #expect(createProperties["managementURL"] == nil)
        #expect(createProperties["associations"] == nil)

        let updateDescriptor = try #require(
            tools.first { $0.name == MCPToolName.prepareUpdateSubscription.rawValue }
        )
        guard case .object(let updateSchema) = updateDescriptor.inputSchema,
              case .object(let updateProperties)? = updateSchema["properties"],
              case .object(let changesSchema)? = updateProperties["changes"],
              case .object(let changesProperties)? = changesSchema["properties"] else {
            Issue.record("更新订阅工具缺少 changes properties")
            return
        }
        #expect(changesProperties["name"] != nil)
        #expect(changesProperties["amount"] != nil)
        #expect(changesProperties["accountLabel"] == nil)
        #expect(changesProperties["managementURL"] == nil)
        #expect(changesProperties["associations"] == nil)

        let paymentDescriptor = try #require(
            tools.first { $0.name == MCPToolName.prepareCreatePayment.rawValue }
        )
        guard case .object(let paymentSchema) = paymentDescriptor.inputSchema,
              case .object(let paymentProperties)? = paymentSchema["properties"] else {
            Issue.record("新增付款工具缺少 properties")
            return
        }
        #expect(paymentProperties["kind"] == nil)
    }

    @Test func overviewSchemaDisclosesRatePolicy() throws {
        let descriptor = try #require(
            MCPToolCatalog.tools(for: fullAccessPolicy)
                .first { $0.name == MCPToolName.getOverview.rawValue }
        )
        guard case .object(let overviewSchema) = descriptor.inputSchema,
              case .object(let properties)? = overviewSchema["properties"] else {
            Issue.record("概览工具缺少 properties")
            return
        }
        #expect(properties["baseCurrency"] != nil)
        #expect(properties["ratePolicy"] != nil)
    }

    @MainActor
    @Test func subscriptionRelationshipAndAccessMetadataUseFixedReadDTO() async throws {
        let services = AppServices(inMemory: true)
        let childID = UUID()
        _ = try await services.subscriptionMutations.create(
            mcpAssociationSubscriptionInput(id: childID, name: "Child"),
            historyPolicy: .skipInitialPeriod
        )
        let parentID = UUID()
        let parentInput = mcpAssociationSubscriptionInput(id: parentID, name: "Parent")
            .replacingAssociationMetadata(
                accountLabel: "personal@example.com",
                managementURL: SubscriptionManagementURL(rawValue: "https://example.com/account"),
                associations: try SubscriptionAssociationPlan(childSubscriptionIDs: [childID])
            )
        _ = try await services.subscriptionMutations.create(
            parentInput,
            historyPolicy: .skipInitialPeriod
        )
        let parent = try await services.automationQueries.subscription(id: parentID).subscription
        let dto = MCPSubscriptionDTO(parent)
        #expect(dto.associations?.childSubscriptionIDs == [childID])
        #expect(dto.accountLabel == "personal@example.com")
        #expect(dto.managementURL == "https://example.com/account")

        let issued = try await services.mcpAuthorization.issueSharedCredential()
        let context = try await services.mcpAuthorization.authenticate(bearerToken: issued.token)
        let accountSearch = MCPSearchSubscriptionsInput(
            query: "personal@example.com",
            managementStates: nil,
            billingKinds: nil,
            categories: nil,
            sort: nil,
            direction: nil,
            pageSize: nil,
            cursor: nil
        )
        let search = try await services.mcpQueries.searchSubscriptions(
            accountSearch,
            context: context
        )
        #expect(search.items.map(\.id) == [parentID])

        let details = MCPMutationCoordinator(services: services).subscriptionDetails(parent)
        #expect(details.contains { $0.text == "账号标识：personal@example.com" })
        #expect(details.contains { $0.text == "管理网址：https://example.com/account" })
        #expect(details.contains { $0.text == "子订阅：\(childID.uuidString)" })
    }

    private func mcpAssociationSubscriptionInput(id: UUID, name: String) -> SubscriptionCreateInput {
        SubscriptionCreateInput(
            id: id,
            name: name,
            symbolName: "creditcard",
            iconResourceName: nil,
            iconURLString: nil,
            category: .other,
            managementState: .active,
            billingKind: .recurring,
            periodStart: nil,
            expiry: nil,
            cycleMonths: 1,
            money: Money(minorUnits: 100, currency: .cny),
            note: "",
            reminderEnabled: false
        )
    }

    private var fullAccessPolicy: MCPAccessPolicy {
        MCPAccessPolicy(globalMode: .full)
    }
}

struct MCPProposalRegistryTests {
    @Test func concurrentRegistrationsShareOnlyUnexpiredPendingSlots() async throws {
        let registry = MCPProposalRegistry()
        @Sendable func register(expiresAt: Date) async throws -> UUID {
            try await registry.register(
                credentialID: UUID(), tool: .prepareCreateSubscription, idempotencyKey: UUID(),
                payload: Data(), payloadDigest: "create", summary: "Create", beforeDetails: [],
                afterDetails: [], impactDetails: [], warnings: [], expiresAt: expiresAt
            ).operation.id
        }
        let expired = try await register(expiresAt: .now.addingTimeInterval(-1))
        let expiry = Date.now.addingTimeInterval(300)
        let executing = try await register(expiresAt: expiry)
        _ = try await registry.markExecuting(id: executing)
        let accepted = try await withThrowingTaskGroup(of: Bool.self) { group in
            for _ in 0..<104 {
                group.addTask {
                    do {
                        _ = try await register(expiresAt: expiry)
                        return true
                    } catch MCPProposalRegistry.RegistryError.queueFull {
                        return false
                    }
                }
            }
            var count = 0
            for try await success in group where success { count += 1 }
            return count
        }
        #expect(accepted == 100)
        #expect(try await registry.operation(id: expired).status == .expired)
        #expect(try await registry.operation(id: executing).status == .executing)
        #expect(await registry.pendingOperations().count == 100)
    }

    @Test func sameIdempotencyKeyReturnsSameOperationAndRejectsDifferentPayload() async throws {
        let registry = MCPProposalRegistry()
        let credentialID = UUID()
        let key = UUID()
        let first = try await registry.register(
            credentialID: credentialID,
            tool: .prepareCreateSubscription,
            idempotencyKey: key,
            payload: Data("first".utf8),
            payloadDigest: "digest-1",
            summary: "Create",
            beforeDetails: [],
            afterDetails: [],
            impactDetails: [],
            warnings: [],
            expiresAt: .now.addingTimeInterval(60)
        )

        let retry = try await registry.register(
            credentialID: credentialID,
            tool: .prepareCreateSubscription,
            idempotencyKey: key,
            payload: Data("first".utf8),
            payloadDigest: "digest-1",
            summary: "Create",
            beforeDetails: [],
            afterDetails: [],
            impactDetails: [],
            warnings: [],
            expiresAt: .now.addingTimeInterval(60)
        )
        #expect(first.wasCreated)
        #expect(!retry.wasCreated)
        #expect(retry.operation.id == first.operation.id)
        await #expect(throws: MCPProposalRegistry.RegistryError.idempotencyKeyReused) {
            _ = try await registry.register(
                credentialID: credentialID,
                tool: .prepareCreateSubscription,
                idempotencyKey: key,
                payload: Data("second".utf8),
                payloadDigest: "digest-2",
                summary: "Create",
                beforeDetails: [],
                afterDetails: [],
                impactDetails: [],
                warnings: [],
                expiresAt: .now.addingTimeInterval(60)
            )
        }
    }

    @Test func concurrentIdempotentRegistrationsCreateOnlyOneOperation() async throws {
        let registry = MCPProposalRegistry()
        let credentialID = UUID()
        let key = UUID()
        let operationIDs = try await withThrowingTaskGroup(of: UUID.self) { group in
            for _ in 0..<20 {
                group.addTask {
                    try await registry.register(
                        credentialID: credentialID,
                        tool: .prepareCreateSubscription,
                        idempotencyKey: key,
                        payload: Data("same".utf8),
                        payloadDigest: "same-digest",
                        summary: "Create",
                        beforeDetails: [],
                        afterDetails: [],
                        impactDetails: [],
                        warnings: [],
                        expiresAt: .now.addingTimeInterval(60)
                    ).operation.id
                }
            }
            var values: [UUID] = []
            for try await value in group {
                values.append(value)
            }
            return values
        }
        #expect(Set(operationIDs).count == 1)
        #expect(await registry.pendingOperations().count == 1)
    }

    @Test func awaitingOperationExpiresWithoutExecuting() async throws {
        let registry = MCPProposalRegistry()
        let registration = try await registry.register(
            credentialID: UUID(),
            tool: .prepareDeleteSubscriptions,
            idempotencyKey: UUID(),
            payload: Data(),
            payloadDigest: "expired",
            summary: "Delete",
            beforeDetails: [],
            afterDetails: [],
            impactDetails: [],
            warnings: [],
            expiresAt: .now.addingTimeInterval(-1)
        )
        let operation = registration.operation

        let refreshed = try await registry.operation(id: operation.id)
        #expect(refreshed.status == .expired)
        await #expect(throws: MCPProposalRegistry.RegistryError.invalidTransition) {
            _ = try await registry.markExecuting(id: operation.id)
        }
    }
}

@MainActor
struct MCPHTTPServerTests {
    @Test func sharedBearerCredentialConnectsAndOAuthRoutesStayRemoved() async throws {
        let suiteName = "PeriodicTests.MCP.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let services = AppServices(inMemory: true, defaults: defaults)
        #expect(services.initializationError == nil)
        let server = MCPHTTPServer(services: services)
        let port = 54_973
        let origin = "http://127.0.0.1:\(port)"
        let endpoint = try #require(URL(string: "\(origin)/mcp"))
        try await server.start(port: port)

        do {
            let unauthorized = modernMCPRequest(
                url: endpoint,
                method: "server/discover",
                id: 1
            )
            let (_, unauthorizedResponse) = try await URLSession.shared.data(for: unauthorized)
            let unauthorizedHTTP = try #require(unauthorizedResponse as? HTTPURLResponse)
            #expect(unauthorizedHTTP.statusCode == 401)
            #expect(
                unauthorizedHTTP.value(forHTTPHeaderField: "WWW-Authenticate")
                    == "Bearer realm=\"Periodic\""
            )

            for path in [
                "/.well-known/oauth-protected-resource/mcp",
                "/.well-known/oauth-authorization-server",
                "/oauth/register",
                "/oauth/authorize",
                "/oauth/authorize/status",
                "/oauth/token"
            ] {
                let url = try #require(URL(string: "\(origin)\(path)"))
                let (_, response) = try await URLSession.shared.data(from: url)
                #expect((response as? HTTPURLResponse)?.statusCode == 404)
            }

            let issued = try await services.mcpAuthorization.issueSharedCredential()
            let initializeRequest = standardInitializeRequest(
                url: endpoint,
                id: 2,
                bearerToken: issued.token
            )
            let (initializeData, initializeResponse) = try await URLSession.shared.data(
                for: initializeRequest
            )
            #expect((initializeResponse as? HTTPURLResponse)?.statusCode == 200)
            let initializeObject = try #require(
                JSONSerialization.jsonObject(with: initializeData) as? [String: Any]
            )
            let initializeResult = try #require(initializeObject["result"] as? [String: Any])
            #expect(
                initializeResult["protocolVersion"] as? String
                    == MCPProtocolRouter.legacyProtocolVersion
            )

            let invalidInitializeParams = [
                "{\"capabilities\":{},\"clientInfo\":{\"name\":\"PeriodicTests\",\"version\":\"1\"}}",
                "{\"protocolVersion\":1,\"capabilities\":{},\"clientInfo\":{\"name\":\"PeriodicTests\",\"version\":\"1\"}}",
                "{\"protocolVersion\":\"\(MCPProtocolRouter.legacyProtocolVersion)\",\"clientInfo\":{\"name\":\"PeriodicTests\",\"version\":\"1\"}}",
                "{\"protocolVersion\":\"\(MCPProtocolRouter.legacyProtocolVersion)\",\"capabilities\":[],\"clientInfo\":{\"name\":\"PeriodicTests\",\"version\":\"1\"}}",
                "{\"protocolVersion\":\"\(MCPProtocolRouter.legacyProtocolVersion)\",\"capabilities\":{}}",
                "{\"protocolVersion\":\"\(MCPProtocolRouter.legacyProtocolVersion)\",\"capabilities\":{},\"clientInfo\":{\"version\":\"1\"}}",
                "{\"protocolVersion\":\"\(MCPProtocolRouter.legacyProtocolVersion)\",\"capabilities\":{},\"clientInfo\":{\"name\":\"PeriodicTests\"}}",
                "{\"protocolVersion\":\"\(MCPProtocolRouter.legacyProtocolVersion)\",\"capabilities\":{},\"clientInfo\":{\"name\":1,\"version\":\"1\"}}"
            ]
            for (offset, paramsJSON) in invalidInitializeParams.enumerated() {
                let invalidRequest = makeInitializeRequest(
                    url: endpoint,
                    id: 20 + offset,
                    bearerToken: issued.token,
                    paramsJSON: paramsJSON
                )
                let (data, response) = try await URLSession.shared.data(for: invalidRequest)
                #expect((response as? HTTPURLResponse)?.statusCode == 400)
                let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
                let error = try #require(object["error"] as? [String: Any])
                #expect(error["code"] as? Int == -32602)
            }

            let unsupportedInitialize = makeInitializeRequest(
                url: endpoint,
                id: 40,
                bearerToken: issued.token,
                paramsJSON: "{\"protocolVersion\":\"2099-01-01\",\"capabilities\":{},\"clientInfo\":{\"name\":\"PeriodicTests\",\"version\":\"1\"}}"
            )
            let (unsupportedInitializeData, unsupportedInitializeResponse) = try await URLSession.shared.data(
                for: unsupportedInitialize
            )
            #expect((unsupportedInitializeResponse as? HTTPURLResponse)?.statusCode == 400)
            let unsupportedInitializeObject = try #require(
                JSONSerialization.jsonObject(with: unsupportedInitializeData) as? [String: Any]
            )
            let unsupportedInitializeError = try #require(
                unsupportedInitializeObject["error"] as? [String: Any]
            )
            #expect(unsupportedInitializeError["code"] as? Int == -32022)

            let standardListRequest = standardMCPRequest(
                url: endpoint,
                method: "tools/list",
                id: 3,
                bearerToken: issued.token
            )
            let (standardListData, standardListResponse) = try await URLSession.shared.data(
                for: standardListRequest
            )
            #expect((standardListResponse as? HTTPURLResponse)?.statusCode == 200)
            let standardListObject = try #require(
                JSONSerialization.jsonObject(with: standardListData) as? [String: Any]
            )
            #expect(standardListObject["result"] != nil)

            let wrongTokenRequest = modernMCPRequest(
                url: endpoint,
                method: "server/discover",
                id: 4,
                bearerToken: issued.token + "-wrong"
            )
            let (_, wrongTokenResponse) = try await URLSession.shared.data(for: wrongTokenRequest)
            #expect((wrongTokenResponse as? HTTPURLResponse)?.statusCode == 401)

            let discoverRequest = modernMCPRequest(
                url: endpoint,
                method: "server/discover",
                id: 5,
                bearerToken: issued.token
            )
            let (discoverData, discoverResponse) = try await URLSession.shared.data(
                for: discoverRequest
            )
            #expect((discoverResponse as? HTTPURLResponse)?.statusCode == 200)
            let discoverObject = try #require(
                JSONSerialization.jsonObject(with: discoverData) as? [String: Any]
            )
            #expect(discoverObject["result"] != nil)

            let listRequest = modernMCPRequest(
                url: endpoint,
                method: "tools/list",
                id: 6,
                bearerToken: issued.token
            )
            let (listData, listResponse) = try await URLSession.shared.data(for: listRequest)
            #expect((listResponse as? HTTPURLResponse)?.statusCode == 200)
            let listObject = try #require(
                JSONSerialization.jsonObject(with: listData) as? [String: Any]
            )
            let result = try #require(listObject["result"] as? [String: Any])
            let tools = try #require(result["tools"] as? [[String: Any]])
            #expect(
                tools.contains {
                    $0["name"] as? String == MCPToolName.searchSubscriptions.rawValue
                }
            )
            #expect(!tools.contains { ($0["name"] as? String)?.hasPrefix("periodic_prepare_") == true })
            #expect(result["ttlMs"] as? Int == 0)

            let unsupportedRequest = standardMCPRequest(
                url: endpoint,
                method: "tools/list",
                id: 7,
                bearerToken: issued.token,
                protocolVersion: "2099-01-01"
            )
            let (unsupportedData, unsupportedResponse) = try await URLSession.shared.data(
                for: unsupportedRequest
            )
            #expect((unsupportedResponse as? HTTPURLResponse)?.statusCode == 400)
            let unsupportedObject = try #require(
                JSONSerialization.jsonObject(with: unsupportedData) as? [String: Any]
            )
            let unsupportedError = try #require(unsupportedObject["error"] as? [String: Any])
            let unsupportedDetails = try #require(unsupportedError["data"] as? [String: Any])
            #expect(
                unsupportedDetails["supported"] as? [String]
                    == [MCPProtocolRouter.protocolVersion, MCPProtocolRouter.legacyProtocolVersion]
            )

            try await services.mcpAuthorization.revokeSharedCredential()
            let (_, revokedResponse) = try await URLSession.shared.data(for: discoverRequest)
            #expect((revokedResponse as? HTTPURLResponse)?.statusCode == 401)
        } catch {
            await server.stop()
            throw error
        }
        await server.stop()
    }

    private func standardInitializeRequest(
        url: URL,
        id: Int,
        bearerToken: String
    ) -> URLRequest {
        makeInitializeRequest(
            url: url,
            id: id,
            bearerToken: bearerToken,
            paramsJSON: "{\"protocolVersion\":\"\(MCPProtocolRouter.legacyProtocolVersion)\",\"capabilities\":{},\"clientInfo\":{\"name\":\"PeriodicTests\",\"version\":\"1\"}}"
        )
    }

    private func makeInitializeRequest(
        url: URL,
        id: Int,
        bearerToken: String,
        paramsJSON: String
    ) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        request.httpBody = Data(
            "{\"jsonrpc\":\"2.0\",\"id\":\(id),\"method\":\"initialize\",\"params\":\(paramsJSON)}".utf8
        )
        return request
    }

    private func standardMCPRequest(
        url: URL,
        method: String,
        id: Int,
        bearerToken: String,
        protocolVersion: String = MCPProtocolRouter.legacyProtocolVersion
    ) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(
            protocolVersion,
            forHTTPHeaderField: "MCP-Protocol-Version"
        )
        request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        request.httpBody = Data(
            """
            {"jsonrpc":"2.0","id":\(id),"method":"\(method)","params":{}}
            """.utf8
        )
        return request
    }

    private func modernMCPRequest(
        url: URL,
        method: String,
        id: Int,
        bearerToken: String? = nil
    ) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(
            MCPProtocolRouter.protocolVersion,
            forHTTPHeaderField: "MCP-Protocol-Version"
        )
        request.setValue(method, forHTTPHeaderField: "Mcp-Method")
        if let bearerToken {
            request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = Data(
            """
            {"jsonrpc":"2.0","id":\(id),"method":"\(method)","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"\(MCPProtocolRouter.protocolVersion)","io.modelcontextprotocol/clientInfo":{"name":"PeriodicTests","version":"1"},"io.modelcontextprotocol/clientCapabilities":{}}}}
            """.utf8
        )
        return request
    }
}
@MainActor
struct MCPMutationIntegrationTests {
    @Test func createSubscriptionWritesOnlyAfterApproval() async throws {
        let suiteName = "PeriodicTests.MCPMutation.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let services = AppServices(inMemory: true, defaults: defaults)
        #expect(services.initializationError == nil)
        await services.mcpAuthorization.setGlobalMode(.full)
        let (_, token) = try await issueFullMCPTestCredential(
            services.mcpAuthorization
        )
        let context = try await services.mcpAuthorization.authenticate(bearerToken: token)
        let toolService = MCPToolCallService(services: services)
        let response = try await toolService.call(
            tool: .prepareCreateSubscription,
            arguments: [
                "idempotencyKey": .string(UUID().uuidString),
                "name": .string("MCP Created"),
                "billingKind": .string("recurring"),
                "periodStart": .string("2026-11-01"),
                "expiry": .string("2026-12-01"),
                "cycleMonths": .int(1),
                "amount": .string("12.34"),
                "currency": .string("CNY")
            ],
            context: context,
            bearerToken: token
        )
        guard case .object(let envelope) = response,
              case .object(let prepared)? = envelope["data"],
              case .string(let rawOperationID)? = prepared["operationID"],
              let operationID = UUID(uuidString: rawOperationID) else {
            Issue.record("prepare 未返回 operationID")
            return
        }
        let beforeApproval = try await services.automationQueries.subscriptions().subscriptions
        #expect(!beforeApproval.contains { $0.name == "MCP Created" })

        async let first = try? services.mcpMutations.approve(id: operationID)
        async let second = try? services.mcpMutations.approve(id: operationID)
        let attempts = await [first, second]
        #expect(attempts.compactMap { $0 }.map(\.status) == [.committed])
        let receipt = try await services.mcpMutations.operation(id: operationID, credentialID: context.credential.id)
        #expect(receipt.status == .committed)
        let afterApproval = try await services.automationQueries.subscriptions().subscriptions
        let created = try #require(afterApproval.first { $0.name == "MCP Created" })
        #expect(afterApproval.count(where: { $0.name == "MCP Created" }) == 1)
        #expect(created.money == Money(minorUnits: 1_234, currency: .cny))
    }

    @Test func updateSubscriptionPreservesReadOnlyAccessMetadataAndRelationships() async throws {
        func input(id: UUID, name: String) -> SubscriptionCreateInput {
            SubscriptionCreateInput(
                id: id,
                name: name,
                symbolName: "creditcard",
                iconResourceName: nil,
                iconURLString: nil,
                category: .other,
                managementState: .active,
                billingKind: .recurring,
                periodStart: nil,
                expiry: nil,
                cycleMonths: 1,
                money: Money(minorUnits: 500, currency: .cny),
                note: "",
                reminderEnabled: false
            )
        }

        let suiteName = "PeriodicTests.MCPReadOnlyMetadata.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let services = AppServices(inMemory: true, defaults: defaults)
        let childID = UUID()
        _ = try await services.subscriptionMutations.create(
            input(id: childID, name: "Child"),
            historyPolicy: .skipInitialPeriod
        )
        let parentID = UUID()
        let parentInput = input(id: parentID, name: "Parent").replacingAssociationMetadata(
            accountLabel: "owner@example.com",
            managementURL: SubscriptionManagementURL(rawValue: "https://example.com/manage"),
            associations: try SubscriptionAssociationPlan(childSubscriptionIDs: [childID])
        )
        _ = try await services.subscriptionMutations.create(
            parentInput,
            historyPolicy: .skipInitialPeriod
        )
        let current = try await services.automationQueries.subscription(id: parentID).subscription

        await services.mcpAuthorization.setGlobalMode(.full)
        let (credential, token) = try await issueFullMCPTestCredential(
            services.mcpAuthorization
        )
        let context = try await services.mcpAuthorization.authenticate(bearerToken: token)
        let response = try await MCPToolCallService(services: services).call(
            tool: .prepareUpdateSubscription,
            arguments: [
                "idempotencyKey": .string(UUID().uuidString),
                "subscriptionID": .string(parentID.uuidString),
                "expectedRevision": .string(String(current.revision)),
                "historyPolicy": .string("currentOnly"),
                "changes": .object(["name": .string("Renamed Parent")])
            ],
            context: context,
            bearerToken: token
        )
        let preparedID = try operationID(from: response)
        let prepared = try await services.mcpMutations.operation(
            id: preparedID,
            credentialID: credential.id
        )
        for details in [prepared.beforeDetails, prepared.afterDetails] {
            #expect(details.contains("账号标识：owner@example.com"))
            #expect(details.contains("管理网址：https://example.com/manage"))
            #expect(details.contains("子订阅：\(childID.uuidString)"))
        }

        _ = try await services.mcpMutations.approve(id: preparedID)
        let updated = try await services.automationQueries.subscription(id: parentID).subscription
        #expect(updated.name == "Renamed Parent")
        #expect(updated.accountLabel == "owner@example.com")
        #expect(updated.managementURL?.rawValue == "https://example.com/manage")
        #expect(updated.associations?.childSubscriptionIDs == [childID])
    }

    @Test func recurringSubscriptionAllowsOnlyOneKnownBoundaryDate() async throws {
        let suiteName = "PeriodicTests.MCPPartialDate.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let services = AppServices(inMemory: true, defaults: defaults)
        await services.mcpAuthorization.setGlobalMode(.full)
        let (_, token) = try await issueFullMCPTestCredential(
            services.mcpAuthorization
        )
        let context = try await services.mcpAuthorization.authenticate(bearerToken: token)
        let toolService = MCPToolCallService(services: services)

        let response = try await toolService.call(
            tool: .prepareCreateSubscription,
            arguments: [
                "idempotencyKey": .string(UUID().uuidString),
                "name": .string("Known Expiry Only"),
                "billingKind": .string("recurring"),
                "expiry": .string("2026-12-01"),
                "cycleMonths": .int(1),
                "amount": .string("9.99"),
                "currency": .string("CNY")
            ],
            context: context,
            bearerToken: token
        )
        let receipt = try await services.mcpMutations.approve(id: try operationID(from: response))
        #expect(receipt.status == .committed)
        let created = try #require(
            try await services.automationQueries.subscriptions().subscriptions
                .first { $0.name == "Known Expiry Only" }
        )
        #expect(created.periodStart == nil)
        let expectedExpiry = try LocalDate(iso8601Text: "2026-12-01")
        #expect(created.expiry == expectedExpiry)
    }

    @Test func lifetimeSubscriptionClearsRecurringOnlyFields() async throws {
        let suiteName = "PeriodicTests.MCPLifetime.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let services = AppServices(inMemory: true, defaults: defaults)
        await services.mcpAuthorization.setGlobalMode(.full)
        let (credential, token) = try await issueFullMCPTestCredential(
            services.mcpAuthorization
        )
        let context = try await services.mcpAuthorization.authenticate(bearerToken: token)
        let toolService = MCPToolCallService(services: services)

        let response = try await toolService.call(
            tool: .prepareCreateSubscription,
            arguments: [
                "idempotencyKey": .string(UUID().uuidString),
                "name": .string("Lifetime"),
                "billingKind": .string("lifetime"),
                "expiry": .string("2026-12-01"),
                "cycleMonths": .int(12),
                "amount": .string("99"),
                "currency": .string("CNY"),
                "reminderEnabled": .bool(true),
                "automaticallyRenews": .bool(true)
            ],
            context: context,
            bearerToken: token
        )
        let operationID = try operationID(from: response)
        let prepared = try await services.mcpMutations.operation(
            id: operationID,
            credentialID: credential.id
        )
        #expect(!prepared.warnings.isEmpty)
        _ = try await services.mcpMutations.approve(id: operationID)
        let created = try #require(
            try await services.automationQueries.subscriptions().subscriptions
                .first { $0.name == "Lifetime" }
        )
        #expect(created.expiry == nil)
        #expect(created.cycleMonths == nil)
        #expect(!created.reminderEnabled)
        #expect(!created.automaticallyRenews)
    }

    @Test func ordinaryPaymentProposalAlwaysCreatesManualPayment() async throws {
        let suiteName = "PeriodicTests.MCPManualPayment.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let services = AppServices(inMemory: true, defaults: defaults)
        let subscriptionID = UUID()
        _ = try await services.subscriptionMutations.create(
            SubscriptionCreateInput(
                id: subscriptionID,
                name: "Payment Owner",
                symbolName: "creditcard",
                iconResourceName: nil,
                iconURLString: nil,
                category: .other,
                managementState: .active,
                billingKind: .recurring,
                periodStart: nil,
                expiry: try LocalDate(iso8601Text: "2026-12-01"),
                cycleMonths: 1,
                money: Money(minorUnits: 1_000, currency: .cny),
                note: "",
                reminderEnabled: false
            ),
            historyPolicy: .skipInitialPeriod
        )
        await services.mcpAuthorization.setGlobalMode(.full)
        let (_, token) = try await issueFullMCPTestCredential(
            services.mcpAuthorization
        )
        let context = try await services.mcpAuthorization.authenticate(bearerToken: token)
        let subscription = try await services.automationQueries.subscription(id: subscriptionID).subscription
        let toolService = MCPToolCallService(services: services)

        let response = try await toolService.call(
            tool: .prepareCreatePayment,
            arguments: [
                "idempotencyKey": .string(UUID().uuidString),
                "subscriptionID": .string(subscriptionID.uuidString),
                "expectedSubscriptionRevision": .string(String(subscription.revision)),
                "paymentDate": .string("2026-11-01"),
                "amount": .string("10"),
                "currency": .string("CNY"),
                "note": .string("Private payment note")
            ],
            context: context,
            bearerToken: token
        )
        _ = try await services.mcpMutations.approve(id: try operationID(from: response))
        let payment = try #require(
            try await services.automationQueries.payments(subscriptionID: subscriptionID).first
        )
        #expect(payment.kind == .manual)

        let current = try await services.automationQueries.subscription(id: subscriptionID).subscription
        let prepared = try await toolService.call(
            tool: .prepareUpdatePayment,
            arguments: [
                "idempotencyKey": .string(UUID().uuidString),
                "subscriptionID": .string(subscriptionID.uuidString),
                "paymentID": .string(payment.id.uuidString),
                "expectedSubscriptionRevision": .string(String(current.revision)),
                "expectedPaymentRevision": .string(String(payment.revision)),
                "changes": .object(["amount": .string("11")])
            ],
            context: context,
            bearerToken: token
        )
        let id = try operationID(from: prepared)
        let receipt = try await toolService.call(
            tool: .getOperation,
            arguments: ["operationID": .string(id.uuidString)],
            context: context,
            bearerToken: token
        )
        for response in [prepared, receipt] {
            let data = try pageData(from: response)
            let encoded = String(decoding: try JSONEncoder().encode(response), as: UTF8.self)
            #expect(encoded.contains("Private payment note"))
            #expect(encoded.contains("Payment Owner"))
            #expect(data["beforeDetails"] != .array([]))
        }
        let native = try await services.mcpMutations.operation(
            id: id,
            credentialID: context.credential.id
        )
        #expect(native.beforeDetails.contains { $0.contains("Private payment note") })
    }

    @Test func accessModeDowngradeRejectsPendingProposal() async throws {
        let suiteName = "PeriodicTests.MCPDowngrade.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let services = AppServices(inMemory: true, defaults: defaults)
        await services.mcpAuthorization.setGlobalMode(.full)
        let (credential, token) = try await issueFullMCPTestCredential(
            services.mcpAuthorization
        )
        let context = try await services.mcpAuthorization.authenticate(bearerToken: token)
        let response = try await MCPToolCallService(services: services).call(
            tool: .prepareCreateSubscription,
            arguments: [
                "idempotencyKey": .string(UUID().uuidString),
                "name": .string("Rejected After Downgrade"),
                "billingKind": .string("recurring"),
                "cycleMonths": .int(1),
                "amount": .string("1"),
                "currency": .string("CNY")
            ],
            context: context,
            bearerToken: token
        )
        let operationID = try operationID(from: response)

        await services.mcpAuthorization.setGlobalMode(.readOnly)

        let operation = try await services.mcpMutations.operation(
            id: operationID,
            credentialID: credential.id
        )
        #expect(operation.status == .rejected)
        #expect(operation.rejectionReason == MCPBusinessErrorCode.accessModeDowngraded.rawValue)
        await #expect(throws: MCPBusinessError.self) {
            _ = try await services.mcpMutations.approve(id: operationID)
        }
        let subscriptions = try await services.automationQueries.subscriptions().subscriptions
        #expect(!subscriptions.contains { $0.name == "Rejected After Downgrade" })
    }


    @Test func nativeBatchDecisionUsesOnlyCapturedOperationIDs() async throws {
        let suiteName = "PeriodicTests.MCPNativeBatch.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let services = AppServices(inMemory: true, defaults: defaults)
        await services.mcpAuthorization.setGlobalMode(.full)
        let (_, token) = try await issueFullMCPTestCredential(services.mcpAuthorization)
        let context = try await services.mcpAuthorization.authenticate(bearerToken: token)
        let toolService = MCPToolCallService(services: services)

        let capturedResponse = try await toolService.call(
            tool: .prepareCreateTemplateCategory,
            arguments: [
                "idempotencyKey": .string(UUID().uuidString),
                "name": .string("Captured")
            ],
            context: context,
            bearerToken: token
        )
        let captured = try operationID(from: capturedResponse)
        let arrivedLaterResponse = try await toolService.call(
            tool: .prepareCreateTemplateCategory,
            arguments: [
                "idempotencyKey": .string(UUID().uuidString),
                "name": .string("Arrived Later")
            ],
            context: context,
            bearerToken: token
        )
        let arrivedLater = try operationID(from: arrivedLaterResponse)
        await services.mcpServer.refreshPendingOperations()

        let results = await services.mcpServer.rejectPending(operationIDs: [captured])
        #expect(results.map(\.operationID) == [captured])
        #expect(results.map(\.status) == [.rejected])
        #expect(try await services.mcpMutations.operation(
            id: captured,
            credentialID: context.credential.id
        ).status == .rejected)
        #expect(try await services.mcpMutations.operation(
            id: arrivedLater,
            credentialID: context.credential.id
        ).status == .awaitingUserConfirmation)
    }

    @Test func executingRevisionConflictIsReportedAsConflicted() async throws {
        let registry = MCPProposalRegistry()
        let operation = try await registry.register(
            credentialID: UUID(),
            tool: .prepareUpdateTemplateCategory,
            idempotencyKey: UUID(),
            payload: Data(),
            payloadDigest: "conflict",
            summary: "Update",
            beforeDetails: [],
            afterDetails: [],
            impactDetails: [],
            warnings: [],
            expiresAt: .now.addingTimeInterval(60)
        ).operation
        _ = try await registry.markExecuting(id: operation.id)
        let conflicted = try await registry.conflict(
            id: operation.id,
            from: .executing,
            code: .revisionConflict,
            message: "revision changed"
        )

        #expect(conflicted.status == .conflicted)
        #expect(conflicted.errorCode == .revisionConflict)
    }

    @Test func missingSubscriptionQueryReturnsEntityNotFound() async throws {
        let services = AppServices(inMemory: true)
        let (_, token) = try await issueFullMCPTestCredential(services.mcpAuthorization)
        let context = try await services.mcpAuthorization.authenticate(bearerToken: token)

        do {
            _ = try await MCPToolCallService(services: services).call(
                tool: .getSubscription,
                arguments: ["subscriptionID": .string(UUID().uuidString)],
                context: context,
                bearerToken: token
            )
            Issue.record("不存在订阅查询应失败。")
        } catch let error as MCPBusinessError {
            #expect(error.code == .entityNotFound)
        }
    }

    @Test func renewalNotDueMapsToStableBusinessError() {
        let services = AppServices(inMemory: true)
        let error = services.mcpMutations.map(SubscriptionRenewalRule.RuleError.notDue)
        #expect(error.code == .renewalNotDue)
    }

    @Test func debugAndReleaseUseDifferentDefaultMCPPorts() {
        #expect(MCPServerController.defaultPort(bundleIdentifier: "local.lhg.Periodic.dev") == 49_374)
        #expect(MCPServerController.defaultPort(bundleIdentifier: "local.lhg.Periodic") == 49_373)
        #expect(MCPServerController.defaultPort(bundleIdentifier: nil) == 49_373)
    }

    @Test func categoryDeletionRejectsReplacedReferenceEvenWhenCountsMatch() async throws {
        let suiteName = "PeriodicTests.MCPDeletionImpact.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let services = AppServices(inMemory: true, defaults: defaults)
        await services.mcpAuthorization.setGlobalMode(.full)
        let (credential, token) = try await issueFullMCPTestCredential(services.mcpAuthorization)
        let context = try await services.mcpAuthorization.authenticate(bearerToken: token)
        let categoryID = UUID()
        try await services.templateMutations.saveCategory(.init(id: categoryID, expectedRevision: nil, name: "Category"))
        func addTemplate(name: String) async throws -> UUID {
            let id = UUID()
            try await services.templateMutations.saveTemplate(.init(
                id: id, expectedRevision: nil, name: name, aliases: [], category: .other,
                customCategoryID: categoryID, symbolName: "creditcard", iconResourceName: nil,
                iconURLString: nil, suggestedBillingKind: .recurring, suggestedCycleMonths: 1,
                suggestedMoney: nil, currency: .cny
            ))
            return id
        }
        let first = try await addTemplate(name: "Original reference")
        let response = try await MCPToolCallService(services: services).call(
            tool: .prepareDeleteTemplateCategory,
            arguments: [
                "idempotencyKey": .string(UUID().uuidString),
                "categoryID": .string(categoryID.uuidString), "expectedRevision": .string("1")
            ],
            context: context, bearerToken: token
        )
        let id = try operationID(from: response)
        try await services.templateMutations.deleteTemplate(id: first, expectedRevision: 1)
        let second = try await addTemplate(name: "New reference")

        await #expect(throws: MCPBusinessError.self) { _ = try await services.mcpMutations.approve(id: id) }
        let receipt = try await services.mcpMutations.operation(id: id, credentialID: credential.id)
        #expect(receipt.errorCode == .revisionConflict)
        #expect(try await services.automationQueries.categories().map(\.id) == [categoryID])
        let templates = try await services.automationQueries.templates().templates
        #expect(templates.first { $0.key == .user(second) }?.customCategoryID == categoryID)

        let pending = try await MCPToolCallService(services: services).call(
            tool: .prepareCreateTemplateCategory,
            arguments: ["idempotencyKey": .string(UUID().uuidString), "name": .string("Pending")],
            context: context, bearerToken: token
        )
        let pendingID = try operationID(from: pending)
        let mixed = await services.mcpServer.rejectPending(operationIDs: [id, pendingID])
        #expect(mixed.map(\.operationID) == [id, pendingID])
        #expect(mixed.map(\.status) == [.conflicted, .rejected])
        #expect(mixed.first?.error?.code == .operationRejected)
        #expect(mixed.last?.error == nil)
    }

    @Test func committedDeletionCanBeRetriedWithTheOriginalRequest() async throws {
        let suiteName = "PeriodicTests.MCPRetry.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let services = AppServices(inMemory: true, defaults: defaults)
        await services.mcpAuthorization.setGlobalMode(.full)
        let (_, token) = try await issueFullMCPTestCredential(services.mcpAuthorization)
        let context = try await services.mcpAuthorization.authenticate(bearerToken: token)
        let tools = MCPToolCallService(services: services)
        let categoryID = UUID()
        try await services.templateMutations.saveCategory(.init(id: categoryID, expectedRevision: nil, name: "Retry"))
        let arguments: [String: MCPJSONValue] = [
            "idempotencyKey": .string(UUID().uuidString),
            "categoryID": .string(categoryID.uuidString), "expectedRevision": "1"
        ]
        let prepared = try await tools.call(
            tool: .prepareDeleteTemplateCategory, arguments: arguments, context: context, bearerToken: token
        )
        let id = try operationID(from: prepared)
        _ = try await services.mcpMutations.approve(id: id)
        let retried = try await tools.call(
            tool: .prepareDeleteTemplateCategory, arguments: arguments, context: context, bearerToken: token
        )
        #expect(try operationID(from: retried) == id)
        #expect(try pageData(from: retried)["status"] == "committed")
        #expect(try await services.automationQueries.categories().isEmpty)
    }

    @Test func staleDatasetRevisionRollsBackAStoreWrite() async throws {
        let services = AppServices(inMemory: true)
        let baseline = try await services.automationQueries.datasetRevision()
        let firstID = UUID()
        try await services.templateMutations.saveCategory(.init(id: firstID, expectedRevision: nil, name: "First"))

        await #expect(throws: DatasetRevisionPersistence.WriteError.self) {
            try await DatasetRevisionPersistence.$expectedWriteRevision.withValue(baseline) {
                try await services.templateMutations.saveCategory(.init(id: UUID(), expectedRevision: nil, name: "Stale"))
            }
        }
        #expect(try await services.automationQueries.categories().map(\.id) == [firstID])
        #expect(try await services.automationQueries.datasetRevision() == baseline + 1)
    }

    @Test func resetDoesNotReuseOverrideRevision() async throws {
        let services = AppServices(inMemory: true)
        let store = try #require(services.builtinTemplateCategoryStore)
        let key = "test-override"
        try await store.assign(.builtin(.other), toBuiltinTemplate: key, expectedRevision: nil)
        let original = try #require(try await store.fetchAssignmentRecords().first)
        try await store.resetBuiltinTemplate(key: key, expectedRevision: original.revision)
        try await store.assign(.builtin(.other), toBuiltinTemplate: key, expectedRevision: nil)

        await #expect(throws: BuiltinTemplateCategoryStore.StoreError.self) {
            try await store.resetBuiltinTemplate(key: key, expectedRevision: original.revision)
        }
        #expect(try await store.fetchAssignmentRecords().map(\.templateKey) == [key])
    }

    @Test func toolSchemaRejectsUnknownNestedPatchFields() async throws {
        let suiteName = "PeriodicTests.MCPSchema.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let services = AppServices(inMemory: true, defaults: defaults)
        let credential = try await services.mcpAuthorization.issueSharedCredential()
        let context = try await services.mcpAuthorization.authenticate(bearerToken: credential.token)
        do {
            _ = try await MCPToolCallService(services: services).call(
                tool: .searchSubscriptions, arguments: ["pageSzie": 20],
                context: context, bearerToken: credential.token
            )
            Issue.record("未知筛选参数应被拒绝")
        } catch let error as MCPBusinessError {
            #expect(error.code == .invalidFieldValue)
        }
        #expect(throws: MCPBusinessError.self) {
            try MCPToolCatalog.validate(tool: .prepareUpdateTemplateCategory, arguments: [
                "idempotencyKey": .string(UUID().uuidString), "categoryID": .string(UUID().uuidString),
                "expectedRevision": "1", "changes": .object(["naem": "Typo"])
            ])
        }
    }

    @Test func subscriptionSearchUsesSignedPagedCursor() async throws {
        let suiteName = "PeriodicTests.MCPPaging.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let services = AppServices(inMemory: true, defaults: defaults)
        for name in ["A", "B", "C"] {
            _ = try await services.subscriptionMutations.create(
                SubscriptionCreateInput(
                    id: UUID(),
                    name: name,
                    symbolName: "creditcard",
                    iconResourceName: nil,
                    iconURLString: nil,
                    category: .other,
                    managementState: .active,
                    billingKind: .recurring,
                    periodStart: nil,
                    expiry: nil,
                    cycleMonths: 1,
                    money: Money(minorUnits: 100, currency: .cny),
                    note: "",
                    reminderEnabled: false
                ),
                historyPolicy: .skipInitialPeriod
            )
        }
        let (_, token) = try await issueFullMCPTestCredential(
            services.mcpAuthorization
        )
        let context = try await services.mcpAuthorization.authenticate(bearerToken: token)
        let toolService = MCPToolCallService(services: services)
        let first = try await toolService.call(
            tool: .searchSubscriptions,
            arguments: [
                "sort": .string("name"),
                "direction": .string("ascending"),
                "pageSize": .int(1)
            ],
            context: context,
            bearerToken: token
        )
        let firstData = try pageData(from: first)
        guard case .string(let cursor)? = firstData["nextCursor"] else {
            Issue.record("第一页缺少 nextCursor")
            return
        }
        let second = try await toolService.call(
            tool: .searchSubscriptions,
            arguments: [
                "sort": .string("name"),
                "direction": .string("ascending"),
                "pageSize": .int(1),
                "cursor": .string(cursor)
            ],
            context: context,
            bearerToken: token
        )
        let secondData = try pageData(from: second)
        guard case .array(let firstItems)? = firstData["items"],
              case .array(let secondItems)? = secondData["items"] else {
            Issue.record("分页结果缺少 items")
            return
        }
        #expect(firstItems.count == 1)
        #expect(secondItems.count == 1)
        #expect(firstItems != secondItems)
    }

    private func operationID(from response: MCPJSONValue) throws -> UUID {
        guard case .object(let envelope) = response,
              case .object(let prepared)? = envelope["data"],
              case .string(let rawOperationID)? = prepared["operationID"],
              let operationID = UUID(uuidString: rawOperationID) else {
            throw MCPBusinessError(.internalError, message: "prepare 未返回 operationID")
        }
        return operationID
    }

    private func pageData(from response: MCPJSONValue) throws -> [String: MCPJSONValue] {
        guard case .object(let envelope) = response,
              case .object(let data)? = envelope["data"] else {
            throw MCPBusinessError(.internalError, message: "查询未返回分页数据")
        }
        return data
    }
}
