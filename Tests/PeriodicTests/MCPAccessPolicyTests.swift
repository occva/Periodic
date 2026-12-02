import CryptoKit
import Foundation
import Testing
@testable import Periodic

private func issueFullMCPTestCredential(
    _ authorization: MCPAuthorizationService
) async throws -> (credential: MCPClientRecord, token: String) {
    let issued = try await authorization.issueCredential(
        name: "Periodic Tests",
        mode: .full,
        permissions: Set(MCPPermission.allCases)
    )
    return (issued.client, issued.token)
}

struct MCPAccessPolicyTests {
    @Test func globalReadOnlyDowngradesFullClientAndRemovesWriteScopes() {
        let policy = MCPAccessPolicy(
            globalMode: .readOnly,
            clientMode: .full,
            permissions: [.recordsRead, .paymentsRead, .recordsPropose, .destructivePropose]
        )

        #expect(policy.effectiveMode == .readOnly)
        #expect(policy.effectivePermissions == [.recordsRead, .paymentsRead])
        #expect(!MCPToolContracts.contract(for: .prepareUpdateSubscription).isAvailable(under: policy))
        #expect(MCPToolContracts.contract(for: .listPayments).isAvailable(under: policy))
    }

    @MainActor
    @Test func oauthCredentialUsesClientPermissionsAndGlobalAccessMode() async throws {
        let suiteName = "PeriodicTests.MCPAuthorization.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let authorization = MCPAuthorizationService(defaults: MCPUserDefaults(defaults))
        let (credential, token) = try await issueFullMCPTestCredential(authorization)
        let persistedClients = try #require(defaults.data(forKey: PreferenceKey.mcpClients))
        #expect(!String(decoding: persistedClients, as: UTF8.self).contains(token))
        await #expect(throws: MCPBusinessError.self) {
            _ = try await authorization.authenticate(bearerToken: token + "-invalid")
        }

        let reloadedAuthorization = MCPAuthorizationService(defaults: MCPUserDefaults(defaults))
        let readOnly = try await reloadedAuthorization.authenticate(bearerToken: token)
        #expect(readOnly.policy.effectiveMode == .readOnly)
        #expect(
            readOnly.policy.effectivePermissions
                == Set(MCPPermission.allCases.filter { !$0.requiresFullMode })
        )

        await reloadedAuthorization.setGlobalMode(.full)
        let full = try await reloadedAuthorization.reauthorize(
            clientID: credential.id,
            tool: .prepareCreateSubscription
        )
        #expect(full.policy.effectiveMode == .full)
        #expect(full.policy.effectivePermissions == Set(MCPPermission.allCases))

        try await reloadedAuthorization.revokeClient(id: credential.id)
        await #expect(throws: MCPBusinessError.self) {
            _ = try await reloadedAuthorization.authenticate(bearerToken: token)
        }
    }

    @MainActor
    @Test func credentialWithoutDigestIsRemovedInsteadOfMigrated() async throws {
        let suiteName = "PeriodicTests.MCPLegacyAuthorization.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let legacy = MCPClientRecord(
            id: UUID(),
            name: "Legacy",
            mode: .full,
            permissions: Set(MCPPermission.allCases),
            isEnabled: true,
            authorizationKind: .oauth,
            tokenDigest: nil,
            createdAt: .now,
            lastAccessedAt: nil
        )
        defaults.set(
            try JSONEncoder().encode([legacy]),
            forKey: PreferenceKey.mcpClients
        )
        let authorization = MCPAuthorizationService(defaults: MCPUserDefaults(defaults))

        #expect(try await authorization.clientRecords().isEmpty)
        await #expect(throws: MCPBusinessError.self) {
            _ = try await authorization.authenticate(bearerToken: "invalid")
        }
    }

    @Test func fullToolCatalogRequiresEverySensitiveScope() {
        let policy = MCPAccessPolicy(
            globalMode: .full,
            clientMode: .full,
            permissions: [.recordsRead, .recordsPropose]
        )
        let names = Set(MCPToolCatalog.tools(for: policy).map(\.name))

        #expect(names.contains(MCPToolName.searchSubscriptions.rawValue))
        #expect(names.contains(MCPToolName.prepareUpdateSubscription.rawValue))
        #expect(!names.contains(MCPToolName.listPayments.rawValue))
        #expect(!names.contains(MCPToolName.prepareDeleteSubscriptions.rawValue))
        #expect(!names.contains(MCPToolName.searchAppleIcons.rawValue))
    }

    @Test func cursorRejectsDatasetAndQueryChanges() throws {
        let metadata = AutomationDatasetMetadata(id: UUID(), revision: 8)
        let cursor = MCPPageCursor(
            datasetID: metadata.id,
            datasetRevision: metadata.revision,
            clientID: UUID(),
            toolName: .searchSubscriptions,
            querySignature: "active|updatedAt",
            nextOffset: 50
        )
        let encoded = try cursor.encoded()
        let decoded = try MCPPageCursor.decode(encoded)

        try decoded.validate(
            metadata: metadata,
            clientID: cursor.clientID,
            toolName: .searchSubscriptions,
            querySignature: "active|updatedAt"
        )
        #expect(throws: MCPBusinessError.self) {
            try decoded.validate(
                metadata: AutomationDatasetMetadata(id: metadata.id, revision: 9),
                clientID: cursor.clientID,
                toolName: .searchSubscriptions,
                querySignature: "active|updatedAt"
            )
        }
        #expect(throws: MCPBusinessError.self) {
            try decoded.validate(
                metadata: metadata,
                clientID: cursor.clientID,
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
    @Test func subscriptionRelationshipIsReadableButAccessMetadataNeedsNotesPermission() async throws {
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
        let withoutNotes = MCPAccessPolicy(
            globalMode: .readOnly,
            clientMode: .readOnly,
            permissions: [.recordsRead]
        )
        let withNotes = MCPAccessPolicy(
            globalMode: .readOnly,
            clientMode: .readOnly,
            permissions: [.recordsRead, .notesRead]
        )

        let restricted = MCPSubscriptionDTO(parent, policy: withoutNotes)
        #expect(restricted.associations?.childSubscriptionIDs == [childID])
        #expect(restricted.accountLabel == nil)
        #expect(restricted.managementURL == nil)

        let permitted = MCPSubscriptionDTO(parent, policy: withNotes)
        #expect(permitted.associations?.childSubscriptionIDs == [childID])
        #expect(permitted.accountLabel == "personal@example.com")
        #expect(permitted.managementURL == "https://example.com/account")

        let recordsOnlyCredential = try await services.mcpAuthorization.issueCredential(
            name: "Records only",
            mode: .readOnly,
            permissions: [.recordsRead]
        )
        let notesCredential = try await services.mcpAuthorization.issueCredential(
            name: "Records and notes",
            mode: .readOnly,
            permissions: [.recordsRead, .notesRead]
        )
        let recordsOnlyContext = try await services.mcpAuthorization.authenticate(
            bearerToken: recordsOnlyCredential.token
        )
        let notesContext = try await services.mcpAuthorization.authenticate(
            bearerToken: notesCredential.token
        )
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
        let hiddenSearch = try await services.mcpQueries.searchSubscriptions(
            accountSearch,
            context: recordsOnlyContext
        )
        let permittedSearch = try await services.mcpQueries.searchSubscriptions(
            accountSearch,
            context: notesContext
        )
        #expect(hiddenSearch.items.isEmpty)
        #expect(permittedSearch.items.map(\.id) == [parentID])

        let details = MCPMutationCoordinator(services: services).subscriptionDetails(parent)
        #expect(details.contains { $0.text == "账号标识：personal@example.com" && $0.requiredPermissions == [.notesRead] })
        #expect(details.contains { $0.text == "管理网址：https://example.com/account" && $0.requiredPermissions == [.notesRead] })
        #expect(details.contains { $0.text == "子订阅：\(childID.uuidString)" && $0.requiredPermissions.isEmpty })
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
        MCPAccessPolicy(
            globalMode: .full,
            clientMode: .full,
            permissions: Set(MCPPermission.allCases)
        )
    }
}

struct MCPProposalRegistryTests {
    @Test func sameIdempotencyKeyReturnsSameOperationAndRejectsDifferentPayload() async throws {
        let registry = MCPProposalRegistry()
        let clientID = UUID()
        let key = UUID()
        let first = try await registry.register(
            clientID: clientID,
            clientName: "Test",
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
            clientID: clientID,
            clientName: "Test",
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
                clientID: clientID,
                clientName: "Test",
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
        let clientID = UUID()
        let key = UUID()
        let operationIDs = try await withThrowingTaskGroup(of: UUID.self) { group in
            for _ in 0..<20 {
                group.addTask {
                    try await registry.register(
                        clientID: clientID,
                        clientName: "Test",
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
            clientID: UUID(),
            clientName: "Test",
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
    @Test func oauthAuthorizationConnectsUsingOnlyTheMCPAddress() async throws {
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
                    == #"Bearer resource_metadata="\#(origin)/.well-known/oauth-protected-resource/mcp""#
            )

            let metadataURL = try #require(
                URL(string: "\(origin)/.well-known/oauth-protected-resource/mcp")
            )
            let (metadataData, metadataResponse) = try await URLSession.shared.data(from: metadataURL)
            #expect((metadataResponse as? HTTPURLResponse)?.statusCode == 200)
            let metadata = try #require(
                JSONSerialization.jsonObject(with: metadataData) as? [String: Any]
            )
            #expect(metadata["resource"] as? String == endpoint.absoluteString)

            var registrationRequest = URLRequest(
                url: try #require(URL(string: "\(origin)/oauth/register"))
            )
            registrationRequest.httpMethod = "POST"
            registrationRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            registrationRequest.httpBody = try JSONSerialization.data(withJSONObject: [
                "client_name": "Periodic OAuth Tests",
                "redirect_uris": ["http://127.0.0.1:55999/callback"],
                "grant_types": ["authorization_code"],
                "response_types": ["code"],
                "token_endpoint_auth_method": "none",
                "application_type": "native"
            ])
            let (registrationData, registrationResponse) = try await URLSession.shared.data(
                for: registrationRequest
            )
            #expect((registrationResponse as? HTTPURLResponse)?.statusCode == 201)
            let registration = try #require(
                JSONSerialization.jsonObject(with: registrationData) as? [String: Any]
            )
            let clientID = try #require(registration["client_id"] as? String)

            let verifier = String(repeating: "periodic-oauth-verifier-", count: 3)
            let challenge = pkceChallenge(verifier)
            let redirectURI = "http://127.0.0.1:55999/callback"
            let defaultRequest = try await services.mcpOAuth.beginAuthorization(
                clientID: clientID, redirectURI: redirectURI, codeChallenge: challenge,
                codeChallengeMethod: "S256", scope: nil, state: nil,
                resource: endpoint.absoluteString, expectedResource: endpoint.absoluteString
            )
            #expect(!defaultRequest.requestedPermissions.contains(.operationsApprove))
            try await services.mcpOAuth.reject(requestID: defaultRequest.id, issuer: origin)
            var authorizationComponents = try #require(
                URLComponents(string: "\(origin)/oauth/authorize")
            )
            authorizationComponents.queryItems = [
                URLQueryItem(name: "response_type", value: "code"),
                URLQueryItem(name: "client_id", value: clientID),
                URLQueryItem(name: "redirect_uri", value: redirectURI),
                URLQueryItem(name: "code_challenge", value: challenge),
                URLQueryItem(name: "code_challenge_method", value: "S256"),
                URLQueryItem(name: "scope", value: "\(MCPPermission.recordsRead.rawValue) \(MCPPermission.paymentsRead.rawValue)"),
                URLQueryItem(name: "state", value: "test-state"),
                URLQueryItem(name: "resource", value: endpoint.absoluteString)
            ]
            let authorizationURL = try #require(authorizationComponents.url)
            let plusEncodedAuthorizationURL = try #require(
                URL(string: authorizationURL.absoluteString.replacingOccurrences(of: "%20", with: "+"))
            )
            let (_, authorizationResponse) = try await URLSession.shared.data(from: plusEncodedAuthorizationURL)
            #expect((authorizationResponse as? HTTPURLResponse)?.statusCode == 200)

            let pending = try #require(await services.mcpOAuth.pendingRequests().first)
            #expect(pending.clientName == "Periodic OAuth Tests")
            try await services.mcpOAuth.approve(requestID: pending.id, issuer: origin)
            #expect(try await services.mcpAuthorization.clientRecords().isEmpty)

            let statusURL = try #require(
                URL(string: "\(origin)/oauth/authorize/status?id=\(pending.id.uuidString)")
            )
            let (statusData, statusResponse) = try await URLSession.shared.data(from: statusURL)
            #expect((statusResponse as? HTTPURLResponse)?.statusCode == 200)
            let status = try #require(
                JSONSerialization.jsonObject(with: statusData) as? [String: Any]
            )
            let redirect = try #require(status["redirect"] as? String)
            let redirectComponents = try #require(URLComponents(string: redirect))
            let code = try #require(
                redirectComponents.queryItems?.first(where: { $0.name == "code" })?.value
            )
            #expect(
                redirectComponents.queryItems?.first(where: { $0.name == "iss" })?.value
                    == origin
            )

            var tokenRequest = URLRequest(
                url: try #require(URL(string: "\(origin)/oauth/token"))
            )
            tokenRequest.httpMethod = "POST"
            tokenRequest.setValue(
                "application/x-www-form-urlencoded",
                forHTTPHeaderField: "Content-Type"
            )
            var form = URLComponents()
            form.queryItems = [
                URLQueryItem(name: "grant_type", value: "authorization_code"),
                URLQueryItem(name: "code", value: code),
                URLQueryItem(name: "client_id", value: clientID),
                URLQueryItem(name: "redirect_uri", value: redirectURI),
                URLQueryItem(name: "code_verifier", value: verifier)
            ]
            tokenRequest.httpBody = Data(try #require(form.percentEncodedQuery).utf8)
            let (tokenData, tokenResponse) = try await URLSession.shared.data(for: tokenRequest)
            #expect((tokenResponse as? HTTPURLResponse)?.statusCode == 200)
            let tokenObject = try #require(
                JSONSerialization.jsonObject(with: tokenData) as? [String: Any]
            )
            let token = try #require(tokenObject["access_token"] as? String)
            let authorizedClient = try #require(
                try await services.mcpAuthorization.clientRecords().first
            )
            #expect(authorizedClient.mode == .readOnly)
            #expect(authorizedClient.permissions == [.recordsRead, .paymentsRead])

            let discoverRequest = modernMCPRequest(
                url: endpoint,
                method: "server/discover",
                id: 2,
                bearerToken: token
            )
            let (discoverData, discoverResponse) = try await URLSession.shared.data(
                for: discoverRequest
            )
            let discoverHTTP = try #require(discoverResponse as? HTTPURLResponse)
            #expect(discoverHTTP.statusCode == 200)
            let discoverObject = try #require(
                JSONSerialization.jsonObject(with: discoverData) as? [String: Any]
            )
            #expect(discoverObject["result"] != nil)

            let listRequest = modernMCPRequest(
                url: endpoint,
                method: "tools/list",
                id: 3,
                bearerToken: token
            )
            let (listData, listResponse) = try await URLSession.shared.data(for: listRequest)
            let listHTTP = try #require(listResponse as? HTTPURLResponse)
            #expect(listHTTP.statusCode == 200)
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
            #expect(result["ttlMs"] as? Int == 0)

            try await services.mcpAuthorization.revokeClient(id: authorizedClient.id)
            let (_, revokedResponse) = try await URLSession.shared.data(for: discoverRequest)
            #expect((revokedResponse as? HTTPURLResponse)?.statusCode == 401)
        } catch {
            await server.stop()
            throw error
        }
        await server.stop()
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

    private func pkceChallenge(_ verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8)))
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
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
        let receipt = try await services.mcpMutations.operation(id: operationID, clientID: context.client.id)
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
            clientID: credential.id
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
            clientID: credential.id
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
        for readPermission: Set<MCPPermission> in [[], [.paymentsRead]] {
            let limited = try await services.mcpAuthorization.issueCredential(
                name: "Limited", mode: .full, permissions: readPermission.union([.paymentsPropose])
            )
            let access = try await services.mcpAuthorization.authenticate(bearerToken: limited.token)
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
                context: access, bearerToken: limited.token
            )
            let id = try operationID(from: prepared)
            let receipt = try await toolService.call(
                tool: .getOperation,
                arguments: ["operationID": .string(id.uuidString)],
                context: access, bearerToken: limited.token
            )
            for response in [prepared, receipt] {
                let data = try pageData(from: response)
                let encoded = String(decoding: try JSONEncoder().encode(response), as: UTF8.self)
                #expect(!encoded.contains("Private payment note"))
                #expect(!encoded.contains("Payment Owner"))
                if readPermission.isEmpty {
                    #expect(data["beforeDetails"] == .array([]))
                } else {
                    #expect(data["beforeDetails"] != .array([]))
                }
            }
            let native = try await services.mcpMutations.operation(id: id, clientID: limited.client.id)
            #expect(native.beforeDetails.contains { $0.contains("Private payment note") })
        }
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
            clientID: credential.id
        )
        #expect(operation.status == .rejected)
        #expect(operation.rejectionReason == MCPBusinessErrorCode.accessModeDowngraded.rawValue)
        await #expect(throws: MCPBusinessError.self) {
            _ = try await services.mcpMutations.approve(id: operationID)
        }
        let subscriptions = try await services.automationQueries.subscriptions().subscriptions
        #expect(!subscriptions.contains { $0.name == "Rejected After Downgrade" })
    }

    @Test func agentConfirmedBatchApprovesOnlyOwnedOperationsAndRecordsDigest() async throws {
        let suiteName = "PeriodicTests.MCPBatchApproval.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let services = AppServices(inMemory: true, defaults: defaults)
        await services.mcpAuthorization.setGlobalMode(.full)
        let (credential, token) = try await issueFullMCPTestCredential(
            services.mcpAuthorization
        )
        let context = try await services.mcpAuthorization.authenticate(bearerToken: token)
        let toolService = MCPToolCallService(services: services)
        var operationIDs: [UUID] = []
        for name in ["Batch A", "Batch B"] {
            let response = try await toolService.call(
                tool: .prepareCreateTemplateCategory,
                arguments: [
                    "idempotencyKey": .string(UUID().uuidString),
                    "name": .string(name)
                ],
                context: context,
                bearerToken: token
            )
            operationIDs.append(try operationID(from: response))
        }

        await #expect(throws: MCPBusinessError.self) {
            _ = try await services.mcpMutations.approveBatch(
                ids: operationIDs,
                clientID: credential.id,
                confirmation: " "
            )
        }
        let other = try await issueFullMCPTestCredential(services.mcpAuthorization).credential
        await #expect(throws: MCPBusinessError.self) {
            _ = try await services.mcpMutations.approveBatch(
                ids: operationIDs,
                clientID: other.id,
                confirmation: "批准这两个分类"
            )
        }

        let results = try await services.mcpMutations.approveBatch(
            ids: operationIDs,
            clientID: credential.id,
            confirmation: "批准这两个分类"
        )
        #expect(results.map(\.status) == [.committed, .committed])
        for id in operationIDs {
            let operation = try await services.mcpMutations.operation(id: id, clientID: credential.id)
            #expect(operation.decisionSource == .agentConfirmed)
            #expect(operation.confirmationDigest?.count == 64)
        }
        let categories = try await services.automationQueries.categories()
        #expect(Set(categories.map(\.name)).isSuperset(of: ["Batch A", "Batch B"]))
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
            clientID: context.client.id
        ).status == .rejected)
        #expect(try await services.mcpMutations.operation(
            id: arrivedLater,
            clientID: context.client.id
        ).status == .awaitingUserConfirmation)
    }

    @Test func executingRevisionConflictIsReportedAsConflicted() async throws {
        let registry = MCPProposalRegistry()
        let operation = try await registry.register(
            clientID: UUID(),
            clientName: "Conflict Test",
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
        let (client, token) = try await issueFullMCPTestCredential(services.mcpAuthorization)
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
        let receipt = try await services.mcpMutations.operation(id: id, clientID: client.id)
        #expect(receipt.status == .conflicted)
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
        let mixed = try await services.mcpMutations.rejectBatch(
            ids: [id, pendingID], clientID: client.id, confirmation: "拒绝这两项", reason: nil
        )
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
        let credential = try await services.mcpAuthorization.issueCredential(
            name: "Validation test", mode: .readOnly, permissions: [.recordsRead]
        )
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
