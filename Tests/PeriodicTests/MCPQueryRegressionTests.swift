import Foundation
import SwiftData
import Testing
@testable import Periodic

@MainActor
struct MCPQueryRegressionTests {
    @Test func historyPagesPreserveValidRowsAndIdentifyCorruptTargets() async throws {
        try await withFixture { services, context, token in
            let subscription = try await createSubscription(services, name: "History")
            let goodPeriodID = UUID()
            let badPeriodID = UUID()
            let goodPaymentID = UUID()
            let badPaymentID = UUID()
            let start = LocalDate.today.addingDays(-30)!
            let end = LocalDate.today.addingDays(-1)!
            let periodInput = SubscriptionPeriodCreateInput(
                id: goodPeriodID,
                subscriptionID: subscription.id,
                billingKind: .recurring,
                cycleMonths: 1,
                start: start,
                end: end,
                money: subscription.money
            )
            let badPeriodInput = SubscriptionPeriodCreateInput(
                id: badPeriodID,
                subscriptionID: subscription.id,
                billingKind: .recurring,
                cycleMonths: 1,
                start: start,
                end: end,
                money: subscription.money
            )
            let goodPaymentInput = SubscriptionPaymentCreateInput(
                id: goodPaymentID,
                subscriptionID: subscription.id,
                periodRecordID: nil,
                kind: .manual,
                paymentDate: .today,
                money: subscription.money,
                periodStart: nil,
                periodEnd: nil,
                note: "valid",
                attachmentReferences: []
            )
            let badPaymentInput = SubscriptionPaymentCreateInput(
                id: badPaymentID,
                subscriptionID: subscription.id,
                periodRecordID: nil,
                kind: .manual,
                paymentDate: .today,
                money: subscription.money,
                periodStart: nil,
                periodEnd: nil,
                note: "corrupt",
                attachmentReferences: []
            )
            let container = try #require(services.modelContainer)
            let goodPeriod = SubscriptionPeriodRecord(input: periodInput)
            let badPeriod = SubscriptionPeriodRecord(input: badPeriodInput)
            badPeriod.billingKindRaw = "corrupt"
            let goodPayment = SubscriptionPaymentRecord(input: goodPaymentInput)
            let badPayment = SubscriptionPaymentRecord(input: badPaymentInput)
            badPayment.currencyCode = "corrupt"
            container.mainContext.insert(goodPeriod)
            container.mainContext.insert(badPeriod)
            container.mainContext.insert(goodPayment)
            container.mainContext.insert(badPayment)
            try container.mainContext.save()

            let periodPage = try await callData(
                .listPeriods,
                arguments: [
                    "subscriptionID": .string(subscription.id.uuidString),
                    "pageSize": .int(10)
                ], services: services, context: context, token: token
            )
            #expect(periodPage["incomplete"] == .bool(true))
            #expect(periodPage["invalidRecordCount"] == .int(1))
            #expect(try itemIDs(periodPage) == [goodPeriodID.uuidString])

            let paymentPage = try await callData(
                .listPayments,
                arguments: [
                    "subscriptionID": .string(subscription.id.uuidString),
                    "pageSize": .int(10)
                ], services: services, context: context, token: token
            )
            #expect(paymentPage["incomplete"] == .bool(true))
            #expect(paymentPage["invalidRecordCount"] == .int(1))
            #expect(try itemIDs(paymentPage) == [goodPaymentID.uuidString])

            let badPeriodError = await businessError {
                try await callData(
                    .getPeriod,
                    arguments: [
                        "subscriptionID": .string(subscription.id.uuidString),
                        "id": .string(badPeriodID.uuidString)
                    ], services: services, context: context, token: token
                )
            }
            #expect(badPeriodError?.code == .invalidStoredRecord)
            let missingPeriodError = await businessError {
                try await callData(
                    .getPeriod,
                    arguments: [
                        "subscriptionID": .string(subscription.id.uuidString),
                        "id": .string(UUID().uuidString)
                    ], services: services, context: context, token: token
                )
            }
            #expect(missingPeriodError?.code == .entityNotFound)

            let badPaymentError = await businessError {
                try await callData(
                    .getPayment,
                    arguments: [
                        "subscriptionID": .string(subscription.id.uuidString),
                        "id": .string(badPaymentID.uuidString)
                    ], services: services, context: context, token: token
                )
            }
            #expect(badPaymentError?.code == .invalidStoredRecord)
            let missingPaymentError = await businessError {
                try await callData(
                    .getPayment,
                    arguments: [
                        "subscriptionID": .string(subscription.id.uuidString),
                        "id": .string(UUID().uuidString)
                    ], services: services, context: context, token: token
                )
            }
            #expect(missingPaymentError?.code == .entityNotFound)
        }
    }

    @Test func upcomingToolBindsPageSizeAndCursor() async throws {
        try await withFixture { services, context, token in
            let firstDate = try #require(LocalDate.today.addingDays(1))
            let secondDate = try #require(LocalDate.today.addingDays(2))
            let thirdDate = try #require(LocalDate.today.addingDays(3))
            let first = try await createSubscription(services, name: "First", expiry: firstDate)
            let second = try await createSubscription(services, name: "Second", expiry: secondDate)
            _ = try await createSubscription(services, name: "Third", expiry: thirdDate)
            let arguments: [String: MCPJSONValue] = [
                "days": .int(7),
                "referenceDate": .string(LocalDate.today.iso8601Text),
                "pageSize": .int(1)
            ]

            let firstPage = try await callData(
                .getUpcoming, arguments: arguments,
                services: services, context: context, token: token
            )
            #expect(try itemIDs(firstPage) == [first.id.uuidString])
            guard case .string(let cursor)? = firstPage["nextCursor"] else {
                Issue.record("Expected a next-page cursor")
                return
            }

            var secondPageArguments = arguments
            secondPageArguments["cursor"] = .string(cursor)
            let secondPage = try await callData(
                .getUpcoming, arguments: secondPageArguments,
                services: services, context: context, token: token
            )
            #expect(try itemIDs(secondPage) == [second.id.uuidString])

            secondPageArguments["pageSize"] = .int(2)
            let changedPageSizeError = await businessError {
                try await callData(
                    .getUpcoming, arguments: secondPageArguments,
                    services: services, context: context, token: token
                )
            }
            #expect(changedPageSizeError?.code == .cursorInvalid)
        }
    }

    @Test func expirySortKeepsUnknownDatesLastAndTiesStable() async throws {
        try await withFixture { services, context, _ in
            let earlier = try #require(LocalDate.today.addingDays(2))
            let tiedDate = try #require(LocalDate.today.addingDays(3))
            let later = try #require(LocalDate.today.addingDays(5))
            let unknown = try await createSubscription(services, name: "Unknown")
            let early = try await createSubscription(services, name: "Early", expiry: earlier)
            let tieLowID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
            let tieHighID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
            let tieHigh = try await createSubscription(
                services, name: "Tie high", id: tieHighID, expiry: tiedDate
            )
            let tieLow = try await createSubscription(
                services, name: "Tie low", id: tieLowID, expiry: tiedDate
            )
            let late = try await createSubscription(services, name: "Late", expiry: later)

            let ascending = try await services.mcpQueries.searchSubscriptions(
                MCPSearchSubscriptionsInput(
                    query: nil, managementStates: nil, billingKinds: nil, categories: nil,
                    sort: "expiry", direction: "ascending", pageSize: 10, cursor: nil
                ), context: context
            )
            #expect(ascending.items.map(\.id) == [early.id, tieLow.id, tieHigh.id, late.id, unknown.id])

            let descending = try await services.mcpQueries.searchSubscriptions(
                MCPSearchSubscriptionsInput(
                    query: nil, managementStates: nil, billingKinds: nil, categories: nil,
                    sort: "expiry", direction: "descending", pageSize: 10, cursor: nil
                ), context: context
            )
            #expect(descending.items.map(\.id) == [late.id, tieLow.id, tieHigh.id, early.id, unknown.id])
        }
    }

    @Test func paymentQueryExposesAttachmentCountButNeverReferenceOrHash() async throws {
        try await withFixture { services, context, token in
            let subscription = try await createSubscription(services, name: "Attachment")
            let paymentID = UUID()
            let hash = String(repeating: "a", count: 64)
            let reference = PaymentAttachmentReference.make(contentHash: hash)
            let payment = SubscriptionPaymentRecord(input: SubscriptionPaymentCreateInput(
                id: paymentID,
                subscriptionID: subscription.id,
                periodRecordID: nil,
                kind: .manual,
                paymentDate: .today,
                money: subscription.money,
                periodStart: nil,
                periodEnd: nil,
                note: "",
                attachmentReferences: []
            ))
            let container = try #require(services.modelContainer)
            container.mainContext.insert(payment)
            container.mainContext.insert(SubscriptionPaymentAttachmentItemRecord(
                paymentID: paymentID, reference: reference, sortOrder: 0
            ))
            try container.mainContext.save()

            let page = try await callData(
                .listPayments,
                arguments: [
                    "subscriptionID": .string(subscription.id.uuidString),
                    "pageSize": .int(10)
                ], services: services, context: context, token: token
            )
            let serialized = String(
                decoding: try JSONEncoder().encode(MCPJSONValue.object(page)),
                as: UTF8.self
            )
            #expect(serialized.contains("\"attachmentCount\":1"))
            #expect(!serialized.contains("attachmentIDs"))
            #expect(!serialized.contains(reference))
            #expect(!serialized.contains(hash))
        }
    }

    @Test func toolTimestampsUseUTCStringsWithoutChangingBusinessDates() async throws {
        try await withFixture { services, context, token in
            let expiry = try LocalDate(iso8601Text: "2026-12-31")
            let subscription = try await createSubscription(services, name: "Dates", expiry: expiry)
            let detail = try await callData(
                .getSubscription, arguments: ["subscriptionID": .string(subscription.id.uuidString)],
                services: services, context: context, token: token
            )
            let page = try await callData(
                .searchSubscriptions, arguments: [:],
                services: services, context: context, token: token
            )
            let items = try #require(page["items"])
            guard case .array(let rows) = items,
                  case .object(let row)? = rows.first else {
                Issue.record("Expected subscription page")
                return
            }
            let formatter = ISO8601DateFormatter()
            for values in [detail, row] {
                for (key, expected) in [
                    ("createdAt", subscription.createdAt), ("updatedAt", subscription.updatedAt)
                ] {
                    guard case .string(let text)? = values[key] else {
                        Issue.record("Expected RFC 3339 timestamp for \(key)")
                        continue
                    }
                    let date = try #require(formatter.date(from: text))
                    #expect(text.hasSuffix("Z"))
                    #expect(abs(date.timeIntervalSince(expected)) < 1)
                }
                #expect(values["expiry"] == .string("2026-12-31"))
            }
            let proposal = try await callData(
                .prepareCreateTemplateCategory,
                arguments: ["idempotencyKey": .string(UUID().uuidString), "name": .string("Dates")],
                services: services, context: context, token: token
            )
            guard case .string(let rawID)? = proposal["operationID"],
                  let id = UUID(uuidString: rawID),
                  case .string(let expiresAt)? = proposal["expiresAt"] else {
                Issue.record("Expected RFC 3339 proposal expiry")
                return
            }
            let operation = try await services.mcpMutations.operation(id: id, clientID: context.client.id)
            let expiration = try #require(formatter.date(from: expiresAt))
            #expect(expiresAt.hasSuffix("Z"))
            #expect(abs(expiration.timeIntervalSince(operation.expiresAt)) < 1)
        }
    }

    private func createSubscription(
        _ services: AppServices,
        name: String,
        id: UUID? = nil,
        expiry: LocalDate? = nil
    ) async throws -> SubscriptionDTO {
        let id = id ?? UUID()
        try await services.subscriptionMutations.create(SubscriptionCreateInput(
            id: id,
            name: name,
            symbolName: "calendar",
            iconResourceName: nil,
            iconURLString: nil,
            category: .tools,
            managementState: .active,
            billingKind: .recurring,
            periodStart: nil,
            expiry: expiry,
            cycleMonths: 1,
            money: Money(minorUnits: 1_000, currency: .cny),
            note: "",
            reminderEnabled: false
        ))
        return try await services.automationQueries.subscription(id: id).subscription
    }

    private func callData(
        _ tool: MCPToolName,
        arguments: [String: MCPJSONValue],
        services: AppServices,
        context: MCPClientAccessContext,
        token: String
    ) async throws -> [String: MCPJSONValue] {
        let response = try await MCPToolCallService(services: services).call(
            tool: tool, arguments: arguments, context: context, bearerToken: token
        )
        guard case .object(let envelope) = response,
              case .object(let data)? = envelope["data"] else {
            throw MCPBusinessError(.internalError, message: "Expected query data")
        }
        return data
    }

    private func itemIDs(_ page: [String: MCPJSONValue]) throws -> [String] {
        guard case .array(let items)? = page["items"] else {
            throw MCPBusinessError(.internalError, message: "Expected query page items")
        }
        return try items.map { item in
            guard case .object(let values) = item,
                  case .string(let id)? = values["id"] else {
                throw MCPBusinessError(.internalError, message: "Expected query item ID")
            }
            return id
        }
    }

    private func businessError(
        _ operation: () async throws -> Void
    ) async -> MCPBusinessError? {
        do {
            try await operation()
            return nil
        } catch let error as MCPBusinessError {
            return error
        } catch {
            return nil
        }
    }

    private func withFixture(
        _ body: @MainActor (AppServices, MCPClientAccessContext, String) async throws -> Void
    ) async throws {
        let suiteName = "PeriodicTests.MCPQueryRegression.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let services = AppServices(inMemory: true, defaults: defaults)
        #expect(services.initializationError == nil)
        await services.mcpAuthorization.setGlobalMode(.full)
        let credential = try await services.mcpAuthorization.issueCredential(
            name: "MCP query regressions",
            mode: .full,
            permissions: Set(MCPPermission.allCases)
        )
        let context = try await services.mcpAuthorization.authenticate(bearerToken: credential.token)
        try await body(services, context, credential.token)
    }
}
