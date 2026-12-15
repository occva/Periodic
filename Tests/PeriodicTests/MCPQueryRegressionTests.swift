import Foundation
import SwiftData
import Testing
@testable import Periodic

@MainActor
struct MCPQueryRegressionTests {
    @Test func fullProposalQueueAllowsRetriesReadsAndReuseAfterDecisions() async throws {
        try await withFixture { services, _, token in
            let router = MCPProtocolRouter(services: services)
            let decoder = JSONDecoder()
            var requestID = 0
            func call(_ tool: MCPToolName, arguments: [String: MCPJSONValue]) async throws -> [String: MCPJSONValue] {
                requestID += 1
                let request = MCPProtocolRequest(
                    jsonrpc: "2.0", id: .integer(requestID), method: "tools/call",
                    params: ["name": .string(tool.rawValue), "arguments": .object(arguments)]
                )
                let response = await router.route(request, bearerToken: token)
                try #require(response.status == 200)
                let body = try #require(response.body)
                guard case .object(let envelope) = try decoder.decode(MCPJSONValue.self, from: body),
                      case .object(let result)? = envelope["result"],
                      case .object(let output)? = result["structuredContent"] else {
                    throw MCPBusinessError(.internalError, message: "Missing tool response")
                }
                return output
            }
            func proposal(_ index: Int) -> [String: MCPJSONValue] {
                ["idempotencyKey": .string(UUID().uuidString), "name": .string("Subscription \(index)"),
                 "billingKind": "recurring", "periodStart": "2026-11-01", "expiry": "2026-12-01",
                 "cycleMonths": 1, "amount": "12.34", "currency": "CNY"]
            }
            func prepare(_ arguments: [String: MCPJSONValue]) async throws -> UUID {
                let output = try await call(.prepareCreateSubscription, arguments: arguments)
                guard case .object(let data)? = output["data"], case .string(let id)? = data["operationID"],
                      let operationID = UUID(uuidString: id) else {
                    throw MCPBusinessError(.internalError, message: "Expected proposal at request \(requestID)")
                }
                return operationID
            }
            let original = proposal(1)
            let first = try await prepare(original)
            let second = try await prepare(proposal(2))
            for index in 3...100 { _ = try await prepare(proposal(index)) }
            let next = proposal(101)
            let denied = try await call(.prepareCreateSubscription, arguments: next)
            guard case .object(let error)? = denied["error"] else {
                Issue.record("Expected full proposal queue")
                return
            }
            #expect(error["code"] == .string("PROPOSAL_QUEUE_FULL"))
            #expect(try await prepare(original) == first)
            let query = try await call(.searchSubscriptions, arguments: [:])
            guard case .object(let page)? = query["data"] else {
                Issue.record("Expected subscription page")
                return
            }
            #expect(try itemIDs(page).isEmpty)
            #expect(await services.mcpProposals.pendingOperations().count == 100)
            _ = try await services.mcpMutations.reject(id: first)
            _ = try await prepare(next)
            _ = try await services.mcpMutations.approve(id: second)
            _ = try await prepare(proposal(102))
            #expect(try await prepare(original) == first)
            #expect(await services.mcpProposals.pendingOperations().count == 100)
            #expect(try await services.automationQueries.subscriptions().subscriptions.map(\.name) == ["Subscription 2"])

            while requestID < 120 {
                _ = try await call(.getCapabilities, arguments: [:])
            }
            let overBudget = MCPProtocolRequest(jsonrpc: "2.0", id: .integer(121), method: "tools/list", params: nil)
            let response = await router.route(overBudget, bearerToken: token)
            #expect(response.status == 429)
            #expect(response.headers["Retry-After"] != nil)
        }
    }

    @Test func routerAllowsSixtySubscriptionsWithBothHistoriesInOneWindow() async throws {
        try await withFixture { services, _, token in
            let anchor = try LocalDate(iso8601Text: "2024-02-29")
            let inputs = DevelopmentSubscriptionDataset.make(referenceDate: anchor, count: 60)
            let history = DevelopmentSubscriptionDataset.makeHistory(for: inputs, referenceDate: anchor)
            let store = try #require(services.subscriptionStore)
            try await store.create(inputs, additionalPeriods: history.periods, payments: history.payments, recordsInitialPeriods: false)
            let router = MCPProtocolRouter(services: services)
            let decoder = JSONDecoder()
            let periods = Dictionary(grouping: history.periods, by: \.subscriptionID)
            let payments = Dictionary(grouping: history.payments, by: \.subscriptionID)
            var requestID = 0
            for input in inputs {
                for tool in [MCPToolName.listPeriods, .listPayments] {
                    requestID += 1
                    let request = MCPProtocolRequest(
                        jsonrpc: "2.0", id: .integer(requestID), method: "tools/call",
                        params: ["name": .string(tool.rawValue), "arguments": .object(["subscriptionID": .string(input.id.uuidString)])]
                    )
                    let response = await router.route(request, bearerToken: token)
                    try #require(response.status == 200, "Request \(requestID) returned \(response.status)")
                    let body = try #require(response.body)
                    guard case .object(let envelope) = try decoder.decode(MCPJSONValue.self, from: body),
                          case .object(let result)? = envelope["result"],
                          case .object(let output)? = result["structuredContent"],
                          case .object(let page)? = output["data"] else {
                        Issue.record("Missing history page at request \(requestID)")
                        return
                    }
                    let expected = tool == .listPeriods
                        ? periods[input.id, default: []].map(\.id.uuidString)
                        : payments[input.id, default: []].map(\.id.uuidString)
                    #expect(try Set(itemIDs(page)) == Set(expected))
                    #expect(page["incomplete"] == false)
                }
            }
        }
    }

    @Test(arguments: [MCPToolName.listPayments, .listPeriods])
    func historyRejectsNonObjectArgumentsButAcceptsOmission(tool: MCPToolName) async throws {
        try await withFixture { services, _, token in
            let router = MCPProtocolRouter(services: services)
            let inputs: [MCPJSONValue?] = [nil, .object([:]), .null, .array([]), .string("invalid"), .int(1), .bool(false)]
            for (index, input) in inputs.enumerated() {
                var params: [String: MCPJSONValue] = ["name": .string(tool.rawValue)]
                params["arguments"] = input
                let request = MCPProtocolRequest(jsonrpc: "2.0", id: .integer(index), method: "tools/call", params: params)
                let response = await router.route(request, bearerToken: token)
                let body = try #require(response.body)
                guard case .object(let envelope) = try JSONDecoder().decode(MCPJSONValue.self, from: body) else {
                    Issue.record("Expected JSON-RPC response")
                    return
                }
                if input == nil || input == .object([:]) {
                    #expect(response.status == 200)
                    guard case .object(let result)? = envelope["result"] else {
                        Issue.record("Expected history result")
                        return
                    }
                    #expect(result["isError"] == false)
                } else {
                    #expect(response.status == 400)
                    guard case .object(let error)? = envelope["error"] else {
                        Issue.record("Expected invalid params error")
                        return
                    }
                    #expect(error["code"] == -32602)
                }
            }
        }
    }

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
            for (tool, expected) in [(MCPToolName.listPayments, paymentPage), (.listPeriods, periodPage)] {
                let global = try await callData(tool, arguments: [:], services: services, context: context, token: token)
                #expect(global == expected)
            }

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

    @Test func paymentSearchOnlyCountsUnreadableParentsInScope() async throws {
        try await withFixture { services, context, token in
            let server = try await createSubscription(services, name: "VMISS", category: .vps)
            let selfLinked = try await createSubscription(services, name: "VMISS Self", category: .vps)
            let container = try #require(services.modelContainer)
            let plan = try SubscriptionAssociationPlan(childSubscriptionIDs: [selfLinked.id])
            container.mainContext.insert(SubscriptionAssociationRecord(
                subscriptionID: selfLinked.id, planData: try JSONEncoder().encode(plan)
            ))
            let input = try #require(DevelopmentSubscriptionDataset.make(referenceDate: .today, count: 1).first)
            let broken = SubscriptionRecord(input: input)
            broken.categoryRaw = "invalid"
            container.mainContext.insert(broken)
            let paymentID = UUID()
            for parent in [server.id, input.id, selfLinked.id] {
                container.mainContext.insert(SubscriptionPaymentRecord(input: .init(
                    id: parent == server.id ? paymentID : UUID(), subscriptionID: parent,
                    periodRecordID: nil, kind: .manual, paymentDate: .today, money: server.money,
                    periodStart: nil, periodEnd: nil, note: "", attachmentReferences: []
                )))
            }
            try container.mainContext.save()
            @MainActor func page(_ id: UUID?) async throws -> [String: MCPJSONValue] {
                var args: [String: MCPJSONValue] = ["query": "vmiss", "categories": .array(["vps"])]
                args["subscriptionID"] = id.map { .string($0.uuidString) }
                return try await callData(.listPayments, arguments: args, services: services, context: context, token: token)
            }
            let scoped = try await page(server.id)
            #expect(try itemIDs(scoped) == [paymentID.uuidString])
            #expect(scoped["invalidRecordCount"] == 0)
            #expect(scoped["incomplete"] == false)
            for id in [input.id, selfLinked.id] {
                let invalid = try await page(id)
                #expect(try itemIDs(invalid).isEmpty)
                #expect(invalid["invalidRecordCount"] == 1)
                #expect(invalid["incomplete"] == true)
            }
            let global = try await page(nil)
            #expect(try itemIDs(global) == [paymentID.uuidString])
            #expect(global["invalidRecordCount"] == 2)
            #expect(global["incomplete"] == true)
        }
    }

    @Test func historyTraversalPreservesOrderErrorsAndRevisionAcrossPages() async throws {
        try await withFixture { services, context, token in
            let anchor = try LocalDate(iso8601Text: "2024-02-29")
            let inputs = DevelopmentSubscriptionDataset.make(referenceDate: anchor, count: 80)
            let history = DevelopmentSubscriptionDataset.makeHistory(for: inputs, referenceDate: anchor)
            let store = try #require(services.subscriptionStore)
            try await store.create(inputs, additionalPeriods: history.periods, payments: history.payments, recordsInitialPeriods: false)
            let database = try #require(services.modelContainer).mainContext
            let badPeriod = SubscriptionPeriodRecord(input: try #require(history.periods.first))
            badPeriod.id = UUID()
            badPeriod.sourceRaw = "invalid"
            database.insert(badPeriod)
            let badPayment = SubscriptionPaymentRecord(input: try #require(history.payments.first))
            badPayment.id = UUID()
            badPayment.kindRaw = "invalid"
            database.insert(badPayment)
            try database.save()
            let linked = Set(history.payments.compactMap(\.periodRecordID))
            var continuations: [(MCPToolName, [String: MCPJSONValue])] = []
            for tool in [MCPToolName.listPayments, .listPeriods] {
                let payments = tool == .listPayments
                let dateField = payments ? "paymentDate" : "start"
                var args: [String: MCPJSONValue] = ["pageSize": 23, "sort": .string(dateField), "direction": "descending"]
                args[payments ? "hasPeriod" : "hasPayment"] = true
                var ids: [String] = []
                var dates: [String] = []
                repeat {
                    let page = try await callData(tool, arguments: args, services: services, context: context, token: token)
                    #expect(page["invalidRecordCount"] == 1)
                    #expect(page["incomplete"] == true)
                    let pageIDs = try itemIDs(page)
                    #expect(!pageIDs.isEmpty && pageIDs.count <= 23)
                    ids.append(contentsOf: pageIDs)
                    dates.append(contentsOf: try itemIDs(page, field: dateField))
                    args["cursor"] = page["nextCursor"]
                    if ids.count == 23, args["cursor"] != nil { continuations.append((tool, args)) }
                } while args["cursor"] != nil && ids.count <= history.periods.count
                let expected = payments ? history.payments.map(\.id) : Array(linked)
                #expect(ids.count == expected.count)
                #expect(Set(ids) == Set(expected.map(\.uuidString)))
                #expect(dates == dates.sorted(by: >))
            }
            #expect(continuations.count == 2)
            _ = try await store.create(try #require(DevelopmentSubscriptionDataset.make(referenceDate: anchor, count: 1).first))
            for (tool, args) in continuations {
                let error = await businessError {
                    _ = try await callData(tool, arguments: args, services: services, context: context, token: token)
                }
                #expect(error?.code == .cursorStale)
            }
        }
    }

    @Test func combinedSubscriptionFiltersRetainExpiryOrderAcrossPages() async throws {
        try await withFixture { services, context, token in
            let anchor = try LocalDate(iso8601Text: "2024-02-29")
            let inputs = DevelopmentSubscriptionDataset.make(referenceDate: anchor)
            let store = try #require(services.subscriptionStore)
            try await store.create(inputs, recordsInitialPeriods: false)
            let expected = inputs.filter {
                $0.managementState == .active && $0.billingKind == .recurring && $0.expiry.map { $0 >= anchor } == true
            }.sorted {
                if let left = $0.expiry, let right = $1.expiry, left != right { return left > right }
                return $0.id < $1.id
            }
            var args: [String: MCPJSONValue] = [
                "managementStates": .array(["active"]), "billingKinds": .array(["recurring"]),
                "categories": .array(ServiceCategory.allCases.map { .string($0.rawValue) }),
                "currencies": .array(Set(inputs.map(\.money.currency)).map { .string($0.rawValue) }),
                "expiryStatuses": .array(["future", "dueToday"]), "referenceDate": .string(anchor.iso8601Text),
                "sort": "expiry", "direction": "descending", "pageSize": 31
            ]
            var ids: [String] = []
            repeat {
                let page = try await callData(.searchSubscriptions, arguments: args, services: services, context: context, token: token)
                ids.append(contentsOf: try itemIDs(page))
                args["cursor"] = page["nextCursor"]
            } while args["cursor"] != nil && ids.count <= inputs.count
            #expect(ids == expected.map(\.id.uuidString))
        }
    }

    @Test func paymentSearchUsesActualCurrencyAndCurrentSubscriptionMetadata() async throws {
        try await withFixture { services, context, token in
            let server = try await createSubscription(services, name: "VMISS", category: .vps)
            let other = try await createSubscription(services, name: "Editor")
            let store = try #require(services.modelContainer).mainContext
            let start = try LocalDate(iso8601Text: "2023-12-31")
            let end = try LocalDate(iso8601Text: "2024-02-29")
            let periodID = UUID()
            store.insert(SubscriptionPeriodRecord(input: .init(
                id: periodID, subscriptionID: server.id, billingKind: .recurring, cycleMonths: 1,
                start: start, end: end, money: server.money
            )))
            @MainActor func insert(
                _ parent: UUID, date: LocalDate, money: Money, link: UUID? = nil
            ) -> String {
                let id = UUID()
                store.insert(SubscriptionPaymentRecord(input: .init(
                    id: id, subscriptionID: parent, periodRecordID: link,
                    kind: link == nil ? .manual : .renewal, paymentDate: date, money: money,
                    periodStart: start, periodEnd: end, note: link == nil ? "" : "Discount",
                    attachmentReferences: []
                )))
                if link != nil {
                    store.insert(SubscriptionPaymentAttachmentItemRecord(
                        paymentID: id, reference: PaymentAttachmentReference.make(contentHash: String(repeating: "a", count: 64)),
                        sortOrder: 0
                    ))
                }
                return id.uuidString
            }
            let paid = insert(server.id, date: end, money: Money(minorUnits: 451, currency: .usd), link: periodID)
            let zero = insert(other.id, date: start, money: Money(minorUnits: 0, currency: .usd))
            let yen = insert(server.id, date: try #require(end.addingDays(1)), money: Money(minorUnits: 451, currency: .jpy))
            try store.save()

            @MainActor func ids(_ args: [String: MCPJSONValue]) async throws -> [String] {
                try itemIDs(await callData(.listPayments, arguments: args, services: services, context: context, token: token))
            }
            #expect(try await ids(["sort": "paymentDate"]) == [zero, paid, yen])
            #expect(try await ids(["paymentDateFrom": "2023-12-31", "paymentDateTo": "2024-02-29", "sort": "paymentDate"]) == [zero, paid])
            #expect(try await ids(["query": " miss ", "categories": .array(["tools"]) ]).isEmpty)
            #expect(try await ids(["categories": .array(["tools"])]) == [zero])
            #expect(try await ids(["query": "editor"]) == [zero])
            #expect(try await ids(["noteQuery": "discount"]) == [paid])
            #expect(try await ids(["hasAttachments": true]) == [paid])
            #expect(try await ids(["hasPeriod": false, "sort": "paymentDate"]) == [zero, yen])
            #expect(try await ids(["kinds": .array(["renewal"])]) == [paid])
            #expect(try await ids(["subscriptionID": .string(server.id.uuidString), "hasAttachments": false]) == [yen])
            #expect(try await ids(["currencies": .array(["JPY"]), "minAmount": "451", "maxAmount": "451"]) == [yen])
            #expect(try await ids(["currencies": .array(["usd"]), "maxAmount": "0"]) == [zero])
            #expect(try await ids(["currencies": .array(["USD"]), "minAmount": "4.51", "hasPeriod": true]) == [paid])
            try await assertListPagination(
                .listPayments, filters: ["currencies": .array(["usd"]), "sort": "amount", "direction": "descending"],
                expected: [paid, zero], changed: ["hasPeriod": true], services: services, context: context, token: token
            )
        }
    }

    @Test func periodSearchIncludesBoundariesAndRequiresExplicitLinks() async throws {
        try await withFixture { services, context, token in
            let first = try await createSubscription(services, name: "First")
            let second = try await createSubscription(services, name: "Second")
            let store = try #require(services.modelContainer).mainContext
            let leapDay = try LocalDate(iso8601Text: "2024-02-29")
            let january = try LocalDate(iso8601Text: "2024-01-31")
            let march = try LocalDate(iso8601Text: "2024-03-31")
            let past = UUID(), current = UUID(), lifetime = UUID()
            store.insert(SubscriptionPeriodRecord(input: .init(
                id: current, subscriptionID: second.id, billingKind: .recurring, cycleMonths: 1,
                start: leapDay, end: march, money: nil, source: .renewal
            )))
            store.insert(SubscriptionPeriodRecord(input: .init(
                id: past, subscriptionID: first.id, billingKind: .recurring, cycleMonths: 1,
                start: january, end: leapDay, money: first.money, source: .initial
            )))
            store.insert(SubscriptionPeriodRecord(input: .init(
                id: lifetime, subscriptionID: first.id, billingKind: .lifetime, cycleMonths: nil,
                start: march, end: nil, money: nil, source: .legacy
            )))
            for _ in 0..<2 {
                store.insert(SubscriptionPaymentRecord(input: .init(
                    id: UUID(), subscriptionID: first.id, periodRecordID: past, kind: .manual,
                    paymentDate: january, money: first.money, periodStart: january, periodEnd: leapDay,
                    note: "", attachmentReferences: []
                )))
            }
            store.insert(SubscriptionPaymentRecord(input: .init(
                id: UUID(), subscriptionID: second.id, periodRecordID: nil, kind: .manual,
                paymentDate: leapDay, money: second.money, periodStart: leapDay, periodEnd: march,
                note: "", attachmentReferences: []
            )))
            try store.save()
            @MainActor func ids(_ args: [String: MCPJSONValue]) async throws -> [String] {
                try itemIDs(await callData(.listPeriods, arguments: args, services: services, context: context, token: token))
            }
            #expect(try await ids(["hasPayment": true]) == [past.uuidString])
            #expect(try await ids(["hasPayment": false, "sort": "start"]) == [current.uuidString, lifetime.uuidString])
            #expect(try await ids(["subscriptionID": .string(first.id.uuidString), "hasPayment": false]) == [lifetime.uuidString])
            #expect(try await ids(["startFrom": "2024-02-29", "startTo": "2024-02-29"]) == [current.uuidString])
            #expect(try await ids(["endFrom": "2024-02-29", "endTo": "2024-02-29"]) == [past.uuidString])
            #expect(try await ids(["sources": .array(["renewal"]), "cycleMonths": .array([1])]) == [current.uuidString])
            #expect(try await ids(["cycleMonths": .array([12])]).isEmpty)
            #expect(try await ids(["billingKinds": .array(["lifetime"]), "isCurrent": true, "referenceDate": "2025-01-01"]) == [lifetime.uuidString])
            #expect(try await ids(["isCurrent": false, "referenceDate": "2024-02-29"]) == [lifetime.uuidString])
            try await assertListPagination(
                .listPeriods, filters: ["isCurrent": true, "referenceDate": "2024-02-29", "sort": "start", "direction": "descending"],
                expected: [current.uuidString, past.uuidString], changed: ["referenceDate": "2024-03-01"],
                services: services, context: context, token: token
            )
        }
    }

    @Test func templateSearchSeparatesFreeFromUnpricedAndRespectsOverrides() async throws {
        try await withFixture { services, context, token in
            let templates = try #require(services.templateStore)
            let categories = try #require(services.templateCategoryStore)
            let assignments = try #require(services.builtinTemplateCategoryStore)
            let builtin = try #require(services.builtinTemplates?.templates.first)
            let category = UUID(), free = UUID(), unpriced = UUID()
            try await categories.save(.init(id: category, expectedRevision: nil, name: "Cloud"))
            try await assignments.assign(.custom(category), toBuiltinTemplate: builtin.id, expectedRevision: nil)
            try await templates.save(.init(
                id: free, expectedRevision: nil, name: "Alpha", aliases: ["Cloud Worker"], category: .other,
                customCategoryID: category, symbolName: "cloud", iconResourceName: nil, iconURLString: nil,
                suggestedBillingKind: .recurring, suggestedCycleMonths: 12,
                suggestedMoney: Money(minorUnits: 0, currency: .usd), currency: .usd
            ))
            try await templates.save(.init(
                id: unpriced, expectedRevision: nil, name: "Beta", aliases: [], category: .other,
                customCategoryID: nil, symbolName: "calendar", iconResourceName: nil, iconURLString: nil,
                suggestedBillingKind: .lifetime, suggestedCycleMonths: nil, suggestedMoney: nil, currency: .jpy
            ))
            let freeKey = TemplateKey.user(free).stableID
            let unpricedKey = TemplateKey.user(unpriced).stableID
            @MainActor func keys(_ args: [String: MCPJSONValue]) async throws -> [String] {
                let page = try await callData(.listTemplates, arguments: args, services: services, context: context, token: token)
                return try itemIDs(page, field: "key")
            }
            let custom = MCPJSONValue.array([.string(category.uuidString)])
            #expect(try await keys(["source": "builtin", "customCategoryIDs": custom]) == [builtin.id])
            #expect(try await keys(["source": "user", "categories": .array(["other"])]) == [unpricedKey])
            #expect(try await keys(["source": "user", "hasPrice": true]) == [freeKey])
            #expect(try await keys(["source": "user", "billingKinds": .array(["lifetime"])]) == [unpricedKey])
            #expect(try await keys(["source": "user", "currencies": .array(["jpy"])]) == [unpricedKey])
            #expect(try await keys(["source": "user", "cycleMonths": .array([1])]).isEmpty)
            #expect(try await keys([
                "source": "user", "query": " worker ", "customCategoryIDs": custom,
                "billingKinds": .array(["recurring"]), "cycleMonths": .array([12]), "currencies": .array(["usd"])
            ]) == [freeKey])
            try await assertListPagination(
                .listTemplates, filters: ["source": "user", "categories": .array(["other"]), "customCategoryIDs": custom],
                expected: [freeKey, unpricedKey], changed: ["hasPrice": false], services: services, context: context, token: token
            )
        }
    }

    @Test func historyAndTemplateSearchRejectAmbiguousOrInvalidBounds() async throws {
        try await withFixture { services, context, token in
            let cases: [(MCPToolName, [String: MCPJSONValue], MCPBusinessErrorCode)] = [
                (.listPayments, ["paymentDateFrom": "2025-01-01", "paymentDateTo": "2024-12-31"], .invalidFieldValue),
                (.listPayments, ["sort": "amount"], .invalidFieldValue),
                (.listPayments, ["currencies": .array(["USD", "CAD"]), "minAmount": "1"], .invalidFieldValue),
                (.listPayments, ["currencies": .array(["USD"]), "minAmount": "2", "maxAmount": "1"], .invalidFieldValue),
                (.listPayments, ["currencies": .array(["JPY"]), "minAmount": "0.01"], .invalidMoney),
                (.listPayments, ["currencies": .array(["USD"]), "maxAmount": "92233720368547758.08"], .invalidMoney),
                (.listPeriods, ["startFrom": "2024-03-01", "startTo": "2024-02-29"], .invalidFieldValue),
                (.listPeriods, ["endFrom": "2024-03-01", "endTo": "2024-02-29"], .invalidFieldValue),
                (.listPeriods, ["referenceDate": "2025-02-29"], .invalidFieldValue),
                (.listTemplates, ["cycleMonths": .array([0])], .invalidFieldValue),
                (.listTemplates, ["customCategoryIDs": .array(["invalid"])], .invalidFieldValue)
            ]
            for (tool, arguments, code) in cases {
                let error = await businessError {
                    _ = try await callData(tool, arguments: arguments, services: services, context: context, token: token)
                }
                #expect(error?.code == code, "\(tool) \(arguments)")
            }
        }
    }

    private func assertListPagination(
        _ tool: MCPToolName, filters: [String: MCPJSONValue], expected: [String], changed: [String: MCPJSONValue],
        services: AppServices, context: MCPAccessContext, token: String
    ) async throws {
        var arguments = filters
        arguments["pageSize"] = 1
        let field = tool == .listTemplates ? "key" : "id"
        let first = try await callData(tool, arguments: arguments, services: services, context: context, token: token)
        arguments["cursor"] = try #require(first["nextCursor"])
        let second = try await callData(tool, arguments: arguments, services: services, context: context, token: token)
        let ids = try itemIDs(first, field: field) + itemIDs(second, field: field)
        #expect(ids == expected)
        #expect(second["nextCursor"] == nil)
        arguments.merge(changed) { _, new in new }
        let error = await businessError {
            _ = try await callData(tool, arguments: arguments, services: services, context: context, token: token)
        }
        #expect(error?.code == .cursorInvalid)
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

    @Test func searchSeparatesExpiryFromManagementAndUsesInclusiveLocalDays() async throws {
        try await withFixture { services, context, token in
            let anchor = try LocalDate(iso8601Text: "2024-02-29")
            let past = try await createSubscription(services, name: "A", expiry: anchor.addingDays(-1), renews: true)
            let today = try await createSubscription(services, name: "B", expiry: anchor)
            let inactive = try await createSubscription(services, name: "C", expiry: anchor, state: .inactive)
            let future = try await createSubscription(services, name: "D", expiry: anchor.addingDays(1), renews: true)
            let unknown = try await createSubscription(services, name: "E")
            let lifetime = try await createSubscription(services, name: "F", kind: .lifetime)
            let renewal = try await createSubscription(services, name: "G", expiry: anchor, renews: true)

            @MainActor func matches(_ filters: [String: MCPJSONValue]) async throws -> [String] {
                var arguments = filters
                arguments["referenceDate"] = .string(anchor.iso8601Text)
                arguments["sort"] = "name"
                arguments["direction"] = "ascending"
                let page = try await callData(
                    .searchSubscriptions, arguments: arguments, services: services, context: context, token: token
                )
                return try itemIDs(page)
            }

            let dueToday = try await matches(["expiryStatuses": .array(["dueToday"])])
            #expect(dueToday == [today, inactive, renewal].map(\.id.uuidString))
            #expect(try await matches([
                "expiryStatuses": .array(["dueToday"]), "managementStates": .array(["active"]),
                "reminderEnabled": false, "automaticallyRenews": false
            ]) == [today.id.uuidString])
            let otherDates = try await matches(["expiryStatuses": .array(["expired", "future"])])
            #expect(otherDates == [past, future].map(\.id.uuidString))
            #expect(try await matches(["expiryStatuses": .array(["unknownDate"])]) == [unknown.id.uuidString])
            #expect(try await matches(["expiryStatuses": .array(["lifetime"])]) == [lifetime.id.uuidString])
            let range = try await matches(["minRemainingDays": -1, "maxRemainingDays": 0])
            #expect(range == [past, today, inactive, renewal].map(\.id.uuidString))
            #expect(try await matches(["minRemainingDays": 1]) == [future.id.uuidString])
            #expect(try await matches(["maxRemainingDays": -1]) == [past.id.uuidString])
            #expect(try await matches(["isPendingRenewal": true]) == [past, renewal].map { $0.id.uuidString })
            #expect(try await matches(["isPendingRenewal": false, "automaticallyRenews": true]) == [future.id.uuidString])
        }
    }

    @Test func searchCombinesPriceSharingSettingsAndSeparateNoteText() async throws {
        try await withFixture { services, context, token in
            let expiry = try LocalDate(iso8601Text: "2027-01-01")
            let cad = try #require(CurrencyCode(rawValue: "CAD"))
            let shared = try await createSubscription(
                services, name: "Compute A", expiry: expiry, currency: cad, shared: true,
                renews: true, note: "Renew in Toronto"
            )
            let ordinary = try await createSubscription(
                services, name: "Compute B", expiry: expiry, currency: .usd, reminder: true, note: "Toronto"
            )
            _ = try await createSubscription(services, name: "Toronto", expiry: expiry, currency: cad)
            await services.mcpAuthorization.setGlobalMode(.readOnly)
            let filters: [String: MCPJSONValue] = [
                "query": " compute ", "noteQuery": " TORONTO ", "currencies": .array(["cad", "USD"]),
                "referenceDate": "2026-12-31", "minRemainingDays": 1, "maxRemainingDays": 1,
                "categories": .array(["tools"]), "sort": "name", "direction": "ascending"
            ]
            @MainActor func matches(_ overrides: [String: MCPJSONValue]) async throws -> [String] {
                let page = try await callData(
                    .searchSubscriptions, arguments: filters.merging(overrides) { _, new in new },
                    services: services, context: context, token: token
                )
                return try itemIDs(page)
            }
            #expect(try await matches([:]) == [shared.id.uuidString, ordinary.id.uuidString])
            #expect(try await matches(["hasSharing": true]) == [shared.id.uuidString])
            #expect(try await matches(["hasSharing": false]) == [ordinary.id.uuidString])
            #expect(try await matches(["reminderEnabled": true]) == [ordinary.id.uuidString])
            #expect(try await matches(["automaticallyRenews": true, "reminderEnabled": false]) == [shared.id.uuidString])
            #expect(try await matches(["currencies": .array(["cad"])]) == [shared.id.uuidString])
            #expect(try await matches(["currencies": .array(["CNY"])]).isEmpty)
            #expect(try await matches(["query": "Toronto"]).isEmpty)
            #expect(try await matches(["noteQuery": "renew"]) == [shared.id.uuidString])
        }
    }

    @Test func searchPaginationBindsFiltersAndResolvedDate() async throws {
        try await withFixture { services, context, token in
            let expiry = try LocalDate(iso8601Text: "2026-12-15")
            _ = try await createSubscription(services, name: "A", expiry: expiry)
            let first = try await createSubscription(services, name: "B", expiry: expiry, note: "private | tag")
            let second = try await createSubscription(services, name: "C", expiry: expiry, note: "private | tag")
            var arguments: [String: MCPJSONValue] = [
                "noteQuery": "private | tag", "currencies": .array(["CNY", "USD"]),
                "referenceDate": "2026-12-15", "expiryStatuses": .array(["dueToday"]),
                "sort": "name", "direction": "ascending", "pageSize": 1
            ]
            let page = try await callData(
                .searchSubscriptions, arguments: arguments, services: services, context: context, token: token
            )
            #expect(try itemIDs(page) == [first.id.uuidString])
            guard case .string(let cursor)? = page["nextCursor"] else {
                Issue.record("Expected a second matching subscription")
                return
            }
            arguments["cursor"] = .string(cursor)
            arguments["currencies"] = .array(["usd", "cny"])
            let next = try await callData(
                .searchSubscriptions, arguments: arguments, services: services, context: context, token: token
            )
            #expect(try itemIDs(next) == [second.id.uuidString])
            #expect(next["nextCursor"] == nil)
            let changes: [String: MCPJSONValue] = [
                "noteQuery": "tag", "referenceDate": "2026-12-16", "hasSharing": false,
                "automaticallyRenews": false, "reminderEnabled": false, "isPendingRenewal": false,
                "minRemainingDays": 0, "maxRemainingDays": 0, "currencies": .array(["CNY"]),
                "expiryStatuses": .array(["future"])
            ]
            for (key, value) in changes {
                var changed = arguments
                changed[key] = value
                let error = await businessError {
                    _ = try await callData(
                        .searchSubscriptions, arguments: changed, services: services, context: context, token: token
                    )
                }
                #expect(error?.code == .cursorInvalid, "Changed filter: \(key)")
            }
        }
    }

    @Test func invalidSubscriptionFiltersReturnFieldErrors() async throws {
        try await withFixture { services, context, token in
            let invalid: [[String: MCPJSONValue]] = [
                ["minRemainingDays": 1, "maxRemainingDays": -1], ["referenceDate": "2025-02-29"],
                ["expiryStatuses": .array(["inactive"])], ["currencies": .array(["CA1"])],
                ["reminderEnabled": "false"]
            ]
            for filters in invalid {
                let error = await businessError {
                    _ = try await callData(
                        .searchSubscriptions, arguments: filters, services: services, context: context, token: token
                    )
                }
                #expect(error?.code == .invalidFieldValue)
            }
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
            let onExpiry = try await callData(
                .searchSubscriptions, arguments: ["referenceDate": "2026-12-31", "expiryStatuses": .array(["dueToday"])],
                services: services, context: context, token: token
            )
            #expect(onExpiry == page)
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
            let operation = try await services.mcpMutations.operation(id: id, credentialID: context.credential.id)
            let expiration = try #require(formatter.date(from: expiresAt))
            #expect(expiresAt.hasSuffix("Z"))
            #expect(abs(expiration.timeIntervalSince(operation.expiresAt)) < 1)
        }
    }

    private func createSubscription(
        _ services: AppServices,
        name: String,
        category: ServiceCategory = .tools,
        id: UUID? = nil,
        expiry: LocalDate? = nil,
        state: ManagementState = .active,
        kind: BillingKind = .recurring,
        currency: CurrencyCode = .cny,
        shared: Bool = false,
        renews: Bool = false,
        reminder: Bool = false,
        note: String = ""
    ) async throws -> SubscriptionDTO {
        let id = id ?? UUID()
        let sharing = shared ? SubscriptionSharingPlan(
            role: .participant, purchaseMoney: nil, members: [.init(id: UUID(), name: "Other", money: nil)]
        ) : nil
        try await services.subscriptionMutations.create(SubscriptionCreateInput(
            id: id,
            name: name,
            symbolName: "calendar",
            iconResourceName: nil,
            iconURLString: nil,
            category: category,
            managementState: state,
            billingKind: kind,
            periodStart: nil,
            expiry: expiry,
            cycleMonths: kind == .recurring ? 1 : nil,
            money: Money(minorUnits: 1_000, currency: currency),
            sharing: sharing,
            note: note,
            reminderEnabled: reminder,
            automaticallyRenews: renews
        ))
        return try await services.automationQueries.subscription(id: id).subscription
    }

    private func callData(
        _ tool: MCPToolName,
        arguments: [String: MCPJSONValue],
        services: AppServices,
        context: MCPAccessContext,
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

    private func itemIDs(_ page: [String: MCPJSONValue], field: String = "id") throws -> [String] {
        guard case .array(let items)? = page["items"] else {
            throw MCPBusinessError(.internalError, message: "Expected query page items")
        }
        return try items.map { item in
            guard case .object(let values) = item,
                  case .string(let id)? = values[field] else {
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
        _ body: @MainActor (AppServices, MCPAccessContext, String) async throws -> Void
    ) async throws {
        let suiteName = "PeriodicTests.MCPQueryRegression.\(UUID().uuidString)"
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
