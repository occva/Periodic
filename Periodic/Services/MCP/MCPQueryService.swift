import Foundation

struct MCPSearchSubscriptionsInput: Codable, Sendable {
    let query: String?
    let managementStates: [String]?
    let billingKinds: [String]?
    let categories: [String]?
    let sort: String?
    let direction: String?
    let pageSize: Int?
    let cursor: String?
}

struct MCPSubscriptionIDInput: Codable, Sendable {
    let subscriptionID: UUID
}

struct MCPSubscriptionListInput: Codable, Sendable {
    let subscriptionID: UUID
    let pageSize: Int?
    let cursor: String?
}

struct MCPPageInput: Codable, Sendable {
    let pageSize: Int?
    let cursor: String?
}

struct MCPSubscriptionChildIDInput: Codable, Sendable {
    let subscriptionID: UUID
    let id: UUID
}

struct MCPUpcomingInput: Codable, Sendable {
    let days: Int?
    let referenceDate: LocalDate?
    let pageSize: Int?
    let cursor: String?
}

struct MCPOverviewInput: Codable, Sendable {
    let referenceDate: LocalDate?
    let baseCurrency: String?
    let ratePolicy: String?
}
struct MCPTemplateListInput: Codable, Sendable {
    let query: String?
    let source: String?
    let pageSize: Int?
    let cursor: String?
}

struct MCPTemplateIDInput: Codable, Sendable {
    let key: String
}

struct MCPAppleIconSearchInput: Codable, Sendable {
    let query: String
    let country: String?
    let limit: Int?
}

struct MCPAppleIconCandidateDTO: Codable, Sendable {
    let id: Int64
    let name: String
    let artistName: String
    let selectionToken: String
    let expiresAt: Date
}

@MainActor
final class MCPQueryService {
    private let services: AppServices
    private let iconTokens = MCPAppleIconSelectionTokenStore()

    init(services: AppServices) {
        self.services = services
    }

    func capabilities(context: MCPClientAccessContext) async throws -> MCPCapabilitiesDTO {
        let metadata = try await services.automationQueries.datasetMetadata()
        let tools = MCPToolContracts.all
            .filter { $0.isAvailable(under: context.policy) }
            .map(\.name.rawValue)
        return MCPCapabilitiesDTO(
            serverVersion: AppReleaseInfo.current.version,
            protocolVersion: MCPProtocolRouter.protocolVersion,
            dtoVersion: 1,
            globalMode: context.policy.globalMode,
            clientMode: context.policy.clientMode,
            effectiveMode: context.policy.effectiveMode,
            permissions: context.policy.effectivePermissions.sorted { $0.rawValue < $1.rawValue },
            datasetID: metadata.id,
            datasetRevision: String(metadata.revision),
            tools: tools
        )
    }

    func searchSubscriptions(
        _ input: MCPSearchSubscriptionsInput,
        context: MCPClientAccessContext
    ) async throws -> MCPPage<MCPSubscriptionDTO> {
        let result = try await services.automationQueries.subscriptions()
        let metadata = try await services.automationQueries.datasetMetadata()
        let signature = searchSignature(input)
        let offset: Int
        if let value = input.cursor {
            let cursor = try MCPPageCursor.decode(value)
            try cursor.validate(
                metadata: metadata,
                clientID: context.client.id,
                toolName: .searchSubscriptions,
                querySignature: signature
            )
            offset = cursor.nextOffset
        } else {
            offset = 0
        }

        let query = input.query?.trimmingCharacters(in: .whitespacesAndNewlines)
        let states = Set(input.managementStates ?? [])
        let billingKinds = Set(input.billingKinds ?? [])
        let categories = Set(input.categories ?? [])
        var values = result.subscriptions.filter { value in
            if let query, !query.isEmpty {
                let matches = value.name.localizedCaseInsensitiveContains(query)
                    || value.category.rawValue.localizedCaseInsensitiveContains(query)
                    || (context.policy.allows(.notesRead) && value.accountLabel?.localizedCaseInsensitiveContains(query) == true)
                if !matches { return false }
            }
            if !states.isEmpty, !states.contains(value.managementState.rawValue) { return false }
            if !billingKinds.isEmpty, !billingKinds.contains(value.billingKind.rawValue) { return false }
            if !categories.isEmpty, !categories.contains(value.category.rawValue) { return false }
            return true
        }
        let ascending = input.direction == "ascending"
        let less: (SubscriptionDTO, SubscriptionDTO) -> Bool = { lhs, rhs in
            switch input.sort ?? "updatedAt" {
            case "name":
                let comparison = lhs.name.localizedStandardCompare(rhs.name)
                return comparison == .orderedSame
                    ? lhs.id.uuidString < rhs.id.uuidString
                    : comparison == .orderedAscending
            case "expiry":
                return self.expiryLess(lhs, rhs, ascending: ascending)
            default:
                return lhs.updatedAt == rhs.updatedAt
                    ? lhs.id.uuidString < rhs.id.uuidString
                    : lhs.updatedAt < rhs.updatedAt
            }
        }
        values.sort {
            input.sort == "expiry" ? less($0, $1) : (ascending ? less($0, $1) : less($1, $0))
        }
        return try makePage(
            items: values.map { MCPSubscriptionDTO($0, policy: context.policy) },
            pageSize: input.pageSize,
            offset: offset,
            metadata: metadata,
            context: context,
            tool: .searchSubscriptions,
            querySignature: signature,
            incomplete: result.invalidRecordCount > 0,
            invalidRecordCount: result.invalidRecordCount
        )
    }

    func subscription(
        id: UUID,
        context: MCPClientAccessContext
    ) async throws -> MCPSubscriptionDTO {
        do {
            let value = try await services.automationQueries.subscription(id: id)
            return MCPSubscriptionDTO(value.subscription, policy: context.policy)
        } catch SubscriptionStore.StoreError.notFound {
            throw MCPBusinessError(.entityNotFound, message: "订阅不存在。")
        }
    }

    func upcoming(
        _ input: MCPUpcomingInput,
        context: MCPClientAccessContext
    ) async throws -> MCPPage<MCPSubscriptionDTO> {
        let days = input.days ?? 30
        guard [7, 15, 30].contains(days) else {
            throw MCPBusinessError(.invalidFieldValue, message: "days 只支持 7、15 或 30。")
        }
        let referenceDate = input.referenceDate ?? .today
        let metadata = try await services.automationQueries.datasetMetadata()
        let signature = "days=\(days)|referenceDate=\(referenceDate.iso8601Text)|pageSize=\(normalizedPageSize(input.pageSize))"
        let offset = try pageOffset(
            cursor: input.cursor,
            metadata: metadata,
            context: context,
            tool: .getUpcoming,
            querySignature: signature
        )
        let result = try await services.automationQueries.upcomingResult(
            within: days,
            referenceDate: referenceDate
        )
        return try makePage(
            items: result.subscriptions.map { MCPSubscriptionDTO($0, policy: context.policy) },
            pageSize: input.pageSize,
            offset: offset,
            metadata: metadata,
            context: context,
            tool: .getUpcoming,
            querySignature: signature,
            incomplete: result.invalidRecordCount > 0,
            invalidRecordCount: result.invalidRecordCount
        )
    }

    func overview(_ input: MCPOverviewInput, context: MCPClientAccessContext) async throws -> MCPOverviewDTO {
        let referenceDate = input.referenceDate ?? .today
        let snapshot = try await services.automationQueries.overview(referenceDate: referenceDate)
        let baseCurrency: CurrencyCode
        if let rawValue = input.baseCurrency {
            guard let value = CurrencyCode(rawValue: rawValue) else {
                throw MCPBusinessError(.invalidMoney, message: "baseCurrency 无效。")
            }
            baseCurrency = value
        } else {
            baseCurrency = services.exchangeRateBaseCurrency
        }
        let currencies = Set(snapshot.currencyForecasts.map(\.currency))
        if currencies.isEmpty || currencies == Set([baseCurrency]) {
            let total = snapshot.currencyForecasts.reduce(Decimal.zero) { $0 + $1.monthly }
            return MCPOverviewDTO(
                snapshot,
                referenceDate: referenceDate,
                baseCurrency: baseCurrency,
                approximateMonthlyTotal: Money.displayNumber(total, currency: baseCurrency),
                rateDate: nil,
                rateSource: "identity",
                isStale: false,
                conversionStatus: "available"
            )
        }
        let catalog: ExchangeRateCatalog?
        switch input.ratePolicy ?? "cachedOnly" {
        case "cachedOnly":
            catalog = await services.exchangeRates.cachedCatalog(baseCurrency: baseCurrency)
        case "refreshIfNeeded":
            guard context.policy.allows(.exchangeRatesRefresh) else {
                throw MCPBusinessError(.sensitiveScopeDenied, message: "客户端没有刷新参考汇率的权限。")
            }
            catalog = try await services.exchangeRates.latestCatalog(baseCurrency: baseCurrency)
        default:
            throw MCPBusinessError(.invalidFieldValue, message: "ratePolicy 无效。")
        }
        guard let catalog,
              currencies.allSatisfy({ catalog.ratesPerBaseUnit[$0.rawValue].map { $0 > 0 } == true }) else {
            return MCPOverviewDTO(
                snapshot,
                referenceDate: referenceDate,
                baseCurrency: baseCurrency,
                approximateMonthlyTotal: nil,
                rateDate: nil,
                rateSource: nil,
                isStale: nil,
                conversionStatus: "unavailable"
            )
        }
        let total = snapshot.currencyForecasts.reduce(Decimal.zero) { partial, forecast in
            partial + forecast.monthly / (catalog.ratesPerBaseUnit[forecast.currency.rawValue] ?? 1)
        }
        return MCPOverviewDTO(
            snapshot,
            referenceDate: referenceDate,
            baseCurrency: baseCurrency,
            approximateMonthlyTotal: Money.displayNumber(total, currency: baseCurrency),
            rateDate: catalog.dateDescription(for: currencies.map(\.rawValue)),
            rateSource: "frankfurter",
            isStale: catalog.isStale,
            conversionStatus: "available"
        )
    }

    func periods(
        _ input: MCPSubscriptionListInput,
        context: MCPClientAccessContext
    ) async throws -> MCPPage<MCPPeriodDTO> {
        let metadata = try await services.automationQueries.datasetMetadata()
        let signature = "subscription=\(input.subscriptionID.uuidString)|pageSize=\(normalizedPageSize(input.pageSize))"
        let offset = try pageOffset(
            cursor: input.cursor,
            metadata: metadata,
            context: context,
            tool: .listPeriods,
            querySignature: signature
        )
        let result = try await services.automationQueries.loadPeriods(
            subscriptionID: input.subscriptionID
        )
        let values = result.items.sorted {
            $0.createdAt == $1.createdAt
                ? $0.id.uuidString < $1.id.uuidString
                : $0.createdAt < $1.createdAt
        }.map { MCPPeriodDTO($0, policy: context.policy) }
        return try makePage(
            items: values,
            pageSize: input.pageSize,
            offset: offset,
            metadata: metadata,
            context: context,
            tool: .listPeriods,
            querySignature: signature,
            incomplete: result.invalidRecordCount > 0,
            invalidRecordCount: result.invalidRecordCount
        )
    }

    func period(
        subscriptionID: UUID,
        id: UUID,
        context: MCPClientAccessContext
    ) async throws -> MCPPeriodDTO {
        let result = try await services.automationQueries.loadPeriods(subscriptionID: subscriptionID)
        guard let value = result.items.first(where: { $0.id == id }) else {
            if result.invalidRecordIDs.contains(id) {
                throw MCPBusinessError(.invalidStoredRecord, message: "周期记录无法读取。")
            }
            throw MCPBusinessError(.entityNotFound, message: "周期记录不存在。")
        }
        return MCPPeriodDTO(value, policy: context.policy)
    }

    func payments(
        _ input: MCPSubscriptionListInput,
        context: MCPClientAccessContext
    ) async throws -> MCPPage<MCPPaymentDTO> {
        let metadata = try await services.automationQueries.datasetMetadata()
        let signature = "subscription=\(input.subscriptionID.uuidString)|pageSize=\(normalizedPageSize(input.pageSize))"
        let offset = try pageOffset(
            cursor: input.cursor,
            metadata: metadata,
            context: context,
            tool: .listPayments,
            querySignature: signature
        )
        let result = try await services.automationQueries.loadPayments(
            subscriptionID: input.subscriptionID
        )
        let values = result.items.sorted {
            $0.createdAt == $1.createdAt
                ? $0.id.uuidString < $1.id.uuidString
                : $0.createdAt < $1.createdAt
        }.map { MCPPaymentDTO($0, policy: context.policy) }
        return try makePage(
            items: values,
            pageSize: input.pageSize,
            offset: offset,
            metadata: metadata,
            context: context,
            tool: .listPayments,
            querySignature: signature,
            incomplete: result.invalidRecordCount > 0,
            invalidRecordCount: result.invalidRecordCount
        )
    }

    func payment(
        subscriptionID: UUID,
        id: UUID,
        context: MCPClientAccessContext
    ) async throws -> MCPPaymentDTO {
        let result = try await services.automationQueries.loadPayments(subscriptionID: subscriptionID)
        guard let value = result.items.first(where: { $0.id == id }) else {
            if result.invalidRecordIDs.contains(id) {
                throw MCPBusinessError(.invalidStoredRecord, message: "付款记录无法读取。")
            }
            throw MCPBusinessError(.entityNotFound, message: "付款记录不存在。")
        }
        return MCPPaymentDTO(value, policy: context.policy)
    }

    func templates(
        _ input: MCPTemplateListInput,
        context: MCPClientAccessContext
    ) async throws -> MCPPage<MCPTemplateDTO> {
        let source: TemplateSource
        if let rawSource = input.source {
            guard let value = TemplateSource(rawValue: rawSource) else {
                throw MCPBusinessError(.invalidFieldValue, message: "source 无效。")
            }
            source = value
        } else {
            source = .all
        }
        let query = input.query?.trimmingCharacters(in: .whitespacesAndNewlines)
        let metadata = try await services.automationQueries.datasetMetadata()
        let signature = "query=\(query ?? "")|source=\(source.rawValue)|pageSize=\(normalizedPageSize(input.pageSize))"
        let offset = try pageOffset(
            cursor: input.cursor,
            metadata: metadata,
            context: context,
            tool: .listTemplates,
            querySignature: signature
        )
        let values = try await services.automationQueries.templates().templates
            .filter { value in
                guard source == .all || value.source == source else { return false }
                guard let query, !query.isEmpty else { return true }
                return value.name.localizedCaseInsensitiveContains(query)
                    || value.aliases.contains { $0.localizedCaseInsensitiveContains(query) }
            }
            .sorted {
                let comparison = $0.name.localizedStandardCompare($1.name)
                return comparison == .orderedSame
                    ? $0.key.stableID < $1.key.stableID
                    : comparison == .orderedAscending
            }
            .map(MCPTemplateDTO.init)
        return try makePage(
            items: values,
            pageSize: input.pageSize,
            offset: offset,
            metadata: metadata,
            context: context,
            tool: .listTemplates,
            querySignature: signature
        )
    }

    func template(key: String) async throws -> MCPTemplateDTO {
        guard let value = try await services.automationQueries.templates().templates
            .first(where: { $0.key.stableID == key }) else {
            throw MCPBusinessError(.entityNotFound, message: "模板不存在。")
        }
        return MCPTemplateDTO(value)
    }

    func categories(
        _ input: MCPPageInput,
        context: MCPClientAccessContext
    ) async throws -> MCPPage<MCPCategoryDTO> {
        let metadata = try await services.automationQueries.datasetMetadata()
        let signature = "categories|pageSize=\(normalizedPageSize(input.pageSize))"
        let offset = try pageOffset(
            cursor: input.cursor,
            metadata: metadata,
            context: context,
            tool: .listTemplateCategories,
            querySignature: signature
        )
        let values = try await services.automationQueries.categories()
            .sorted {
                let comparison = $0.name.localizedStandardCompare($1.name)
                return comparison == .orderedSame
                    ? $0.id.uuidString < $1.id.uuidString
                    : comparison == .orderedAscending
            }
            .map(MCPCategoryDTO.init)
        return try makePage(
            items: values,
            pageSize: input.pageSize,
            offset: offset,
            metadata: metadata,
            context: context,
            tool: .listTemplateCategories,
            querySignature: signature
        )
    }

    func assignments(
        _ input: MCPPageInput,
        context: MCPClientAccessContext
    ) async throws -> MCPPage<MCPBuiltinAssignmentDTO> {
        let metadata = try await services.automationQueries.datasetMetadata()
        let signature = "builtin-assignments|pageSize=\(normalizedPageSize(input.pageSize))"
        let offset = try pageOffset(
            cursor: input.cursor,
            metadata: metadata,
            context: context,
            tool: .listBuiltinCategoryAssignments,
            querySignature: signature
        )
        let values = try await services.automationQueries.builtinAssignments()
            .sorted { $0.templateKey < $1.templateKey }
            .map(MCPBuiltinAssignmentDTO.init)
        return try makePage(
            items: values,
            pageSize: input.pageSize,
            offset: offset,
            metadata: metadata,
            context: context,
            tool: .listBuiltinCategoryAssignments,
            querySignature: signature
        )
    }

    func searchAppleIcons(
        _ input: MCPAppleIconSearchInput,
        clientID: UUID
    ) async throws -> [MCPAppleIconCandidateDTO] {
        let limit = min(max(input.limit ?? 12, 1), 30)
        let results = try await services.appleIconSearch.search(
            term: input.query,
            country: input.country ?? "cn",
            limit: limit
        )
        return await iconTokens.issue(results: results, clientID: clientID)
    }

    func consumeAppleIconToken(_ token: String, clientID: UUID) async throws -> URL {
        try await iconTokens.consume(token, clientID: clientID)
    }

    func validateAppleIconToken(_ token: String, clientID: UUID) async throws {
        _ = try await iconTokens.resolve(token, clientID: clientID, consume: false)
    }

    private func searchSignature(_ input: MCPSearchSubscriptionsInput) -> String {
        [
            input.query ?? "",
            (input.managementStates ?? []).sorted().joined(separator: ","),
            (input.billingKinds ?? []).sorted().joined(separator: ","),
            (input.categories ?? []).sorted().joined(separator: ","),
            input.sort ?? "updatedAt",
            input.direction ?? "descending",
            String(min(max(input.pageSize ?? 50, 1), 100))
        ].joined(separator: "|")
    }

    private func expiryLess(
        _ lhs: SubscriptionDTO,
        _ rhs: SubscriptionDTO,
        ascending: Bool
    ) -> Bool {
        switch (lhs.expiry, rhs.expiry) {
        case let (left?, right?):
            if left != right { return ascending ? left < right : left > right }
            return lhs.id.uuidString < rhs.id.uuidString
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        case (nil, nil):
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }
    private func pageOffset(
        cursor: String?,
        metadata: AutomationDatasetMetadata,
        context: MCPClientAccessContext,
        tool: MCPToolName,
        querySignature: String
    ) throws -> Int {
        guard let cursor else { return 0 }
        let value = try MCPPageCursor.decode(cursor)
        try value.validate(
            metadata: metadata,
            clientID: context.client.id,
            toolName: tool,
            querySignature: querySignature
        )
        return value.nextOffset
    }

    private func makePage<Item: Codable & Sendable>(
        items: [Item],
        pageSize requestedPageSize: Int?,
        offset: Int,
        metadata: AutomationDatasetMetadata,
        context: MCPClientAccessContext,
        tool: MCPToolName,
        querySignature: String,
        incomplete: Bool = false,
        invalidRecordCount: Int = 0
    ) throws -> MCPPage<Item> {
        let pageSize = normalizedPageSize(requestedPageSize)
        let start = min(offset, items.count)
        let end = min(start + pageSize, items.count)
        let nextCursor: String?
        if end < items.count {
            nextCursor = try MCPPageCursor(
                datasetID: metadata.id,
                datasetRevision: metadata.revision,
                clientID: context.client.id,
                toolName: tool,
                querySignature: querySignature,
                nextOffset: end
            ).encoded()
        } else {
            nextCursor = nil
        }
        return MCPPage(
            items: Array(items[start..<end]),
            nextCursor: nextCursor,
            incomplete: incomplete,
            invalidRecordCount: invalidRecordCount
        )
    }

    private func normalizedPageSize(_ value: Int?) -> Int {
        min(max(value ?? 50, 1), 100)
    }
}

private actor MCPAppleIconSelectionTokenStore {
    private struct Entry: Sendable {
        let clientID: UUID
        let url: URL
        let expiresAt: Date
    }

    private var entries: [String: Entry] = [:]

    func issue(results: [AppleIconSearchResult], clientID: UUID) -> [MCPAppleIconCandidateDTO] {
        removeExpired()
        return results.compactMap { result in
            guard let token = try? randomToken() else { return nil }
            let expiresAt = Date.now.addingTimeInterval(10 * 60)
            entries[token] = Entry(clientID: clientID, url: result.artworkURL, expiresAt: expiresAt)
            return MCPAppleIconCandidateDTO(
                id: result.id,
                name: result.name,
                artistName: result.artistName,
                selectionToken: token,
                expiresAt: expiresAt
            )
        }
    }

    func consume(_ token: String, clientID: UUID) throws -> URL {
        try resolve(token, clientID: clientID, consume: true)
    }

    func resolve(_ token: String, clientID: UUID, consume: Bool) throws -> URL {
        removeExpired()
        guard let entry = entries[token], entry.clientID == clientID else {
            throw MCPBusinessError(.invalidFieldValue, message: "Apple 图标选择令牌无效或已过期。")
        }
        if consume { entries.removeValue(forKey: token) }
        return entry.url
    }
    private func removeExpired() {
        let now = Date.now
        entries = entries.filter { $0.value.expiresAt > now }
    }

    private func randomToken() throws -> String {
        try MCPTokenGenerator.generate()
    }
}
