import Foundation
import Testing
@testable import Periodic

@MainActor
struct WorkspaceFeatureCacheTests {
    @Test func paymentActivityCacheUsesVersionAndSupportsForcedRefresh() async throws {
        let services = AppServices(inMemory: true)
        let store = try #require(services.subscriptionStore)
        let feature = PaymentActivityFeature()

        await feature.load(using: services)
        #expect(feature.hasLoaded)
        #expect(feature.snapshot.items.isEmpty)

        let subscriptions = DevelopmentSubscriptionDataset.make(
            referenceDate: .today,
            count: 8
        )
        let subscriptionIDs = Set(subscriptions.map(\.id))
        _ = try await feature.timelineLayout(subscriptionIDs: subscriptionIDs, referenceDate: .today)
        #expect(feature.cachedTimelineLayout(subscriptionIDs: subscriptionIDs, referenceDate: .today)?.events.isEmpty == true)
        let history = DevelopmentSubscriptionDataset.makeHistory(
            for: subscriptions,
            referenceDate: .today
        )
        try await store.create(
            subscriptions,
            additionalPeriods: history.periods,
            payments: history.payments,
            recordsInitialPeriods: false
        )
        #expect(!history.payments.isEmpty)

        await feature.load(using: services)
        #expect(feature.snapshot.items.isEmpty)

        await feature.load(using: services, force: true)
        #expect(feature.snapshot.items.count == history.payments.count)
        #expect(feature.cachedTimelineLayout(subscriptionIDs: subscriptionIDs, referenceDate: .today) == nil)
        let timeline = try await feature.timelineLayout(subscriptionIDs: subscriptionIDs, referenceDate: .today)
        #expect(Set(timeline.events.filter { $0.kind == .actual }.map(\.id))
            == Set(history.payments.map { "actual-\($0.id.uuidString)" }))
        #expect(feature.cachedTimelineLayout(subscriptionIDs: subscriptionIDs, referenceDate: .today) == timeline)
        let filteredIDs = Set(subscriptions.prefix(1).map(\.id))
        #expect(feature.cachedTimelineLayout(subscriptionIDs: filteredIDs, referenceDate: .today) == nil)
        let filtered = try await feature.timelineLayout(subscriptionIDs: filteredIDs, referenceDate: .today)
        #expect(filtered.events == timeline.events.filter { filteredIDs.contains($0.subscriptionID) })
        #expect(feature.cachedTimelineLayout(subscriptionIDs: subscriptionIDs, referenceDate: .today) == timeline)

        let reportYear = LocalDate.today.year
        let currencies = feature.snapshot.reportCurrencies(year: reportYear).union([.cny])
        let quote = ExchangeRateQuote(
            baseCurrency: .cny,
            date: LocalDate.today.displayText,
            ratesPerBaseUnit: Dictionary(uniqueKeysWithValues: currencies.map { ($0, Decimal(1)) }),
            isStale: false,
            source: .frankfurter
        )
        let report = try await feature.report(
            year: reportYear,
            baseCurrency: .cny,
            exchangeRateQuote: quote
        )
        #expect(report.items.count <= feature.snapshot.items.count)
        #expect(feature.cachedReport(year: reportYear, baseCurrency: .cny) != nil)
    }

    @Test func paymentWindowsReuseMenuReadUntilStoreRevisionChangesOrUserRefreshes() async throws {
        let services = AppServices(inMemory: true)
        let store = try #require(services.subscriptionStore)
        let today = LocalDate.today
        let menu = MenuBarFeature()
        await menu.reload(using: services, referenceDate: today, shouldLoadExchangeRates: false)
        let first = PaymentActivityFeature()
        await first.load(using: services, referenceDate: today)
        #expect(first.hasLoaded)
        #expect(await store.fullSubscriptionReadCount == 1)

        // The store commit can land before the main actor publishes its data version.
        let inputs = DevelopmentSubscriptionDataset.make(referenceDate: today, count: 8)
        let history = DevelopmentSubscriptionDataset.makeHistory(for: inputs, referenceDate: today)
        try await store.create(
            inputs,
            additionalPeriods: history.periods,
            payments: history.payments,
            recordsInitialPeriods: false
        )
        let reopened = PaymentActivityFeature()
        await reopened.load(using: services, referenceDate: today)
        #expect(Set(reopened.snapshot.items.map(\.id)) == Set(history.payments.map(\.id)))
        #expect(await store.fullSubscriptionReadCount == 2)

        let another = PaymentActivityFeature()
        await another.load(using: services, referenceDate: today)
        #expect(another.snapshot.items == reopened.snapshot.items)
        #expect(await store.fullSubscriptionReadCount == 2)
        await another.load(using: services, referenceDate: today, force: true)
        #expect(await store.fullSubscriptionReadCount == 3)
    }

    @Test func dashboardOnNewYearsDayMatchesCalendarPaymentsWithRenewalsDue() async throws {
        let date = try LocalDate(iso8601Text: "2027-01-01")
        let services = AppServices(inMemory: true)
        let store = try #require(services.subscriptionStore)
        let inputs = DevelopmentSubscriptionDataset.make(referenceDate: date)
        let history = DevelopmentSubscriptionDataset.makeHistory(for: inputs, referenceDate: date)
        try await store.create(
            inputs,
            additionalPeriods: history.periods,
            payments: history.payments,
            recordsInitialPeriods: false
        )
        let feature = PaymentActivityFeature()
        let request = feature.loadRequest(using: services, referenceDate: date)
        await feature.load(using: services, request: request)
        let actual = feature.snapshot.items(on: date)
        #expect(!actual.isEmpty)
        #expect(!feature.snapshot.renewalForecasts(on: date).isEmpty)
        let spending = try #require(feature.monthToDateSpending(for: request))
        let quote = ExchangeRateQuote(
            baseCurrency: .cny, date: date.displayText,
            ratesPerBaseUnit: [.cny: 1, .usd: Decimal(1) / 8, .jpy: 20, .kwd: Decimal(1) / 25],
            isStale: false, source: .frankfurter
        )
        let expected = try actual.reduce(Decimal.zero) { total, item in
            total + (try #require(quote.converting(item.money.decimalValue, from: item.money.currency)))
        }
        #expect(spending.paymentCount == actual.count)
        #expect(spending.total(in: .cny, using: quote) == expected)
    }

    @Test func paymentActivityCacheInvalidatesWhenReferenceDateChanges() async throws {
        let services = AppServices(inMemory: true)
        let feature = PaymentActivityFeature()
        let firstDate = try #require(LocalDate.today.addingDays(-1))
        let secondDate = LocalDate.today

        await feature.load(using: services, referenceDate: firstDate)
        let firstRevision = feature.snapshotRevision
        #expect(feature.snapshot.referenceDate == firstDate)
        let request = feature.loadRequest(using: services, referenceDate: secondDate)
        #expect(feature.monthToDateSpending(for: request) == nil)
        _ = try await feature.timelineLayout(subscriptionIDs: [], referenceDate: firstDate)
        #expect(feature.cachedTimelineLayout(subscriptionIDs: [], referenceDate: firstDate) != nil)
        #expect(feature.cachedTimelineLayout(subscriptionIDs: [], referenceDate: secondDate) == nil)

        await feature.load(using: services, referenceDate: secondDate)

        #expect(feature.snapshot.referenceDate == secondDate)
        #expect(feature.monthToDateSpending(for: request)?.paymentCount == 0)
        #expect(feature.snapshotRevision == firstRevision + 1)
        #expect(feature.cachedTimelineLayout(subscriptionIDs: [], referenceDate: firstDate) == nil)
    }

    @Test func cancellingPendingPaymentReloadLeavesSnapshotAvailableForRetry() async throws {
        let services = AppServices(inMemory: true)
        let feature = PaymentActivityFeature()
        let initial = try LocalDate(iso8601Text: "2026-11-27")
        let next = try LocalDate(iso8601Text: "2026-11-28")
        await feature.load(using: services, referenceDate: initial)
        let revision = feature.snapshotRevision
        let request = feature.loadRequest(using: services, referenceDate: next)

        let reload = feature.reload(using: services, request: request)
        feature.cancelPendingWork()
        await reload.value

        #expect(!feature.isLoading)
        #expect(feature.error == nil)
        #expect(feature.snapshotRevision == revision)
        #expect(feature.snapshot.referenceDate == initial)
        await feature.load(using: services, request: request)
        #expect(feature.snapshot.referenceDate == next)
    }

    @Test func cancelledReportDoesNotClearPreviouslyCachedQuote() async throws {
        let feature = PaymentActivityFeature()
        let quote = ExchangeRateQuote(
            baseCurrency: .cny,
            date: "2026-11-27",
            ratesPerBaseUnit: [.cny: 1],
            isStale: false,
            source: .identity
        )
        _ = try await feature.report(year: 2026, baseCurrency: .cny, exchangeRateQuote: quote)
        let task = Task { @MainActor in
            try await feature.report(
                year: 2025,
                baseCurrency: .usd,
                exchangeRateQuote: ExchangeRateQuote(
                    baseCurrency: .usd,
                    date: quote.date,
                    ratesPerBaseUnit: [.usd: 1],
                    isStale: false,
                    source: .identity
                )
            )
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(feature.cachedReport(year: 2026, baseCurrency: .cny) != nil)
        #expect(feature.cachedReport(year: 2025, baseCurrency: .usd) == nil)
    }

    @Test func cancelledPaymentTimelineRequestDoesNotPublishCache() async throws {
        let feature = PaymentActivityFeature()
        let referenceDate = try LocalDate(iso8601Text: "2026-11-27")
        let task = Task { @MainActor in
            try await feature.timelineLayout(subscriptionIDs: [], referenceDate: referenceDate)
        }
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("Cancelled timeline request returned a layout")
        } catch is CancellationError {
        } catch {
            Issue.record(error)
        }
        #expect(feature.cachedTimelineLayout(subscriptionIDs: [], referenceDate: referenceDate) == nil)
    }

    @Test func dashboardExchangeRateCacheInvalidatesWhenReferenceDateChanges() async throws {
        let feature = DashboardExchangeRates()
        let client = FrankfurterExchangeRateClient()
        let firstDate = try #require(LocalDate.today.addingDays(-1))
        let secondDate = LocalDate.today
        let firstRequest = DashboardExchangeRateRequest(
            baseCurrency: .cny,
            currencies: [.cny],
            referenceDate: firstDate,
            refreshRevision: 1
        )
        let secondRequest = DashboardExchangeRateRequest(
            baseCurrency: .cny,
            currencies: [.cny],
            referenceDate: secondDate,
            refreshRevision: 1
        )

        await feature.loadExchangeRates(using: client, request: firstRequest)
        #expect(feature.exchangeRateQuote?.date == firstDate.displayText)

        await feature.loadExchangeRates(using: client, request: secondRequest)

        #expect(feature.exchangeRateQuote?.date == secondDate.displayText)
    }

    @Test func cancelledDashboardLoadDoesNotPublishSharedQuote() async throws {
        let feature = DashboardExchangeRates()
        let (started, start) = AsyncStream<Void>.makeStream()
        let (blocked, release) = AsyncStream<Void>.makeStream()
        let client = FrankfurterExchangeRateClient(cacheURL: nil) { _ in
            start.finish()
            for await _ in blocked {}
            try Task.checkCancellation()
            return .init(
                data: Data(#"[{"date":"2026-11-27","base":"CNY","quote":"USD","rate":0.14}]"#.utf8),
                statusCode: 200
            )
        }
        let request = DashboardExchangeRateRequest(
            baseCurrency: .cny,
            currencies: [.usd],
            referenceDate: .today,
            refreshRevision: 1
        )
        let load = Task { @MainActor in
            await feature.loadExchangeRates(using: client, request: request)
        }
        for await _ in started {}
        load.cancel()
        release.finish()
        await load.value
        #expect(feature.exchangeRateQuote == nil)
        #expect(feature.exchangeRateError == nil)

        let quote = try await client.latestQuote(baseCurrency: .cny, currencies: [.usd])
        #expect(quote.ratesPerBaseUnit[.usd] == Decimal(string: "0.14"))
    }

    @Test func staleIconDataTaskCannotRemoveNewerTask() {
        let registry = IconDataTaskRegistry()
        let stale = registry.entry(for: "icon") { nil }
        registry.finish(stale, for: "icon")
        let current = registry.entry(for: "icon") { Data([1]) }

        registry.finish(stale, for: "icon")
        let reused = registry.entry(for: "icon") { Data([2]) }

        #expect(reused.token == current.token)
        registry.finish(current, for: "icon")
    }

    @Test func templateLibraryCacheUsesVersionAndSupportsForcedRefresh() async throws {
        let services = AppServices(inMemory: true)
        let store = try #require(services.templateStore)
        let feature = services.templateLibrary

        await feature.load(using: services)
        #expect(feature.hasLoaded)
        #expect(feature.userTemplates.isEmpty)

        try await store.save(ServiceTemplateInput(
            id: UUID(),
            expectedRevision: nil,
            name: "Cached Template",
            aliases: [],
            category: .tools,
            customCategoryID: nil,
            symbolName: "calendar",
            iconResourceName: nil,
            iconURLString: nil,
            suggestedBillingKind: .recurring,
            suggestedCycleMonths: 1,
            suggestedMoney: Money(minorUnits: 1_000, currency: .cny),
            currency: .cny
        ))

        await feature.load(using: services)
        #expect(feature.userTemplates.isEmpty)

        await feature.load(using: services, force: true)
        #expect(feature.userTemplates.map(\.name) == ["Cached Template"])
        #expect(feature.sortedTemplates.contains { $0.name == "Cached Template" })
    }

    @Test func templateCommitAfterCloseWaitsForNextPresentationToReload() async throws {
        let services = AppServices(inMemory: true)
        let library = services.templateLibrary
        await library.load(using: services)
        let input = ServiceTemplateInput(
            id: UUID(), expectedRevision: nil, name: "Saved after close", aliases: [],
            category: .tools, customCategoryID: nil, symbolName: "calendar",
            iconResourceName: nil, iconURLString: nil, suggestedBillingKind: .recurring,
            suggestedCycleMonths: 1, suggestedMoney: nil, currency: .cny
        )
        let save = Task { try await services.templateMutations.saveTemplate(input) }
        services.releaseForegroundCaches()
        try await save.value
        let staleLoad = Task { await library.load(using: services) }
        staleLoad.cancel()
        await staleLoad.value
        #expect(library.sortedTemplates.isEmpty)
        await library.load(using: services)
        #expect(library.userTemplates.map(\.name) == [input.name])
    }

    @Test func templateLibrarySortsVPSProvidersAlphabetically() async {
        let services = AppServices(inMemory: true)
        let feature = services.templateLibrary

        await feature.load(using: services)

        let vpsNames = feature.sortedTemplates
            .filter { $0.category == .vps }
            .map(\.name)
        #expect(vpsNames == [
            "Akamai Cloud", "阿里云", "AWS", "BandwagonHost", "CloudCone", "Cloudnium",
            "Contabo", "DigitalOcean", "DMIT", "Gcore", "Google Cloud", "Hetzner",
            "HostHatch", "Hostwinds", "华为云", "IBM Cloud", "IONOS", "LOCVPS",
            "Microsoft Azure", "netcup", "Oracle Cloud", "OVHcloud", "PPFlight",
            "RackNerd", "RAKsmart", "Scaleway", "腾讯云", "VMISS", "Vultr", "Zouter",
        ])
    }
}
