import Foundation
import SwiftData
import Testing
@testable import Periodic

@MainActor
struct MCPPeriodRenewalIntegrityTests {
    @Test(arguments: [false, true])
    func expandedPeriodPatchPreservesOmissionsAndHonorsExplicitClears(clearsFields: Bool) async throws {
        try await withFixture { services, context, token in
            let subscription = try await createSubscription(services, sharing: .participant)
            let store = try #require(services.subscriptionStore)
            let period = SubscriptionPeriodCreateInput(
                id: UUID(), subscriptionID: subscription.id, billingKind: .recurring,
                cycleMonths: 1, start: try LocalDate(iso8601Text: "2026-01-01"),
                end: try LocalDate(iso8601Text: "2026-01-31"), money: subscription.money,
                sharing: subscription.sharing, note: "Keep this historical note"
            )
            try await store.addPeriod(.init(period: period, expectedSubscriptionRevision: 1))
            var patch: [String: MCPJSONValue] = ["amount": .string("15.00")]
            if clearsFields {
                patch["sharing"] = .null
                patch["note"] = .string("")
            }
            let operation = try await prepare(
                .prepareUpdatePeriod,
                arguments: [
                    "subscriptionID": .string(subscription.id.uuidString),
                    "periodID": .string(period.id.uuidString),
                    "expectedSubscriptionRevision": .string("2"),
                    "expectedPeriodRevision": .string("1"),
                    "changes": .object(patch)
                ], services: services, context: context, token: token
            )
            let expectedNote = clearsFields ? "无" : period.note
            #expect(operation.afterDetails.contains("备注：\(expectedNote)"))
            let approved = try await services.mcpMutations.approve(id: operation.id)
            #expect(approved.status == .committed)
            let saved = try #require(try await store.fetchPeriods(for: subscription.id).first)
            #expect(saved.note == (clearsFields ? "" : period.note))
            #expect(saved.sharing == (clearsFields ? nil : period.sharing))
            #expect(saved.money == Money(minorUnits: 1_500, currency: .cny))
            #expect(saved.start == period.start)
            #expect(saved.end == period.end)
            #expect(saved.source == .manual)
        }
    }

    @Test func lifetimePeriodDefaultMatchesPreviewPersistenceAndExport() async throws {
        try await withFixture { services, context, token in
            let subscription = try await createSubscription(services)
            let operation = try await prepare(
                .prepareCreatePeriod,
                arguments: [
                    "subscriptionID": .string(subscription.id.uuidString),
                    "expectedSubscriptionRevision": .string("1"),
                    "billingKind": .string("lifetime"),
                    "start": .string("2026-01-01")
                ], services: services, context: context, token: token
            )
            #expect(operation.afterDetails.contains("结束日：2099-12-31"))
            let approved = try await services.mcpMutations.approve(id: operation.id)
            #expect(approved.status == .committed)
            let saved = try #require(
                try await services.automationQueries.periods(subscriptionID: subscription.id).first
            )
            #expect(saved.end == .defaultLifetimeHistoryEnd)
            let container = try #require(services.modelContainer)
            let exchange = DataExchangeStore(database: DatabaseSession(modelContainer: container))
            let snapshot = try await exchange.snapshot()
            let encoded = try DataPackageCodec.encode(snapshot: snapshot, assets: [:])
            let decoded = try DataPackageCodec.decode(fileWrapper: DataPackageCodec.fileWrapper(for: encoded))
            #expect(decoded.snapshot.periods.first?.end == .defaultLifetimeHistoryEnd)

            await #expect(throws: MCPBusinessError.self) {
                _ = try await prepare(
                    .prepareCreatePeriod,
                    arguments: [
                        "subscriptionID": .string(subscription.id.uuidString),
                        "expectedSubscriptionRevision": .string("2"),
                        "billingKind": .string("lifetime"),
                        "start": .string("2100-01-01")
                    ], services: services, context: context, token: token
                )
            }
            #expect(try await services.automationQueries.periods(subscriptionID: subscription.id).count == 1)
        }
    }

    @Test(arguments: [false, true], [nil, SubscriptionSharingRole.organizer])
    func renewalPreviewMatchesActualPaymentAndRedactsSensitiveFields(
        explicitPayment: Bool, sharing: SubscriptionSharingRole?
    ) async throws {
        try await withFixture { services, context, token in
            let subscription = try await createSubscription(services, sharing: sharing, renews: true)
            var arguments: [String: MCPJSONValue] = [
                "subscriptionID": .string(subscription.id.uuidString),
                "expectedRevision": .string("1"),
                "expiry": .string(LocalDate.today.iso8601Text),
                "cycleMonths": .int(1), "amount": .string("12.34"), "currency": .string("CNY")
            ]
            if explicitPayment {
                arguments["paymentAmount"] = .string("9.00")
                arguments["paymentDate"] = .string(try #require(LocalDate.today.addingDays(-1)).iso8601Text)
                arguments["paymentNote"] = .string("Actual payment note")
            }
            let operation = try await prepare(
                .prepareRenewSubscription, arguments: arguments,
                services: services, context: context, token: token
            )
            let defaultAmount: Int64 = sharing == .organizer ? 10_000 : 1_234
            let expectedMoney = Money(minorUnits: explicitPayment ? 900 : defaultAmount, currency: .cny)
            let expectedNote = explicitPayment ? "Actual payment note" : ""
            let expectedDate = explicitPayment ? try #require(LocalDate.today.addingDays(-1)) : .today
            #expect(operation.afterDetails.contains("实付金额：\(expectedMoney.displayText)"))
            #expect(operation.afterDetails.contains("付款日：\(expectedDate.iso8601Text)"))
            #expect(operation.afterDetails.contains("付款备注：\(expectedNote.isEmpty ? "无" : expectedNote)"))
            let receipt = services.mcpMutations.receipt(
                operation,
                policy: MCPAccessPolicy(globalMode: .full)
            )
            #expect(receipt.afterDetails.contains("实付金额：\(expectedMoney.displayText)"))
            #expect(receipt.afterDetails.contains("付款备注：\(expectedNote.isEmpty ? "无" : expectedNote)"))
            let approved = try await services.mcpMutations.approve(id: operation.id)
            #expect(approved.status == .committed)
            let detail = try await services.automationQueries.subscription(id: subscription.id)
            let payment = try #require(detail.payments.first)
            #expect(payment.money == expectedMoney)
            #expect(payment.paymentDate == expectedDate)
            #expect(payment.note == expectedNote)
            #expect(payment.kind == .renewal)
            #expect(detail.periods.last?.money == Money(minorUnits: 1_234, currency: .cny))
            #expect(detail.subscription.money == subscription.money)
            let paymentDetails = services.mcpMutations.paymentDetails(payment)
            #expect(paymentDetails.allSatisfy { $0.requiredPermissions.contains(.paymentsRead) })
            #expect(paymentDetails.last?.requiredPermissions == [.paymentsRead, .notesRead])
        }
    }

    @Test(arguments: [10, -10])
    func manualRenewalCommitsOnlyTheApprovedPeriodAndPreservesHistory(daysUntilExpiry: Int) async throws {
        try await withFixture { services, context, token in
            let today = LocalDate.today
            let expiry = try #require(today.addingDays(daysUntilExpiry))
            let subscription = try await createSubscription(services, manualExpiry: expiry)
            let original = try await services.automationQueries.subscription(id: subscription.id)
            let start = daysUntilExpiry > 0 ? expiry : today
            let end = try #require(daysUntilExpiry > 0 ? expiry.addingMonths(3) : today.addingMonths(3)?.addingDays(-1))
            let operation = try await prepare(
                .prepareRenewSubscription,
                arguments: [
                    "subscriptionID": .string(subscription.id.uuidString), "expectedRevision": "1",
                    "expiry": .string(expiry.iso8601Text), "cycleMonths": 3,
                    "amount": "30.00", "currency": "CNY", "paymentAmount": "24.00"
                ],
                services: services, context: context, token: token
            )
            #expect(operation.afterDetails.contains("新周期：\(start.iso8601Text) 至 \(end.iso8601Text)"))
            #expect(try await services.automationQueries.subscription(id: subscription.id).periods == original.periods)
            let approved = try await services.mcpMutations.approve(id: operation.id)
            #expect(approved.status == .committed)
            let detail = try await services.automationQueries.subscription(id: subscription.id)
            #expect(detail.subscription.periodStart == (daysUntilExpiry > 0 ? subscription.periodStart : today))
            #expect(detail.subscription.expiry == end)
            #expect(!detail.subscription.automaticallyRenews)
            #expect(detail.periods.count == 2)
            #expect(detail.periods.first == original.periods.first)
            let renewal = try #require(detail.periods.last)
            #expect(renewal.source == .renewal)
            #expect(renewal.start == start)
            #expect(renewal.end == end)
            #expect(renewal.money == Money(minorUnits: 3_000, currency: .cny))
            #expect(detail.payments.count == 1)
            let payment = try #require(detail.payments.first)
            #expect(payment.periodRecordID == renewal.id)
            #expect(payment.periodStart == start)
            #expect(payment.periodEnd == end)
            #expect(payment.money == Money(minorUnits: 2_400, currency: .cny))
        }
    }

    @Test func manualRenewalRejectsDateRolloverAfterApprovalPreview() async throws {
        try await withFixture { services, context, _ in
            let today = LocalDate.today
            let tomorrow = try #require(today.addingDays(1))
            let subscription = try await createSubscription(services, manualExpiry: today)
            let plan = try await services.mcpMutations.validateAndDescribe(
                tool: .prepareRenewSubscription,
                arguments: mutationArguments([
                    "idempotencyKey": .string(UUID().uuidString),
                    "subscriptionID": .string(subscription.id.uuidString), "expectedRevision": 1,
                    "expiry": .string(today.iso8601Text), "cycleMonths": 1,
                    "amountMinor": 1_000, "currency": "CNY", "paymentDate": .string(today.iso8601Text)
                ]),
                context: context
            )
            let approvedRequest = try #require(plan.renewalRequest)
            await #expect(throws: SubscriptionStore.StoreError.revisionConflict) {
                try await services.subscriptionMutations.renew(approvedRequest, referenceDate: tomorrow)
            }
            let detail = try await services.automationQueries.subscription(id: subscription.id)
            #expect(detail.subscription.revision == subscription.revision)
            #expect(detail.periods.count == 1)
            #expect(detail.payments.isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func rejectedRenewalReturnsBusinessErrorWithoutCreatingProposal(automaticallyRenews: Bool) async throws {
        try await withFixture { services, context, token in
            let expiry = try #require(LocalDate.today.addingDays(1))
            let id = UUID()
            try await services.subscriptionMutations.create(SubscriptionCreateInput(
                id: id, name: "Ineligible renewal", symbolName: "calendar",
                iconResourceName: nil, iconURLString: nil, category: .tools,
                managementState: automaticallyRenews ? .active : .inactive, billingKind: .recurring,
                periodStart: .today, expiry: expiry, cycleMonths: 1,
                money: Money(minorUnits: 1_000, currency: .cny), note: "",
                reminderEnabled: false, automaticallyRenews: automaticallyRenews
            ))
            let before = try await services.automationQueries.datasetMetadata()
            let request = try JSONDecoder().decode(MCPProtocolRequest.self, from: JSONEncoder().encode(
                MCPJSONValue.object([
                    "jsonrpc": "2.0", "id": 1, "method": "tools/call",
                    "params": .object([
                        "name": .string(MCPToolName.prepareRenewSubscription.rawValue),
                        "arguments": .object([
                            "idempotencyKey": .string(UUID().uuidString),
                            "subscriptionID": .string(id.uuidString), "expectedRevision": "1",
                            "expiry": .string(expiry.iso8601Text), "cycleMonths": 1,
                            "amount": "10.00", "currency": "CNY"
                        ])
                    ])
                ])
            ))
            let response = await MCPProtocolRouter(services: services).route(request, bearerToken: token)
            #expect(response.status == 200)
            let body = try #require(response.body)
            let json = try JSONDecoder().decode(MCPJSONValue.self, from: body)
            guard case .object(let envelope) = json,
                  case .object(let result)? = envelope["result"],
                  case .object(let output)? = result["structuredContent"],
                  case .object(let error)? = output["error"] else {
                Issue.record("Expected structured MCP business error")
                return
            }
            #expect(result["isError"] == .bool(true))
            let expected: MCPBusinessErrorCode = automaticallyRenews ? .renewalNotDue : .invalidFieldValue
            #expect(error["code"] == .string(expected.rawValue))
            guard case .string(let message)? = error["message"] else {
                Issue.record("Expected actionable renewal error")
                return
            }
            let ruleError: SubscriptionRenewalRule.RuleError = automaticallyRenews ? .notDue : .unavailable
            #expect(message == ruleError.localizedDescription)
            #expect(await services.mcpProposals.pendingOperations().isEmpty)
            let after = try await services.automationQueries.datasetMetadata()
            #expect(after.revision == before.revision)
        }
    }

    @Test func normalizedRenewalRetainsDateAcrossMidnightAndRejectsInvalidActualPayments() async throws {
        try await withFixture { services, _, _ in
            let subscription = try await createSubscription(services, renews: true)
            let frozenDate = LocalDate.today
            let nextDay = try #require(frozenDate.addingDays(1))
            var values: [String: MCPJSONValue] = [
                "idempotencyKey": .string(UUID().uuidString),
                "expectedRevision": .int(1), "expiry": .string(frozenDate.iso8601Text),
                "cycleMonths": .int(1), "amountMinor": .int(1_234), "currency": .string("CNY"),
                "paymentDate": .string(frozenDate.iso8601Text), "paymentNote": .string(""),
                "note": .string("Fallback note")
            ]
            let normalized = try mutationArguments(values)
            let prepared = try services.mcpMutations.makeRenewalInput(
                normalized, subscription: subscription, referenceDate: frozenDate
            )
            let executed = try services.mcpMutations.makeRenewalInput(
                normalized, subscription: subscription, referenceDate: nextDay
            )
            #expect(prepared.preview == executed.preview)
            #expect(prepared.request.paymentDate == executed.request.paymentDate)
            #expect(executed.request.paymentDate == frozenDate)
            #expect(executed.request.paymentNote.isEmpty)
            values.removeValue(forKey: "paymentNote")
            let fallback = try services.mcpMutations.makeRenewalInput(
                mutationArguments(values), subscription: subscription
            )
            #expect(fallback.request.paymentNote == "Fallback note")

            values["paymentAmountMinor"] = .int(-1)
            #expect(throws: MCPBusinessError.self) {
                try services.mcpMutations.makeRenewalInput(mutationArguments(values), subscription: subscription)
            }
            values["paymentAmountMinor"] = .int(0)
            let zeroPayment = try services.mcpMutations.makeRenewalInput(
                mutationArguments(values), subscription: subscription
            )
            #expect(zeroPayment.request.paymentMoney.minorUnits == 0)
            values["paymentDate"] = .string(nextDay.iso8601Text)
            #expect(throws: MCPBusinessError.self) {
                try services.mcpMutations.makeRenewalInput(mutationArguments(values), subscription: subscription)
            }
            values.removeValue(forKey: "paymentDate")
            #expect(throws: MCPBusinessError.self) {
                try services.mcpMutations.makeRenewalInput(mutationArguments(values), subscription: subscription)
            }
            #expect(try await services.automationQueries.subscription(id: subscription.id).payments.isEmpty)
        }
    }

    @Test func builtinCategoryPreviewsDistinguishCustomCategoryIdentities() async throws {
        try await withFixture { services, context, token in
            let categories = [UUID(), UUID()]
            for (index, id) in categories.enumerated() {
                try await services.templateMutations.saveCategory(.init(
                    id: id, expectedRevision: nil, name: "Custom \(index)"
                ))
            }
            let builtin = try #require(
                try await services.automationQueries.templates().templates.first { $0.source == .builtin }
            )
            let key = builtin.key.stableID
            try await services.templateMutations.assignBuiltinCategory(
                .custom(categories[0]), templateKey: key, expectedRevision: nil
            )
            let current = try #require(
                try await services.automationQueries.builtinAssignments().first { $0.templateKey == key }
            )
            let assign = try await prepare(
                .prepareAssignBuiltinTemplateCategory,
                arguments: [
                    "templateKey": .string(key), "expectedRevision": .string(String(current.revision)),
                    "category": .string("other"), "customCategoryID": .string(categories[1].uuidString)
                ], services: services, context: context, token: token
            )
            #expect(assign.beforeDetails.contains { $0.contains(categories[0].uuidString) })
            #expect(assign.afterDetails.contains { $0.contains(categories[1].uuidString) })
            let reset = try await prepare(
                .prepareResetBuiltinTemplateCategory,
                arguments: [
                    "templateKey": .string(key), "expectedRevision": .string(String(current.revision))
                ], services: services, context: context, token: token
            )
            #expect(reset.beforeDetails.contains { $0.contains(categories[0].uuidString) })
        }
    }

    @Test func compoundCreateRecordsActualPaymentsOnlyAfterApproval() async throws {
        try await withFixture { services, context, token in
            let today = LocalDate.today
            let start = try #require(today.addingDays(-1))
            let payment: MCPJSONValue = .object([
                "paymentDate": .string(today.iso8601Text), "amount": "8.50", "currency": "USD"
            ])
            let startRevision = try await services.automationQueries.datasetRevision()
            let creation = try await prepare(
                .prepareCreateSubscription,
                arguments: [
                    "name": "Compound creation", "billingKind": "recurring", "cycleMonths": 1,
                    "amount": "10.00", "currency": "CNY", "periodStart": .string(start.iso8601Text),
                    "expiry": .string(today.iso8601Text), "recordInitialPayment": true, "initialPayment": payment
                ], services: services, context: context, token: token
            )
            #expect(try await services.automationQueries.subscriptions().subscriptions.isEmpty)
            #expect(creation.afterDetails.contains("实付金额：\(Money(minorUnits: 850, currency: .usd).displayText)"))
            let result = try await services.mcpMutations.approve(id: creation.id)
            #expect(result.status == .committed)
            let subscription = try #require(try await services.automationQueries.subscriptions().subscriptions.first)
            let initial = try await services.automationQueries.subscription(id: subscription.id)
            let initialPeriod = try #require(initial.periods.first)
            let initialPayment = try #require(initial.payments.first)
            #expect(initialPeriod.source == .initial)
            #expect(initialPayment.kind == .initial)
            #expect(initialPayment.periodRecordID == initialPeriod.id)
            #expect(initialPayment.money == Money(minorUnits: 850, currency: .usd))
            #expect(try await services.automationQueries.datasetRevision() == startRevision + 1)

            let end = try #require(today.addingDays(30))
            let next = try await prepare(
                .prepareCreatePeriod,
                arguments: [
                    "subscriptionID": .string(subscription.id.uuidString),
                    "expectedSubscriptionRevision": .string(String(subscription.revision)),
                    "billingKind": "recurring", "cycleMonths": 1,
                    "start": .string(today.iso8601Text), "end": .string(end.iso8601Text), "payment": payment
                ], services: services, context: context, token: token
            )
            #expect(next.impactDetails.contains { $0.contains(start.iso8601Text) && $0.contains(end.iso8601Text) })
            #expect(try await services.automationQueries.subscription(id: subscription.id).subscription.expiry == today)
            let approved = try await services.mcpMutations.approve(id: next.id)
            #expect(approved.status == .committed)
            let updated = try await services.automationQueries.subscription(id: subscription.id)
            let manualPeriod = try #require(updated.periods.first { $0.source == .manual })
            let manualPayment = try #require(updated.payments.first { $0.kind == .manual })
            #expect(manualPayment.periodRecordID == manualPeriod.id)
            #expect(manualPayment.periodStart == manualPeriod.start)
            #expect(manualPayment.periodEnd == manualPeriod.end)
            #expect(updated.subscription.periodStart == start)
            #expect(updated.subscription.expiry == end)
            #expect(updated.payments.count == 2)
            #expect(updated.subscription.revision == subscription.revision + 1)
            #expect(try await services.automationQueries.datasetRevision() == startRevision + 2)
        }
    }


    private func mutationArguments(_ values: [String: MCPJSONValue]) throws -> MCPMutationArguments {
        try JSONDecoder().decode(MCPMutationArguments.self, from: JSONEncoder().encode(MCPJSONValue.object(values)))
    }

    private func createSubscription(
        _ services: AppServices,
        sharing: SubscriptionSharingRole? = nil,
        renews: Bool = false,
        manualExpiry: LocalDate? = nil
    ) async throws -> SubscriptionDTO {
        let expiry = renews ? LocalDate.today : manualExpiry
        let plan = sharing.map { role in
            SubscriptionSharingPlan(
                role: role,
                purchaseMoney: role == .organizer ? Money(minorUnits: 10_000, currency: .cny) : nil,
                members: [.init(id: UUID(), name: "Other member", money: nil)]
            )
        }
        let input = SubscriptionCreateInput(
            id: UUID(), name: "Isolated period integrity", symbolName: "calendar",
            iconResourceName: nil, iconURLString: nil, category: .tools,
            managementState: .active, billingKind: .recurring,
            periodStart: expiry?.addingDays(-29),
            expiry: expiry, cycleMonths: 1,
            money: Money(minorUnits: 1_000, currency: .cny), sharing: plan,
            note: "", reminderEnabled: false, automaticallyRenews: renews
        )
        try await services.subscriptionMutations.create(input)
        return try await services.automationQueries.subscription(id: input.id).subscription
    }

    private func prepare(
        _ tool: MCPToolName,
        arguments: [String: MCPJSONValue],
        services: AppServices,
        context: MCPAccessContext,
        token: String
    ) async throws -> MCPMutationOperation {
        var arguments = arguments
        arguments["idempotencyKey"] = .string(UUID().uuidString)
        let response = try await MCPToolCallService(services: services).call(
            tool: tool, arguments: arguments, context: context, bearerToken: token
        )
        guard case .object(let envelope) = response,
              case .object(let data)? = envelope["data"],
              case .string(let rawID)? = data["operationID"],
              let id = UUID(uuidString: rawID) else {
            throw MCPBusinessError(.internalError, message: "Expected prepared operation")
        }
        return try await services.mcpMutations.operation(id: id, credentialID: context.credential.id)
    }

    private func withFixture(
        _ body: @MainActor (AppServices, MCPAccessContext, String) async throws -> Void
    ) async throws {
        let suiteName = "PeriodicTests.MCPPeriodRenewalIntegrity.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let services = AppServices(inMemory: true, defaults: defaults)
        #expect(services.initializationError == nil)
        await services.mcpAuthorization.setGlobalMode(.full)
        let credential = try await services.mcpAuthorization.issueSharedCredential()
        let context = try await services.mcpAuthorization.authenticate(bearerToken: credential.token)
        try await body(services, context, credential.token)
    }
}
