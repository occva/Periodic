import Foundation

struct MCPSubscriptionIDInput: Codable, Sendable {
    let subscriptionID: UUID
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
    private let historyPages = MCPHistoryPageIndex()

    init(services: AppServices) {
        self.services = services
    }

    func capabilities(context: MCPAccessContext) async throws -> MCPCapabilitiesDTO {
        let metadata = try await services.automationQueries.datasetMetadata()
        let tools = MCPToolContracts.all
            .filter { $0.isAvailable(under: context.policy) }
            .map(\.name.rawValue)
        return MCPCapabilitiesDTO(
            serverVersion: AppReleaseInfo.current.version,
            protocolVersion: MCPProtocolRouter.protocolVersion,
            dtoVersion: 2,
            globalMode: context.policy.globalMode,
            effectiveMode: context.policy.effectiveMode,
            permissions: context.policy.effectivePermissions.sorted { $0.rawValue < $1.rawValue },
            datasetID: metadata.id,
            datasetRevision: String(metadata.revision),
            tools: tools
        )
    }

    func searchSubscriptions(
        _ input: MCPSearchSubscriptionsInput,
        context: MCPAccessContext
    ) async throws -> MCPPage<MCPSubscriptionDTO> {
        let (search, signature) = try await input.prepare(pageSize: normalizedPageSize(input.pageSize))
        let metadata = try await services.automationQueries.datasetMetadata()
        let offset = try pageOffset(
            cursor: input.cursor,
            metadata: metadata,
            context: context,
            tool: .searchSubscriptions,
            querySignature: signature
        )
        let result = try await services.automationQueries.subscriptions()
        let values = await search.results(in: result.subscriptions)
        return try makePage(
            items: values.lazy.map(MCPSubscriptionDTO.init),
            pageSize: search.pageSize,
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
        context: MCPAccessContext
    ) async throws -> MCPSubscriptionDTO {
        do {
            let value = try await services.automationQueries.subscription(id: id)
            return MCPSubscriptionDTO(value.subscription)
        } catch SubscriptionStore.StoreError.notFound {
            throw MCPBusinessError(.entityNotFound, message: "订阅不存在。")
        }
    }

    func upcoming(
        _ input: MCPUpcomingInput,
        context: MCPAccessContext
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
            items: result.subscriptions.map(MCPSubscriptionDTO.init),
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

    func overview(_ input: MCPOverviewInput, context: MCPAccessContext) async throws -> MCPOverviewDTO {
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
                throw MCPBusinessError(.sensitiveScopeDenied, message: "当前全局模式不允许刷新参考汇率。")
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
        _ input: MCPPeriodListInput,
        context: MCPAccessContext
    ) async throws -> MCPPage<MCPPeriodDTO> {
        let search = try input.normalized(pageSize: normalizedPageSize(input.pageSize))
        let signature = try MCPPageCursor.digest(of: search)
        let metadata = try await services.automationQueries.datasetMetadata()
        let offset = try pageOffset(
            cursor: input.cursor,
            metadata: metadata,
            context: context,
            tool: .listPeriods,
            querySignature: signature
        )
        let queries = services.automationQueries
        return try await historyPages.page(
            key: .init(datasetID: metadata.id, revision: metadata.revision, credentialID: context.credential.id,
                       tool: .listPeriods, signature: signature),
            offset: offset, pageSize: normalizedPageSize(search.pageSize),
            prepare: {
                let result = try await queries.loadPeriods(
                    in: .init(subscriptionID: search.subscriptionID), hasPayment: search.hasPayment
                )
                return (await search.results(in: result.items), result.invalidRecordCount)
            },
            fetch: { try await queries.loadPeriods(in: .records($0)).items },
            transform: MCPPeriodDTO.init
        )
    }

    func period(
        subscriptionID: UUID,
        id: UUID,
        context: MCPAccessContext
    ) async throws -> MCPPeriodDTO {
        let result = try await services.automationQueries.loadPeriods(in: .subscription(subscriptionID))
        guard let value = result.items.first(where: { $0.id == id }) else {
            if result.invalidRecordIDs.contains(id) {
                throw MCPBusinessError(.invalidStoredRecord, message: "周期记录无法读取。")
            }
            throw MCPBusinessError(.entityNotFound, message: "周期记录不存在。")
        }
        return MCPPeriodDTO(value)
    }

    func payments(
        _ input: MCPPaymentListInput,
        context: MCPAccessContext
    ) async throws -> MCPPage<MCPPaymentDTO> {
        let search = try input.normalized(pageSize: normalizedPageSize(input.pageSize))
        let amountRange = try search.amountRange()
        let signature = try MCPPageCursor.digest(of: search)
        let metadata = try await services.automationQueries.datasetMetadata()
        let offset = try pageOffset(
            cursor: input.cursor,
            metadata: metadata,
            context: context,
            tool: .listPayments,
            querySignature: signature
        )
        let queries = services.automationQueries
        return try await historyPages.page(
            key: .init(datasetID: metadata.id, revision: metadata.revision, credentialID: context.credential.id,
                       tool: .listPayments, signature: signature),
            offset: offset, pageSize: normalizedPageSize(search.pageSize),
            prepare: {
                let result = try await queries.loadPayments(in: .init(subscriptionID: search.subscriptionID))
                let parents = search.needsSubscriptions ? try await queries.subscriptions(id: search.subscriptionID) : nil
                let values = await search.results(
                    in: result.items, subscriptions: parents?.subscriptions, amountRange: amountRange
                )
                return (values, result.invalidRecordCount + (parents?.invalidRecordCount ?? 0))
            },
            fetch: { try await queries.loadPayments(in: .records($0)).items },
            transform: MCPPaymentDTO.init
        )
    }

    func payment(
        subscriptionID: UUID,
        id: UUID,
        context: MCPAccessContext
    ) async throws -> MCPPaymentDTO {
        let result = try await services.automationQueries.loadPayments(in: .subscription(subscriptionID))
        guard let value = result.items.first(where: { $0.id == id }) else {
            if result.invalidRecordIDs.contains(id) {
                throw MCPBusinessError(.invalidStoredRecord, message: "付款记录无法读取。")
            }
            throw MCPBusinessError(.entityNotFound, message: "付款记录不存在。")
        }
        return MCPPaymentDTO(value)
    }

    func templates(
        _ input: MCPTemplateListInput,
        context: MCPAccessContext
    ) async throws -> MCPPage<MCPTemplateDTO> {
        let search = input.normalized(pageSize: normalizedPageSize(input.pageSize))
        let signature = try MCPPageCursor.digest(of: search)
        let metadata = try await services.automationQueries.datasetMetadata()
        let offset = try pageOffset(
            cursor: input.cursor,
            metadata: metadata,
            context: context,
            tool: .listTemplates,
            querySignature: signature
        )
        let snapshot = try await services.automationQueries.templates()
        let values = await search.results(in: snapshot.templates)
        return try makePage(
            items: values.lazy.map(MCPTemplateDTO.init),
            pageSize: search.pageSize,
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
        context: MCPAccessContext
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
        context: MCPAccessContext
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
        credentialID: UUID
    ) async throws -> [MCPAppleIconCandidateDTO] {
        let limit = min(max(input.limit ?? 12, 1), 30)
        let results = try await services.appleIconSearch.search(
            term: input.query,
            country: input.country ?? "cn",
            limit: limit
        )
        return await iconTokens.issue(results: results, credentialID: credentialID)
    }

    func consumeAppleIconToken(_ token: String, credentialID: UUID) async throws -> URL {
        try await iconTokens.consume(token, credentialID: credentialID)
    }

    func validateAppleIconToken(_ token: String, credentialID: UUID) async throws {
        _ = try await iconTokens.resolve(token, credentialID: credentialID, consume: false)
    }

    private func pageOffset(
        cursor: String?,
        metadata: AutomationDatasetMetadata,
        context: MCPAccessContext,
        tool: MCPToolName,
        querySignature: String
    ) throws -> Int {
        guard let cursor else { return 0 }
        let value = try MCPPageCursor.decode(cursor)
        try value.validate(
            metadata: metadata,
            credentialID: context.credential.id,
            toolName: tool,
            querySignature: querySignature
        )
        return value.nextOffset
    }

    private func makePage<Item: Codable & Sendable>(
        items: some RandomAccessCollection<Item>,
        pageSize requestedPageSize: Int?,
        offset: Int,
        metadata: AutomationDatasetMetadata,
        context: MCPAccessContext,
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
                credentialID: context.credential.id,
                toolName: tool,
                querySignature: querySignature,
                nextOffset: end
            ).encoded()
        } else {
            nextCursor = nil
        }
        return MCPPage(
            items: Array(items.dropFirst(start).prefix(pageSize)),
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
        let credentialID: UUID
        let url: URL
        let expiresAt: Date
    }

    private var entries: [String: Entry] = [:]

    func issue(results: [AppleIconSearchResult], credentialID: UUID) -> [MCPAppleIconCandidateDTO] {
        removeExpired()
        return results.compactMap { result in
            guard let token = try? randomToken() else { return nil }
            let expiresAt = Date.now.addingTimeInterval(10 * 60)
            entries[token] = Entry(
                credentialID: credentialID,
                url: result.artworkURL,
                expiresAt: expiresAt
            )
            return MCPAppleIconCandidateDTO(
                id: result.id,
                name: result.name,
                artistName: result.artistName,
                selectionToken: token,
                expiresAt: expiresAt
            )
        }
    }

    func consume(_ token: String, credentialID: UUID) throws -> URL {
        try resolve(token, credentialID: credentialID, consume: true)
    }

    func resolve(_ token: String, credentialID: UUID, consume: Bool) throws -> URL {
        removeExpired()
        guard let entry = entries[token], entry.credentialID == credentialID else {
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
